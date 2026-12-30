// Self-Checking Testbench for Configurable 256b/512b AXI-Stream Shared DMA Decoder Array
`timescale 1ns/1ps

module tb_axi_scalable_array #(
    parameter NUM_CLUSTERS       = 2,
    parameter CLUSTER_WAYS       = 32,
    parameter AXI_DATA_W         = 512,  // 256 or 512
    parameter BLOCKS_PER_CLUSTER = 64,
    parameter BUBBLE_EN          = 1
);
    localparam TOTAL_WAYS            = NUM_CLUSTERS * CLUSTER_WAYS;
    localparam MAX_BEATS_PER_CLUSTER = 512;
    localparam TOTAL_BLKS            = NUM_CLUSTERS * BLOCKS_PER_CLUSTER;

    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    reg cfg_we = 0; reg [6:0] cfg_waddr = 0; reg [15:0] cfg_wdata = 0;
    reg [NUM_CLUSTERS-1:0]   tile_start = 0, bypass_mode = 0;
    reg [NUM_CLUSTERS*4-1:0] fmt_sel = 0;
    reg [NUM_CLUSTERS*8-1:0] base_val = 0, num_blocks = 0;
    wire [NUM_CLUSTERS-1:0]  cluster_busy;

    reg  [NUM_CLUSTERS-1:0]            s_axis_tvalid = 0;
    wire [NUM_CLUSTERS-1:0]            s_axis_tready;
    reg  [NUM_CLUSTERS*AXI_DATA_W-1:0] s_axis_tdata = 0;
    reg  [NUM_CLUSTERS-1:0]            s_axis_tlast = 0;

    reg  [NUM_CLUSTERS-1:0]            meta_in_valid = 0;
    wire [NUM_CLUSTERS-1:0]            meta_in_ready;
    reg  [NUM_CLUSTERS*8-1:0]          meta_in_byte = 0;

    wire [NUM_CLUSTERS-1:0]            blk_out_valid;
    wire [NUM_CLUSTERS*4-1:0]          blk_out_fmt;
    wire [NUM_CLUSTERS*8-1:0]          blk_out_meta;
    wire [NUM_CLUSTERS*512-1:0]        blk_out_elems;

    scalable_axi_decoder_array_top #(
        .NUM_CLUSTERS(NUM_CLUSTERS),
        .CLUSTER_WAYS(CLUSTER_WAYS),
        .AXI_DATA_W  (AXI_DATA_W),
        .FIFO_ADDR_W (2)
    ) dut (
        .clk(clk), .rst_n(rst_n), .cfg_we(cfg_we), .cfg_waddr(cfg_waddr), .cfg_wdata(cfg_wdata),
        .tile_start(tile_start), .fmt_sel(fmt_sel), .bypass_mode(bypass_mode),
        .base_val(base_val), .num_blocks(num_blocks), .cluster_busy(cluster_busy),
        .s_axis_tvalid(s_axis_tvalid), .s_axis_tready(s_axis_tready),
        .s_axis_tdata(s_axis_tdata), .s_axis_tlast(s_axis_tlast),
        .meta_in_valid(meta_in_valid), .meta_in_ready(meta_in_ready), .meta_in_byte(meta_in_byte),
        .blk_out_valid(blk_out_valid), .blk_out_fmt(blk_out_fmt),
        .blk_out_meta(blk_out_meta), .blk_out_elems(blk_out_elems)
    );

    reg [15:0]           cfg_mem      [0:95];
    reg [31:0]           c_meta_mem   [0:NUM_CLUSTERS-1];
    reg [31:0]           beat_cnt_mem [0:NUM_CLUSTERS-1];
    reg [AXI_DATA_W-1:0] axi_beats    [0:NUM_CLUSTERS*MAX_BEATS_PER_CLUSTER-1];
    reg [7:0]            blk_meta_mem [0:TOTAL_BLKS-1];
    reg [519:0]          golden_mem   [0:TOTAL_BLKS-1];

    integer i, c, total_cycles, first_blk_cyc, steady_cycles, errors, total_done;
    integer beat_ptr [0:NUM_CLUSTERS-1], beat_end [0:NUM_CLUSTERS-1];
    integer c_meta_ptr [0:NUM_CLUSTERS-1], c_blk_done [0:NUM_CLUSTERS-1];
    reg [NUM_CLUSTERS-1:0] fire_axi, fire_meta, got_blk;
    reg [NUM_CLUSTERS*512-1:0] cap_elems;
    reg [NUM_CLUSTERS*8-1:0]   cap_meta;
    reg [15:0] lfsr;

    initial begin
        $readmemh("sim/canon_cfg.hex",    cfg_mem);
        $readmemh("sim/cluster_meta.hex", c_meta_mem);
        $readmemh("sim/axi_beat_cnt.hex", beat_cnt_mem);
        $readmemh("sim/axi_beats.hex",    axi_beats);
        $readmemh("sim/blk_meta.hex",     blk_meta_mem);
        $readmemh("sim/golden_blk.hex",   golden_mem);

        lfsr  = 16'hACE1;
        rst_n = 0; repeat (4) @(negedge clk); rst_n = 1; @(negedge clk);

        for (i = 0; i < 96; i = i + 1) begin
            cfg_we = 1'b1; cfg_waddr = i[6:0]; cfg_wdata = cfg_mem[i]; @(negedge clk);
        end
        cfg_we = 1'b0; @(negedge clk);

        for (c = 0; c < NUM_CLUSTERS; c = c + 1) begin
            bypass_mode[c]       = c_meta_mem[c][31];
            fmt_sel[c*4 +: 4]    = c_meta_mem[c][30:27];
            base_val[c*8 +: 8]   = c_meta_mem[c][26:19];
            num_blocks[c*8 +: 8] = c_meta_mem[c][18:11];
            beat_ptr[c]          = 0;
            beat_end[c]          = beat_cnt_mem[c];
            c_meta_ptr[c]        = c * BLOCKS_PER_CLUSTER;
            c_blk_done[c]        = 0;
        end

        tile_start = {NUM_CLUSTERS{1'b1}}; @(negedge clk); tile_start = {NUM_CLUSTERS{1'b0}};
        total_cycles = 0; first_blk_cyc = -1; errors = 0; total_done = 0;

        while (total_done < TOTAL_BLKS) begin
            for (c = 0; c < NUM_CLUSTERS; c = c + 1) begin
                s_axis_tvalid[c]                         = (beat_ptr[c] < beat_end[c]) && (!BUBBLE_EN || lfsr[c % 16]);
                s_axis_tdata[c*AXI_DATA_W +: AXI_DATA_W] = (beat_ptr[c] < beat_end[c]) ? axi_beats[c*MAX_BEATS_PER_CLUSTER + beat_ptr[c]] : {AXI_DATA_W{1'b0}};
                s_axis_tlast[c]                          = (beat_ptr[c] == (beat_end[c] - 1));
                meta_in_valid[c]                         = (c_meta_ptr[c] < (c + 1) * BLOCKS_PER_CLUSTER);
                meta_in_byte[c*8 +: 8]                   = meta_in_valid[c] ? blk_meta_mem[c_meta_ptr[c]] : 8'd0;
            end
            @(posedge clk);
            fire_axi  = s_axis_tvalid & s_axis_tready;
            fire_meta = meta_in_valid & meta_in_ready;
            got_blk   = blk_out_valid;
            cap_meta  = blk_out_meta;
            cap_elems = blk_out_elems;

            @(negedge clk);
            lfsr = {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            total_cycles = total_cycles + 1;

            for (c = 0; c < NUM_CLUSTERS; c = c + 1) begin
                if (fire_axi[c])  beat_ptr[c]   = beat_ptr[c] + 1;
                if (fire_meta[c]) c_meta_ptr[c] = c_meta_ptr[c] + 1;
                if (got_blk[c]) begin
                    if (first_blk_cyc == -1) first_blk_cyc = total_cycles;
                    if ({cap_meta[c*8 +: 8], cap_elems[c*512 +: 512]} !== golden_mem[c*BLOCKS_PER_CLUSTER + c_blk_done[c]]) begin
                        $display("[FAIL] Cluster %0d Blk %0d", c, c_blk_done[c]);
                        errors = errors + 1;
                    end
                    c_blk_done[c] = c_blk_done[c] + 1;
                    total_done    = total_done + 1;
                end
            end
        end

        steady_cycles = total_cycles - first_blk_cyc + 1;
        $display("================================================================================");
        $display("%0d-bit AXI-Stream Shared DMA Array (%0dx%0d-way = %0d-way, BUBBLE=%0d):",
                 AXI_DATA_W, NUM_CLUSTERS, CLUSTER_WAYS, TOTAL_WAYS, BUBBLE_EN);
        $display("  Blocks Verified   : %0d (%0d elements)", total_done, total_done * 32);
        $display("  Total Cycles      : %0d | Overall: %.2f elems/cyc", total_cycles, (total_done * 32.0) / total_cycles);
        $display("  Steady-State Cyc  : %0d | Steady : %.2f elems/cyc (%.2f%% of ideal %0d el/cyc)",
                 steady_cycles, (total_done * 32.0) / steady_cycles,
                 ((total_done * 32.0) / steady_cycles) / TOTAL_WAYS * 100.0, TOTAL_WAYS);
        $display("  Errors            : %0d | STATUS: %s", errors, (errors == 0) ? "PASS (BIT-EXACT)" : "FAIL");
        $display("================================================================================");
        $finish;
    end
endmodule
