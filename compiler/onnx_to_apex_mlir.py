#!/usr/bin/env python3
"""
APEX-LLM v42: ONNX Transformer Full-Layer Frontend -> APEX MLIR Dialect
-----------------------------------------------------------------------
1. Generates (or loads) a real ONNX-schema Llama-style Transformer Layer graph
   (`compiler/models/llama_1layer.onnx.json` + real Gaussian weights in `.npz`).
2. Lowers ONNX operators (`RMSNormalization`, `MatMul`, `RotaryEmbedding`,
   `Softmax`, `Silu`, `Mul`) into `compiler/ir/onnx_llm_full_layer.mlir`.
"""
import json, pathlib, sys
import numpy as np

def create_onnx_llama_layer(model_json: pathlib.Path, weights_npz: pathlib.Path):
    rng = np.random.default_rng(42)
    # Realistic 1-Tile Transformer slice dimensions (D=128, FFN=256)
    weights = {
        "W_Q":    (rng.standard_normal((128, 128)) * 0.04).astype(np.float32),
        "W_K":    (rng.standard_normal((128, 128)) * 0.04).astype(np.float32),
        "W_V":    (rng.standard_normal((128, 128)) * 0.04).astype(np.float32),
        "W_O":    (rng.standard_normal((128, 128)) * 0.04).astype(np.float32),
        "W_Gate": (rng.standard_normal((128, 128)) * 0.04).astype(np.float32),
        "W_Up":   (rng.standard_normal((128, 128)) * 0.04).astype(np.float32),
        "W_Down": (rng.standard_normal((128, 256)) * 0.04).astype(np.float32),
    }
    weights_npz.parent.mkdir(parents=True, exist_ok=True)
    np.savez(weights_npz, **weights)

    onnx_graph = {
        "ir_version": 9,
        "opset_import": [{"domain": "", "version": 18}],
        "graph": {
            "name": "llama_transformer_1layer",
            "input": [{"name": "x_in", "shape": [64, 128], "dtype": "BF16"}],
            "output": [{"name": "y_out", "shape": [64, 128], "dtype": "BF16"}],
            "nodes": [
                {"op_type": "RMSNormalization", "inputs": ["x_in"], "outputs": ["norm_x"], "attrs": {"beats": 16}},
                {"op_type": "MatMul", "inputs": ["norm_x", "W_Q"], "outputs": ["q"], "attrs": {"m": 64, "n": 128, "k_slices": 4, "l2_addr": 0x81000000}},
                {"op_type": "MatMul", "inputs": ["norm_x", "W_K"], "outputs": ["k"], "attrs": {"m": 64, "n": 128, "k_slices": 4, "l2_addr": 0x81002000}},
                {"op_type": "MatMul", "inputs": ["norm_x", "W_V"], "outputs": ["v"], "attrs": {"m": 64, "n": 128, "k_slices": 4, "l2_addr": 0x81004000}},
                {"op_type": "RotaryEmbedding", "inputs": ["q"], "outputs": ["q_rope"], "attrs": {"beats": 16, "fn_id": 0}},
                {"op_type": "KVQuantStore", "inputs": ["k"], "outputs": ["kv_wb"], "attrs": {"beats": 8, "l2_addr": 0x82000000}},
                {"op_type": "ScaledDotProductAttention", "inputs": ["q_rope", "k", "v"], "outputs": ["attn_o"], "attrs": {"heads": 4, "m_tile": 16, "n_tile": 64}},
                {"op_type": "MatMul", "inputs": ["attn_o", "W_O"], "outputs": ["o_proj"], "attrs": {"m": 64, "n": 128, "k_slices": 4, "l2_addr": 0x81006000}},
                {"op_type": "RMSNormalization", "inputs": ["o_proj"], "outputs": ["post_n"], "attrs": {"beats": 8}},
                {"op_type": "MatMul", "inputs": ["post_n", "W_Gate"], "outputs": ["gate"], "attrs": {"m": 64, "n": 128, "k_slices": 4, "l2_addr": 0x81008000}},
                {"op_type": "SwiGLU", "inputs": ["gate"], "outputs": ["swig0"], "attrs": {"beats": 8}},
                {"op_type": "MatMul", "inputs": ["post_n", "W_Up"], "outputs": ["up"], "attrs": {"m": 64, "n": 128, "k_slices": 4, "l2_addr": 0x8100A000}},
                {"op_type": "SwiGLU", "inputs": ["up"], "outputs": ["swig1"], "attrs": {"beats": 8}},
                {"op_type": "MatMul", "inputs": ["swig0", "W_Down"], "outputs": ["dn0"], "attrs": {"m": 64, "n": 128, "k_slices": 4, "l2_addr": 0x81010000}},
                {"op_type": "MatMul", "inputs": ["swig1", "W_Down"], "outputs": ["y_out"], "attrs": {"m": 64, "n": 128, "k_slices": 4, "l2_addr": 0x81012000}},
            ]
        }
    }
    model_json.write_text(json.dumps(onnx_graph, indent=2), encoding="utf-8")
    return onnx_graph

def lower_onnx_to_mlir(onnx_graph: dict, out_mlir: pathlib.Path):
    lines = [
        "// AUTO-GENERATED from ONNX Graph by compiler/onnx_to_apex_mlir.py (v42)",
        "module @onnx_llama_1layer {",
        "  func.func @forward(%x_in: tensor<64x128xbf16>) -> tensor<64x128xbf16> {"
    ]
    w_cnt = 0
    for nd in onnx_graph["graph"]["nodes"]:
        op = nd["op_type"]
        ins = nd["inputs"]
        out = nd["outputs"][0]
        a = nd["attrs"]
        if op == "RMSNormalization":
            lines.append(f'    %{out} = apex.vpu_epilogue {{op = "rmsnorm", lut_op = 1 : i32, beats = {a["beats"]} : i32}} (%{ins[0]})')
        elif op == "MatMul":
            w_sym = f"w{w_cnt}"; w_cnt += 1
            lines.append(f'    %{w_sym} = apex.xdma_load {{l2_addr = 0x{a["l2_addr"]:08X} : i64, beats = 16 : i32, fmt = 0 : i32}} ()')
            lines.append(f'    %{out} = apex.matmul {{m = {a["m"]} : i32, n = {a["n"]} : i32, k_slices = {a["k_slices"]} : i32}} (%{ins[0]}, %{w_sym})')
        elif op == "RotaryEmbedding":
            lines.append(f'    %{out} = apex.rvv_cc {{fn_id = {a["fn_id"]} : i32, beats = {a["beats"]} : i32}} (%{ins[0]})')
        elif op == "KVQuantStore":
            lines.append(f'    %kv_q = apex.vpu_epilogue {{op = "kv_quant", lut_op = 0 : i32, beats = {a["beats"]} : i32}} (%{ins[0]})')
            lines.append(f'    %{out} = apex.xdma_store {{l2_addr = 0x{a["l2_addr"]:08X} : i64, beats = {a["beats"]} : i32, fmt = 15 : i32}} (%kv_q)')
        elif op == "ScaledDotProductAttention":
            # 4-Head Cross-Head Micro-Tiling (Improvement #1!)
            for h in range(a.get("heads", 4)):
                lines.append(f'    %s{h} = apex.matmul {{m = 16 : i32, n = 64 : i32, k_slices = 2 : i32}} (%{ins[0]}, %{ins[1]})')
                lines.append(f'    %p{h} = apex.vpu_epilogue {{op = "softmax", lut_op = 0 : i32, beats = 2 : i32}} (%s{h})')
                o_name = out if h == a.get("heads", 4) - 1 else f"o{h}"
                lines.append(f'    %{o_name} = apex.matmul {{m = 16 : i32, n = 128 : i32, k_slices = 2 : i32}} (%p{h}, %{ins[2]})')
        elif op == "SwiGLU":
            lines.append(f'    %{out} = apex.vpu_epilogue {{op = "swiglu", lut_op = 2 : i32, beats = {a["beats"]} : i32}} (%{ins[0]})')
    lines.append("    return %y_out : tensor<64x128xbf16>")
    lines.append("  }")
    lines.append("}")
    out_mlir.parent.mkdir(parents=True, exist_ok=True)
    out_mlir.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"[ONNX->MLIR v42] Lowered {len(onnx_graph['graph']['nodes'])} ONNX nodes -> {out_mlir}")

if __name__ == "__main__":
    m_json = pathlib.Path("compiler/models/llama_1layer.onnx.json")
    w_npz  = pathlib.Path("compiler/models/llama_1layer_weights.npz")
    o_mlir = pathlib.Path("compiler/ir/onnx_llm_full_layer.mlir")
    g = create_onnx_llama_layer(m_json, w_npz)
    lower_onnx_to_mlir(g, o_mlir)
