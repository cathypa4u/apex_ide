// ============================================================================
// Module: switchable_weight_canon_core (v5 — Shared Ctrl, 26b Mux, 6b Diff)
//   Stage 1: 10-bit Canonical Huffman Length Decode + 96-bit BitBuf Shift/Refill
//   Stage 2: Format-Specific Reconstruction (expmap / zpi8_sd / bypass mux)
//   Breaks combinational feedback to axi_dma_rr_fetcher (ready_to_dec = 1'b1).
//   Keeps bit_buf[95:0] and REFILL_THRESH=64 invariant (bit_cnt <= 64).
// ============================================================================
`timescale 1ns/1ps

module switchable_weight_canon_core #(
    parameter PIPE_STAGE_RECON = 1,
    parameter ELEM_CNT_W       = 16
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire [109:0]          cfg_limits_flat,
    input  wire [99:0]           cfg_fcodes_flat,
    input  wire [59:0]           cfg_fsyms_flat,
    input  wire [203:0]          cfg_symlut_flat,
    input  wire [255:0]          cfg_expmap_flat,
    input  wire                  tile_start,
    input  wire [3:0]            fmt_sel,       // Cluster-shared registered fmt_r
    input  wire                  bypass_mode,   // Cluster-shared registered bypass_r
    input  wire [4:0]            bypass_len_i,  // Cluster-shared bypass_len from fmt_r
    input  wire [ELEM_CNT_W-1:0] total_elems,
    input  wire                  decode_en,
    output wire                  ready_to_dec,
    input  wire                  in_valid,
    output wire                  in_ready,
    input  wire [31:0]           in_word,
    output reg                   out_valid,
    input  wire                  out_ready,
    output reg  [15:0]           out_elem,
    output wire                  tile_done
);
    localparam [5:0] ESCAPE_SYM = 6'd33;
    reg [95:0]           bit_buf;   // intentionally unreset (cleared sync on tile_start)
    reg [6:0]            bit_cnt;   // 0..96
    reg                  active;
    reg [ELEM_CNT_W-1:0] elems_rem;

    // Stage 1 -> Stage 2 Pipeline Registers (wide data intentionally unreset)
    reg        s1_valid;
    reg [5:0]  s1_sym_idx;
    reg [15:0] s1_raw16;

    // Purely registered request & lockstep-free ready_to_dec (REFILL_THRESH = 64)
    assign in_ready     = active && (bit_cnt <= 7'd64);
    assign ready_to_dec = 1'b1;
    assign tile_done    = !active && !s1_valid && !out_valid;

    wire [10:0] lim      [0:9];
    wire [5:0]  fcode6   [0:9];
    wire [5:0]  fsym     [0:9];
    wire [5:0]  symlut   [0:33];
    wire [33:0] zero_msk;
    wire [33:0] esc_msk;
    wire [7:0]  expmap   [0:31];

    genvar g;
    generate
        for (g = 0; g < 10; g = g + 1) begin : gen_cfg10
            assign lim[g]    = cfg_limits_flat[g*11 +: 11];
            assign fcode6[g] = cfg_fcodes_flat[g*10 +: 6];
            assign fsym[g]   = cfg_fsyms_flat[g*6   +: 6];
        end
        for (g = 0; g < 34; g = g + 1) begin : gen_symlut
            assign symlut[g]   = cfg_symlut_flat[g*6 +: 6];
            assign zero_msk[g] = (cfg_symlut_flat[g*6 +: 6] == 6'd0);
            assign esc_msk[g]  = (cfg_symlut_flat[g*6 +: 6] == ESCAPE_SYM);
        end
        for (g = 0; g < 32; g = g + 1) begin : gen_expmap
            assign expmap[g] = cfg_expmap_flat[g*8 +: 8];
        end
    endgenerate

    // -------------------------------------------------------------------------
    // Stage 1: Parallel 10-way Huffman Compare + One-Hot Select (1 GHz)
    // -------------------------------------------------------------------------
    wire [9:0]  window     = bit_buf[95:86];
    wire [10:0] window_ext = {1'b0, window};

    wire [8:0] lt_vec;
    generate
        for (g = 0; g < 9; g = g + 1) begin : gen_lt
            assign lt_vec[g] = (window_ext < lim[g]);
        end
    endgenerate

    wire [9:0] len_oh;
    assign len_oh[0] = lt_vec[0];
    generate
        for (g = 1; g < 9; g = g + 1) begin : gen_oh
            assign len_oh[g] = lt_vec[g] & ~lt_vec[g-1];
        end
    endgenerate
    assign len_oh[9] = ~lt_vec[8];

    // Parallel one-hot AND-OR select (flat 1-level tree instead of 10-deep if/else)
    wire [3:0] huff_len = ({4{len_oh[0]}} & 4'd1) | ({4{len_oh[1]}} & 4'd2)
                        | ({4{len_oh[2]}} & 4'd3) | ({4{len_oh[3]}} & 4'd4)
                        | ({4{len_oh[4]}} & 4'd5) | ({4{len_oh[5]}} & 4'd6)
                        | ({4{len_oh[6]}} & 4'd7) | ({4{len_oh[7]}} & 4'd8)
                        | ({4{len_oh[8]}} & 4'd9) | ({4{len_oh[9]}} & 4'd10);

    wire [5:0] shifted_win6 = ({6{len_oh[0]}} & {5'd0, window[9]})
                            | ({6{len_oh[1]}} & {4'd0, window[9:8]})
                            | ({6{len_oh[2]}} & {3'd0, window[9:7]})
                            | ({6{len_oh[3]}} & {2'd0, window[9:6]})
                            | ({6{len_oh[4]}} & {1'd0, window[9:5]})
                            | ({6{len_oh[5]}} & window[9:4])
                            | ({6{len_oh[6]}} & window[8:3])
                            | ({6{len_oh[7]}} & window[7:2])
                            | ({6{len_oh[8]}} & window[6:1])
                            | ({6{len_oh[9]}} & window[5:0]);

    wire [5:0] sel_fcode6 = ({6{len_oh[0]}} & fcode6[0]) | ({6{len_oh[1]}} & fcode6[1])
                          | ({6{len_oh[2]}} & fcode6[2]) | ({6{len_oh[3]}} & fcode6[3])
                          | ({6{len_oh[4]}} & fcode6[4]) | ({6{len_oh[5]}} & fcode6[5])
                          | ({6{len_oh[6]}} & fcode6[6]) | ({6{len_oh[7]}} & fcode6[7])
                          | ({6{len_oh[8]}} & fcode6[8]) | ({6{len_oh[9]}} & fcode6[9]);

    wire [5:0] sel_fsym   = ({6{len_oh[0]}} & fsym[0])   | ({6{len_oh[1]}} & fsym[1])
                          | ({6{len_oh[2]}} & fsym[2])   | ({6{len_oh[3]}} & fsym[3])
                          | ({6{len_oh[4]}} & fsym[4])   | ({6{len_oh[5]}} & fsym[5])
                          | ({6{len_oh[6]}} & fsym[6])   | ({6{len_oh[7]}} & fsym[7])
                          | ({6{len_oh[8]}} & fsym[8])   | ({6{len_oh[9]}} & fsym[9]);

    wire [5:0] code_diff6 = shifted_win6 - sel_fcode6;
    wire [5:0] sym_idx    = sel_fsym + code_diff6;

    // 1-bit flags in Stage 1 (full 6-bit symlut[sym_idx] lookup moved to Stage 2!)
    wire s1_is_zero = (sym_idx < 6'd34) ? zero_msk[sym_idx] : 1'b1;
    wire s1_is_esc  = (sym_idx < 6'd34) ? esc_msk[sym_idx]  : 1'b0;

    // One-hot 26-bit raw16 extraction directly off bit_buf (in parallel with sym_idx!)
    wire [15:0] raw16 = ({16{len_oh[0]}} & bit_buf[94:79])
                      | ({16{len_oh[1]}} & bit_buf[93:78])
                      | ({16{len_oh[2]}} & bit_buf[92:77])
                      | ({16{len_oh[3]}} & bit_buf[91:76])
                      | ({16{len_oh[4]}} & bit_buf[90:75])
                      | ({16{len_oh[5]}} & bit_buf[89:74])
                      | ({16{len_oh[6]}} & bit_buf[88:73])
                      | ({16{len_oh[7]}} & bit_buf[87:72])
                      | ({16{len_oh[8]}} & bit_buf[86:71])
                      | ({16{len_oh[9]}} & bit_buf[85:70]);

    reg [4:0] raw_consume;
    always @(*) begin
        case (fmt_sel)
            4'd0, 4'd6:       raw_consume = 5'd0;
            4'd1, 4'd2:       raw_consume = s1_is_zero ? 5'd0 : 5'd1;
            4'd3, 4'd4, 4'd5: raw_consume = s1_is_zero ? 5'd0 : 5'd3;
            4'd7:             raw_consume = s1_is_zero ? 5'd0 : (s1_is_esc ? 5'd8 : 5'd3);
            4'd8:             raw_consume = s1_is_zero ? 5'd0 : 5'd5;
            4'd9:             raw_consume = s1_is_zero ? 5'd0 : 5'd11;
            default:          raw_consume = s1_is_zero ? 5'd0 : (s1_is_esc ? 5'd16 : 5'd8);
        endcase
    end

    wire [4:0] huff_total_len = {1'b0, huff_len} + raw_consume;
    wire [4:0] dec_len        = bypass_mode ? bypass_len_i : huff_total_len;

    wire s2_ready     = !out_valid || out_ready;
    wire s1_ready     = !s1_valid  || s2_ready;
    wire core_has_bit = (bit_cnt >= {2'd0, dec_len}) && (dec_len > 5'd0);
    wire can_decode   = decode_en && active && (elems_rem > {ELEM_CNT_W{1'b0}}) && s1_ready && core_has_bit;
    wire do_refill    = in_valid && in_ready;

    // Parallel refill alignment (depends ONLY on registered bit_cnt, breaks double 96b shift!)
    wire [95:0] refill_aligned  = do_refill ? ({64'd0, in_word} << (7'd64 - bit_cnt)) : 96'd0;
    wire [95:0] buf_with_refill = bit_buf | refill_aligned;
    wire [95:0] next_buf        = can_decode ? (buf_with_refill << dec_len) : buf_with_refill;
    wire [6:0]  next_cnt        = bit_cnt
                                - (can_decode ? {2'd0, dec_len} : 7'd0)
                                + (do_refill  ? 7'd32           : 7'd0);

    // -------------------------------------------------------------------------
    // Stage 2: symlut Lookup + Format-Specific Reconstruction (off Stage-1 path)
    // -------------------------------------------------------------------------
    wire [5:0]  s2_dec_sym  = (s1_sym_idx < 6'd34) ? symlut[s1_sym_idx] : 6'd0;
    wire        s2_is_zero  = (s2_dec_sym == 6'd0);
    wire        s2_is_esc   = (s2_dec_sym == ESCAPE_SYM);
    wire [4:0]  s2_pref5    = s2_dec_sym[4:0] - 5'd1;
    wire [7:0]  s2_bf16_e   = (s2_dec_sym >= 6'd1 && s2_dec_sym <= 6'd32) ? expmap[s2_pref5] : 8'd0;
    wire [7:0]  s2_zpi8_mag = {1'b0, s2_pref5, s1_raw16[14:13]};
    wire [7:0]  s2_zpi8_sd  = s1_raw16[15] ? (~s2_zpi8_mag + 8'd1) : s2_zpi8_mag;

    reg [15:0] s2_recon_elem, s2_bypass_elem;
    always @(*) begin
        case (fmt_sel)
            4'd0, 4'd6: begin
                s2_recon_elem  = {12'd0, s2_dec_sym[3:0]};
                s2_bypass_elem = {12'd0, s1_raw16[15:12]};
            end
            4'd1, 4'd2: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : {10'd0, s1_raw16[15], s2_pref5};
                s2_bypass_elem = {10'd0, s1_raw16[15:10]};
            end
            4'd3, 4'd4, 4'd5: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : {8'd0, s1_raw16[15], s2_pref5, s1_raw16[14:13]};
                s2_bypass_elem = {8'd0, s1_raw16[15:8]};
            end
            4'd7: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : (s2_is_esc ? {8'd0, s1_raw16[15:8]} : {8'd0, s2_zpi8_sd});
                s2_bypass_elem = {8'd0, s1_raw16[15:8]};
            end
            4'd8: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : {6'd0, s1_raw16[15], s2_pref5, s1_raw16[14:11]};
                s2_bypass_elem = {6'd0, s1_raw16[15:6]};
            end
            4'd9: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : {s1_raw16[15], s2_pref5, s1_raw16[14:5]};
                s2_bypass_elem = s1_raw16;
            end
            default: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : (s2_is_esc ? s1_raw16 : {s1_raw16[15], s2_bf16_e, s1_raw16[14:8]});
                s2_bypass_elem = s1_raw16;
            end
        endcase
    end

    wire [15:0] s2_dec_elem = bypass_mode ? s2_bypass_elem : s2_recon_elem;

    // Control registers (async reset)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bit_cnt   <= 7'd0;
            active    <= 1'b0;
            elems_rem <= {ELEM_CNT_W{1'b0}};
            s1_valid  <= 1'b0;
            out_valid <= 1'b0;
        end else if (tile_start) begin
            bit_cnt   <= 7'd0;
            active    <= 1'b1;
            elems_rem <= total_elems;
            s1_valid  <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            bit_cnt <= next_cnt;
            if (decode_en) begin
                if (s2_ready)
                    out_valid <= s1_valid;
                if (can_decode) begin
                    s1_valid  <= 1'b1;
                    elems_rem <= elems_rem - {{(ELEM_CNT_W-1){1'b0}}, 1'b1};
                    if (elems_rem == {{(ELEM_CNT_W-1){1'b0}}, 1'b1}) active <= 1'b0;
                end else if (s2_ready) begin
                    s1_valid <= 1'b0;
                end
            end
        end
    end

    // Datapath registers (intentionally unreset — saves 134 DFFR async-reset pins/way)
    always @(posedge clk) begin
        if (tile_start) begin
            bit_buf <= 96'd0;
        end else begin
            bit_buf <= next_buf;
            if (decode_en) begin
                if (s2_ready && s1_valid)
                    out_elem <= s2_dec_elem;
                if (can_decode) begin
                    s1_sym_idx <= sym_idx;
                    s1_raw16   <= bypass_mode ? bit_buf[95:80] : raw16;
                end
            end
        end
    end
endmodule
