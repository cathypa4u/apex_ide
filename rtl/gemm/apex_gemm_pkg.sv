package apex_gemm_pkg;

  parameter int unsigned DEFAULT_MESH_ROW   = 8;
  parameter int unsigned DEFAULT_BASE_K     = 8;
  parameter int unsigned DEFAULT_MESH_COL   = 8;
  parameter int unsigned DEFAULT_ACC_SCALE  = 2;
  parameter int unsigned CMD_FIFO_DEPTH     = 8;
  parameter int unsigned DEFAULT_DRAIN_ROWS = 2;

  typedef enum logic [0:0] {
    CTRL_CV32_XIF_DIRECT = 1'b0,
    CTRL_SNITCH_ASYNC_CC = 1'b1
  } ctrl_mode_e;

  typedef enum logic [2:0] {
    FMT_INT8   = 3'd0,
    FMT_ZPINT4 = 3'd1,
    FMT_MXFP4  = 3'd2,
    FMT_MXFP8  = 3'd3,
    FMT_BF16   = 3'd4,
    FMT_MXFP6  = 3'd5,
    FMT_ZPINT8 = 3'd6,
    FMT_ZPINT6 = 3'd7
  } prec_fmt_e;

  typedef enum logic [1:0] {
    SIMD_1X_BASE   = 2'd0,
    SIMD_2X_KU16   = 2'd1,
    SIMD_4X_KU32   = 2'd2,
    SIMD_W4A8_WIDE = 2'd3
  } simd_mode_e;

  typedef enum logic [0:0] {
    LOOP_OUTPUT_STATIONARY = 1'b0,
    LOOP_WEIGHT_STATIONARY = 1'b1
  } loop_order_e;

  typedef struct packed {
    logic [31:0]       ptr_a;
    logic [31:0]       ptr_b;
    logic [31:0]       ptr_c;
    logic [7:0]        scale_exp_a;
    logic [7:0]        scale_exp_b;
    logic [15:0]       dim_m;
    logic [15:0]       dim_n;
    logic [15:0]       dim_k;
    logic [15:0]       stride_a;
    logic [15:0]       stride_b;
    logic [15:0]       stride_c;
    logic signed [7:0] zp_a;
    logic signed [7:0] zp_b;
    prec_fmt_e         fmt_a;
    prec_fmt_e         fmt_b;
    loop_order_e       loop_order;
    logic              b_is_row_major;
  } gemm_cmd_t;

  typedef struct packed {
    logic [31:0]       tile_addr_a;
    logic [31:0]       tile_addr_b;
    logic [31:0]       tile_addr_c;
    logic [7:0]        scale_exp_a;
    logic [7:0]        scale_exp_b;
    logic [7:0]        valid_rows;
    logic [7:0]        valid_cols;
    logic [7:0]        valid_k;
    logic              first_k;
    logic              last_k;
    prec_fmt_e         fmt_a;
    prec_fmt_e         fmt_b;
    simd_mode_e        simd_mode;
    logic              b_is_row_major;
    logic signed [7:0] zp_a;
    logic signed [7:0] zp_b;
    logic [15:0]       stride_a;
    logic [15:0]       stride_b;
    logic [15:0]       stride_c;
  } micro_tile_uop_t;

  // Spatz-32 (Zve32f + Zvfh + Zvfbfmin, NO-FP64
  typedef enum logic [1:0] {
    SEW_FP32 = 2'd0, // 4-Lane FP32 (RVF=1, RVD=0)
    SEW_FP16 = 2'd1, // 8-Lane FP16 (XF16=1)
    SEW_BF16 = 2'd2  // 8-Lane BF16 (XF16ALT=1)
  } spatz_sew_e;

  typedef enum logic [2:0] {
    SFU_OP_EXP    = 3'd0,
    SFU_OP_RCP    = 3'd1,
    SFU_OP_RSQRT  = 3'd2,
    SFU_OP_SILU   = 3'd3,
    SFU_OP_GELU   = 3'd4,
    SFU_OP_CUSTOM = 3'd5
  } sfu_op_e;

  typedef enum logic [3:0] {
    VOP_VLE         = 4'd0,
    VOP_VSE         = 4'd1,
    VOP_VFADD       = 4'd2,
    VOP_VFMUL       = 4'd3,
    VOP_VFMACC      = 4'd4,
    VOP_VSFU        = 4'd5,
    VOP_VFRED_SUM   = 4'd6,
    VOP_VFRED_MAX   = 4'd7,
    VOP_VFCVT_16_32 = 4'd8,
    VOP_VFCVT_32_16 = 4'd9
  } spatz_vop_e;

  typedef struct packed {
    spatz_vop_e  vop;
    spatz_sew_e  sew;
    sfu_op_e     sfu_op;
    logic [4:0]  vd;
    logic [4:0]  vs1;
    logic [4:0]  vs2;
    logic [7:0]  vl;
    logic        use_scalar;
    logic [31:0] scalar_fp32;
    logic [31:0] tcdm_addr;
  } spatz_uop_t;

  typedef struct packed {
    logic [31:0] src_addr;
    logic [31:0] dst_addr;
    logic [15:0] num_bytes;
    logic        dir_l2_to_l1;
  } idma_cmd_t;

  localparam logic [6:0] OPCODE_APEX_CUSTOM1 = 7'b0101011;

  typedef struct packed {
    logic [31:0] instr;
    logic [3:0]  id;
    logic [31:0] rs1;
    logic [31:0] rs2;
    logic [31:0] rs3;
    logic [4:0]  rd;
  } cvxif_issue_req_t;

  typedef struct packed {
    logic accept;
    logic writeback;
  } cvxif_issue_resp_t;

  typedef struct packed {
    logic [3:0]  id;
    logic [4:0]  rd;
    logic [31:0] data;
    logic        we;
  } cvxif_result_t;

  typedef struct packed {
    logic [7:0] aggr_id;
    logic [7:0] dir_mask;
  } fracsync_req_t;

  function automatic logic is_4bit_fmt(input prec_fmt_e f);
    return (f == FMT_MXFP4) || (f == FMT_ZPINT4);
  endfunction

  function automatic simd_mode_e resolve_simd_mode(input prec_fmt_e fa, input prec_fmt_e fb);
    begin
      if (is_4bit_fmt(fa) && is_4bit_fmt(fb))            resolve_simd_mode = SIMD_4X_KU32;
      else if ((fa == FMT_MXFP8) && (fb == FMT_MXFP8))   resolve_simd_mode = SIMD_2X_KU16;
      else if ((fa == FMT_MXFP8) && is_4bit_fmt(fb))     resolve_simd_mode = SIMD_W4A8_WIDE;
      else                                               resolve_simd_mode = SIMD_1X_BASE;
    end
  endfunction

  function automatic logic [31:0] elem_to_bytes(input logic [31:0] elems, input prec_fmt_e fmt);
    begin
      unique case (fmt)
        FMT_ZPINT4, FMT_MXFP4: elem_to_bytes = elems >> 1;
        FMT_BF16:              elem_to_bytes = elems << 1;
        default:               elem_to_bytes = elems;
      endcase
    end
  endfunction

endpackage
