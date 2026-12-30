// Module: axi_decoder_cluster_top (32-Way Cluster + Configurable 256b/512b AXI-Stream DMA)
`timescale 1ns/1ps

module axi_decoder_cluster_top #(
    parameter CLUSTER_WAYS = 32,
    parameter AXI_DATA_W   = 512,  // 256 or 512
    parameter FIFO_ADDR_W      = 2,
    parameter PIPE_STAGE_RECON = 1
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire                  cfg_we,
    input  wire [6:0]            cfg_waddr,
    input  wire [15:0]           cfg_wdata,
    input  wire                  tile_start,
    input  wire [3:0]            fmt_sel,
    input  wire                  bypass_mode,
    input  wire [7:0]            base_val,
    input  wire [7:0]            num_blocks,
    output wire                  cluster_busy,
    input  wire                  s_axis_tvalid,
    output wire                  s_axis_tready,
    input  wire [AXI_DATA_W-1:0] s_axis_tdata,
    input  wire                  s_axis_tlast,
    input  wire                  meta_in_valid,
    output wire                  meta_in_ready,
    input  wire [7:0]            meta_in_byte,
    output wire                  blk_out_valid,
    output wire [3:0]            blk_out_fmt,
    output wire [7:0]            blk_out_meta,
    output wire [511:0]          blk_out_elems
);
    wire [CLUSTER_WAYS-1:0]     lane_req, lane_can_dec, lane_valid;
    wire [CLUSTER_WAYS*32-1:0]  lane_words;
    wire                        decode_en;

    axi_dma_rr_fetcher #(
        .CLUSTER_WAYS(CLUSTER_WAYS),
        .AXI_DATA_W  (AXI_DATA_W)
    ) u_dma_fetcher (
        .clk(clk), .rst_n(rst_n), .tile_start(tile_start),
        .s_axis_tvalid(s_axis_tvalid), .s_axis_tready(s_axis_tready),
        .s_axis_tdata(s_axis_tdata), .s_axis_tlast(s_axis_tlast),
        .lane_req(lane_req), .lane_can_dec(lane_can_dec),
        .lane_valid(lane_valid), .lane_words(lane_words), .decode_en(decode_en)
    );

    decoder_cluster_top #(.CLUSTER_WAYS(CLUSTER_WAYS), .FIFO_ADDR_W(FIFO_ADDR_W), .PIPE_STAGE_RECON(PIPE_STAGE_RECON)) u_cluster (
        .clk(clk), .rst_n(rst_n),
        .cfg_we(cfg_we), .cfg_waddr(cfg_waddr), .cfg_wdata(cfg_wdata),
        .tile_start(tile_start), .fmt_sel(fmt_sel), .bypass_mode(bypass_mode),
        .base_val(base_val), .num_blocks(num_blocks), .cluster_busy(cluster_busy),
        .decode_en(decode_en), .lane_can_dec(lane_can_dec),
        .elem_in_valid(lane_valid), .elem_in_ready(lane_req), .elem_in_words(lane_words),
        .meta_in_valid(meta_in_valid), .meta_in_ready(meta_in_ready), .meta_in_byte(meta_in_byte),
        .blk_out_valid(blk_out_valid), .blk_out_fmt(blk_out_fmt),
        .blk_out_meta(blk_out_meta), .blk_out_elems(blk_out_elems)
    );
endmodule
