// Module: decoder_cluster_top (Unit Cluster: 1..32 ways + Per-lane Elastic FIFO + Local Config)
`timescale 1ns/1ps

module decoder_cluster_top #(
    parameter CLUSTER_WAYS = 32,
    parameter FIFO_ADDR_W      = 2,
    parameter PIPE_STAGE_RECON = 1
) (
    input  wire                        clk,
    input  wire                        rst_n,
    input  wire                        cfg_we,
    input  wire [6:0]                  cfg_waddr,
    input  wire [15:0]                 cfg_wdata,
    input  wire                        tile_start,
    input  wire [3:0]                  fmt_sel,
    input  wire                        bypass_mode,
    input  wire [7:0]                  base_val,
    input  wire [7:0]                  num_blocks,
    output wire                        cluster_busy,
    input  wire                        decode_en,
    output wire [CLUSTER_WAYS-1:0]     lane_can_dec,
    input  wire [CLUSTER_WAYS-1:0]     elem_in_valid,
    output wire [CLUSTER_WAYS-1:0]     elem_in_ready,
    input  wire [CLUSTER_WAYS*32-1:0]  elem_in_words,
    input  wire                        meta_in_valid,
    output wire                        meta_in_ready,
    input  wire [7:0]                  meta_in_byte,
    output reg                         blk_out_valid,
    output reg  [3:0]                  blk_out_fmt,
    output reg  [7:0]                  blk_out_meta,
    output reg  [511:0]                blk_out_elems
);
    localparam CHUNKS_PER_BLK = 32 / CLUSTER_WAYS;
    localparam CHUNK_BITS     = CLUSTER_WAYS * 16;
    localparam ELEM_CNT_W     = (CLUSTER_WAYS == 32) ? 8 : ((CLUSTER_WAYS == 16) ? 9 : 10);

    wire [15:0] elems_per_way = num_blocks * CHUNKS_PER_BLK;
    reg [3:0] fmt_r;
    reg       bypass_r;
    reg [7:0] base_val_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fmt_r <= 4'd0; bypass_r <= 1'b0; base_val_r <= 8'd0;
        end else if (tile_start) begin
            fmt_r <= fmt_sel; bypass_r <= bypass_mode; base_val_r <= base_val;
        end
    end

    // Shared bypass_len decoder (1x per cluster instead of 32x per way)
    reg [4:0] bypass_len_shared;
    always @(*) begin
        case (fmt_r)
            4'd0, 4'd6:       bypass_len_shared = 5'd4;
            4'd1, 4'd2:       bypass_len_shared = 5'd6;
            4'd3, 4'd4, 4'd5: bypass_len_shared = 5'd8;
            4'd7:             bypass_len_shared = 5'd8;
            4'd8:             bypass_len_shared = 5'd10;
            default:          bypass_len_shared = 5'd16;
        endcase
    end

    reg [109:0] cfg_limits_flat;
    reg [59:0]  cfg_fcodes6_flat; // Only lower 6b/entry used (code_diff < 34) -> saves 40 FFs!
    reg [59:0]  cfg_fsyms_flat;
    reg [203:0] cfg_symlut_flat;
    reg [255:0] cfg_expmap_flat;

    wire [99:0] cfg_fcodes_pad;
    genvar gf;
    generate
        for (gf = 0; gf < 10; gf = gf + 1) begin : gen_fcode_pad
            assign cfg_fcodes_pad[gf*10 +: 10] = {4'd0, cfg_fcodes6_flat[gf*6 +: 6]};
        end
    endgenerate

    always @(posedge clk) begin
        if (cfg_we) begin
            if (cfg_waddr < 7'd10)
                cfg_limits_flat[cfg_waddr*11 +: 11] <= cfg_wdata[10:0];
            else if (cfg_waddr < 7'd20)
                cfg_fcodes6_flat[(cfg_waddr - 7'd10)*6 +: 6] <= cfg_wdata[5:0];
            else if (cfg_waddr < 7'd30)
                cfg_fsyms_flat[(cfg_waddr - 7'd20)*6 +: 6] <= cfg_wdata[5:0];
            else if (cfg_waddr < 7'd64)
                cfg_symlut_flat[(cfg_waddr - 7'd30)*6 +: 6] <= cfg_wdata[5:0];
            else if (cfg_waddr < 7'd96)
                cfg_expmap_flat[(cfg_waddr - 7'd64)*8 +: 8] <= cfg_wdata[7:0];
        end
    end

    wire [CLUSTER_WAYS-1:0]  fifo_out_valid;
    wire [CLUSTER_WAYS-1:0]  fifo_out_ready;
    wire [CHUNK_BITS-1:0]    fifo_out_elems;
    wire [CLUSTER_WAYS-1:0]  way_tile_done;

    wire all_ways_valid = &fifo_out_valid;
    assign fifo_out_ready = {CLUSTER_WAYS{decode_en && all_ways_valid}};
    assign cluster_busy   = !(&way_tile_done) || (|fifo_out_valid) || blk_out_valid;

    genvar g;
    generate
        for (g = 0; g < CLUSTER_WAYS; g = g + 1) begin : gen_way
            wire        core_out_valid, core_out_ready;
            wire [15:0] core_out_elem;

            switchable_weight_canon_core #(
                .PIPE_STAGE_RECON ( PIPE_STAGE_RECON ),
                .ELEM_CNT_W       ( ELEM_CNT_W       )
            ) u_core (
                .clk(clk), .rst_n(rst_n),
                .cfg_limits_flat(cfg_limits_flat), .cfg_fcodes_flat(cfg_fcodes_pad),
                .cfg_fsyms_flat(cfg_fsyms_flat), .cfg_symlut_flat(cfg_symlut_flat),
                .cfg_expmap_flat(cfg_expmap_flat),
                .tile_start(tile_start), .fmt_sel(fmt_r), .bypass_mode(bypass_r),
                .bypass_len_i(bypass_len_shared),
                .total_elems(elems_per_way[ELEM_CNT_W-1:0]),
                .decode_en(decode_en), .ready_to_dec(lane_can_dec[g]),
                .in_valid(elem_in_valid[g]), .in_ready(elem_in_ready[g]),
                .in_word(elem_in_words[g*32 +: 32]),
                .out_valid(core_out_valid), .out_ready(core_out_ready),
                .out_elem(core_out_elem), .tile_done(way_tile_done[g])
            );

            elastic_fifo #(.WIDTH(16), .ADDR_W(FIFO_ADDR_W)) u_fifo (
                .clk(clk), .rst_n(rst_n), .flush(tile_start),
                .in_valid(decode_en && core_out_valid), .in_ready(core_out_ready), .in_data(core_out_elem),
                .out_valid(fifo_out_valid[g]), .out_ready(fifo_out_ready[g]),
                .out_data(fifo_out_elems[(CLUSTER_WAYS - 1 - g)*16 +: 16])
            );
        end
    endgenerate

    reg [511:0] blk_data_latched; // intentionally unreset (gated by blk_data_ready)
    reg         blk_data_ready;
    wire        meta_valid;
    wire [7:0]  meta_out;
    wire        chunk_last_fire;
    wire [511:0] next_shift;

    generate
        if (CLUSTER_WAYS == 32) begin : gen_direct_32w
            // Zero dead 512b shift register / chunk counter for 32-way full-block output
            assign next_shift      = fifo_out_elems;
            assign meta_in_ready   = decode_en && all_ways_valid;
            assign chunk_last_fire = decode_en && all_ways_valid;
        end else begin : gen_shift_nw
            reg [511:0] data_shift_reg;
            reg [4:0]   chunk_cnt;
            assign next_shift      = {data_shift_reg[511 - CHUNK_BITS : 0], fifo_out_elems};
            assign meta_in_ready   = decode_en && all_ways_valid && (chunk_cnt == (CHUNKS_PER_BLK - 1));
            assign chunk_last_fire = decode_en && all_ways_valid && (chunk_cnt == (CHUNKS_PER_BLK - 1));
            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    chunk_cnt <= 5'd0;
                end else if (tile_start) begin
                    chunk_cnt <= 5'd0;
                end else if (decode_en && all_ways_valid) begin
                    if (chunk_cnt == (CHUNKS_PER_BLK - 1)) chunk_cnt <= 5'd0;
                    else                                   chunk_cnt <= chunk_cnt + 5'd1;
                end
            end
            always @(posedge clk) begin
                if (tile_start)
                    data_shift_reg <= 512'd0;
                else if (decode_en && all_ways_valid)
                    data_shift_reg <= next_shift;
            end
        end
    endgenerate

    blk_meta_delta_dec u_path_b (
        .clk(clk), .rst_n(rst_n), .bypass_mode(bypass_r), .base_val(base_val_r),
        .delta_valid(meta_in_valid && meta_in_ready), .delta_in(meta_in_byte),
        .meta_valid(meta_valid), .meta_out(meta_out)
    );

    wire [511:0] blk_data_post_zp;
    generate
        for (g = 0; g < 32; g = g + 1) begin : gen_post_zp
            wire [15:0] raw_slot = blk_data_latched[g*16 +: 16];
            assign blk_data_post_zp[g*16 +: 16] =
                (!bypass_r && fmt_r == 4'd6) ? {12'd0, raw_slot[3:0] + meta_out[3:0]} :
                (!bypass_r && fmt_r == 4'd7) ? {8'd0,  raw_slot[7:0] + meta_out} :
                raw_slot;
        end
    endgenerate

    // Control registers (async reset)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            blk_data_ready <= 1'b0;
            blk_out_valid  <= 1'b0;
            blk_out_fmt    <= 4'd0;
            blk_out_meta   <= 8'd0;
        end else if (tile_start) begin
            blk_data_ready <= 1'b0;
            blk_out_valid  <= 1'b0;
        end else begin
            blk_data_ready <= chunk_last_fire;
            if (meta_valid && blk_data_ready) begin
                blk_out_valid <= 1'b1;
                blk_out_fmt   <= fmt_r;
                blk_out_meta  <= meta_out;
            end else begin
                blk_out_valid <= 1'b0;
            end
        end
    end

    // Wide 512b output datapath registers (intentionally unreset — saves 1,024 DFFR pins)
    always @(posedge clk) begin
        if (chunk_last_fire)
            blk_data_latched <= next_shift;
        if (meta_valid && blk_data_ready)
            blk_out_elems <= blk_data_post_zp;
    end
endmodule
