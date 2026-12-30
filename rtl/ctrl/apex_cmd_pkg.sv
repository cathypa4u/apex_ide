// =============================================================================
// APEX-CMD v34: Unified 256-bit Tile Command ISA & Credit-Token Chaining Spec
// -----------------------------------------------------------------------------
// Standardizes ALL Functional Units (GEMM, xDMA, APEX-VPU, RVV-CC, Sequencer)
// into a single 256-bit (32-Byte) descriptor format directly lowerable from
// SNAX-MLIR (`linalg` / `affine` -> `apex.cmd` Ring Buffer in L1 TCDM).
//
// Key v34 Guarantees:
//   1. Bypass in CMD: Explicit `src_ch` / `dst_ch` fields encode Direct Bypass #1
//      (xDMA -> GEMM Port B) & Bypass #2 (GEMM C -> APEX-VPU) with EOT boundary.
//   2. Unambiguous FU-to-FU Tile Chaining: Monotonic 4-bit Credit/Token counters
//      (`wait_evt_mask` + `signal_evt_mask` + `tile_tag[1:0]` + `eot`) prevent
//      double-buffer race conditions & head-of-line deadlocks.
//   3. Dynamic HW Sequencing: Native opcodes for PagedAttention Page-Walker,
//      MoE Top-K Indirect Expert Dispatch, and Speculative Predicated Skip.
// =============================================================================
package apex_cmd_pkg;

  typedef enum logic [3:0] {
    FU_GEMM     = 4'd0,  // 8x(4x32x8) Block-DPE Matrix Engine
    FU_XDMA     = 4'd1,  // L2<->L1 AXI4 Burst + 11-Fmt Decompressor + Macro Transpose
    FU_VPU_SSR  = 4'd2,  // Mode B: APEX-VPU SSR Streamer + 4-Stage Epilogue + LUT-SFU
    FU_RVV_CC = 4'd3,  // Mode A: RVV-CC RVV 1.0 Vector Core (RoPE / Top-K / Mask)
    FU_SEQ      = 4'd4,  // Dynamic HW Sequencer (PagedAttention / MoE / Predicate)
    FU_SYNC     = 4'd5   // Explicit Credit Barrier / Tile FractalSync Fence
  } fu_id_e;

  typedef enum logic [1:0] {
    CH_TCDM          = 2'd0, // Standard L1 Shared TCDM Buffer (explicit address)
    CH_BYPASS_XDMA_B = 2'd1, // Direct Bypass #1: xDMA Out -> GEMM Port B (1024b)
    CH_BYPASS_GEMM_C = 2'd2, // Direct Bypass #2: GEMM Port C -> APEX-VPU (512b->1024b)
    CH_L2_AXI4       = 2'd3  // External L2/HBM via FlooNoC Wide Port (512b)
  } stream_ch_e;

  typedef enum logic [3:0] {
    SEQ_OP_NOP           = 4'd0,
    SEQ_OP_PAGED_KV      = 4'd1, // PagedAttention Block-Table Page-Walker -> xDMA chain
    SEQ_OP_MOE_DISPATCH  = 4'd2, // MoE Top-K Indirect Dispatch -> xDMA+GEMM+VPU chain
    SEQ_OP_SET_PRED_MASK = 4'd3, // Update 16-bit Speculative/EOS Predicate Mask
    SEQ_OP_WEIGHT_SEG    = 4'd4  // v47 Coarse-Grained Weight Segment Table Lookup -> xDMA
  } seq_op_e;

  // Packed 12-bit flags field inside HEADER[31:20]
  typedef struct packed {
    logic       eot_mark;       // [11] Emit End-of-Tile (EOT) sideband on last beat
    logic       indirect_addr;  // [10] Resolve base address via L1 routing/page table
    logic       decode_nsplit;  // [9]  Decode N-Split parallel mode (all 8 blocks)
    logic       decode_ckg;     // [8]  Decode CKG 87.5% power-save mode (1 block)
    logic [1:0] tile_slot;      // [7:6] Ping-pong double-buffer slot tag (0..3)
    logic [1:0] dst_ch;         // [5:4] stream_ch_e for output (TCDM / Bypass #1/#2)
    logic [1:0] src_b_ch;       // [3:2] stream_ch_e for input B (TCDM / Bypass #1)
    logic [1:0] src_a_ch;       // [1:0] stream_ch_e for input A (TCDM / Bypass #2)
  } cmd_flags_t;

  // Unified 256-bit (8 x 32-bit word) Standard APEX-CMD Descriptor
  // Bit layout matches MLIR `apex.cmd` lowering & C struct `apex_cmd_256_t`
  typedef struct packed {
    // Word 7 [255:224]: 3D/4D Auto-Strides (in 64-Byte units)
    logic [9:0]  stride_a;      // [255:246]
    logic [10:0] stride_b;      // [245:235]
    logic [10:0] stride_c;      // [234:224]
    // Word 6 [223:192]: 3D/4D HW Tile Loop Bounds (0 -> treated as 1)
    logic [7:0]  loop_b;        // [223:216] Batch / Head / Page / Expert loop
    logic [7:0]  loop_m;        // [215:208] M-tile loop
    logic [7:0]  loop_n;        // [207:200] N-tile loop
    logic [7:0]  loop_k;        // [199:192] K-tile loop
    // Word 5 [191:160]: Tile Dimensions / Beat Count
    logic [11:0] dim_m;         // [191:180] M or xDMA/VPU beats
    logic [11:0] dim_n;         // [179:168] N or page_bytes_shift
    logic [7:0]  dim_k_slices;  // [167:160] K-slices (K / 32)
    // Word 4 [159:128]: Output / Destination L1 Address
    logic [31:0] addr_c;        // [159:128]
    // Word 3 [127:96]: Weight / Secondary / Lookup Table L1 Address
    logic [31:0] addr_b;        // [127:96]
    // Word 1-2 [95:32]: Primary / Source 64-bit Base Address (L1 or L2/HBM)
    logic [63:0] addr_a;        // [95:32]
    // Word 0 [31:0]: Common Control Header
    cmd_flags_t  flags;         // [31:20] Bypass, Tile Slot, EOT, Decode Mode
    logic [3:0]  pred_reg_id;   // [19:16] 0=always run; 1..15=run iff pred_mask[id]==1
    logic [3:0]  sig_evt_mask;  // [15:12] Producer credit increment mask on completion
    logic [3:0]  wait_evt_mask; // [11:8]  Consumer credit wait mask before launch
    logic [3:0]  opcode;        // [7:4]   FU-specific op (Format / LUT op / Seq op)
    logic [3:0]  fu_id;         // [3:0]   Target FU (fu_id_e)
  } apex_cmd_t;

endpackage
