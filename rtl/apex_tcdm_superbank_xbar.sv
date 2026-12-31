// =============================================================================
// APEX-SNAX Hierarchical Superbank L1 TCDM Crossbar (v11 — Full 2048b GEMM BW)
// -----------------------------------------------------------------------------
// Total Aggregate L1 Bandwidth = 64 Banks x 64b = 4,096 bits/cycle (8 Superbanks):
//   Port 0: GEMM Activation A (1,024-bit Dual-Superbank Read : 2 Superbanks)
//   Port 1: GEMM Weight B     (1,024-bit Dual-Superbank Read : 2 Superbanks)
//   Port 2: GEMM C-Drain      (  512-bit Single-Superbank Wr : 1 Superbank)
//   Port 3: Spatz-32 1024b    (1,024-bit Dual-Superbank R/W  : 2 Superbanks)
//   Port 4: SNAX xDMA         (  512-bit Single-Superbank Wr : 1 Superbank)
//   Sum   : 2 + 2 + 1 + 2 + 1 = 8 Superbanks = 4,096 bits/cycle (Zero BW Deficit)
// =============================================================================
module apex_tcdm_superbank_xbar
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned NUM_BANKS       = APEX_TCDM_BANKS,
  parameter int unsigned BANK_W_BITS     = APEX_TCDM_BANK_W,
  parameter int unsigned SB_BANKS        = APEX_TCDM_SB_BANKS,
  parameter int unsigned PIPELINE_STAGES = APEX_TCDM_PIPE_STAGES,
  parameter bit          XOR_SWIZZLE     = APEX_TCDM_XOR_SWIZZLE,
  parameter int unsigned ADDR_W          = 32,
  parameter int unsigned SB_DATA_W       = SB_BANKS * BANK_W_BITS,
  parameter int unsigned GEMM_A_W        = APEX_GEMM_HCI_A_BITS,
  parameter int unsigned GEMM_B_W        = APEX_GEMM_HCI_B_BITS,
  parameter int unsigned GEMM_C_W        = APEX_GEMM_HCI_C_BITS,
  parameter int unsigned SPATZ_DATA_W    = APEX_SPATZ_DLEN,
  parameter int unsigned LINES_PER_SB    = 64
)(
  input  logic                    clk_i,
  input  logic                    rst_ni,

  // Port 0: GEMM A Read (1024-bit Dual-Superbank)
  input  logic                    gemm_a_req_i,
  output logic                    gemm_a_gnt_o,
  input  logic [ADDR_W-1:0]       gemm_a_addr_i,
  output logic [GEMM_A_W-1:0]     gemm_a_rdata_o,
  output logic                    gemm_a_rvalid_o,

  // Port 1: GEMM B Read (1024-bit Dual-Superbank)
  input  logic                    gemm_b_req_i,
  output logic                    gemm_b_gnt_o,
  input  logic [ADDR_W-1:0]       gemm_b_addr_i,
  output logic [GEMM_B_W-1:0]     gemm_b_rdata_o,
  output logic                    gemm_b_rvalid_o,

  // Port 2: GEMM C-Drain Write (512-bit Single-Superbank)
  input  logic                    gemm_c_req_i,
  output logic                    gemm_c_gnt_o,
  input  logic [ADDR_W-1:0]       gemm_c_addr_i,
  input  logic [GEMM_C_W-1:0]     gemm_c_wdata_i,

  // Port 3: Spatz-32 1024-bit Dual-Superbank Read/Write
  input  logic                    spatz_req_i,
  output logic                    spatz_gnt_o,
  input  logic                    spatz_we_i,
  input  logic [ADDR_W-1:0]       spatz_addr_i,
  input  logic [SPATZ_DATA_W-1:0] spatz_wdata_i,
  output logic [SPATZ_DATA_W-1:0] spatz_rdata_o,
  output logic                    spatz_rvalid_o,

  // Port 4: SNAX xDMA Read/Write (512-bit Single-Superbank, v20 Bidirectional for AXI4 WB)
  input  logic                    xdma_req_i,
  output logic                    xdma_gnt_o,
  input  logic                    xdma_we_i,
  input  logic [ADDR_W-1:0]       xdma_addr_i,
  input  logic [SB_DATA_W-1:0]    xdma_wdata_i,
  output logic [SB_DATA_W-1:0]    xdma_rdata_o,
  output logic                    xdma_rvalid_o,

  // Verification Read-Only Peek Port (for bit-exact TCDM checks)
  input  logic [ADDR_W-1:0]       tcdm_peek_addr_i,
  output logic [SB_DATA_W-1:0]    tcdm_peek_data_o,

  output logic [31:0]             perf_sb_conflicts_o
);

  localparam int unsigned NUM_SB     = (NUM_BANKS / SB_BANKS > 1) ? (NUM_BANKS / SB_BANKS) : 1;
  localparam int unsigned SB_IDX_W   = (NUM_SB > 1) ? $clog2(NUM_SB) : 1;
  localparam int unsigned BYTE_OFF_W = $clog2(SB_DATA_W / 8);
  localparam int unsigned LINE_IDX_W = $clog2(LINES_PER_SB);

  localparam bit A_IS_DUAL = (GEMM_A_W > SB_DATA_W);
  localparam bit B_IS_DUAL = (GEMM_B_W > SB_DATA_W);
  localparam bit S_IS_DUAL = (SPATZ_DATA_W > SB_DATA_W);

  function automatic logic [SB_IDX_W-1:0] calc_sb_id(input logic [ADDR_W-1:0] addr);
    logic [SB_IDX_W-1:0] raw_id, hi_id;
    raw_id = addr[BYTE_OFF_W +: SB_IDX_W];
    hi_id  = addr[BYTE_OFF_W + SB_IDX_W +: SB_IDX_W];
    return XOR_SWIZZLE ? (raw_id ^ hi_id) : raw_id;
  endfunction

  function automatic logic [LINE_IDX_W-1:0] calc_line_id(input logic [ADDR_W-1:0] addr);
    return addr[BYTE_OFF_W + SB_IDX_W +: LINE_IDX_W];
  endfunction

  function automatic logic sb_hit(
    input logic [SB_IDX_W-1:0] id0, input bit dual0,
    input logic [SB_IDX_W-1:0] id1, input bit dual1
  );
    logic [SB_IDX_W-1:0] id0_p, id1_p;
    id0_p = id0 ^ SB_IDX_W'(1);
    id1_p = id1 ^ SB_IDX_W'(1);
    return (id0 == id1) ||
           (dual0 && (id0_p == id1)) ||
           (dual1 && (id0 == id1_p)) ||
           (dual0 && dual1 && (id0_p == id1_p));
  endfunction

  logic [SB_DATA_W-1:0] sb_mem [0:NUM_SB-1][0:LINES_PER_SB-1];

  logic [SB_IDX_W-1:0] sb_a, sb_b, sb_c, sb_s, sb_x;
  assign sb_a = calc_sb_id(gemm_a_addr_i);
  assign sb_b = calc_sb_id(gemm_b_addr_i);
  assign sb_c = calc_sb_id(gemm_c_addr_i);
  assign sb_s = calc_sb_id(spatz_addr_i);
  assign sb_x = calc_sb_id(xdma_addr_i);

  // Priority: GEMM_A > GEMM_B > GEMM_C (drain) > SPATZ > XDMA
  logic conflict_a, conflict_b, conflict_c, conflict_s, conflict_x;
  assign conflict_a   = 1'b0;
  assign gemm_a_gnt_o = gemm_a_req_i;
  assign conflict_b   = gemm_b_req_i && (gemm_a_gnt_o && sb_hit(sb_b, B_IS_DUAL, sb_a, A_IS_DUAL));
  assign gemm_b_gnt_o = gemm_b_req_i && !conflict_b;
  assign conflict_c   = gemm_c_req_i && ((gemm_a_gnt_o && sb_hit(sb_c, 1'b0, sb_a, A_IS_DUAL)) ||
                                         (gemm_b_gnt_o && sb_hit(sb_c, 1'b0, sb_b, B_IS_DUAL)));
  assign gemm_c_gnt_o = gemm_c_req_i && !conflict_c;
  assign conflict_s   = spatz_req_i  && ((gemm_a_gnt_o && sb_hit(sb_s, S_IS_DUAL, sb_a, A_IS_DUAL)) ||
                                         (gemm_b_gnt_o && sb_hit(sb_s, S_IS_DUAL, sb_b, B_IS_DUAL)) ||
                                         (gemm_c_gnt_o && sb_hit(sb_s, S_IS_DUAL, sb_c, 1'b0)));
  assign spatz_gnt_o  = spatz_req_i  && !conflict_s;
  assign conflict_x   = xdma_req_i   && ((gemm_a_gnt_o && sb_hit(sb_x, 1'b0, sb_a, A_IS_DUAL)) ||
                                         (gemm_b_gnt_o && sb_hit(sb_x, 1'b0, sb_b, B_IS_DUAL)) ||
                                         (gemm_c_gnt_o && sb_hit(sb_x, 1'b0, sb_c, 1'b0)) ||
                                         (spatz_gnt_o  && sb_hit(sb_x, 1'b0, sb_s, S_IS_DUAL)));
  assign xdma_gnt_o   = xdma_req_i   && !conflict_x;

  localparam int unsigned PIPE_D = (PIPELINE_STAGES < 1) ? 1 : PIPELINE_STAGES;
  logic [PIPE_D-1:0]                   a_rvalid_pipe_q, b_rvalid_pipe_q, s_rvalid_pipe_q, x_rvalid_pipe_q;
  logic [PIPE_D-1:0][GEMM_A_W-1:0]     a_rdata_pipe_q;
  logic [PIPE_D-1:0][GEMM_B_W-1:0]     b_rdata_pipe_q;
  logic [PIPE_D-1:0][SPATZ_DATA_W-1:0] s_rdata_pipe_q;
  logic [PIPE_D-1:0][SB_DATA_W-1:0]    x_rdata_pipe_q;
  logic [31:0]                         conflict_cnt_q;

  assign gemm_a_rvalid_o     = a_rvalid_pipe_q[PIPE_D-1];
  assign gemm_a_rdata_o      = a_rdata_pipe_q[PIPE_D-1];
  assign gemm_b_rvalid_o     = b_rvalid_pipe_q[PIPE_D-1];
  assign gemm_b_rdata_o      = b_rdata_pipe_q[PIPE_D-1];
  assign spatz_rvalid_o      = s_rvalid_pipe_q[PIPE_D-1];
  assign spatz_rdata_o       = s_rdata_pipe_q[PIPE_D-1];
  assign xdma_rvalid_o       = x_rvalid_pipe_q[PIPE_D-1];
  assign xdma_rdata_o        = x_rdata_pipe_q[PIPE_D-1];
  assign perf_sb_conflicts_o = conflict_cnt_q;
  assign tcdm_peek_data_o    = sb_mem[calc_sb_id(tcdm_peek_addr_i)][calc_line_id(tcdm_peek_addr_i)];

  logic [GEMM_A_W-1:0]     gemm_a_rd_line;
  logic [GEMM_B_W-1:0]     gemm_b_rd_line;
  logic [SPATZ_DATA_W-1:0] spatz_rd_line;

  generate
    if (A_IS_DUAL) begin : gen_gemm_a_dual_rd
      assign gemm_a_rd_line = {sb_mem[sb_a ^ SB_IDX_W'(1)][calc_line_id(gemm_a_addr_i)],
                               sb_mem[sb_a][calc_line_id(gemm_a_addr_i)]};
    end else begin : gen_gemm_a_std_rd
      assign gemm_a_rd_line = sb_mem[sb_a][calc_line_id(gemm_a_addr_i)][GEMM_A_W-1:0];
    end

    if (B_IS_DUAL) begin : gen_gemm_b_dual_rd
      assign gemm_b_rd_line = {sb_mem[sb_b ^ SB_IDX_W'(1)][calc_line_id(gemm_b_addr_i)],
                               sb_mem[sb_b][calc_line_id(gemm_b_addr_i)]};
    end else begin : gen_gemm_b_std_rd
      assign gemm_b_rd_line = sb_mem[sb_b][calc_line_id(gemm_b_addr_i)][GEMM_B_W-1:0];
    end

    if (S_IS_DUAL) begin : gen_spatz_wide_rd
      assign spatz_rd_line = {sb_mem[sb_s ^ SB_IDX_W'(1)][calc_line_id(spatz_addr_i)],
                              sb_mem[sb_s][calc_line_id(spatz_addr_i)]};
    end else begin : gen_spatz_std_rd
      assign spatz_rd_line = sb_mem[sb_s][calc_line_id(spatz_addr_i)][SPATZ_DATA_W-1:0];
    end
  endgenerate

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      a_rvalid_pipe_q <= '0; b_rvalid_pipe_q <= '0; s_rvalid_pipe_q <= '0; x_rvalid_pipe_q <= '0;
      conflict_cnt_q  <= 32'd0;
      for (int p = 0; p < PIPE_D; p++) begin
        a_rdata_pipe_q[p] <= '0; b_rdata_pipe_q[p] <= '0; s_rdata_pipe_q[p] <= '0; x_rdata_pipe_q[p] <= '0;
      end
    end else begin
      if (conflict_a || conflict_b || conflict_s || conflict_x)
        conflict_cnt_q <= conflict_cnt_q + 32'd1;

      if (gemm_c_gnt_o)
        sb_mem[sb_c][calc_line_id(gemm_c_addr_i)] <= gemm_c_wdata_i[SB_DATA_W-1:0];
      if (spatz_gnt_o && spatz_we_i) begin
        sb_mem[sb_s][calc_line_id(spatz_addr_i)] <= spatz_wdata_i[SB_DATA_W-1:0];
        if (S_IS_DUAL)
          sb_mem[sb_s ^ SB_IDX_W'(1)][calc_line_id(spatz_addr_i)] <= spatz_wdata_i[SPATZ_DATA_W-1 -: SB_DATA_W];
      end
      if (xdma_gnt_o && xdma_we_i)
        sb_mem[sb_x][calc_line_id(xdma_addr_i)] <= xdma_wdata_i;

      a_rvalid_pipe_q[0] <= gemm_a_gnt_o;
      a_rdata_pipe_q[0]  <= gemm_a_gnt_o ? gemm_a_rd_line : '0;
      b_rvalid_pipe_q[0] <= gemm_b_gnt_o;
      b_rdata_pipe_q[0]  <= gemm_b_gnt_o ? gemm_b_rd_line : '0;
      s_rvalid_pipe_q[0] <= spatz_gnt_o && !spatz_we_i;
      s_rdata_pipe_q[0]  <= (spatz_gnt_o && !spatz_we_i) ? spatz_rd_line : '0;
      x_rvalid_pipe_q[0] <= xdma_gnt_o && !xdma_we_i;
      x_rdata_pipe_q[0]  <= (xdma_gnt_o && !xdma_we_i) ? sb_mem[sb_x][calc_line_id(xdma_addr_i)] : '0;

      for (int p = 1; p < PIPE_D; p++) begin
        a_rvalid_pipe_q[p] <= a_rvalid_pipe_q[p-1]; a_rdata_pipe_q[p] <= a_rdata_pipe_q[p-1];
        b_rvalid_pipe_q[p] <= b_rvalid_pipe_q[p-1]; b_rdata_pipe_q[p] <= b_rdata_pipe_q[p-1];
        s_rvalid_pipe_q[p] <= s_rvalid_pipe_q[p-1]; s_rdata_pipe_q[p] <= s_rdata_pipe_q[p-1];
        x_rvalid_pipe_q[p] <= x_rvalid_pipe_q[p-1]; x_rdata_pipe_q[p] <= x_rdata_pipe_q[p-1];
      end
    end
  end

endmodule
