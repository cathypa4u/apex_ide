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

def sb_pair(addr: int) -> int:
    """Matches apex_tcdm_superbank_xbar.sv XOR-swizzled dual-superbank pair ID {0, 2, 4, 6}."""
    return ((addr >> 6) ^ (addr >> 9)) & 0x6

def pass1_tcdm_slot_alloc(ops: List[OpNode], sb_color: bool = False) -> Dict[str, int]:
    """Pass 1: Liveness-aware TCDM Ping-Pong Virtual Slot Allocation + XOR-swizzled Superbank Coloring."""
    tensor_addr: Dict[str, int] = {"%x_in": 0x0000}
    consumers: Dict[str, List[OpNode]] = {}
    for op in ops:
        for arg in op.operands:
            consumers.setdefault(arg, []).append(op)

    next_slot = 1
    xdma_slot = 0
    last_xdma_pair = -1
    xdma_pool = [0x4000, 0x4400, 0x4800, 0x4C00] # PIC-compatible under BASE_W_SCRATCH

    for op in ops:
        if len(op.operands) >= 1:
            op.src_a_addr = tensor_addr.get(op.operands[0], 0x1000)
        if op.op_kind == "apex.matmul" and len(op.operands) >= 2:
            op.src_b_addr = tensor_addr.get(op.operands[1], 0x4000)
        elif op.op_kind == "apex.xdma_load":
            op.src_a_addr = op.attrs.get("l2_addr", 0x81000000)
        elif op.op_kind == "apex.xdma_store":
            op.src_a_addr = op.attrs.get("l2_addr", 0x82000000)

        if op.op_kind == "apex.xdma_load":
            if sb_color:
                forbidden = {
                    sb_pair(tensor_addr[arg])
                    for c in consumers.get(op.res, [])
                    if c.op_kind == "apex.matmul"
                    for arg in c.operands
                    if arg != op.res and arg in tensor_addr
                }
                if last_xdma_pair >= 0:
                    forbidden.add(last_xdma_pair)
                addr = xdma_pool[xdma_slot % len(xdma_pool)]
                for k in range(len(xdma_pool)):
                    cand = xdma_pool[(xdma_slot + k) % len(xdma_pool)]
                    if sb_pair(cand) not in forbidden:
                        addr = cand
                        break
                last_xdma_pair = sb_pair(addr)
            else:
                addr = 0x4000 if (xdma_slot % 2 == 0) else 0x4800
            xdma_slot += 1
        elif op.op_kind == "apex.xdma_store":
            addr = tensor_addr.get(op.operands[0], 0x3800) if op.operands else 0x3800
        else:
            if sb_color:
                forbidden = set()
                if len(op.operands) >= 1 and op.operands[0] in tensor_addr:
                    forbidden.add(sb_pair(tensor_addr[op.operands[0]]))
                if op.op_kind == "apex.matmul" and len(op.operands) >= 2 and op.operands[1] in tensor_addr:
                    forbidden.add(sb_pair(tensor_addr[op.operands[1]]))
                for c in consumers.get(op.res, []):
                    if c.op_kind == "apex.matmul":
                        for arg in c.operands:
                            if arg != op.res and arg in tensor_addr:
                                forbidden.add(sb_pair(tensor_addr[arg]))
                addr = 0x1000 + (next_slot % 12) * 0x0400
                for k in range(11):
                    s = ((next_slot + k - 1) % 11) + 1
                    cand = 0x1000 + s * 0x0400
                    if sb_pair(cand) not in forbidden:
                        addr = cand
                        next_slot = s + 1
                        break
                else:
                    next_slot += 1
            else:
                addr = 0x1000 + (next_slot % 12) * 0x0400
                next_slot += 1

        if op.op_kind != "apex.xdma_store":
            tensor_addr[op.res] = addr
        op.dst_addr = addr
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

def _split_streaming_prologue(ops: List[OpNode]) -> List[OpNode]:
    """Split initial VPU prologue norm (e.g., %norm_x, beats>=8) into two streaming micro-tiles."""
    if not ops or ops[0].op_kind != "apex.vpu_epilogue":
        return ops
    p = ops[0]
    orig_beats = p.attrs.get("beats", 0)
    if orig_beats < 8:
        return ops
    cons = [op for op in ops[1:] if p.res in op.operands]
    if len(cons) < 2 or not all(c.op_kind == "apex.matmul" for c in cons):
        return ops

    p0_attrs = dict(p.attrs)
    p1_attrs = dict(p.attrs)
    p0_attrs["beats"] = 4
    p1_attrs["beats"] = orig_beats - 4
    p0_res = f"{p.res}_p0"
    p0 = OpNode(0, p0_res, p.op_kind, p.fu, p0_attrs, list(p.operands), est_cyc=p0_attrs["beats"] * 3)
    p1 = OpNode(1, p.res, p.op_kind, p.fu, p1_attrs, list(p.operands) + [p0_res], est_cyc=p1_attrs["beats"] * 3)
    # First consumer (%q) starts immediately once p0 completes; remaining (%k, %v) wait on p1
    first_c = cons[0]
    first_c.operands = [p0_res if a == p.res else a for a in first_c.operands]
    new_ops = [p0, p1] + ops[1:]
    for i, op in enumerate(new_ops):
        op.idx = i
    return new_ops

def pass1_post_sched_sb_color(sched: List[OpNode]) -> Dict[str, int]:
    """Post-schedule phase-aware XOR-swizzled superbank coloring.

    Enforces all three hardware concurrency invariants in apex_gemm_dpe_tile_wrapper.sv:
      1) Within-GEMM overlapped preload: sb_pair(A + 0x400) != sb_pair(B)
      2) Cross-Command preload: sb_pair(gn.A) != sb_pair(g.B + (k_slices - 1) * 0x400)
      3) Background C-drain (byp_c == 0): sb_pair(gp.C) not in {sb_pair(g.A + 0x400), sb_pair(g.B)}
    """
    gemm_seq = [op for op in sched if op.op_kind == "apex.matmul"]
    last_use: Dict[str, int] = {}
    for i, op in enumerate(sched):
        for a in op.operands:
            last_use[a] = i

    tensor_addr: Dict[str, int] = {"%x_in": 0x0000}
    act_pool = [0x1000 + s * 0x0400 for s in range(0, 12)]  # 12 slots, 3 per sb_pair, PIC-safe <= 0x3FFF
    xdma_pool = [0x4000, 0x4400, 0x4800, 0x4C00]             # PIC-safe under BASE_W_SCRATCH (<= 0x0FFF)
    slot_free_at: Dict[int, int] = {a: -1 for a in act_pool + xdma_pool}

    def forbidden_sb_for(res: str):
        hard = set()
        drain = set()
        for g_idx, g in enumerate(gemm_seq):
            a_sym = g.operands[0] if len(g.operands) >= 1 else None
            b_sym = g.operands[1] if len(g.operands) >= 2 else None
            ks = g.attrs.get("k_slices", 4)
            # 1) Within-GEMM overlapped preload: A(K+1) != B(K) (skip B when streamed via Bypass #1)
            if g.byp_b == 0:
                if res == b_sym and a_sym in tensor_addr:
                    hard.add((sb_pair(tensor_addr[a_sym]) + 2) & 0x6)
                if res == a_sym and b_sym in tensor_addr:
                    hard.add((sb_pair(tensor_addr[b_sym]) - 2) & 0x6)
            # 2) Cross-Command preload: gn.A != g.B_last (skip when g.byp_b == 1)
            if g_idx + 1 < len(gemm_seq) and g.byp_b == 0:
                gn = gemm_seq[g_idx + 1]
                na_sym = gn.operands[0] if len(gn.operands) >= 1 else None
                if res == na_sym and b_sym in tensor_addr:
                    hard.add(sb_pair(tensor_addr[b_sym] + (ks - 1) * 0x400))
                if res == b_sym and na_sym in tensor_addr:
                    hard.add((sb_pair(tensor_addr[na_sym]) - (ks - 1) * 2) & 0x6)
            # 3) Background C-drain (byp_c == 0) vs next GEMM A(K+1) and B(K)
            if g_idx > 0:
                gp = gemm_seq[g_idx - 1]
                if gp.byp_c == 0:
                    if res == gp.res:
                        if a_sym in tensor_addr:
                            drain.add((sb_pair(tensor_addr[a_sym]) + 2) & 0x6)
                        if g.byp_b == 0 and b_sym in tensor_addr:
                            drain.add(sb_pair(tensor_addr[b_sym]))
                    if res == a_sym and gp.res in tensor_addr:
                        drain.add((sb_pair(tensor_addr[gp.res]) - 2) & 0x6)
                    if g.byp_b == 0 and res == b_sym and gp.res in tensor_addr:
                        drain.add(sb_pair(tensor_addr[gp.res]))
        # 4) VPU/RVV concurrent superbank avoidance against active GEMM A/C
        for idx_o, o in enumerate(sched):
            if o.res == res and o.op_kind in ("apex.vpu_epilogue", "apex.rvv_cc"):
                for j in range(max(0, idx_o - 2), min(len(sched), idx_o + 3)):
                    gj = sched[j]
                    if gj.op_kind == "apex.matmul":
                        if gj.operands and gj.operands[0] in tensor_addr:
                            drain.add(sb_pair(tensor_addr[gj.operands[0]]))
                        if gj.byp_c == 0 and gj.res in tensor_addr:
                            drain.add(sb_pair(tensor_addr[gj.res]))
        return hard, drain

    for idx, op in enumerate(sched):
        if op.op_kind == "apex.xdma_store":
            continue
        pool = xdma_pool if op.op_kind == "apex.xdma_load" else act_pool
        hard, drain = forbidden_sb_for(op.res)
        soft_forb = {sb_pair(tensor_addr[a]) for a in op.operands if a in tensor_addr}
        best = min(
            pool,
            key=lambda s: (
                1 if slot_free_at[s] >= idx else 0,
                1 if sb_pair(s) in hard else 0,
                1 if sb_pair(s) in drain else 0,
                1 if sb_pair(s) in soft_forb else 0,
                slot_free_at[s],
                s,
            ),
        )
        tensor_addr[op.res] = best
        slot_free_at[best] = last_use.get(op.res, idx)
        op.dst_addr = best

    # 3-pass fixpoint re-coloring across ALL allocated ops to resolve late-allocated neighbors
    for _ in range(3):
        changed = False
        for idx, op in enumerate(sched):
            if op.op_kind == "apex.xdma_store" or op.res not in tensor_addr:
                continue
            hard, drain = forbidden_sb_for(op.res)
            cur_sb = sb_pair(tensor_addr[op.res])
            if cur_sb in hard or cur_sb in drain:
                pool = xdma_pool if op.op_kind == "apex.xdma_load" else act_pool
                lu = last_use.get(op.res, idx)
                live_slots = {
                    tensor_addr[o.res]
                    for j, o in enumerate(sched)
                    if o.res in tensor_addr and o.res != op.res and j <= lu and last_use.get(o.res, j) >= idx
                }
                cands = [s for s in pool if s not in live_slots and sb_pair(s) not in hard and sb_pair(s) not in drain]
                if not cands and cur_sb in hard:
                    cands = [s for s in pool if s not in live_slots and sb_pair(s) not in hard]
                if cands:
                    tensor_addr[op.res] = cands[0]
                    op.dst_addr = cands[0]
                    changed = True
        if not changed:
            break

    for op in sched:
        if op.op_kind == "apex.xdma_load":
            op.src_a_addr = op.attrs.get("l2_addr", 0x81000000)
        elif op.op_kind == "apex.xdma_store":
            op.src_a_addr = op.attrs.get("l2_addr", 0x82000000)
            op.dst_addr = tensor_addr.get(op.operands[0], 0x3800) if op.operands else 0x3800
        else:
            if len(op.operands) >= 1:
                op.src_a_addr = tensor_addr.get(op.operands[0], 0x1000)
            if op.op_kind == "apex.matmul" and len(op.operands) >= 2:
                op.src_b_addr = tensor_addr.get(op.operands[1], 0x4000)
    return tensor_addr


def compile_optimized(ops_orig: List[OpNode], target: dict) -> List[OpNode]:
    """4-Pass Optimizing MLIR Lowering (Target-Driven from apex_compiler_target.json)."""
    import copy
    ops = copy.deepcopy(ops_orig)
    ops = _split_streaming_prologue(ops)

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

    # Pass 2: Stream Bypass Promotion (Strict Producer/Consumer Pairing — Deadlock-Free!)
    bypass_edges = set()
    for op in ops:
        # Bypass #1: 1:1 xdma_load -> matmul operand B
        # Fixed-Fast 3:4 gearbox + 2:1 512b->1024b packer: 24 in beats -> 32 out -> 16 wide beats (ACT_STAT_CYC=16)!
        if has_byp1 and op.op_kind == "apex.matmul" and len(op.operands) == 2:
            p_b = prod.get(op.operands[1])
            act_stat_cyc = int(target.get("gemm_dpe", {}).get("act_stat_cyc", 16))
            req_beats = op.attrs.get("k_slices", 4) * ((act_stat_cyc * 3) // 2)
            if p_b and p_b.op_kind == "apex.xdma_load" and use_cnt.get(p_b.res, 0) == 1 and p_b.attrs.get("beats", 16) >= req_beats:
                op.byp_b = 1
                p_b.byp_dst = 1
                bypass_edges.add((p_b.res, op.res))
        # Bypass #2: 1:1 matmul -> vpu_epilogue (Softmax / RMSNorm / SwiGLU)
        if has_byp2 and op.op_kind == "apex.vpu_epilogue" and len(op.operands) == 1:
            p_a = prod.get(op.operands[0])
            if p_a and p_a.op_kind == "apex.matmul" and use_cnt.get(p_a.res, 0) == 1:
                p_a.byp_c = 1
                op.byp_in_vpu = 1
                bypass_edges.add((p_a.res, op.res))

    # Pass 4: Cycle-Aware FU Readiness & Latency-Hiding Scheduler
    remaining = list(ops)
    done_res = {"%x_in"}

    consumers: Dict[str, List[OpNode]] = {}
    for op in ops:
        for arg in op.operands:
            consumers.setdefault(arg, []).append(op)

    def unblocks_matmul(op: OpNode) -> bool:
        return any(c.op_kind == "apex.matmul" for c in consumers.get(op.res, []))

    # Bottom-up critical-path depth to graph sink
    crit_depth: Dict[str, int] = {}
    for op in reversed(ops):
        crit_depth[op.res] = 1 + max((crit_depth.get(c.res, 0) for c in consumers.get(op.res, [])), default=0)

    xdma_cons_idx: Dict[str, int] = {
        op.res: min((c.idx for c in consumers.get(op.res, [])), default=op.idx)
        for op in ops
        if op.op_kind == "apex.xdma_load"
    }

    reaches_matmul: Dict[str, bool] = {}
    for op in reversed(ops):
        reaches_matmul[op.res] = (op.op_kind == "apex.matmul") or any(
            reaches_matmul.get(c.res, False) for c in consumers.get(op.res, [])
        )

    fu_free: Dict[int, int] = {FU_GEMM: 0, FU_XDMA: 0, FU_VPU: 0, FU_RVV: 0}
    est_done: Dict[str, int] = {"%x_in": 0}
    est_comp_done: Dict[str, int] = {"%x_in": 0}
    gemm_started = False

    def dep_ready_t(op: OpNode, xcmd_lead: bool = False) -> int:
        ts = [0]
        for a in op.operands:
            p = prod.get(a)
            if p is None:
                continue
            if p.fu == op.fu or (a, op.res) in bypass_edges:
                ts.append(est_comp_done.get(a, 0))
            else:
                lead = 15 if (xcmd_lead and op.op_kind == "apex.matmul" and gemm_started) else 0
                ts.append(est_done.get(a, 0) + lead)
        return max(ts)

    xdma_in_flight = 0
    byp1_in_flight = 0
    vpu_credit_q: List[str] = []
    sched: List[OpNode] = []
    while remaining:
        ready = [
            op for op in remaining
            if all((a not in prod) or (a in done_res) for a in op.operands)
        ]
        if not ready:
            sched.extend(remaining)
            break

        has_main_work = any(reaches_matmul[o.res] for o in remaining)
        oldest_vpu = vpu_credit_q[0] if vpu_credit_q else None

        def sched_key(op: OpNode):
            dr = dep_ready_t(op, xcmd_lead=True)
            stall = max(0, dr - fu_free[op.fu])
            # Defer non-matmul sink chain (e.g., %kv_q -> %kv_wb) to avoid xDMA HoL-blocking & credit shift
            if not reaches_matmul[op.res]:
                return (6 if has_main_work else 2, 0, 0, dr, op.idx)
            # Launch first xdma_load at Ring Index 0 (starts slowest AXI4+decomp path on cycle 1)
            if op.op_kind == "apex.xdma_load" and not sched:
                return (-1, 0, 0, xdma_cons_idx[op.res], op.idx)
            # 0: VPU/RVV ops that unblock a waiting matmul (run immediately in parallel)
            if op.op_kind in ("apex.vpu_epilogue", "apex.rvv_cc") and unblocks_matmul(op):
                return (0, 0, 0, dr, -crit_depth.get(op.res, 1))
            # 1: Ping-Pong Bypass #1 (BYP1_FIFO_DEPTH=128 holds 2 streams); allow 4-ahead for disjoint TCDM loads
            if op.op_kind == "apex.xdma_load":
                if op.byp_dst == 1 and byp1_in_flight >= 2:
                    return (5, 0, 0, stall, xdma_cons_idx[op.res])
                if xdma_in_flight < 4:
                    return (1, 0, 0, stall, xdma_cons_idx[op.res])
            # 3: Ready matmul (zero-stall GEMMs first, keep VPU credits FIFO-ordered, then critical-path depth)
            if op.op_kind == "apex.matmul":
                consumes_newer_vpu = any((a in vpu_credit_q and a != oldest_vpu) for a in op.operands)
                return (3, 1 if stall > 0 else 0, 1 if consumes_newer_vpu else 0, stall, -crit_depth.get(op.res, 1))
            # 4: Remaining xdma_load
            return (4, 0, 0, stall, xdma_cons_idx.get(op.res, op.idx))

        pick = min(ready, key=sched_key)
        dr = dep_ready_t(pick, xcmd_lead=False)
        st = max(fu_free[pick.fu], dr)
        if pick.op_kind == "apex.matmul":
            comp = pick.attrs.get("k_slices", 4) * 8 + (8 if not gemm_started else 0)
            gemm_started = True
            fu_free[FU_GEMM] = st + comp
            est_comp_done[pick.res] = st + comp
            est_done[pick.res] = st + comp + (4 if pick.byp_c else 12)
            for a in pick.operands:
                if a in vpu_credit_q:
                    vpu_credit_q.remove(a)
            if pick.byp_b == 1 and byp1_in_flight > 0:
                byp1_in_flight -= 1
        elif pick.op_kind in ("apex.xdma_load", "apex.xdma_store"):
            dur = pick.attrs.get("beats", 16) + 18
            fu_free[FU_XDMA] = st + dur
            est_comp_done[pick.res] = st + dur
            est_done[pick.res] = st + dur
            if pick.op_kind == "apex.xdma_load" and pick.byp_dst == 1:
                byp1_in_flight += 1
        elif pick.op_kind == "apex.vpu_epilogue":
            dur = pick.attrs.get("beats", 8) + 10
            fu_free[FU_VPU] = st + dur
            est_comp_done[pick.res] = st + dur
            est_done[pick.res] = st + dur
            if unblocks_matmul(pick):
                vpu_credit_q.append(pick.res)
        elif pick.op_kind == "apex.rvv_cc":
            dur = pick.attrs.get("beats", 16) + 32
            fu_free[FU_RVV] = st + dur
            est_comp_done[pick.res] = st + dur
            est_done[pick.res] = st + dur

        sched.append(pick)
        done_res.add(pick.res)
        remaining.remove(pick)
        if pick.op_kind == "apex.xdma_load":
            xdma_in_flight += 1
        elif pick.op_kind == "apex.matmul":
            for arg in pick.operands:
                p = prod.get(arg)
                if p and p.op_kind == "apex.xdma_load" and xdma_in_flight > 0:
                    xdma_in_flight -= 1

    # Pass 1 (Post-Schedule): Phase-Aware XOR-Swizzled Superbank Coloring
    pass1_post_sched_sb_color(sched)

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
    import copy
    ops = copy.deepcopy(ops_orig)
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
    return compile_optimized(ops, target)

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
    macro_m     = int(sys.argv[4]) if len(sys.argv) > 4 else 0

    target = json.loads(target_path.read_text(encoding="utf-8"))
    raw_ops = parse_mlir(mlir_path)
    if macro_m > 0:
        for op in raw_ops:
            if op.op_kind == "apex.matmul" and op.attrs.get("m", 64) >= 64:
                op.attrs["m"] = macro_m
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
