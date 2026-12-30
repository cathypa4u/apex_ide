// Lightweight Circular Elastic FIFO (v2.1 — Yosys proc_dff async-reset clean)
`timescale 1ns/1ps

module elastic_fifo #(
    parameter WIDTH  = 16,
    parameter ADDR_W = 2
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             flush,
    input  wire             in_valid,
    output wire             in_ready,
    input  wire [WIDTH-1:0] in_data,
    output wire             out_valid,
    input  wire             out_ready,
    output wire [WIDTH-1:0] out_data
);
    localparam DEPTH = 1 << ADDR_W;
    reg [WIDTH-1:0]  mem [0:DEPTH-1];
    reg [ADDR_W:0]   wptr, rptr;

    wire empty = (wptr == rptr);
    wire full  = (wptr[ADDR_W] != rptr[ADDR_W]) && (wptr[ADDR_W-1:0] == rptr[ADDR_W-1:0]);

    assign in_ready  = !full;
    assign out_valid = !empty;
    assign out_data  = mem[rptr[ADDR_W-1:0]];

    wire do_push = in_valid && in_ready;
    wire do_pop  = out_valid && out_ready;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wptr <= {(ADDR_W+1){1'b0}};
            rptr <= {(ADDR_W+1){1'b0}};
        end else if (flush) begin
            wptr <= {(ADDR_W+1){1'b0}};
            rptr <= {(ADDR_W+1){1'b0}};
        end else begin
            if (do_push) begin
                mem[wptr[ADDR_W-1:0]] <= in_data;
                wptr <= wptr + 1'b1;
            end
            if (do_pop) begin
                rptr <= rptr + 1'b1;
            end
        end
    end
endmodule
