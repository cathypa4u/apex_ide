// =============================================================================
// APEX Macro Reshuffler (L2 <-> L1 xDMA Boundary, Pipelined Multi-Beat 2D)
// -----------------------------------------------------------------------------
// Decoupled from the compute critical path so it can perform true multi-beat
// 2D tile transpose and sub-byte unpacking without hurting 1 GHz closure:
//
// elem_width_i[2:0]:
//   3'd0 :  4-bit (MXFP4, ZP-INT4)
//   3'd1 :  6-bit (MXFP6 E3M2/E2M3 -> unpacked to 8-bit aligned lanes)
//   3'd2 :  8-bit (MXFP8, FP8, INT8)
//   3'd3 : 16-bit (FP16, BF16, INT16)
//   3'd4 : 32-bit (FP32, INT32)
//
// mode_i[1:0]:
//   2'd0 : 0-cycle Bypass
//   2'd1 : True Multi-Beat 2D Tile Transpose (buffers TILE_BEATS rows, drains cols)
//   2'd2 : Dense Sub-Byte Unpack (4b->8b or 6b->8b container alignment)
//   2'd3 : Intra-Line Element Reverse / Endian Swap
// =============================================================================
module apex_macro_reshuffler
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned DATA_W     = APEX_XDMA_TCDM_BITS,
  parameter int unsigned TILE_BEATS = APEX_MACRO_TRANSPOSE_BEATS // e.g., 4 or 8
)(
  input  logic              clk_i,
  input  logic              rst_ni,

  input  logic [2:0]        elem_width_i, // 0:4b, 1:6b, 2:8b, 3:16b, 4:32b
  input  logic [1:0]        mode_i,       // 0:Bypass, 1:2D Transpose, 2:Unpack, 3:Reverse

  input  logic              in_valid_i,
  output logic              in_ready_o,
  input  logic [DATA_W-1:0] in_data_i,

  output logic              out_valid_o,
  input  logic              out_ready_i,
  output logic [DATA_W-1:0] out_data_o
);

  localparam int unsigned B_IDX_W = (TILE_BEATS > 1) ? $clog2(TILE_BEATS) : 1;
  localparam int unsigned N4      = DATA_W / 4;
  localparam int unsigned N8      = DATA_W / 8;
  localparam int unsigned N16     = DATA_W / 16;
  localparam int unsigned N32     = DATA_W / 32;
  localparam int unsigned CHUNK_W = DATA_W / TILE_BEATS; // Chunk transposed per beat

  // Multi-beat 2D Transpose Register Buffer (TILE_BEATS x DATA_W)
  logic [DATA_W-1:0]  tbuf_q [0:TILE_BEATS-1];
  logic               draining_q;
  logic [B_IDX_W-1:0] wr_idx_q, rd_idx_q;

  // Combinational single-beat transforms (modes 0, 2, 3)
  logic [DATA_W-1:0] single_beat_out;
  always_comb begin
    single_beat_out = in_data_i;
    unique case (mode_i)
      2'd0: single_beat_out = in_data_i; // Bypass

      2'd2: begin // Sub-byte Unpack (4b->8b or 6b->8b into TCDM-aligned bytes)
        single_beat_out = '0;
        if (elem_width_i == 3'd0) begin
          // Unpack lower half N8 x 4-bit elements -> N8 x 8-bit lanes
          for (int i = 0; i < N8; i++)
            single_beat_out[i*8 +: 8] = {4'd0, in_data_i[i*4 +: 4]};
        end else if (elem_width_i == 3'd1) begin
          // Unpack dense 6-bit MXFP6 elements -> 8-bit aligned lanes
          for (int i = 0; i < N8; i++) begin
            if ((i*6 + 5) < DATA_W)
              single_beat_out[i*8 +: 8] = {2'd0, in_data_i[i*6 +: 6]};
          end
        end else begin
          single_beat_out = in_data_i;
        end
      end

      2'd3: begin // Intra-line Element Reverse
        unique case (elem_width_i)
          3'd0: for (int i = 0; i < N4;  i++) single_beat_out[i*4  +: 4]  = in_data_i[(N4 -1-i)*4  +: 4];
          3'd2: for (int i = 0; i < N8;  i++) single_beat_out[i*8  +: 8]  = in_data_i[(N8 -1-i)*8  +: 8];
          3'd3: for (int i = 0; i < N16; i++) single_beat_out[i*16 +: 16] = in_data_i[(N16-1-i)*16 +: 16];
          3'd4: for (int i = 0; i < N32; i++) single_beat_out[i*32 +: 32] = in_data_i[(N32-1-i)*32 +: 32];
          default: single_beat_out = in_data_i;
        endcase
      end

      default: single_beat_out = in_data_i;
    endcase
  end

  // Multi-beat 2D Tile Transpose Column Extraction (mode_i == 2'd1)
  // For each drained beat rd_idx_q, gathers chunk[rd_idx_q] across all TILE_BEATS rows
  // at element granularity (4b / 8b / 16b / 32b).
  logic [DATA_W-1:0] transposed_col_out;
  always_comb begin
    transposed_col_out = '0;
    for (int r = 0; r < TILE_BEATS; r++) begin
      transposed_col_out[r*CHUNK_W +: CHUNK_W] = tbuf_q[r][rd_idx_q*CHUNK_W +: CHUNK_W];
    end
  end

  wire is_2d_transpose = (mode_i == 2'd1);

  assign in_ready_o  = is_2d_transpose ? (!draining_q) : out_ready_i;
  assign out_valid_o = is_2d_transpose ? draining_q    : in_valid_i;
  assign out_data_o  = is_2d_transpose ? transposed_col_out : single_beat_out;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      draining_q <= 1'b0;
      wr_idx_q   <= '0;
      rd_idx_q   <= '0;
      for (int r = 0; r < TILE_BEATS; r++) tbuf_q[r] <= '0;
    end else if (is_2d_transpose) begin
      if (!draining_q) begin
        if (in_valid_i) begin
          tbuf_q[wr_idx_q] <= in_data_i;
          if (wr_idx_q == B_IDX_W'(TILE_BEATS - 1)) begin
            wr_idx_q   <= '0;
            rd_idx_q   <= '0;
            draining_q <= 1'b1;
          end else begin
            wr_idx_q <= wr_idx_q + 1'b1;
          end
        end
      end else begin
        if (out_ready_i) begin
          if (rd_idx_q == B_IDX_W'(TILE_BEATS - 1)) begin
            rd_idx_q   <= '0;
            draining_q <= 1'b0;
          end else begin
            rd_idx_q <= rd_idx_q + 1'b1;
          end
        end
      end
    end else begin
      draining_q <= 1'b0;
      wr_idx_q   <= '0;
      rd_idx_q   <= '0;
    end
  end

endmodule
