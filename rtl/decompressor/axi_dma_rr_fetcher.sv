// ============================================================================
// Module  : axi_dma_rr_fetcher (v4 — Zero-Shift 4-Bank Unreset Ring Buffer)
// Function: Shared AXI-Stream DMA (256b or 512b) -> N-Lane Round-Robin Distributor
//   - Replaces 48-word shifting array + dynamic write crossbar with 4 fixed
//     write banks (1-of-4 WE, unreset storage) and 4:1 per-lane read muxes.
//   - Preserves exact TREADY_THRESH = 2 * WORDS_PER_BEAT backpressure parity.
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
    localparam integer NUM_BANKS      = 4;
    localparam integer BUF_WORDS      = NUM_BANKS * WORDS_PER_BEAT; // 32 or 64
    localparam integer PTR_W          = $clog2(BUF_WORDS);          // 5 or 6
    localparam integer CNT_W          = $clog2(BUF_WORDS + 1);      // 6 or 7
    localparam integer SLOT_W         = $clog2(WORDS_PER_BEAT);     // 3 or 4
    localparam integer GRANT_W        = $clog2(WORDS_PER_BEAT + 1); // 4 or 5
    localparam integer WAY_W          = (CLUSTER_WAYS > 1) ? $clog2(CLUSTER_WAYS) : 1;

    localparam [5:0]         WPB_6         = WORDS_PER_BEAT;
    localparam [CNT_W-1:0]   WPB_CNT       = WORDS_PER_BEAT;
    localparam [CNT_W-1:0]   TREADY_THRESH = 2 * WORDS_PER_BEAT;
    localparam [WAY_W-1:0]   WAY_MASK      = CLUSTER_WAYS - 1;
    localparam [SLOT_W-1:0]  SLOT_MASK     = WORDS_PER_BEAT - 1;

    // Intentionally unreset 4-bank circular ring buffer (1D flat for tool portability)
    reg [31:0]      word_buf [0:BUF_WORDS-1];
    reg [1:0]       w_bank;
    reg [PTR_W-1:0] rptr;
    reg [CNT_W-1:0] word_cnt;
    reg [WAY_W-1:0] rr_ptr;

    assign s_axis_tready = (word_cnt <= TREADY_THRESH);

    reg [CLUSTER_WAYS-1:0] req_rot;
    integer i, j;

    always @(*) begin
        for (i = 0; i < CLUSTER_WAYS; i = i + 1) begin
            req_rot[i] = lane_req[(rr_ptr + i[WAY_W-1:0]) & WAY_MASK];
        end
    end

    // 5-stage parallel Hillis-Steele prefix sum (cuts 32 serial adds -> 5 levels!)
    reg [5:0] ps0 [0:CLUSTER_WAYS-1];
    reg [5:0] ps1 [0:CLUSTER_WAYS-1];
    reg [5:0] ps2 [0:CLUSTER_WAYS-1];
    reg [5:0] ps3 [0:CLUSTER_WAYS-1];
    reg [5:0] ps4 [0:CLUSTER_WAYS-1];
    reg [5:0] ps5 [0:CLUSTER_WAYS-1];
    reg [5:0] rank_rot [0:CLUSTER_WAYS-1];
    reg [5:0] n_req;

    always @(*) begin
        for (i = 0; i < CLUSTER_WAYS; i = i + 1)
            ps0[i] = {5'd0, req_rot[i]};
        for (i = 0; i < CLUSTER_WAYS; i = i + 1)
            ps1[i] = (i >= 1)  ? (ps0[i] + ps0[i-1])  : ps0[i];
        for (i = 0; i < CLUSTER_WAYS; i = i + 1)
            ps2[i] = (i >= 2)  ? (ps1[i] + ps1[i-2])  : ps1[i];
        for (i = 0; i < CLUSTER_WAYS; i = i + 1)
            ps3[i] = (i >= 4)  ? (ps2[i] + ps2[i-4])  : ps2[i];
        for (i = 0; i < CLUSTER_WAYS; i = i + 1)
            ps4[i] = (i >= 8)  ? (ps3[i] + ps3[i-8])  : ps3[i];
        for (i = 0; i < CLUSTER_WAYS; i = i + 1)
            ps5[i] = (i >= 16) ? (ps4[i] + ps4[i-16]) : ps4[i];
        for (i = 0; i < CLUSTER_WAYS; i = i + 1)
            rank_rot[i] = (i == 0) ? 6'd0 : ps5[i-1];
        n_req = ps5[CLUSTER_WAYS-1];
    end

    wire [5:0] needed_words = (n_req > WPB_6) ? WPB_6 : n_req;
    wire [6:0] word_cnt_7;
    generate
        if (CNT_W >= 7) begin : gen_wcnt7_direct
            assign word_cnt_7 = word_cnt[6:0];
        end else begin : gen_wcnt7_pad
            assign word_cnt_7 = {{(7-CNT_W){1'b0}}, word_cnt};
        end
    endgenerate
    wire       have_enough  = (word_cnt_7 >= {1'b0, needed_words});

    wire [GRANT_W-1:0] n_grant = have_enough ? needed_words[GRANT_W-1:0] : {GRANT_W{1'b0}};
    // v4 1 GHz Lockstep-Free: decode_en depends only on registered word_cnt & lane_req
    assign decode_en = have_enough;

    reg [CLUSTER_WAYS-1:0] grant_rot;
    reg [SLOT_W-1:0]       slot_rot [0:CLUSTER_WAYS-1];
    wire [5:0]             n_grant_6 = {{(6-GRANT_W){1'b0}}, n_grant};
    // Exact highest granted index: last_rot_idx = index where req_rot[i] && rank_rot[i] == n_grant - 1
    // (pure one-hot OR tree -> replaces 32-stage serial priority chain!)
    wire [5:0]             last_rank_target = n_grant_6 - 6'd1;
    wire [CLUSTER_WAYS-1:0] last_hit_mask;
    wire [WAY_W-1:0]        last_rot_idx;
    genvar gw, gb;
    generate
        for (gw = 0; gw < CLUSTER_WAYS; gw = gw + 1) begin : gen_last_hit
            assign last_hit_mask[gw] = req_rot[gw] && (rank_rot[gw] == last_rank_target);
        end
        for (gb = 0; gb < WAY_W; gb = gb + 1) begin : gen_last_idx_bit
            wire [CLUSTER_WAYS-1:0] bit_terms;
            for (gw = 0; gw < CLUSTER_WAYS; gw = gw + 1) begin : gen_idx_bit
                assign bit_terms[gw] = ((gw & (1 << gb)) != 0) ? last_hit_mask[gw] : 1'b0;
            end
            assign last_rot_idx[gb] = |bit_terms;
        end
    endgenerate

    always @(*) begin
        for (i = 0; i < CLUSTER_WAYS; i = i + 1) begin
            if (req_rot[i] && (rank_rot[i] < n_grant_6)) begin
                grant_rot[i] = 1'b1;
                slot_rot[i]  = rank_rot[i][SLOT_W-1:0];
            end else begin
                grant_rot[i] = 1'b0;
                slot_rot[i]  = {SLOT_W{1'b0}};
            end
        end
    end

    // Zero-shift circular read: 4:1 bank mux per lane + head-window rotate
    wire [1:0]        r_bank = rptr[PTR_W-1:SLOT_W];
    wire [1:0]        r_bank_next = r_bank + 2'd1;
    wire [SLOT_W-1:0] r_lane = rptr[SLOT_W-1:0];

    reg [31:0] bank_out   [0:WORDS_PER_BEAT-1];
    reg [31:0] head_words [0:WORDS_PER_BEAT-1];
    reg [1:0]  lane_bank;
    integer l, k;

    always @(*) begin
        for (l = 0; l < WORDS_PER_BEAT; l = l + 1) begin
            lane_bank = (l[SLOT_W-1:0] < r_lane) ? r_bank_next : r_bank;
            case (lane_bank)
                2'd0:    bank_out[l] = word_buf[0*WORDS_PER_BEAT + l];
                2'd1:    bank_out[l] = word_buf[1*WORDS_PER_BEAT + l];
                2'd2:    bank_out[l] = word_buf[2*WORDS_PER_BEAT + l];
                default: bank_out[l] = word_buf[3*WORDS_PER_BEAT + l];
            endcase
        end
        for (k = 0; k < WORDS_PER_BEAT; k = k + 1) begin
            head_words[k] = bank_out[(r_lane + k[SLOT_W-1:0]) & SLOT_MASK];
        end
    end

    reg [WAY_W-1:0] rot_pos;
    always @(*) begin
        for (i = 0; i < CLUSTER_WAYS; i = i + 1) begin
            rot_pos                = (i[WAY_W-1:0] - rr_ptr) & WAY_MASK;
            lane_valid[i]          = grant_rot[rot_pos];
            lane_words[i*32 +: 32] = head_words[slot_rot[rot_pos]];
        end
    end

    wire do_axi_push = s_axis_tvalid && s_axis_tready;

    // Intentionally unreset 1-of-4 bank write (no async-reset pins, zero write crossbar)
    always @(posedge clk) begin
        if (do_axi_push) begin
            case (w_bank)
                2'd0: for (j = 0; j < WORDS_PER_BEAT; j = j + 1)
                          word_buf[0*WORDS_PER_BEAT + j] <= s_axis_tdata[AXI_DATA_W - 1 - j*32 -: 32];
                2'd1: for (j = 0; j < WORDS_PER_BEAT; j = j + 1)
                          word_buf[1*WORDS_PER_BEAT + j] <= s_axis_tdata[AXI_DATA_W - 1 - j*32 -: 32];
                2'd2: for (j = 0; j < WORDS_PER_BEAT; j = j + 1)
                          word_buf[2*WORDS_PER_BEAT + j] <= s_axis_tdata[AXI_DATA_W - 1 - j*32 -: 32];
                default: for (j = 0; j < WORDS_PER_BEAT; j = j + 1)
                             word_buf[3*WORDS_PER_BEAT + j] <= s_axis_tdata[AXI_DATA_W - 1 - j*32 -: 32];
            endcase
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            word_cnt <= {CNT_W{1'b0}};
            rr_ptr   <= {WAY_W{1'b0}};
            w_bank   <= 2'd0;
            rptr     <= {PTR_W{1'b0}};
        end else if (tile_start) begin
            word_cnt <= {CNT_W{1'b0}};
            rr_ptr   <= {WAY_W{1'b0}};
            w_bank   <= 2'd0;
            rptr     <= {PTR_W{1'b0}};
        end else begin
            word_cnt <= word_cnt - {{(CNT_W-GRANT_W){1'b0}}, n_grant}
                        + (do_axi_push ? WPB_CNT : {CNT_W{1'b0}});
            rptr     <= rptr + {{(PTR_W-GRANT_W){1'b0}}, n_grant};
            if (do_axi_push) begin
                w_bank <= w_bank + 2'd1;
            end
            if (n_grant > {GRANT_W{1'b0}}) begin
                rr_ptr <= (rr_ptr + last_rot_idx + {{(WAY_W-1){1'b0}}, 1'b1}) & WAY_MASK;
            end
        end
    end
endmodule
