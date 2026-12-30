// =============================================================================
// APEX-Tile v27: Direct Bypass #2 512b -> 1024b 2-Beat Packing Buffer
// -----------------------------------------------------------------------------
// Bridges GEMM Port C (512-bit) into APEX-VPU Fused Epilogue (1024-bit, 64xBF16):
//   - pack_2beat_en_i == 0 : 0-cycle pass-through (zero-padded upper 512b)
//   - pack_2beat_en_i == 1 : Packs 2 consecutive 512-bit GEMM C beats into one
//                            full 1024-bit beat -> 100% APEX-VPU 64-lane util!
//   - flush_i              : Drains any trailing odd 512b beat cleanly.
// =============================================================================
`timescale 1ns/1ps

module apex_bypass_c_packer #(
  parameter int unsigned IN_W  = 512,
  parameter int unsigned OUT_W = 1024
)(
  input  logic              clk_i,
  input  logic              rst_ni,
  input  logic              pack_2beat_en_i,
  input  logic              flush_i,

  input  logic              in_valid_i,
  output logic              in_ready_o,
  input  logic [IN_W-1:0]   in_data_i,

  output logic              out_valid_o,
  input  logic              out_ready_i,
  output logic [OUT_W-1:0]  out_data_o,

  output logic [31:0]       perf_packed_beats_o
);

  generate
    if (OUT_W >= 2 * IN_W) begin : gen_pack_2to1
      logic            has_lo_q;
      logic [IN_W-1:0] lo_buf_q;
      logic [31:0]     packed_cnt_q;

      // Combinational output mux
      always_comb begin
        out_valid_o = 1'b0;
        out_data_o  = '0;
        in_ready_o  = out_ready_i;

        if (!pack_2beat_en_i) begin
          // Mode 0: Legacy 0-cycle pass-through
          out_valid_o         = in_valid_i;
          out_data_o[IN_W-1:0]= in_data_i;
          in_ready_o          = out_ready_i;
        end else begin
          // Mode 1: 2-Beat 512b -> 1024b Packing
          if (has_lo_q && in_valid_i) begin
            out_valid_o                  = 1'b1;
            out_data_o[IN_W-1:0]         = lo_buf_q;
            out_data_o[2*IN_W-1:IN_W]    = in_data_i;
            in_ready_o                   = out_ready_i;
          end else if (has_lo_q && flush_i) begin
            out_valid_o                  = 1'b1;
            out_data_o[IN_W-1:0]         = lo_buf_q;
            in_ready_o                   = 1'b0;
          end else begin
            // Capturing first beat (lo half) -> always ready
            out_valid_o                  = 1'b0;
            in_ready_o                   = 1'b1;
          end
        end
      end

      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          has_lo_q     <= 1'b0;
          lo_buf_q     <= '0;
          packed_cnt_q <= 32'd0;
        end else if (!pack_2beat_en_i) begin
          has_lo_q <= 1'b0;
        end else begin
          if (!has_lo_q && in_valid_i && in_ready_o) begin
            has_lo_q <= 1'b1;
            lo_buf_q <= in_data_i;
          end else if (has_lo_q && in_valid_i && out_ready_i) begin
            has_lo_q     <= 1'b0;
            packed_cnt_q <= packed_cnt_q + 32'd1;
          end else if (has_lo_q && flush_i && out_ready_i) begin
            has_lo_q     <= 1'b0;
            packed_cnt_q <= packed_cnt_q + 32'd1;
          end
        end
      end

      assign perf_packed_beats_o = packed_cnt_q;
    end else begin : gen_direct_pass
      assign in_ready_o          = out_ready_i;
      assign out_valid_o         = in_valid_i;
      assign out_data_o          = in_data_i[OUT_W-1:0];
      assign perf_packed_beats_o = 32'd0;
    end
  endgenerate

endmodule
