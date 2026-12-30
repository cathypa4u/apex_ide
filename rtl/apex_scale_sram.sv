// =============================================================================
// APEX Sideband SoA Block Scale SRAM (E8M0 / ZP, 0x000E_0000+) — v11-v9
// -----------------------------------------------------------------------------
// Stores shared 8-bit E8M0 block scales (1B per 32 elements) split out by
// xDMA's 11-format decompressor, keeping main Superbank TCDM 2^N aligned.
// Provides 2 dedicated byte-addressed read ports for GEMM A/B per-block fetch.
// =============================================================================
module apex_scale_sram #(
  parameter int unsigned DEPTH_WORDS = 256, // 256 x 32-bit = 1 KiB scale storage
  parameter int unsigned ADDR_W      = 32
)(
  input  logic              clk_i,
  input  logic              rst_ni,

  // Write Port from xDMA 11-Format Decompressor (SoA Split-Stream)
  input  logic              wr_valid_i,
  input  logic [ADDR_W-1:0] wr_addr_i,
  input  logic [31:0]       wr_data_i,

  // Read Port for Spatz-32 SSR / Debug Peek (32-bit word)
  input  logic [ADDR_W-1:0] rd_addr_i,
  output logic [31:0]       rd_data_o,

  // Dedicated Dual Byte Read Ports for GEMM Per-Block SoA Scale Fetch
  input  logic [ADDR_W-1:0] gemm_rd_addr_a_i,
  output logic [7:0]        gemm_rd_data_a_o,
  input  logic [ADDR_W-1:0] gemm_rd_addr_b_i,
  output logic [7:0]        gemm_rd_data_b_o
);

  localparam int unsigned IDX_W = $clog2(DEPTH_WORDS);
  logic [DEPTH_WORDS-1:0][31:0] mem_q;

  assign rd_data_o = mem_q[rd_addr_i[IDX_W+1:2]];

  wire [31:0] word_a = mem_q[gemm_rd_addr_a_i[IDX_W+1:2]];
  wire [31:0] word_b = mem_q[gemm_rd_addr_b_i[IDX_W+1:2]];
  assign gemm_rd_data_a_o = word_a[gemm_rd_addr_a_i[1:0] * 8 +: 8];
  assign gemm_rd_data_b_o = word_b[gemm_rd_addr_b_i[1:0] * 8 +: 8];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mem_q <= '0;
    end else if (wr_valid_i) begin
      mem_q[wr_addr_i[IDX_W+1:2]] <= wr_data_i;
    end
  end

endmodule
