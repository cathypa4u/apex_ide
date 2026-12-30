// =============================================================================
// APEX-LLM v38: Standardized RVV 1.0 Tile-Op SDK Template (Dual-CV32E40X Tile)
// -----------------------------------------------------------------------------
// Allows developers & MLIR passes to add new RVV-CC Tile Ops without touching
// RTL: write a standard RVV 1.0 Intrinsics C function (LMUL=4/8) and register
// it via APEX_REGISTER_RVV_OP(op_id, fn). Loaded into the 16 KB Shared I-Cache
// and dispatched in 1 cycle via 256-bit APEX-CMD (`fu_id = APEX_FU_RVV_CC`).
// =============================================================================
#ifndef APEX_RVV_OP_TEMPLATE_H
#define APEX_RVV_OP_TEMPLATE_H

#include <stdint.h>
#include <stddef.h>
#if defined(__riscv_vector)
#include <riscv_vector.h>
#endif

// Standard 128-bit Payload unpacked from APEX-CMD FIFO into RVV-CC CV32 CSRs
typedef struct {
    void*    src_a;      // L1 TCDM input A (64B aligned)
    void*    src_b;      // L1 TCDM input B / table pointer
    void*    dst_c;      // L1 TCDM output C
    uint32_t n_elems;    // Number of vector elements (dims_mnk.dim_m)
    uint32_t aux_param;  // Scale / eps / top-k / rotary angle stride
} apex_tile_op_args_t;

typedef void (*apex_rvv_op_fn_t)(const apex_tile_op_args_t* args);

typedef struct {
    uint8_t          op_id;     // 0..3 built-in, 4..255 extensible custom ops
    uint8_t          lut_op;    // Resident 4-Bank LUT-SFU mode (0..3)
    apex_rvv_op_fn_t fn;
} apex_rvv_op_entry_t;

// Auto-registers function into `.apex_op_table` linker section for HW Dispatch Table
#define APEX_REGISTER_RVV_OP(OP_ID, LUT_OP, FN_NAME)                          \
    __attribute__((section(".apex_op_table"), used))                          \
    static const apex_rvv_op_entry_t _apex_rvv_op_##OP_ID = {                 \
        (uint8_t)(OP_ID), (uint8_t)(LUT_OP), (FN_NAME)                        \
    }

// -----------------------------------------------------------------------------
// Example Custom Op (OP_ID = 5): LMUL=4 Fused Scale-Add (100% Std RVV 1.0)
//   - LMUL=4 processes 128x FP32 (4096b) per iteration on DLEN=1024b Spatz,
//     completely hiding scalar loop control behind the 16-entry Issue Queue.
// -----------------------------------------------------------------------------
#if defined(__riscv_vector)
static void rvv_op_fused_scale_add(const apex_tile_op_args_t* a) {
    const float* x = (const float*)a->src_a;
    const float* y = (const float*)a->src_b;
    float*       z = (float*)a->dst_c;
    size_t       n = (size_t)a->n_elems;
    union { uint32_t u; float f; } sc = { a->aux_param };

    for (size_t vl; n > 0; n -= vl, x += vl, y += vl, z += vl) {
        vl = __riscv_vsetvl_e32m4(n);
        vfloat32m4_t vx = __riscv_vle32_v_f32m4(x, vl);
        vfloat32m4_t vy = __riscv_vle32_v_f32m4(y, vl);
        vfloat32m4_t vz = __riscv_vfmacc_vf_f32m4(vy, sc.f, vx, vl);
        __riscv_vse32_v_f32m4(z, vz, vl);
    }
}
APEX_REGISTER_RVV_OP(5, 0, rvv_op_fused_scale_add);
#endif

#endif // APEX_RVV_OP_TEMPLATE_H
