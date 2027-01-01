#!/usr/bin/env python3
"""
APEX-CC Zero-Dependency ONNX Protobuf (.onnx) Reader & Writer
-------------------------------------------------------------
Pure-Python Protobuf wire-format decoder/encoder covering the core ONNX schema:
  ModelProto, GraphProto, NodeProto, TensorProto, ValueInfoProto,
  TypeProto, TensorTypeProto, TensorShapeProto, AttributeProto.

Supports both binary `.onnx` files (standard ONNX opset/IR) and APEX `.onnx.json`
descriptions without requiring the external `onnx` package.
"""
from __future__ import annotations

import json
import pathlib
import struct
from typing import Any
import numpy as np

# ONNX TensorProto DataType enum values
ONNX_FLOAT = 1
ONNX_UINT8 = 2
ONNX_INT8 = 3
ONNX_INT32 = 6
ONNX_INT64 = 7
ONNX_FLOAT16 = 10
ONNX_BFLOAT16 = 16

_DTYPE_TO_NP = {
    ONNX_FLOAT: np.float32,
    ONNX_UINT8: np.uint8,
    ONNX_INT8: np.int8,
    ONNX_INT32: np.int32,
    ONNX_INT64: np.int64,
    ONNX_FLOAT16: np.float16,
}

# ONNX AttributeProto AttributeType enum values
ATTR_FLOAT = 1
ATTR_INT = 2
ATTR_STRING = 3
ATTR_FLOATS = 6
ATTR_INTS = 7


# ---------------------------------------------------------------------------
# Protobuf Wire-Format Primitives
# ---------------------------------------------------------------------------
def _encode_varint(v: int) -> bytes:
    if v < 0:
        v &= (1 << 64) - 1
    out = bytearray()
    while True:
        b = v & 0x7F
        v >>= 7
        if v:
            out.append(b | 0x80)
        else:
            out.append(b)
            break
    return bytes(out)


def _decode_varint(buf: bytes, pos: int) -> tuple[int, int]:
    shift = 0
    val = 0
    while pos < len(buf):
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7
    raise ValueError("Truncated protobuf varint")


def _encode_tag(field_num: int, wire_type: int) -> bytes:
    return _encode_varint((field_num << 3) | wire_type)


def _encode_len(field_num: int, payload: bytes) -> bytes:
    return _encode_tag(field_num, 2) + _encode_varint(len(payload)) + payload


def _encode_str(field_num: int, s: str) -> bytes:
    return _encode_len(field_num, s.encode("utf-8"))


def _encode_int(field_num: int, v: int) -> bytes:
    return _encode_tag(field_num, 0) + _encode_varint(v)


def _encode_float(field_num: int, v: float) -> bytes:
    return _encode_tag(field_num, 5) + struct.pack("<f", float(v))


def _iter_fields(buf: bytes):
    pos = 0
    n = len(buf)
    while pos < n:
        tag, pos = _decode_varint(buf, pos)
        field_num = tag >> 3
        wire_type = tag & 0x07
        if wire_type == 0:
            val, pos = _decode_varint(buf, pos)
            yield field_num, wire_type, val
        elif wire_type == 1:
            yield field_num, wire_type, buf[pos:pos + 8]
            pos += 8
        elif wire_type == 2:
            length, pos = _decode_varint(buf, pos)
            yield field_num, wire_type, buf[pos:pos + length]
            pos += length
        elif wire_type == 5:
            yield field_num, wire_type, buf[pos:pos + 4]
            pos += 4
        else:
            raise ValueError(f"Unsupported protobuf wire type: {wire_type}")


def _to_signed64(v: int) -> int:
    return v - (1 << 64) if v >= (1 << 63) else v


def _bf16_raw_to_f32(raw: bytes) -> np.ndarray:
    u16 = np.frombuffer(raw, dtype=np.uint16).astype(np.uint32)
    return (u16 << 16).view(np.float32)


# ---------------------------------------------------------------------------
# ONNX Decoding
# ---------------------------------------------------------------------------
def _decode_attribute(buf: bytes) -> tuple[str, Any]:
    name = ""
    atype = 0
    f_val = 0.0
    i_val = 0
    s_val = b""
    floats: list[float] = []
    ints: list[int] = []
    for fnum, wtype, val in _iter_fields(buf):
        if fnum == 1 and wtype == 2:
            name = val.decode("utf-8")
        elif fnum == 2 and wtype == 5:
            f_val = struct.unpack("<f", val)[0]
        elif fnum == 3 and wtype == 0:
            i_val = _to_signed64(val)
        elif fnum == 4 and wtype == 2:
            s_val = val
        elif fnum == 7 and wtype == 5:
            floats.append(struct.unpack("<f", val)[0])
        elif fnum == 7 and wtype == 2:
            for k in range(0, len(val), 4):
                floats.append(struct.unpack("<f", val[k:k + 4])[0])
        elif fnum == 8 and wtype == 0:
            ints.append(_to_signed64(val))
        elif fnum == 8 and wtype == 2:
            p = 0
            while p < len(val):
                iv, p = _decode_varint(val, p)
                ints.append(_to_signed64(iv))
        elif fnum == 20 and wtype == 0:
            atype = val
    if atype == ATTR_FLOAT:
        return name, f_val
    if atype == ATTR_INT:
        return name, i_val
    if atype == ATTR_STRING:
        return name, s_val.decode("utf-8", errors="replace")
    if atype == ATTR_FLOATS:
        return name, floats
    if atype == ATTR_INTS:
        return name, ints
    if ints:
        return name, ints
    if floats:
        return name, floats
    if s_val:
        return name, s_val.decode("utf-8", errors="replace")
    return name, i_val if i_val != 0 else f_val


def _decode_tensor(buf: bytes) -> tuple[str, np.ndarray]:
    dims: list[int] = []
    dtype = ONNX_FLOAT
    name = ""
    raw_data = b""
    float_data: list[float] = []
    int32_data: list[int] = []
    int64_data: list[int] = []
    for fnum, wtype, val in _iter_fields(buf):
        if fnum == 1:
            if wtype == 0:
                dims.append(_to_signed64(val))
            elif wtype == 2:
                p = 0
                while p < len(val):
                    dv, p = _decode_varint(val, p)
                    dims.append(_to_signed64(dv))
        elif fnum == 2 and wtype == 0:
            dtype = val
        elif fnum == 4:
            if wtype == 5:
                float_data.append(struct.unpack("<f", val)[0])
            elif wtype == 2:
                for k in range(0, len(val), 4):
                    float_data.append(struct.unpack("<f", val[k:k + 4])[0])
        elif fnum == 5 and wtype == 0:
            int32_data.append(_to_signed64(val))
        elif fnum == 7 and wtype == 0:
            int64_data.append(_to_signed64(val))
        elif fnum == 8 and wtype == 2:
            name = val.decode("utf-8")
        elif fnum == 9 and wtype == 2:
            raw_data = val

    if raw_data:
        if dtype == ONNX_BFLOAT16:
            arr = _bf16_raw_to_f32(raw_data)
        elif dtype in _DTYPE_TO_NP:
            arr = np.frombuffer(raw_data, dtype=_DTYPE_TO_NP[dtype]).copy()
        else:
            raise ValueError(f"Unsupported TensorProto data_type={dtype} for {name}")
    elif float_data:
        arr = np.array(float_data, dtype=np.float32)
    elif int64_data:
        arr = np.array(int64_data, dtype=np.int64)
    elif int32_data:
        arr = np.array(int32_data, dtype=np.int32)
    else:
        arr = np.zeros(tuple(dims) if dims else (0,), dtype=np.float32)

    if dims and int(np.prod(dims)) == arr.size:
        arr = arr.reshape(tuple(dims))
    return name, arr


def _decode_value_info(buf: bytes) -> dict[str, Any]:
    name = ""
    shape: list[int] = []
    elem_type = ONNX_FLOAT
    for fnum, wtype, val in _iter_fields(buf):
        if fnum == 1 and wtype == 2:
            name = val.decode("utf-8")
        elif fnum == 2 and wtype == 2:
            # TypeProto.tensor_type (field 1)
            for tfnum, twtype, tval in _iter_fields(val):
                if tfnum == 1 and twtype == 2:
                    for tt_f, tt_w, tt_v in _iter_fields(tval):
                        if tt_f == 1 and tt_w == 0:
                            elem_type = tt_v
                        elif tt_f == 2 and tt_w == 2:
                            for sf, sw, sv in _iter_fields(tt_v):
                                if sf == 1 and sw == 2:
                                    dim_val = 0
                                    for df, dw, dv in _iter_fields(sv):
                                        if df == 1 and dw == 0:
                                            dim_val = _to_signed64(dv)
                                    shape.append(dim_val)
    dtype_str = "BF16" if elem_type == ONNX_BFLOAT16 else ("FP16" if elem_type == ONNX_FLOAT16 else "FP32")
    return {"name": name, "shape": shape, "dtype": dtype_str}


def _decode_node(buf: bytes) -> dict[str, Any]:
    inputs: list[str] = []
    outputs: list[str] = []
    name = ""
    op_type = ""
    attrs: dict[str, Any] = {}
    for fnum, wtype, val in _iter_fields(buf):
        if fnum == 1 and wtype == 2:
            inputs.append(val.decode("utf-8"))
        elif fnum == 2 and wtype == 2:
            outputs.append(val.decode("utf-8"))
        elif fnum == 3 and wtype == 2:
            name = val.decode("utf-8")
        elif fnum == 4 and wtype == 2:
            op_type = val.decode("utf-8")
        elif fnum == 5 and wtype == 2:
            ak, av = _decode_attribute(val)
            attrs[ak] = av
    return {"name": name, "op_type": op_type, "inputs": inputs, "outputs": outputs, "attrs": attrs}


def _decode_graph(buf: bytes) -> tuple[dict[str, Any], dict[str, np.ndarray]]:
    name = "graph"
    nodes: list[dict[str, Any]] = []
    initializers: dict[str, np.ndarray] = {}
    inputs: list[dict[str, Any]] = []
    outputs: list[dict[str, Any]] = []
    for fnum, wtype, val in _iter_fields(buf):
        if fnum == 1 and wtype == 2:
            nodes.append(_decode_node(val))
        elif fnum == 2 and wtype == 2:
            name = val.decode("utf-8")
        elif fnum == 5 and wtype == 2:
            tname, tarr = _decode_tensor(val)
            initializers[tname] = tarr
        elif fnum == 11 and wtype == 2:
            inputs.append(_decode_value_info(val))
        elif fnum == 12 and wtype == 2:
            outputs.append(_decode_value_info(val))
    return {"name": name, "input": inputs, "output": outputs, "nodes": nodes}, initializers


def load_onnx_model(path: str | pathlib.Path) -> tuple[dict[str, Any], dict[str, np.ndarray]]:
    """Load binary `.onnx` protobuf or `.onnx.json` into (model_dict, initializers)."""
    p = pathlib.Path(path)
    if p.suffix == ".json":
        obj = json.loads(p.read_text(encoding="utf-8"))
        return obj, {}

    raw = p.read_bytes()
    ir_version = 9
    opset = 18
    graph_dict: dict[str, Any] = {"name": p.stem, "input": [], "output": [], "nodes": []}
    initializers: dict[str, np.ndarray] = {}
    for fnum, wtype, val in _iter_fields(raw):
        if fnum == 1 and wtype == 0:
            ir_version = val
        elif fnum == 7 and wtype == 2:
            graph_dict, initializers = _decode_graph(val)
        elif fnum == 8 and wtype == 2:
            for of, ow, ov in _iter_fields(val):
                if of == 2 and ow == 0:
                    opset = ov
    return {
        "ir_version": ir_version,
        "opset_import": [{"domain": "", "version": opset}],
        "graph": graph_dict,
    }, initializers


# ---------------------------------------------------------------------------
# ONNX Encoding (Binary Protobuf Writer)
# ---------------------------------------------------------------------------
def _encode_attribute(name: str, val: Any) -> bytes:
    b = bytearray()
    b += _encode_str(1, name)
    if isinstance(val, bool):
        b += _encode_int(3, int(val))
        b += _encode_int(20, ATTR_INT)
    elif isinstance(val, int):
        b += _encode_int(3, val)
        b += _encode_int(20, ATTR_INT)
    elif isinstance(val, float):
        b += _encode_float(2, val)
        b += _encode_int(20, ATTR_FLOAT)
    elif isinstance(val, str):
        b += _encode_len(4, val.encode("utf-8"))
        b += _encode_int(20, ATTR_STRING)
    elif isinstance(val, list) and all(isinstance(x, int) for x in val):
        for x in val:
            b += _encode_int(8, x)
        b += _encode_int(20, ATTR_INTS)
    elif isinstance(val, list) and all(isinstance(x, (int, float)) for x in val):
        for x in val:
            b += _encode_float(7, float(x))
        b += _encode_int(20, ATTR_FLOATS)
    return bytes(b)


def _encode_tensor(name: str, arr: np.ndarray) -> bytes:
    arr = np.ascontiguousarray(arr)
    b = bytearray()
    for d in arr.shape:
        b += _encode_int(1, int(d))
    if arr.dtype == np.float32:
        b += _encode_int(2, ONNX_FLOAT)
    elif arr.dtype == np.float16:
        b += _encode_int(2, ONNX_FLOAT16)
    elif arr.dtype == np.int64:
        b += _encode_int(2, ONNX_INT64)
    elif arr.dtype == np.int32:
        b += _encode_int(2, ONNX_INT32)
    elif arr.dtype == np.int8:
        b += _encode_int(2, ONNX_INT8)
    else:
        arr = arr.astype(np.float32)
        b += _encode_int(2, ONNX_FLOAT)
    b += _encode_str(8, name)
    b += _encode_len(9, arr.tobytes())
    return bytes(b)


def _encode_value_info(name: str, shape: list[int], elem_type: int = ONNX_FLOAT) -> bytes:
    dims_b = bytearray()
    for d in shape:
        dims_b += _encode_len(1, _encode_int(1, int(d)))
    tensor_type = _encode_int(1, elem_type) + _encode_len(2, bytes(dims_b))
    type_proto = _encode_len(1, tensor_type)
    return _encode_str(1, name) + _encode_len(2, type_proto)


def _encode_node(nd: dict[str, Any]) -> bytes:
    b = bytearray()
    for i in nd.get("inputs", []):
        b += _encode_str(1, i)
    for o in nd.get("outputs", []):
        b += _encode_str(2, o)
    if nd.get("name"):
        b += _encode_str(3, nd["name"])
    b += _encode_str(4, nd["op_type"])
    for k, v in nd.get("attrs", {}).items():
        b += _encode_len(5, _encode_attribute(k, v))
    return bytes(b)


def write_onnx_model(
    path: str | pathlib.Path,
    graph_name: str,
    nodes: list[dict[str, Any]],
    initializers: dict[str, np.ndarray],
    inputs: list[tuple[str, list[int]]],
    outputs: list[tuple[str, list[int]]],
    ir_version: int = 9,
    opset: int = 18,
) -> pathlib.Path:
    """Write a standard binary ONNX protobuf (.onnx) file."""
    g = bytearray()
    for nd in nodes:
        g += _encode_len(1, _encode_node(nd))
    g += _encode_str(2, graph_name)
    for tname, tarr in initializers.items():
        g += _encode_len(5, _encode_tensor(tname, tarr))
    for iname, ishape in inputs:
        g += _encode_len(11, _encode_value_info(iname, ishape))
    for oname, oshape in outputs:
        g += _encode_len(12, _encode_value_info(oname, oshape))

    opset_b = _encode_str(1, "") + _encode_int(2, opset)
    m = bytearray()
    m += _encode_int(1, ir_version)
    m += _encode_str(2, "apex-cc")
    m += _encode_len(7, bytes(g))
    m += _encode_len(8, opset_b)

    out_p = pathlib.Path(path)
    out_p.parent.mkdir(parents=True, exist_ok=True)
    out_p.write_bytes(bytes(m))
    return out_p
