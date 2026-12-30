// Module: scalable_axi_decoder_array_top (NUM_CLUSTERS x 32-way with 256b/512b AXI-Stream)
`timescale 1ns/1ps

module scalable_axi_decoder_array_top #(
    parameter NUM_CLUSTERS = 2,
    parameter CLUSTER_WAYS = 32,
    parameter AXI_DATA_W   = 512,  // 256 or 512
    parameter FIFO_ADDR_W  = 2
) (
    input  wire                               clk,
    input  wire                               rst_n,
    input  wire                               cfg_we,
    input  wire [6:0]                         cfg_waddr,
    input  wire [15:0]                        cfg_wdata,
    input  wire [NUM_CLUSTERS-1:0]            tile_start,
    input  wire [NUM_CLUSTERS*4-1:0]          fmt_sel,
    input  wire [NUM_CLUSTERS-1:0]            bypass_mode,
    input  wire [NUM_CLUSTERS*8-1:0]          base_val,
    input  wire [NUM_CLUSTERS*8-1:0]          num_blocks,
    output wire [NUM_CLUSTERS-1:0]            cluster_busy,
    input  wire [NUM_CLUSTERS-1:0]            s_axis_tvalid,
    output wire [NUM_CLUSTERS-1:0]            s_axis_tready,
    input  wire [NUM_CLUSTERS*AXI_DATA_W-1:0] s_axis_tdata,
    input  wire [NUM_CLUSTERS-1:0]            s_axis_tlast,
    input  wire [NUM_CLUSTERS-1:0]            meta_in_valid,
    output wire [NUM_CLUSTERS-1:0]            meta_in_ready,
    input  wire [NUM_CLUSTERS*8-1:0]          meta_in_byte,
    output wire [NUM_CLUSTERS-1:0]            blk_out_valid,
    output wire [NUM_CLUSTERS*4-1:0]          blk_out_fmt,
    output wire [NUM_CLUSTERS*8-1:0]          blk_out_meta,
    output wire [NUM_CLUSTERS*512-1:0]        blk_out_elems
);
    genvar c;
    generate
        for (c = 0; c < NUM_CLUSTERS; c = c + 1) begin : gen_cluster
            axi_decoder_cluster_top #(
                .CLUSTER_WAYS(CLUSTER_WAYS),
                .AXI_DATA_W  (AXI_DATA_W),
                .FIFO_ADDR_W (FIFO_ADDR_W)
            ) u_axi_cluster (
                .clk(clk), .rst_n(rst_n),
                .cfg_we(cfg_we), .cfg_waddr(cfg_waddr), .cfg_wdata(cfg_wdata),
                .tile_start(tile_start[c]), .fmt_sel(fmt_sel[c*4 +: 4]),
                .bypass_mode(bypass_mode[c]), .base_val(base_val[c*8 +: 8]),
                .num_blocks(num_blocks[c*8 +: 8]), .cluster_busy(cluster_busy[c]),
                .s_axis_tvalid(s_axis_tvalid[c]), .s_axis_tready(s_axis_tready[c]),
                .s_axis_tdata(s_axis_tdata[c*AXI_DATA_W +: AXI_DATA_W]), .s_axis_tlast(s_axis_tlast[c]),
                .meta_in_valid(meta_in_valid[c]), .meta_in_ready(meta_in_ready[c]),
                .meta_in_byte(meta_in_byte[c*8 +: 8]),
                .blk_out_valid(blk_out_valid[c]), .blk_out_fmt(blk_out_fmt[c*4 +: 4]),
                .blk_out_meta(blk_out_meta[c*8 +: 8]), .blk_out_elems(blk_out_elems[c*512 +: 512])
            );
        end
    endgenerate
endmodule
