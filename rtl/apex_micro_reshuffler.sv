// =============================================================================
// APEX Sliced Micro Reshuffler (1024-bit = 2 x 512-bit 1 GHz Timing-Closed)
// -----------------------------------------------------------------------------
// Partitions DATA_W (e.g., 1024-bit) into independent SLICE_W (512-bit) lane
// groups so 0-cycle shuffle/interleave/broadcast/shift closes cleanly at 1 GHz
// without cross-chip 1024-bit wire congestion.
// =============================================================================
module apex_micro_reshuffler
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned DATA_W  = APEX_SPATZ_DLEN,       // 1024b default
  parameter int unsigned SLICE_W = APEX_MICRO_SLICE_BITS  // 512b per slice
)(
  input  logic [1:0]        elem_width_i, // 0:4b, 1:8b, 2:16b, 3:32b
  input  logic [2:0]        mode_i,       // 0:Bypass,1:Interleave,2:DeInt,3:Bcast,4:Unpack,5:Shift
  input  logic [2:0]        shift_amt_i,
  input  logic [DATA_W-1:0] data_i,
  output logic [DATA_W-1:0] data_o
);

  localparam int unsigned EFF_SLICE_W = (DATA_W >= SLICE_W) ? SLICE_W : DATA_W;
  localparam int unsigned NUM_SLICES  = DATA_W / EFF_SLICE_W;
  localparam int unsigned N4          = EFF_SLICE_W / 4;
  localparam int unsigned N8          = EFF_SLICE_W / 8;
  localparam int unsigned N16         = EFF_SLICE_W / 16;
  localparam int unsigned N32         = EFF_SLICE_W / 32;

  always_comb begin
    data_o = data_i;
    for (int s = 0; s < NUM_SLICES; s++) begin
      logic [EFF_SLICE_W-1:0] sl_in, sl_out;
      sl_in  = data_i[s*EFF_SLICE_W +: EFF_SLICE_W];
      sl_out = sl_in;

      unique case (mode_i)
        3'd0: sl_out = sl_in;

        3'd1: begin // Even/Odd Interleave within 512b lane-group slice
          unique case (elem_width_i)
            2'd0: for (int i = 0; i < N4/2;  i++) begin
              sl_out[(2*i)*4    +: 4]  = sl_in[i*4          +: 4];
              sl_out[(2*i+1)*4  +: 4]  = sl_in[(i+N4/2)*4   +: 4];
            end
            2'd1: for (int i = 0; i < N8/2;  i++) begin
              sl_out[(2*i)*8    +: 8]  = sl_in[i*8          +: 8];
              sl_out[(2*i+1)*8  +: 8]  = sl_in[(i+N8/2)*8   +: 8];
            end
            2'd2: for (int i = 0; i < N16/2; i++) begin
              sl_out[(2*i)*16   +: 16] = sl_in[i*16         +: 16];
              sl_out[(2*i+1)*16 +: 16] = sl_in[(i+N16/2)*16 +: 16];
            end
            2'd3: for (int i = 0; i < N32/2; i++) begin
              sl_out[(2*i)*32   +: 32] = sl_in[i*32         +: 32];
              sl_out[(2*i+1)*32 +: 32] = sl_in[(i+N32/2)*32 +: 32];
            end
          endcase
        end

        3'd2: begin // De-Interleave
          unique case (elem_width_i)
            2'd0: for (int i = 0; i < N4/2;  i++) begin
              sl_out[i*4          +: 4]  = sl_in[(2*i)*4    +: 4];
              sl_out[(i+N4/2)*4   +: 4]  = sl_in[(2*i+1)*4  +: 4];
            end
            2'd1: for (int i = 0; i < N8/2;  i++) begin
              sl_out[i*8          +: 8]  = sl_in[(2*i)*8    +: 8];
              sl_out[(i+N8/2)*8   +: 8]  = sl_in[(2*i+1)*8  +: 8];
            end
            2'd2: for (int i = 0; i < N16/2; i++) begin
              sl_out[i*16         +: 16] = sl_in[(2*i)*16   +: 16];
              sl_out[(i+N16/2)*16 +: 16] = sl_in[(2*i+1)*16 +: 16];
            end
            2'd3: for (int i = 0; i < N32/2; i++) begin
              sl_out[i*32         +: 32] = sl_in[(2*i)*32   +: 32];
              sl_out[(i+N32/2)*32 +: 32] = sl_in[(2*i+1)*32 +: 32];
            end
          endcase
        end

        3'd3: begin // Element-0 Broadcast
          unique case (elem_width_i)
            2'd0: for (int i = 0; i < N4;  i++) sl_out[i*4  +: 4]  = sl_in[3:0];
            2'd1: for (int i = 0; i < N8;  i++) sl_out[i*8  +: 8]  = sl_in[7:0];
            2'd2: for (int i = 0; i < N16; i++) sl_out[i*16 +: 16] = sl_in[15:0];
            2'd3: for (int i = 0; i < N32; i++) sl_out[i*32 +: 32] = sl_in[31:0];
          endcase
        end

        3'd4: begin // Sub-Word Zero-Extend Unpack
          unique case (elem_width_i)
            2'd0: for (int i = 0; i < N8;  i++) sl_out[i*8  +: 8]  = {4'd0,  sl_in[i*4  +: 4]};
            2'd1: for (int i = 0; i < N16; i++) sl_out[i*16 +: 16] = {8'd0,  sl_in[i*8  +: 8]};
            2'd2: for (int i = 0; i < N32; i++) sl_out[i*32 +: 32] = {16'd0, sl_in[i*16 +: 16]};
            2'd3: sl_out = sl_in;
          endcase
        end

        3'd5: begin // Cyclic Word Shift
          for (int i = 0; i < N32; i++) begin
            sl_out[i*32 +: 32] = sl_in[((i + int'(shift_amt_i)) % N32)*32 +: 32];
          end
        end

        default: sl_out = sl_in;
      endcase

      data_o[s*EFF_SLICE_W +: EFF_SLICE_W] = sl_out;
    end
  end

endmodule
