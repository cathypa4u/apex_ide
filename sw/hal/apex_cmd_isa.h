// =============================================================================
// APEX-CMD v38 C/MLIR HAL: Unified 256-bit Descriptor & Dynamic Sequencer API
// =============================================================================
#ifndef APEX_CMD_ISA_H
#define APEX_CMD_ISA_H

#include <stdint.h>

#define APEX_FU_GEMM      0U
#define APEX_FU_XDMA      1U
#define APEX_FU_VPU_SSR   2U
#define APEX_FU_RVV_CC  3U
#define APEX_FU_SEQ       4U
#define APEX_FU_SYNC      5U

#define APEX_CH_TCDM          0U
#define APEX_CH_BYPASS_XDMA_B 1U
#define APEX_CH_BYPASS_GEMM_C 2U
#define APEX_CH_L2_AXI4       3U

#define APEX_SEQ_PAGED_KV      1U
#define APEX_SEQ_MOE_DISPATCH  2U
#define APEX_SEQ_SET_PRED_MASK 3U
#define APEX_SEQ_WEIGHT_SEG    4U  // v47 Coarse-Grained Weight Segment Table -> xDMA

#define APEX_EVT_GEMM   (1U << 0)
#define APEX_EVT_XDMA   (1U << 1)
#define APEX_EVT_VPU    (1U << 2)
#define APEX_EVT_RVV_CC  (1U << 3)

typedef struct __attribute__((aligned(32))) {
    uint32_t header;     // [3:0]fu, [7:4]op, [11:8]wait, [15:12]sig, [19:16]pred, [31:20]flags
    uint32_t addr_a_lo;  // 64-bit src/base lo
    uint32_t addr_a_hi;  // 64-bit src/base hi
    uint32_t addr_b;     // weight / page_table / moe_routing_table L1 ptr
    uint32_t addr_c;     // dst L1 ptr
    uint32_t dims_mnk;   // [31:20]M/beats, [19:8]N/shift, [7:0]K_slices
    uint32_t loop_3d4d;  // [31:24]loop_b, [23:16]loop_m, [15:8]loop_n, [7:0]loop_k
    uint32_t strides;    // [31:22]stride_a, [21:11]stride_b, [10:0]stride_c (64B units)
} apex_cmd_256_t;

static inline uint32_t apex_cmd_pack_flags(
    uint8_t src_a_ch, uint8_t src_b_ch, uint8_t dst_ch,
    uint8_t tile_slot, uint8_t decode_ckg, uint8_t decode_nsplit,
    uint8_t indirect_addr, uint8_t eot_mark)
{
    return ((uint32_t)(src_a_ch & 3U)      << 0)  |
           ((uint32_t)(src_b_ch & 3U)      << 2)  |
           ((uint32_t)(dst_ch & 3U)        << 4)  |
           ((uint32_t)(tile_slot & 3U)     << 6)  |
           ((uint32_t)(decode_ckg & 1U)    << 8)  |
           ((uint32_t)(decode_nsplit & 1U) << 9)  |
           ((uint32_t)(indirect_addr & 1U) << 10) |
           ((uint32_t)(eot_mark & 1U)      << 11);
}

static inline uint32_t apex_cmd_pack_header(
    uint8_t fu_id, uint8_t opcode, uint8_t wait_evt,
    uint8_t sig_evt, uint8_t pred_id, uint32_t flags12)
{
    return ((uint32_t)(fu_id & 0xFU)    << 0)  |
           ((uint32_t)(opcode & 0xFU)   << 4)  |
           ((uint32_t)(wait_evt & 0xFU) << 8)  |
           ((uint32_t)(sig_evt & 0xFU)  << 12) |
           ((uint32_t)(pred_id & 0xFU)  << 16) |
           ((flags12 & 0xFFFU)          << 20);
}


// =============================================================================
// v38 Dual-CV32E40X: RVV-CC 16 KB Shared I-Cache & Extensible 256-Op RVV Microkernel API
// =============================================================================
#define APEX_RVV_CC_IBUF_ADDR_OFF  0x70U // MMIO 0x0010_3070: word index (0..4095)
#define APEX_RVV_CC_IBUF_DATA_OFF  0x74U // MMIO 0x0010_3074: 32b insn write (auto-inc)
#define APEX_RVV_CC_REG_FN_OFF     0x78U // MMIO 0x0010_3078: {fn_id[7:0], lut_op[1:0], 0, pc[11:0]}
#define APEX_RVV_CC_STATUS_OFF     0x7CU // MMIO 0x0010_307C: status & executed op count

// Built-in RVV Microkernel Function IDs (0..3); User/MLIR Extensible Ops: 4..255
#define APEX_RVV_CC_FN_ROPE         0U
#define APEX_RVV_CC_FN_TOPK         1U
#define APEX_RVV_CC_FN_DYN_MASK     2U
#define APEX_RVV_CC_FN_DEQUANT      3U
#define APEX_RVV_CC_FN_CUSTOM_BASE  4U

static inline uint32_t apex_rvv_cc_pack_reg_fn(uint8_t fn_id, uint8_t lut_op, uint16_t entry_pc_word) {
    return ((uint32_t)(fn_id & 0xFFU) << 24) |
           ((uint32_t)(lut_op & 0x3U) << 22) |
           ((uint32_t)(entry_pc_word & 0xFFFU));
}


// =============================================================================
// v47 Central Base Register Bank (MBOX+0xB0..0xCC) & Position-Independent CMD
// -----------------------------------------------------------------------------
// BASE[0] = hardwired 0 (100% absolute-address backward compatibility)
// BASE[1..7] = software-writable 32-bit bases (Act_Ping, Act_Pong, W_Scratch,
//              KV_Ring, DRAM_W_Seg, DRAM_KV_Seg, Custom)
// Encoded in upper 3 bits [31:29] of addr_a_hi (for A), addr_b (for B), addr_c (for C).
// Bridge resolves `BASE[id] + offset[28:0]` ONCE at dispatch -> 0 FIFO race!
// =============================================================================
#define APEX_BASE_REG_OFF(id)  (0xB0U + (((uint32_t)(id) & 7U) << 2))
#define APEX_BASE_ABS          0U
#define APEX_BASE_ACT_PING     1U
#define APEX_BASE_ACT_PONG     2U
#define APEX_BASE_W_SCRATCH    3U
#define APEX_BASE_KV_RING      4U
#define APEX_BASE_DRAM_W       5U
#define APEX_BASE_DRAM_KV      6U
#define APEX_BASE_CUSTOM       7U

static inline uint32_t apex_cmd_pack_base_off(uint8_t base_id, uint32_t offset) {
    return (((uint32_t)(base_id & 7U)) << 29) | (offset & 0x1FFFFFFFU);
}

static inline uint32_t apex_cmd_pack_base_a_hi(uint8_t base_a_id, uint32_t addr_a_hi_lo29) {
    return (((uint32_t)(base_a_id & 7U)) << 29) | (addr_a_hi_lo29 & 0x1FFFFFFFU);
}

// v47 Coarse-Grained Weight Segment Table Entry (32-bit L1-resident)
static inline uint32_t apex_pack_weight_seg_entry(uint8_t fmt_sel, uint8_t meta_beats, uint32_t dram_addr_4kb) {
    return (((uint32_t)(fmt_sel & 0xFU)) << 28) |
           (((uint32_t)(meta_beats & 0xFFU)) << 20) |
           ((dram_addr_4kb >> 12) & 0xFFFFFU);
}

// v47 Dynamic PagedKV PTE Entry (32-bit compact / 64-bit compatible)
static inline uint32_t apex_pack_kv_pte(uint8_t evicted, uint8_t dyn_fmt, uint8_t comp_beats, uint16_t phys_page_id) {
    return (((uint32_t)(evicted & 1U)) << 29) |
           (((uint32_t)(dyn_fmt & 0xFU)) << 25) |
           (((uint32_t)(comp_beats & 0xFFU)) << 17) |
           ((uint32_t)phys_page_id & 0xFFFFU);
}

#endif // APEX_CMD_ISA_H


