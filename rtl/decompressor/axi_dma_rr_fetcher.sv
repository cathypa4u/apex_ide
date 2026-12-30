// ============================================================================
// Module  : axi_dma_rr_fetcher (v3 — Configurable 256b/512b, 100% 512b Throughput)
// Function: Shared AXI-Stream DMA (256b or 512b) -> N-Lane Round-Robin Distributor
// ============================================================================
`timescale 1ns/1ps

module axi_dma_rr_fetcher #(
    parameter CLUSTER_WAYS = 32,   // 8, 16, or 32
    parameter AXI_DATA_W   = 512   // 256 or 512
) (
    input  wire                        clk,
    input  wire                        rst_n,
    input  wire                        tile_start,

    input  wire                        s_axis_tvalid,
    output wire                        s_axis_tready,
    input  wire [AXI_DATA_W-1:0]       s_axis_tdata,
    input  wire                        s_axis_tlast,

    input  wire [CLUSTER_WAYS-1:0]     lane_req,
    input  wire [CLUSTER_WAYS-1:0]     lane_can_dec,
    output reg  [CLUSTER_WAYS-1:0]     lane_valid,
    output reg  [CLUSTER_WAYS*32-1:0]  lane_words,
    output wire                        decode_en
);
    localparam integer WORDS_PER_BEAT = AXI_DATA_W / 32;            // 8 or 16
    localparam integer BUF_WORDS      = 3 * WORDS_PER_BEAT;         // 24 or 48
    localparam integer CNT_W          = $clog2(BUF_WORDS + 1);      // 5 or 6
    localparam integer SLOT_W         = $clog2(WORDS_PER_BEAT);     // 3 or 4
    localparam integer GRANT_W        = $clog2(WORDS_PER_BEAT + 1); // 4 or 5

    localparam [5:0]         WPB_6         = WORDS_PER_BEAT;
    localparam [CNT_W-1:0]   WPB_CNT       = WORDS_PER_BEAT;
    localparam [CNT_W-1:0]   TREADY_THRESH = 2 * WORDS_PER_BEAT;

    reg [31:0]        word_buf [0:BUF_WORDS-1];
    reg [CNT_W-1:0]   word_cnt;
    reg [4:0]         rr_ptr;

    assign s_axis_tready = (word_cnt <= TREADY_THRESH);

    reg [CLUSTER_WAYS-1:0] req_rot;
    integer i, j;

    always @(*) begin
        for (i = 0; i < CLUSTER_WAYS; i = i + 1) begin
            req_rot[i] = lane_req[(rr_ptr + i) % CLUSTER_WAYS];
        end
    end

    reg [5:0] rank_rot [0:CLUSTER_WAYS-1];
    reg [5:0] n_req;

    always @(*) begin
        n_req = 6'd0;
        for (i = 0; i < CLUSTER_WAYS; i = i + 1) begin
            rank_rot[i] = n_req;
            n_req       = n_req + {5'd0, req_rot[i]};
        end
    end

    wire [5:0] needed_words = (n_req > WPB_6) ? WPB_6 : n_req;
    wire [5:0] word_cnt_6   = {{(6-CNT_W){1'b0}}, word_cnt};
    wire       have_enough  = (word_cnt_6 >= needed_words);

    wire [GRANT_W-1:0] n_grant = have_enough ? needed_words[GRANT_W-1:0] : {GRANT_W{1'b0}};
    // v4 1 GHz Lockstep-Free: decode_en depends only on registered word_cnt & lane_req
    assign decode_en = have_enough;

    reg [CLUSTER_WAYS-1:0] grant_rot;
    reg [SLOT_W-1:0]       slot_rot [0:CLUSTER_WAYS-1];
    reg [4:0]              last_rot_idx;

    always @(*) begin
        last_rot_idx = 5'd0;
        for (i = 0; i < CLUSTER_WAYS; i = i + 1) begin
            if (req_rot[i] && (rank_rot[i] < {{(6-GRANT_W){1'b0}}, n_grant})) begin
                grant_rot[i] = 1'b1;
                slot_rot[i]  = rank_rot[i][SLOT_W-1:0];
                last_rot_idx = i[4:0];
            end else begin
                grant_rot[i] = 1'b0;
                slot_rot[i]  = {SLOT_W{1'b0}};
            end
        end
    end

    reg [4:0] rot_pos;
    always @(*) begin
        for (i = 0; i < CLUSTER_WAYS; i = i + 1) begin
            rot_pos                = (i + CLUSTER_WAYS - rr_ptr) % CLUSTER_WAYS;
            lane_valid[i]          = grant_rot[rot_pos];
            lane_words[i*32 +: 32] = word_buf[slot_rot[rot_pos]];
        end
    end

    wire do_axi_push = s_axis_tvalid && s_axis_tready;
    reg [31:0]      next_buf [0:BUF_WORDS-1];
    reg [CNT_W-1:0] cnt_after_pop;
    reg [CNT_W-1:0] next_cnt;

    always @(*) begin
        cnt_after_pop = word_cnt - {{(CNT_W-GRANT_W){1'b0}}, n_grant};
        for (j = 0; j < BUF_WORDS; j = j + 1) begin
            if (j + n_grant < BUF_WORDS)
                next_buf[j] = word_buf[j + n_grant];
            else
                next_buf[j] = 32'd0;
        end

        if (do_axi_push) begin
            for (j = 0; j < WORDS_PER_BEAT; j = j + 1) begin
                next_buf[cnt_after_pop + j] = s_axis_tdata[AXI_DATA_W - 1 - j*32 -: 32];
            end
            next_cnt = cnt_after_pop + WPB_CNT;
        end else begin
            next_cnt = cnt_after_pop;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            word_cnt <= {CNT_W{1'b0}};
            rr_ptr   <= 5'd0;
            for (j = 0; j < BUF_WORDS; j = j + 1) begin
                word_buf[j] <= 32'd0;
            end
        end else if (tile_start) begin
            word_cnt <= {CNT_W{1'b0}};
            rr_ptr   <= 5'd0;
        end else begin
            word_cnt <= next_cnt;
            for (j = 0; j < BUF_WORDS; j = j + 1) begin
                word_buf[j] <= next_buf[j];
            end
            if (n_grant > {GRANT_W{1'b0}}) begin
                rr_ptr <= (rr_ptr + last_rot_idx + 5'd1) % CLUSTER_WAYS;
            end
        end
    end
endmodule
