#!/usr/bin/env python3
"""
APEX-CC Pass 1: ONNX Graph Ingestion, Normalization & Operator Fusion
---------------------------------------------------------------------
Converts raw ONNX graph dicts + initializers into canonical `ApexGraph` IR.
Normalizes arbitrary ops (`MatMul`, `Gemm`, `Conv`, `RMSNormalization`,
`LayerNormalization`, `RotaryEmbedding`, `ScaledDotProductAttention`,
`Softmax`, `Silu`, `Gelu`, `Relu`, `SwiGLU`, `Mul`, `Add`, `Reshape`,
`Transpose`) and performs pattern fusion (`MatMul+Add -> Linear`,
`Silu+Mul -> SwiGLU`).
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any
import numpy as np


@dataclass
class ApexTensor:
    name: str
    shape: list[int]
    dtype: str = "BF16"
    is_weight: bool = False
    data: np.ndarray | None = None
    # Populated by Pass 2 (bw_opt_pass)
    quant_fmt: str = "BF16"
    hw_fmt_id: int = 10
    blk_size: int = 32
    l2_offset: int = 0
    packed_bytes: int = 0
    sensitivity_score: float = 0.0
    role: str = "generic"


@dataclass
class ApexNode:
    name: str
    op_type: str
    inputs: list[str]
    outputs: list[str]
    attrs: dict[str, Any] = field(default_factory=dict)
    m: int = 64
    n: int = 128
    k: int = 128
    flops: int = 0
    fused_from: list[str] = field(default_factory=list)


@dataclass
class ApexGraph:
    name: str
    inputs: list[dict[str, Any]]
    outputs: list[dict[str, Any]]
    nodes: list[ApexNode] = field(default_factory=list)
    tensors: dict[str, ApexTensor] = field(default_factory=dict)
    total_params: int = 0
    total_flops: int = 0


def _infer_role(tname: str, shape: list[int]) -> str:
    low = tname.lower()
    if any(k in low for k in ("q_proj", "w_q", "k_proj", "w_k", "v_proj", "w_v", "o_proj", "w_o", "attn")):
        return "attention"
    if any(k in low for k in ("down_proj", "w_down", "lm_head", "classifier", "head", "out_proj")):
        return "residual_or_head"
    if any(k in low for k in ("gate_proj", "w_gate", "up_proj", "w_up", "fc1", "ffn")):
        return "ffn_bulk"
    if len(shape) == 2 and shape[0] >= 256 and shape[1] >= 256:
        return "linear_weight"
    return "generic"


def _fuse_patterns(nodes: list[ApexNode], tensors: dict[str, ApexTensor]) -> list[ApexNode]:
    """Simple peephole fusion: (MatMul + Add) -> Linear, (Silu + Mul) -> SwiGLU."""
    out: list[ApexNode] = []
    i = 0
    while i < len(nodes):
        cur = nodes[i]
        if i + 1 < len(nodes):
            nxt = nodes[i + 1]
            # Fuse MatMul/Gemm + Add (bias) -> Linear
            if cur.op_type in ("MatMul", "Gemm") and nxt.op_type == "Add" and cur.outputs and cur.outputs[0] in nxt.inputs:
                fused = ApexNode(
                    name=cur.name or f"fused_linear_{i}",
                    op_type="Linear",
                    inputs=list(cur.inputs) + [x for x in nxt.inputs if x != cur.outputs[0]],
                    outputs=list(nxt.outputs),
                    attrs=dict(cur.attrs),
                    m=cur.m, n=cur.n, k=cur.k, flops=cur.flops,
                    fused_from=[cur.op_type, nxt.op_type],
                )
                out.append(fused)
                i += 2
                continue
            # Fuse Silu + Mul -> SwiGLU
            if cur.op_type == "Silu" and nxt.op_type == "Mul" and cur.outputs and cur.outputs[0] in nxt.inputs:
                fused = ApexNode(
                    name=cur.name or f"fused_swiglu_{i}",
                    op_type="SwiGLU",
                    inputs=list(cur.inputs) + [x for x in nxt.inputs if x != cur.outputs[0]],
                    outputs=list(nxt.outputs),
                    attrs=dict(cur.attrs),
                    m=cur.m, n=cur.n, k=cur.k, flops=cur.flops,
                    fused_from=[cur.op_type, nxt.op_type],
                )
                out.append(fused)
                i += 2
                continue
        out.append(cur)
        i += 1
    return out


def build_apex_graph(model_dict: dict[str, Any], initializers: dict[str, np.ndarray]) -> ApexGraph:
    """Pass 1: Ingest raw ONNX model dict & initializers into normalized ApexGraph."""
    gdict = model_dict["graph"]
    graph = ApexGraph(
        name=gdict.get("name", "apex_model"),
        inputs=list(gdict.get("input", [])),
        outputs=list(gdict.get("output", [])),
    )

    # Register weight initializers
    for tname, arr in initializers.items():
        shape = list(arr.shape)
        role = _infer_role(tname, shape)
        graph.tensors[tname] = ApexTensor(
            name=tname,
            shape=shape,
            dtype="FP32" if arr.dtype == np.float32 else str(arr.dtype),
            is_weight=True,
            data=arr.astype(np.float32),
            role=role,
        )
        graph.total_params += int(arr.size)

    # Register graph input shapes for shape propagation
    shapes: dict[str, list[int]] = {}
    for inp in graph.inputs:
        s = [int(x) for x in inp.get("shape", [64, 128])]
        shapes[inp["name"]] = s
        if inp["name"] not in graph.tensors:
            graph.tensors[inp["name"]] = ApexTensor(name=inp["name"], shape=s, dtype=inp.get("dtype", "BF16"))
    for tname, t in graph.tensors.items():
        shapes[tname] = list(t.shape)

    # Normalize nodes & infer M, N, K + FLOPs
    raw_nodes: list[ApexNode] = []
    for idx, nd in enumerate(gdict.get("nodes", [])):
        op = nd["op_type"]
        ins = list(nd.get("inputs", []))
        outs = list(nd.get("outputs", []))
        attrs = dict(nd.get("attrs", {}))
        name = nd.get("name") or f"{op.lower()}_{idx}"

        m, n, k = int(attrs.get("m", 64)), int(attrs.get("n", 128)), int(attrs.get("k", 128))
        flops = 0

        if op in ("MatMul", "Gemm", "Linear"):
            in_shape = shapes.get(ins[0], [m, k]) if ins else [m, k]
            w_shape = shapes.get(ins[1], [k, n]) if len(ins) > 1 else [k, n]
            if len(in_shape) >= 2:
                m = int(np.prod(in_shape[:-1]))
                k = int(in_shape[-1])
            if len(w_shape) == 2:
                trans_b = int(attrs.get("transB", 0))
                if trans_b:
                    n = int(w_shape[0])
                elif w_shape[0] == k:
                    n = int(w_shape[1])
                elif w_shape[1] == k:
                    n = int(w_shape[0])
                else:
                    n = int(w_shape[1])
            flops = 2 * m * n * k
            if outs:
                shapes[outs[0]] = [m, n]
        elif op == "Conv":
            # Im2Col normalization to GEMM dimensions
            w_shape = shapes.get(ins[1], [64, 3, 3, 3]) if len(ins) > 1 else [64, 3, 3, 3]
            n = int(w_shape[0])
            k = int(np.prod(w_shape[1:]))
            m = int(attrs.get("m", 64))
            flops = 2 * m * n * k
            if outs:
                shapes[outs[0]] = [m, n]
        else:
            in_shape = shapes.get(ins[0], [m, n]) if ins else [m, n]
            if len(in_shape) >= 2:
                m = int(np.prod(in_shape[:-1]))
                n = int(in_shape[-1])
                k = n
            if op == "ScaledDotProductAttention":
                flops = 4 * m * m * n
            else:
                flops = 2 * m * n
            if outs:
                shapes[outs[0]] = list(in_shape)

        raw_nodes.append(ApexNode(
            name=name, op_type=op, inputs=ins, outputs=outs, attrs=attrs,
            m=m, n=n, k=k, flops=flops,
        ))

    graph.nodes = _fuse_patterns(raw_nodes, graph.tensors)
    graph.total_flops = sum(nd.flops for nd in graph.nodes)
    return graph
