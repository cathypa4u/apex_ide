// AUTO-GENERATED from configs/system_4pod_hbm_1024g.yaml (apex_sys_4pod_hbm_1024g v51.0.0) — DO NOT EDIT
package apex_hybrid_cfg_pkg;

  // System, Pod & Asymmetric Multi-Plane NoC
  localparam int unsigned APEX_TARGET_FREQ_MHZ       = 1000;
  localparam int unsigned APEX_MESH_ROWS             = 2;
  localparam int unsigned APEX_MESH_COLS             = 2;
  localparam int unsigned APEX_FLOONOC_WIDE_BITS     = 512;
  localparam int unsigned APEX_POD_ROWS              = 2;
  localparam int unsigned APEX_POD_COLS              = 2;
  localparam int unsigned APEX_POD_TILES             = 4;
  localparam int unsigned APEX_POD_DRAM_CHANNELS     = 1;
  localparam int unsigned APEX_POD_BW_GBS            = 256;
  localparam bit          APEX_POD_HW_SEQ_EN         = 1'b1;
  localparam bit          APEX_POD_COLL_OFFLOAD_EN   = 1'b1;
  localparam bit          APEX_POD_XDMA_MCAST_EN     = 1'b1;
  localparam int unsigned APEX_SYS_POD_ROWS          = 2;
  localparam int unsigned APEX_SYS_POD_COLS          = 2;
  localparam int unsigned APEX_SYS_PODS              = 4;
  localparam int unsigned APEX_SYS_TOTAL_TILES       = 16;
  localparam int unsigned APEX_SYS_DRAM_BW_GBS       = 1024;
  localparam bit          APEX_SYS_D2D_UCIE_EN       = 1'b1;
  localparam int unsigned APEX_SYS_D2D_LAT_CYC       = 12;
  localparam int unsigned APEX_SYS_D2D_BW_GBS        = 256;
  localparam int unsigned APEX_NOC_WIDE_BITS         = 512;
  localparam int unsigned APEX_NOC_NARROW_BITS       = 32;
  localparam bit          APEX_NOC_DUAL_PLANE_EN     = 1'b1;
  localparam bit          APEX_NOC_WGT_MCAST_EN      = 1'b0;
  localparam bit          APEX_NOC_ACT_MCAST_EN      = 1'b1;
  localparam int unsigned APEX_NOC_POD_LINK_BITS     = 512;
  localparam int unsigned APEX_NOC_PLANES_PER_EDGE   = 3;
  localparam int unsigned APEX_NOC_VCS               = 2;
  // Hierarchical TeraNoC-style Pod NoC & System NoC
  localparam int unsigned APEX_POD_NOC_WIDE_BITS     = 512;
  localparam int unsigned APEX_POD_NOC_NARROW_BITS   = 32;
  localparam int unsigned APEX_POD_NOC_U_PLANES      = 2;
  localparam int unsigned APEX_POD_NOC_C_PLANES      = 1;
  localparam int unsigned APEX_POD_NOC_VCS           = 2;
  localparam int unsigned APEX_POD_NOC_STEER_MODE    = 1;
  localparam int unsigned APEX_POD_NOC_AGG_BW_GBS    = 192;
  localparam int unsigned APEX_SYS_NOC_WIDE_BITS     = 512;
  localparam int unsigned APEX_SYS_NOC_NARROW_BITS   = 64;
  localparam int unsigned APEX_SYS_NOC_U_PLANES      = 2;
  localparam int unsigned APEX_SYS_NOC_C_PLANES      = 1;
  localparam int unsigned APEX_SYS_NOC_VCS           = 2;
  localparam int unsigned APEX_SYS_NOC_STEER_MODE    = 2;
  localparam int unsigned APEX_SYS_NOC_AGG_BW_GBS    = 192;
  localparam bit          APEX_PULP_CLUSTER_EN       = 1'b0;
  localparam bit          APEX_RVV_CC_EN      = 1'b1;

  // L1 Superbank TCDM & Sideband Scale SRAM
  localparam int unsigned APEX_TCDM_KB               = 1024;
  localparam int unsigned APEX_TCDM_BANKS            = 64;
  localparam int unsigned APEX_TCDM_BANK_W           = 64;
  localparam int unsigned APEX_TCDM_SB_BANKS         = 8;
  localparam int unsigned APEX_TCDM_SB_W             = 512;
  localparam int unsigned APEX_TCDM_PIPE_STAGES      = 2;
  localparam int unsigned APEX_TCDM_LINES_PER_SB     = 64;
  localparam int unsigned APEX_SCALE_SRAM_WORDS      = 256;
  localparam bit          APEX_TCDM_XOR_SWIZZLE      = 1'b1;
  localparam int unsigned APEX_MXFP_BLK_SIZE         = 32;

  // APEX-GEMM (Architectural Target + Auto-Derived RTL Geometry)
  localparam int unsigned APEX_GEMM_MMIO_BASE        = 32'h00100000;
  localparam int unsigned APEX_GEMM_HCI_A_BITS       = 1024;
  localparam int unsigned APEX_GEMM_HCI_B_BITS       = 1024;
  localparam int unsigned APEX_GEMM_HCI_C_BITS       = 512;
  localparam int unsigned APEX_GEMM_MESH_ROW         = 8;
  localparam int unsigned APEX_GEMM_MESH_COL         = 16;
  localparam int unsigned APEX_GEMM_BASE_K           = 16;
  localparam int unsigned APEX_GEMM_ACC_SCALE        = 2;
  localparam int unsigned APEX_GEMM_RTL_ROW          = 8;
  localparam int unsigned APEX_GEMM_RTL_COL          = 8;
  localparam int unsigned APEX_GEMM_RTL_BASE_K       = 16;
  localparam int unsigned APEX_GEMM_RTL_ACC_SCALE    = 2;
  localparam int unsigned APEX_GEMM_RTL_DRAIN_ROWS   = 1;
  localparam int unsigned APEX_GEMM_RF_FOLD_FACTOR   = 2;
  localparam int unsigned APEX_GEMM_PE_A_BITS        = 2048;
  localparam int unsigned APEX_GEMM_PE_B_BITS        = 2048;
  localparam bit          APEX_GEMM_PIPE_STAGE_MUL   = 1'b1;
  localparam int unsigned APEX_GEMM_CMD_QUEUE_DEPTH  = 4;

  // v26 Configurable N x (R, K_blk, C) Activation-Stationary Systolic Block-DPE
  localparam bit          APEX_GEMM_DPE_EN           = 1'b1;
  localparam int unsigned APEX_GEMM_DPE_BLOCKS       = 16;
  localparam int unsigned APEX_GEMM_DPE_IN_ROW       = 4;
  localparam int unsigned APEX_GEMM_DPE_DP_LEN       = 32;
  localparam int unsigned APEX_GEMM_DPE_OUT_COL      = 8;
  localparam int unsigned APEX_GEMM_DPE_ACT_BITS     = 8;
  localparam int unsigned APEX_GEMM_DPE_WGT_BITS     = 4;
  localparam int unsigned APEX_GEMM_ACT_STAT_CYC     = 16;
  localparam int unsigned APEX_GEMM_SYSTOLIC_GRP     = 4;
  localparam bit          APEX_GEMM_DECODE_BCAST_EN  = 1'b1;
  localparam int unsigned APEX_GEMM_PSUM_SRAM_KB     = 32;
  localparam bit          APEX_GEMM_UNIFIED_MXFP_DPE = 1'b1;

  // Spatz-32 VPU + APEX-VPU + 4-Bank Resident LUT-SFU
  localparam int unsigned APEX_SPATZ_VLEN            = 1024;
  localparam int unsigned APEX_SPATZ_DLEN            = 1024;
  localparam int unsigned APEX_SPATZ_LANES           = 32;
  localparam bit          APEX_SPATZ_LUT_EN          = 1'b1;
  localparam int unsigned APEX_SPATZ_LUT_BANKS       = 4;
  localparam int unsigned APEX_SPATZ_LUT_ENTRIES     = 128;
  localparam int unsigned APEX_SPATZ_LUT_BITS        = 16;
  localparam bit          APEX_SPATZ_LUT_RR          = 1'b1;
  localparam int unsigned APEX_SSR_MMIO_BASE         = 32'h00101000;
  localparam int unsigned APEX_LUT_MMIO_BASE         = 32'h00101800;
  localparam int unsigned APEX_SPATZ_SSR_FIFO        = 8;

  // Bifurcated Macro/Micro Reshuffler
  localparam int unsigned APEX_MACRO_TRANSPOSE_BEATS = 4;
  localparam int unsigned APEX_MICRO_SLICE_BITS      = 512;

  // SNAX xDMA + v51 Fixed-Length Fast Decompressor (3:4 Gearbox + Bypass #1 1024b)
  localparam int unsigned APEX_XDMA_MMIO_BASE        = 32'h00102000;
  localparam int unsigned APEX_XDMA_L2_BITS          = 512;
  localparam int unsigned APEX_XDMA_TCDM_BITS        = 512;
  localparam int unsigned APEX_XDMA_DEC_CLUSTERS     = 1;
  localparam int unsigned APEX_XDMA_DEC_WAYS         = 32;
  localparam bit          APEX_XDMA_DEC_EN           = 1'b1;
  localparam bit          APEX_XDMA_DEC_FIXED_FAST   = 1'b1;
  localparam bit          APEX_XDMA_MACRO_EN         = 1'b1;
  localparam bit          APEX_XDMA_SPLIT_SCALE_EN   = 1'b1;
  localparam bit          APEX_XDMA_PIPE_STAGE_RECON = 1'b1;
  localparam bit          APEX_XDMA_DUAL_CH_EN       = 1'b1;

  typedef struct packed {
    logic [31:0] ptr_a;
    logic [31:0] ptr_b;
    logic [31:0] ptr_c;
    logic [31:0] ptr_scale_a;
    logic [31:0] ptr_scale_b;
    logic [15:0] dim_m;
    logic [15:0] dim_n;
    logic [15:0] dim_k;
    logic [2:0]  fmt_a;
    logic [2:0]  fmt_b;
    logic [15:0] stride_a;
    logic [15:0] stride_b;
    logic [15:0] stride_c;
    logic [7:0]  scale_exp_a;
    logic [7:0]  scale_exp_b;
    logic [7:0]  loop_m;
    logic [7:0]  loop_n;
    logic [7:0]  loop_k;
    logic        loop_order;
    logic [2:0]  reshuf_mode_a;
    logic [2:0]  reshuf_mode_b;
    logic signed [7:0] zp_a;
    logic signed [7:0] zp_b;
    logic        soa_scale_en;
    logic [1:0]  out_fmt;
    logic        c_preload_en;
    logic [31:0] c_bias;
    logic [7:0]  loop_batch;
    logic [15:0] batch_stride_a;
    logic [15:0] batch_stride_b;
    logic [15:0] batch_stride_c;
    logic        direct_xdma_b_en;
    logic        reuse_b_en;
    logic        reuse_a_en;
    logic [1:0]  reuse_factor;
    logic        temporal_fold_en;
    logic        direct_spatz_c_en;
  } apex_gemm_desc_t;

  // v37 Standardized Macro-ISA, FU Socket Topology & Bypass Matrix Parameters
  localparam int unsigned APEX_NUM_FUS              = 4;
  localparam int unsigned APEX_CMD_RING_LOG2        = 6;
  localparam int unsigned APEX_SPLIT_Q_DEPTH        = 4;
  localparam int unsigned APEX_NUM_BARRIERS         = 8;
  localparam bit          APEX_OOO_ISSUE_EN         = 1'b1;
  localparam bit          APEX_PARALLEL_COMMIT_EN   = 1'b1;
  // v39 Dual-CV32 Shared I-Cache (Tile) & RVV-CC L0 I-Buffer + CV-X-IF Adapter
  localparam bit          APEX_SHARED_ICACHE_EN     = 1'b1;
  localparam int unsigned APEX_SHARED_ICACHE_KB     = 16;
  localparam int unsigned APEX_SHARED_ICACHE_BANKS  = 2;
  localparam int unsigned APEX_RVV_CC_L0_IBUF_BYTES = 1024;
  localparam int unsigned APEX_RVV_CC_ISSUE_Q_DEPTH = 16;
  localparam bit          APEX_RVV_CC_FAST_VSETVL   = 1'b1;
  localparam bit          APEX_RVV_CC_ACC_REG_SLICE = 1'b1;
  localparam int unsigned APEX_RVV_CC_MAX_UKERNELS  = 32;
  localparam bit          APEX_RVV_CC_VENTAGLIO_EN  = 1'b0;
  localparam int unsigned APEX_RVV_CC_VENTAGLIO_STRM= 2;
  // v43 Configurable Mixed-Format KV-Cache Compressor (MXFP4/6/8 + KIVI2/4/6/8)
  localparam bit          APEX_KV_COMP_EN           = 1'b1;
  localparam bit          APEX_KV_TIER1_EN          = 1'b1;
  localparam bit          APEX_KV_TIER2_EN          = 1'b0;
  localparam bit          APEX_KV_MIXED_FMT_EN      = 1'b1;
  localparam bit          APEX_BYPASS_XDMA_GEMM_EN  = 1'b1;
  localparam bit          APEX_BYPASS_GEMM_VPU_EN   = 1'b1;
  localparam int unsigned APEX_BYPASS_SKID_DEPTH    = 4;
  localparam bit          APEX_FU0_MICRO_RESHUF_EN  = 1'b1;
  localparam bit          APEX_FU1_MICRO_RESHUF_EN  = 1'b0;
  localparam bit          APEX_FU2_MICRO_RESHUF_EN  = 1'b1;
  localparam bit          APEX_FU3_MICRO_RESHUF_EN  = 1'b0;
  localparam bit          APEX_VPU_LUT_SFU_EN       = 1'b1;
  localparam bit          APEX_VPU_FUSED_EPILOGUE_EN= 1'b1;

endpackage
