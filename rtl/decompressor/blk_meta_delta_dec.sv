// Path B: Per-Block Metadata (E8M0 Delta / ZP) Decoder
`timescale 1ns/1ps

module blk_meta_delta_dec (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       bypass_mode,
    input  wire [7:0] base_val,
    input  wire       delta_valid,
    input  wire [7:0] delta_in,
    output reg        meta_valid,
    output reg  [7:0] meta_out
);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            meta_valid <= 1'b0;
            meta_out   <= 8'd0;
        end else if (delta_valid) begin
            meta_valid <= 1'b1;
            meta_out   <= bypass_mode ? delta_in : (base_val + delta_in);
        end else begin
            meta_valid <= 1'b0;
        end
    end
endmodule
