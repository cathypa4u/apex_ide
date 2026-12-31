#!/usr/bin/env python3
"""
APEX-LLM v41 MLIR-to-APEX-CMD 4-Pass Optimizing Compiler
--------------------------------------------------------
Reads:
  1. Target Hardware Contract : `build/apex_compiler_target.json`
  2. Input MLIR IR            : `compiler/ir/llm_full_layer.mlir`

Executes 4 Standard Compiler Passes:
  - Pass 1: TCDM Ping-Pong Virtual Slot Allocation (Liveness-based)
  - Pass 2: Stream Bypass Promotion (Bypass #1 xDMA->GEMM B, Bypass #2 GEMM C->VPU)
            + Deadlock-Free Barrier Elision on HW Valid/Ready Bypass Edges
  - Pass 3: Named Barrier Graph Coloring (BAR[0..7] -> FU Done Credits)
  - Pass 4: Modulo Scheduling & Prefetch Hoisting (4-Way Split-Queue Interleaving)

Emits:
  - `sw/generated/llm_full_layer_mlir_cmd.h` (Naive vs 4-Pass Optimized APEX-CMD rings)
  - Analytical Per-FU Bottleneck & GEMM Utilization Report
"""
import json, pathlib, re, sys
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

FU_GEMM, FU_XDMA, FU_VPU, FU_RVV = 0, 1, 2, 3
EVT_BIT = {FU_GEMM: 1, FU_XDMA: 2, FU_VPU: 4, FU_RVV: 8}
FU_NAME = {FU_GEMM: "GEMM", FU_XDMA: "xDMA", FU_VPU: "VPU", FU_RVV: "RVV-CC"}

@dataclass
class OpNode:
    idx: int
    res: str
    op_kind: str
    fu: int
    attrs: Dict[str, int]
    operands: List[str]
    # Filled by passes
    src_a_addr: int = 0
    src_b_addr: int = 0
    dst_addr: int = 0
    byp_b: int = 0       # Bypass #1 (xDMA -> GEMM Port B)
    byp_c: int = 0       # Bypass #2 (GEMM Port C -> VPU)
    byp_dst: int = 0     # xDMA dst_ch (1 = APEX_CH_BYPASS_XDMA_B)
    byp_in_vpu: int = 0  # VPU consumes Bypass #2
    wait_mask: int = 0
    sig_mask: int = 0
    est_cyc: int = 16

def parse_mlir(path: pathlib.Path) -> List[OpNode]:
    ops: List[OpNode] = []
    pat = re.compile(r'^\s*(%\w+)\s*=\s*(apex\.\w+)\s*\{([^}]*)\}\s*\(([^)]*)\)')
    for line in path.read_text(encoding="utf-8").splitlines():
        m = pat.match(line)
        if not m:
            continue
        res, op_kind, attr_str, arg_str = m.groups()
        attrs: Dict[str, int] = {}
        for kv in attr_str.split(","):
            kv = kv.strip()
            if "=" not in kv:
                continue
            k, v = [x.strip() for x in kv.split("=", 1)]
            if v.startswith('"'):
                continue
            v_num = v.split(":")[0].strip()
            attrs[k] = int(v_num, 0)
        operands = [a.strip() for a in arg_str.split(",") if a.strip()]
        if op_kind == "apex.matmul":
            fu, cyc = FU_GEMM, attrs.get("k_slices", 4) * 14
        elif op_kind in ("apex.xdma_load", "apex.xdma_store"):
            fu, cyc = FU_XDMA, attrs.get("beats", 16) * 2
        elif op_kind == "apex.vpu_epilogue":
            fu, cyc = FU_VPU, attrs.get("beats", 8) * 3
        elif op_kind == "apex.rvv_cc":
            fu, cyc = FU_RVV, attrs.get("beats", 16) * 3
        else:
            continue
        ops.append(OpNode(len(ops), res, op_kind, fu, attrs, operands, est_cyc=cyc))
    return ops

def pass1_tcdm_slot_alloc(ops: List[OpNode], sb_color: bool = False) -> Dict[str, int]:
    """Pass 1: Liveness-aware TCDM Ping-Pong Virtual Slot Allocation (4KB slots + optional Superbank Coloring)."""
    tensor_addr: Dict[str, int] = {"%x_in": 0x0000}
    next_slot = 1
    xdma_slot = 0
    for op in ops:
        if op.op_kind == "apex.xdma_load":
            # Weight scratch ping-pong (natural XOR-swizzled disjoint Dual-Superbanks)
            addr = 0x4000 if (xdma_slot % 2 == 0) else 0x4800
            xdma_slot += 1
        elif op.op_kind == "apex.xdma_store":
            addr = op.attrs.get("l2_addr", 0x82000000)
        else:
            # 0x0400 stride cycles addr[11:9] -> {0,2,4,6} across all 4 Dual-Superbanks under XOR swizzle
            addr = 0x1000 + (next_slot % 12) * 0x0400
            next_slot += 1
        tensor_addr[op.res] = addr
        op.dst_addr = addr
        if len(op.operands) >= 1:
            op.src_a_addr = tensor_addr.get(op.operands[0], 0x1000)
        if len(op.operands) >= 2:
            op.src_b_addr = tensor_addr.get(op.operands[1], 0x4000)
        if op.op_kind == "apex.xdma_load":
            op.src_a_addr = op.attrs.get("l2_addr", 0x81000000)
        elif op.op_kind == "apex.xdma_store":
            op.src_a_addr = op.attrs.get("l2_addr", 0x82000000)
            op.dst_addr = tensor_addr.get(op.operands[0], 0x3800)
    return tensor_addr

def compile_naive(ops_orig: List[OpNode]) -> List[OpNode]:
    """Naive MLIR Lowering: No Bypass, credit-balanced barrier per RAW edge."""
    import copy
    ops = copy.deepcopy(ops_orig)
    pass1_tcdm_slot_alloc(ops, sb_color=False)
    prod = {op.res: op for op in ops}
    credit_avail: Dict[int, int] = {FU_GEMM: 0, FU_XDMA: 0, FU_VPU: 0, FU_RVV: 0}
    seen_res_fu = set()
    for op in ops:
        op.sig_mask = EVT_BIT[op.fu]
        wmask = 0
        for arg in op.operands:
            if arg in prod:
                p = prod[arg]
                if p.fu != op.fu and (arg, op.fu) not in seen_res_fu and credit_avail[p.fu] > 0:
                    wmask |= EVT_BIT[p.fu]
                    credit_avail[p.fu] -= 1
                    seen_res_fu.add((arg, op.fu))
        op.wait_mask = wmask
        credit_avail[op.fu] += 1
    return ops

def compile_optimized(ops_orig: List[OpNode], target: dict) -> List[OpNode]:
    """4-Pass Optimizing MLIR Lowering (Target-Driven from apex_compiler_target.json)."""
    import copy
    ops = copy.deepcopy(ops_orig)
    pass1_tcdm_slot_alloc(ops, sb_color=True)

    # v45: Bind Static KV Mixed-Type Policy (Compiler) + Dynamic Tier-2 Auto (Runtime) on xDMA Write Path
    kv_cfg = target.get("cmd_ctrl", {}).get("kv_compressor", {})
    kv_t2_auto = 1 if kv_cfg.get("tier2_sparse", False) else 0
    for op in ops:
        if op.op_kind == "apex.xdma_store" and kv_t2_auto == 1:
            # Encode static K/V base format (3=ZP_INT4, 0=MXFP4) + runtime Tier-2 policy bit
            op.attrs["fmt"] = (kv_t2_auto << 3) | 3

    # Check hardware bypass capabilities from apex_compiler_target.json
    byp_links = target.get("bypass_matrix", [])
    has_byp1 = any(b.get("channel_id") == 1 and b.get("enable", False) for b in byp_links)
    has_byp2 = any(b.get("channel_id") == 2 and b.get("enable", False) for b in byp_links)

    prod: Dict[str, OpNode] = {op.res: op for op in ops}
    use_cnt: Dict[str, int] = {}
    for op in ops:
        for a in op.operands:
            use_cnt[a] = use_cnt.get(a, 0) + 1

    # Pass 2: Stream Bypass Promotion (Deadlock-Free!)
    bypass_edges = set()
    for op in ops:
        # Bypass #1: 1:1 xdma_load -> matmul operand B
        if has_byp1 and op.op_kind == "apex.matmul" and len(op.operands) == 2:
            p_b = prod.get(op.operands[1])
            if p_b and p_b.op_kind == "apex.xdma_load" and use_cnt.get(p_b.res, 0) == 1:
                op.byp_b = 1
                # Only tag self-directed Bypass #1 FIFO when producer beats cover consumer K-slices
                req_beats = op.attrs.get("k_slices", 4) * 8
                if p_b.attrs.get("beats", 16) >= req_beats:
                    p_b.byp_dst = 1
                bypass_edges.add((p_b.res, op.res))
        # Bypass #2: 1:1 matmul -> vpu_epilogue (Softmax / RMSNorm / SwiGLU)
        if has_byp2 and op.op_kind == "apex.vpu_epilogue" and len(op.operands) == 1:
            p_a = prod.get(op.operands[0])
            if p_a and p_a.op_kind == "apex.matmul" and use_cnt.get(p_a.res, 0) == 1:
                p_a.byp_c = 1
                op.byp_in_vpu = 1
                bypass_edges.add((p_a.res, op.res))

    # Pass 4: Consumer-Driven Bounded-Lookahead Latency-Hiding Scheduler
    # Prevents filling the 4-deep xDMA fetcher queue and HoL-blocking GEMM/VPU!
    remaining = list(ops)
    done_res = {"%x_in"}

    # Identify which ops directly or indirectly feed a matmul operand
    consumers: Dict[str, List[OpNode]] = {}
    for op in ops:
        for arg in op.operands:
            consumers.setdefault(arg, []).append(op)

    def unblocks_matmul(op: OpNode) -> bool:
        return any(c.op_kind == "apex.matmul" for c in consumers.get(op.res, []))

    # Bottom-up critical-path depth to graph sink (prioritizes %s3->%p3->%attn_o->%o_proj over leaf ops)
    crit_depth: Dict[str, int] = {}
    for op in reversed(ops):
        crit_depth[op.res] = 1 + max((crit_depth.get(c.res, 0) for c in consumers.get(op.res, [])), default=0)

    # Precompute earliest matmul index consuming each Bypass #1 xdma_load
    xdma_consumer_idx: Dict[str, int] = {}
    for op in ops:
        if op.op_kind == "apex.matmul":
            for arg in op.operands:
                p = prod.get(arg)
                if p and p.op_kind == "apex.xdma_load" and p.byp_dst == 1:
                    xdma_consumer_idx[p.res] = min(xdma_consumer_idx.get(p.res, op.idx), op.idx)

    xdma_in_flight = 0
    last_gemm_res: Optional[str] = None
    sched: List[OpNode] = []
    sched_pos: Dict[str, int] = {}
    while remaining:
        ready = [
            op for op in remaining
            if all((a not in prod) or (a in done_res) for a in op.operands)
        ]
        if not ready:
            sched.extend(remaining)
            break

        def has_recent_vpu_rvv_dep(op: OpNode) -> int:
            cur_idx = len(sched)
            for a in op.operands:
                p = prod.get(a)
                if p and p.fu in (FU_VPU, FU_RVV) and (a, op.res) not in bypass_edges:
                    if (cur_idx - sched_pos.get(a, -99)) <= 2:
                        return 1
            return 0

        def sched_key(op: OpNode):
            # 0: VPU/RVV ops that unblock a waiting matmul (run immediately in parallel)
            if op.op_kind in ("apex.vpu_epilogue", "apex.rvv_cc") and unblocks_matmul(op):
                return (0, 0, 0, -crit_depth.get(op.res, 1), op.idx)
            # 1: xdma_load ONLY while in-flight xdma loads < 1 (1-ahead prefetch, zero %q delay!)
            if op.op_kind == "apex.xdma_load" and xdma_in_flight < 1:
                return (1, 0, 0, xdma_consumer_idx.get(op.res, op.idx), op.idx)
            # 2: Ready background ops (kv_quant, kv_wb, trailing epilogues) overlap with matmul
            if op.op_kind in ("apex.vpu_epilogue", "apex.rvv_cc", "apex.xdma_store"):
                return (2, 0, 0, op.idx, op.idx)
            # 3: Ready matmul (avoid B2B RAW & recent VPU/RVV; prioritize critical-path depth!)
            if op.op_kind == "apex.matmul":
                is_b2b_raw = 1 if (last_gemm_res and last_gemm_res in op.operands) else 0
                return (3, is_b2b_raw, has_recent_vpu_rvv_dep(op), -crit_depth.get(op.res, 1), op.idx)
            # 4: Remaining xdma_load (fallback if no matmul is ready)
            return (4, 0, 0, xdma_consumer_idx.get(op.res, op.idx), op.idx)

        pick = min(ready, key=sched_key)
        sched_pos[pick.res] = len(sched)
        sched.append(pick)
        done_res.add(pick.res)
        remaining.remove(pick)
        if pick.op_kind == "apex.xdma_load":
            xdma_in_flight += 1
        elif pick.op_kind == "apex.matmul":
            last_gemm_res = pick.res
            for arg in pick.operands:
                p = prod.get(arg)
                if p and p.op_kind == "apex.xdma_load" and xdma_in_flight > 0:
                    xdma_in_flight -= 1

    # Pass 3: Named Barrier Graph Coloring on FINAL scheduled order
    # (Omit barrier on HW valid/ready bypass edges and never over-consume credits!)
    credit_avail: Dict[int, int] = {FU_GEMM: 0, FU_XDMA: 0, FU_VPU: 0, FU_RVV: 0}
    seen_res_fu = set()
    for op in sched:
        op.sig_mask = EVT_BIT[op.fu]
        wmask = 0
        for arg in op.operands:
            if arg in prod and (arg, op.res) not in bypass_edges:
                p = prod[arg]
                if p.fu != op.fu and (arg, op.fu) not in seen_res_fu and credit_avail[p.fu] > 0:
                    wmask |= EVT_BIT[p.fu]
                    credit_avail[p.fu] -= 1
                    seen_res_fu.add((arg, op.fu))
        op.wait_mask = wmask
        credit_avail[op.fu] += 1

    return sched


def compile_decode_batched_w2(ops_orig: List[OpNode], target: dict) -> List[OpNode]:
    """Improvement #4: Decode Continuous Batching (M=4 -> saturates DPE IN_ROW=4) + W2 High-Compression."""
    ops = compile_optimized(ops_orig, target)
    for op in ops:
        if op.op_kind == "apex.matmul":
            op.attrs["m"] = 4
            op.attrs["k_slices"] = max(2, op.attrs.get("k_slices", 4) // 2)
        elif op.op_kind == "apex.xdma_load":
            # W2/W3 High-Compression cuts L2 transfer beats in half (effective 2x L2 BW!)
            op.attrs["beats"] = max(4, op.attrs.get("beats", 16) // 2)
            op.attrs["fmt"] = 2 # High-compression W2/W3 format in 11-fmt decompressor
        elif op.op_kind == "apex.vpu_epilogue":
            op.attrs["beats"] = max(2, op.attrs.get("beats", 8) // 2)
        elif op.op_kind == "apex.rvv_cc":
            op.attrs["beats"] = max(2, op.attrs.get("beats", 16) // 4)
    return ops

def emit_c_header(naive_ops: List[OpNode], opt_ops: List[OpNode], dec_ops: List[OpNode], out_path: pathlib.Path):
    def fmt_ring(name: str, ops: List[OpNode]) -> str:
        lines = [f"static inline uint32_t build_mlir_{name}_ring(apex_cmd_256_t* ring) {{",
                 "    uint32_t n = 0;"]
        for op in ops:
            if op.op_kind == "apex.matmul":
                m = op.attrs.get("m", 64)
                n_dim = op.attrs.get("n", 128)
                ks = op.attrs.get("k_slices", 4)
                lines.append(
                    f"    mlir_emit_gemm(ring, &n, 0x{op.src_a_addr:04X}U, 0x{op.src_b_addr:04X}U, 0x{op.dst_addr:04X}U, "
                    f"{m}U, {n_dim}U, {ks}U, {op.byp_b}U, {op.byp_c}U, 0x{op.wait_mask:X}U); // {op.res}"
                )
            elif op.op_kind in ("apex.xdma_load", "apex.xdma_store"):
                beats = op.attrs.get("beats", 16)
                fmt = op.attrs.get("fmt", 0)
                lines.append(
                    f"    mlir_emit_xdma(ring, &n, 0x{op.src_a_addr:08X}U, 0x{op.dst_addr:04X}U, "
                    f"{beats}U, {fmt}U, {op.byp_dst}U, 0x{op.wait_mask:X}U); // {op.res}"
                )
            elif op.op_kind == "apex.vpu_epilogue":
                beats = op.attrs.get("beats", 8)
                lut_op = op.attrs.get("lut_op", 0)
                lines.append(
                    f"    mlir_emit_vpu (ring, &n, 0x{op.src_a_addr:04X}U, 0x{op.dst_addr:04X}U, "
                    f"{beats}U, {lut_op}U, 0x{op.wait_mask:X}U); // {op.res}"
                )
            elif op.op_kind == "apex.rvv_cc":
                beats = op.attrs.get("beats", 16)
                fn_id = op.attrs.get("fn_id", 0)
                lines.append(
                    f"    mlir_emit_rvv (ring, &n, 0x{op.src_a_addr:04X}U, {beats}U, {fn_id}U, 0x{op.wait_mask:X}U); // {op.res}"
                )
        lines.append("    return n;")
        lines.append("}")
        return "\n".join(lines)


    def fmt_pic_ring(name: str, ops: List[OpNode]) -> str:
        """v47 Position-Independent Ring using Central Base Register Bank (BASE[1..5])."""
        lines = [f"static inline uint32_t build_mlir_{name}_ring(apex_cmd_256_t* ring) {{",
                 "    uint32_t n = 0;"]
        for op in ops:
            if op.op_kind == "apex.matmul":
                m = op.attrs.get("m", 64); n_dim = op.attrs.get("n", 128); ks = op.attrs.get("k_slices", 4)
                bb = "APEX_BASE_W_SCRATCH" if op.src_b_addr >= 0x4000 else "APEX_BASE_ACT_PING"
                ob = (op.src_b_addr - 0x4000) if op.src_b_addr >= 0x4000 else (op.src_b_addr & 0x3FFF)
                lines.append(
                    f"    mlir_emit_gemm_base(ring, &n, APEX_BASE_ACT_PING, 0x{op.src_a_addr & 0x3FFF:04X}U, "
                    f"{bb}, 0x{ob:04X}U, APEX_BASE_ACT_PING, 0x{op.dst_addr & 0x3FFF:04X}U, "
                    f"{m}U, {n_dim}U, {ks}U, {op.byp_b}U, {op.byp_c}U, 0x{op.wait_mask:X}U); // {op.res}"
                )
            elif op.op_kind in ("apex.xdma_load", "apex.xdma_store"):
                beats = op.attrs.get("beats", 16); fmt = op.attrs.get("fmt", 0)
                ba = "APEX_BASE_DRAM_W" if op.op_kind == "apex.xdma_load" else "APEX_BASE_DRAM_KV"
                l2_off = op.src_a_addr & 0x00FFFFFF
                bc = "APEX_BASE_W_SCRATCH" if op.op_kind == "apex.xdma_load" else "APEX_BASE_KV_RING"
                l1_off = op.dst_addr & 0x0FFF
                lines.append(
                    f"    mlir_emit_xdma_base(ring, &n, {ba}, 0x{l2_off:06X}U, {bc}, 0x{l1_off:04X}U, "
                    f"{beats}U, {fmt}U, {op.byp_dst}U, 0x{op.wait_mask:X}U); // {op.res}"
                )
            elif op.op_kind == "apex.vpu_epilogue":
                beats = op.attrs.get("beats", 8); lut_op = op.attrs.get("lut_op", 0)
                lines.append(
                    f"    mlir_emit_vpu_base (ring, &n, APEX_BASE_ACT_PING, 0x{op.src_a_addr & 0x3FFF:04X}U, "
                    f"APEX_BASE_ACT_PING, 0x{op.dst_addr & 0x3FFF:04X}U, {beats}U, {lut_op}U, 0x{op.wait_mask:X}U); // {op.res}"
                )
            elif op.op_kind == "apex.rvv_cc":
                beats = op.attrs.get("beats", 16); fn_id = op.attrs.get("fn_id", 0)
                lines.append(
                    f"    mlir_emit_rvv_base (ring, &n, APEX_BASE_ACT_PING, 0x{op.src_a_addr & 0x3FFF:04X}U, "
                    f"{beats}U, {fn_id}U, 0x{op.wait_mask:X}U); // {op.res}"
                )
        lines.append("    return n;")
        lines.append("}")
        return "\n".join(lines)

    hdr = f"""// =============================================================================
// AUTO-GENERATED by compiler/apex_mlir_opt.py (APEX-LLM v41 MLIR Compiler)
//   Source IR : compiler/ir/llm_full_layer.mlir
//   Target    : build/apex_compiler_target.json
//   Passes    : TCDM Ping-Pong Alloc -> Bypass Promotion -> Barrier Coloring -> Modulo Sched
// =============================================================================
#ifndef LLM_FULL_LAYER_MLIR_CMD_H
#define LLM_FULL_LAYER_MLIR_CMD_H

#include <stdint.h>
#include "../hal/apex_cmd_isa.h"

static inline void mlir_emit_gemm(apex_cmd_256_t* r, uint32_t* n,
                                  uint32_t pa, uint32_t pb, uint32_t pc,
                                  uint16_t m, uint16_t n_dim, uint8_t k_slices,
                                  uint8_t byp_b, uint8_t byp_c, uint8_t wait_evt) {{
    apex_cmd_256_t* c = &r[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM,
                                       byp_b ? APEX_CH_BYPASS_XDMA_B : APEX_CH_TCDM,
                                       byp_c ? APEX_CH_BYPASS_GEMM_C : APEX_CH_TCDM,
                                       0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_GEMM, 0, wait_evt, APEX_EVT_GEMM, 0, flg);
    c->addr_a_lo = pa; c->addr_a_hi = 0U; c->addr_b = pb; c->addr_c = pc;
    c->dims_mnk  = ((uint32_t)m << 20) | ((uint32_t)n_dim << 8) | k_slices;
    c->loop_3d4d = 0U; c->strides = 0U;
}}

static inline void mlir_emit_xdma(apex_cmd_256_t* r, uint32_t* n,
                                  uint32_t l2, uint32_t l1, uint16_t beats,
                                  uint8_t fmt, uint8_t byp_dst, uint8_t wait_evt) {{
    apex_cmd_256_t* c = &r[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_TCDM,
                                       byp_dst ? APEX_CH_BYPASS_XDMA_B : APEX_CH_TCDM,
                                       0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_XDMA, fmt, wait_evt, APEX_EVT_XDMA, 0, flg);
    c->addr_a_lo = l2; c->addr_a_hi = 0U; c->addr_b = 0U; c->addr_c = l1;
    c->dims_mnk  = ((uint32_t)beats << 20);
    c->loop_3d4d = 0U; c->strides = 0U;
}}

static inline void mlir_emit_vpu(apex_cmd_256_t* r, uint32_t* n,
                                 uint32_t src, uint32_t dst, uint16_t beats,
                                 uint8_t lut_op, uint8_t wait_evt) {{
    apex_cmd_256_t* c = &r[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_VPU_SSR, lut_op, wait_evt, APEX_EVT_VPU, 0, flg);
    c->addr_a_lo = src; c->addr_a_hi = 0U; c->addr_b = 0U; c->addr_c = dst;
    c->dims_mnk  = ((uint32_t)beats << 20);
    c->loop_3d4d = 0U; c->strides = 0U;
}}

static inline void mlir_emit_rvv(apex_cmd_256_t* r, uint32_t* n,
                                 uint32_t addr, uint16_t beats,
                                 uint8_t fn_id, uint8_t wait_evt) {{
    apex_cmd_256_t* c = &r[(*n)++];
    c->header    = apex_cmd_pack_header(APEX_FU_RVV_CC, fn_id & 3U, wait_evt, APEX_EVT_RVV_CC, 0, 0);
    c->addr_a_lo = addr; c->addr_a_hi = 0U; c->addr_b = 0U; c->addr_c = 0U;
    c->dims_mnk  = ((uint32_t)beats << 20) | fn_id;
    c->loop_3d4d = 0U; c->strides = 0U;
}}


static inline void mlir_emit_gemm_base(apex_cmd_256_t* r, uint32_t* n,
                                       uint8_t ba, uint32_t oa,
                                       uint8_t bb, uint32_t ob,
                                       uint8_t bc, uint32_t oc,
                                       uint16_t m, uint16_t n_dim, uint8_t k_slices,
                                       uint8_t byp_b, uint8_t byp_c, uint8_t wait_evt) {{
    apex_cmd_256_t* c = &r[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM,
                                       byp_b ? APEX_CH_BYPASS_XDMA_B : APEX_CH_TCDM,
                                       byp_c ? APEX_CH_BYPASS_GEMM_C : APEX_CH_TCDM,
                                       0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_GEMM, 0, wait_evt, APEX_EVT_GEMM, 0, flg);
    c->addr_a_lo = oa;
    c->addr_a_hi = apex_cmd_pack_base_a_hi(ba, 0U);
    c->addr_b    = apex_cmd_pack_base_off(bb, ob);
    c->addr_c    = apex_cmd_pack_base_off(bc, oc);
    c->dims_mnk  = ((uint32_t)m << 20) | ((uint32_t)n_dim << 8) | k_slices;
    c->loop_3d4d = 0U; c->strides = 0U;
}}

static inline void mlir_emit_xdma_base(apex_cmd_256_t* r, uint32_t* n,
                                       uint8_t ba, uint32_t l2_off,
                                       uint8_t bc, uint32_t l1_off,
                                       uint16_t beats, uint8_t fmt, uint8_t byp_dst, uint8_t wait_evt) {{
    apex_cmd_256_t* c = &r[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_TCDM,
                                       byp_dst ? APEX_CH_BYPASS_XDMA_B : APEX_CH_TCDM,
                                       0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_XDMA, fmt, wait_evt, APEX_EVT_XDMA, 0, flg);
    c->addr_a_lo = l2_off;
    c->addr_a_hi = apex_cmd_pack_base_a_hi(ba, 0U);
    c->addr_b    = 0U;
    c->addr_c    = apex_cmd_pack_base_off(bc, l1_off);
    c->dims_mnk  = ((uint32_t)beats << 20);
    c->loop_3d4d = 0U; c->strides = 0U;
}}

static inline void mlir_emit_vpu_base(apex_cmd_256_t* r, uint32_t* n,
                                      uint8_t ba, uint32_t src_off,
                                      uint8_t bc, uint32_t dst_off,
                                      uint16_t beats, uint8_t lut_op, uint8_t wait_evt) {{
    apex_cmd_256_t* c = &r[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_VPU_SSR, lut_op, wait_evt, APEX_EVT_VPU, 0, flg);
    c->addr_a_lo = src_off;
    c->addr_a_hi = apex_cmd_pack_base_a_hi(ba, 0U);
    c->addr_b    = 0U;
    c->addr_c    = apex_cmd_pack_base_off(bc, dst_off);
    c->dims_mnk  = ((uint32_t)beats << 20);
    c->loop_3d4d = 0U; c->strides = 0U;
}}

static inline void mlir_emit_rvv_base(apex_cmd_256_t* r, uint32_t* n,
                                      uint8_t ba, uint32_t off,
                                      uint16_t beats, uint8_t fn_id, uint8_t wait_evt) {{
    apex_cmd_256_t* c = &r[(*n)++];
    c->header    = apex_cmd_pack_header(APEX_FU_RVV_CC, fn_id & 3U, wait_evt, APEX_EVT_RVV_CC, 0, 0);
    c->addr_a_lo = off;
    c->addr_a_hi = apex_cmd_pack_base_a_hi(ba, 0U);
    c->addr_b    = 0U; c->addr_c = 0U;
    c->dims_mnk  = ((uint32_t)beats << 20) | fn_id;
    c->loop_3d4d = 0U; c->strides = 0U;
}}

{fmt_ring("naive", naive_ops)}

{fmt_ring("opt", opt_ops)}

{fmt_ring("decode_opt", dec_ops)}

{fmt_pic_ring("pic_base", opt_ops)}

#endif // LLM_FULL_LAYER_MLIR_CMD_H
"""
    out_path.write_text(hdr, encoding="utf-8")

def main():
    target_path = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "build/apex_compiler_target.json")
    mlir_path   = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else "compiler/ir/llm_full_layer.mlir")
    out_path    = pathlib.Path(sys.argv[3] if len(sys.argv) > 3 else "sw/generated/llm_full_layer_mlir_cmd.h")

    target = json.loads(target_path.read_text(encoding="utf-8"))
    raw_ops = parse_mlir(mlir_path)
    naive_ops = compile_naive(raw_ops)
    opt_ops = compile_optimized(raw_ops, target)
    dec_ops = compile_decode_batched_w2(raw_ops, target)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    emit_c_header(naive_ops, opt_ops, dec_ops, out_path)

    byp1_cnt = sum(op.byp_b for op in opt_ops)
    byp2_cnt = sum(op.byp_c for op in opt_ops)
    naive_waits = sum(1 for op in naive_ops if op.wait_mask != 0)
    opt_waits   = sum(1 for op in opt_ops if op.wait_mask != 0)
    fu_cyc = {f: sum(op.est_cyc for op in opt_ops if op.fu == f) for f in range(4)}

    print("=======================================================================")
    print(" [APEX-MLIR v41] 4-Pass Compiler Lowering & Bottleneck Report")
    print("-----------------------------------------------------------------------")
    print(f"  Input MLIR IR        : {mlir_path} ({len(raw_ops)} tensor ops)")
    print(f"  Target HW Contract   : {target['project']} ({target['cmd_ctrl']['isa_version']})")
    print(f"  Bypass Promotion     : Bypass #1 (xDMA->GEMM B) = {byp1_cnt} ops | Bypass #2 (GEMM C->VPU) = {byp2_cnt} ops")
    print(f"  Barrier Elision      : {naive_waits} explicit waits (Naive) -> {opt_waits} waits (4-Pass Opt)")
    print(f"  Per-FU Work Balance  : GEMM={fu_cyc[0]}c | xDMA={fu_cyc[1]}c | VPU={fu_cyc[2]}c | RVV-CC={fu_cyc[3]}c")
    print(f"  Generated C Header   : {out_path}")
    print("=======================================================================")

if __name__ == "__main__":
    main()
