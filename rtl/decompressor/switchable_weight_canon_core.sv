// ============================================================================
// Module: switchable_weight_canon_core (v4 — 1 GHz 2-Stage Pipeline, Lockstep-Free)
//   Stage 1: 10-bit Canonical Huffman Length Decode + 96-bit BitBuf Shift/Refill
//   Stage 2: Format-Specific Reconstruction (expmap / zpi8_sd / bypass mux)
//   Breaks combinational feedback to axi_dma_rr_fetcher (ready_to_dec = 1'b1).
// ============================================================================
`timescale 1ns/1ps

module switchable_weight_canon_core #(
    parameter PIPE_STAGE_RECON = 1
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [109:0] cfg_limits_flat,
    input  wire [99:0]  cfg_fcodes_flat,
    input  wire [59:0]  cfg_fsyms_flat,
    input  wire [203:0] cfg_symlut_flat,
    input  wire [255:0] cfg_expmap_flat,
    input  wire         tile_start,
    input  wire [3:0]   fmt_sel,
    input  wire         bypass_mode,
    input  wire [15:0]  total_elems,
    input  wire         decode_en,
    output wire         ready_to_dec,
    input  wire         in_valid,
    output wire         in_ready,
    input  wire [31:0]  in_word,
    output reg          out_valid,
    input  wire         out_ready,
    output reg  [15:0]  out_elem,
    output wire         tile_done
);
    localparam [5:0] ESCAPE_SYM = 6'd33;
    reg [95:0] bit_buf;
    reg [6:0]  bit_cnt;   // 0..96
    reg        active;
    reg [3:0]  fmt_r;
    reg        bypass_r;
    reg [15:0] elems_rem;

    // Stage 1 -> Stage 2 Pipeline Registers
    reg        s1_valid;
    reg [5:0]  s1_dec_sym;
    reg [15:0] s1_raw16;
    reg [15:0] s1_byp_raw16;
    reg [3:0]  s1_fmt;
    reg        s1_bypass;

    // Purely registered request & lockstep-free ready_to_dec
    assign in_ready     = active && (bit_cnt <= 7'd64);
    assign ready_to_dec = 1'b1;
    assign tile_done    = !active && !s1_valid && !out_valid;

    wire [10:0] lim    [0:9];
    wire [9:0]  fcode  [0:9];
    wire [5:0]  fsym   [0:9];
    wire [5:0]  symlut [0:33];
    wire [7:0]  expmap [0:31];

    genvar g;
    generate
        for (g = 0; g < 10; g = g + 1) begin : gen_cfg10
            assign lim[g]   = cfg_limits_flat[g*11 +: 11];
            assign fcode[g] = cfg_fcodes_flat[g*10 +: 10];
            assign fsym[g]  = cfg_fsyms_flat[g*6   +: 6];
        end
        for (g = 0; g < 34; g = g + 1) begin : gen_symlut
            assign symlut[g] = cfg_symlut_flat[g*6 +: 6];
        end
        for (g = 0; g < 32; g = g + 1) begin : gen_expmap
            assign expmap[g] = cfg_expmap_flat[g*8 +: 8];
        end
    endgenerate

    // -------------------------------------------------------------------------
    // Stage 1: Canonical Huffman Prefix Match & Bit Consumption Length
    // -------------------------------------------------------------------------
    wire [9:0]  window     = bit_buf[95:86];
    wire [10:0] window_ext = {1'b0, window};
    reg [3:0] huff_len;
    reg [9:0] shifted_win, sel_fcode;
    reg [5:0] sel_fsym;

    always @(*) begin
        if (window_ext < lim[0]) begin
            huff_len = 4'd1; shifted_win = {9'd0, window[9:9]}; sel_fcode = fcode[0]; sel_fsym = fsym[0];
        end else if (window_ext < lim[1]) begin
            huff_len = 4'd2; shifted_win = {8'd0, window[9:8]}; sel_fcode = fcode[1]; sel_fsym = fsym[1];
        end else if (window_ext < lim[2]) begin
            huff_len = 4'd3; shifted_win = {7'd0, window[9:7]}; sel_fcode = fcode[2]; sel_fsym = fsym[2];
        end else if (window_ext < lim[3]) begin
            huff_len = 4'd4; shifted_win = {6'd0, window[9:6]}; sel_fcode = fcode[3]; sel_fsym = fsym[3];
        end else if (window_ext < lim[4]) begin
            huff_len = 4'd5; shifted_win = {5'd0, window[9:5]}; sel_fcode = fcode[4]; sel_fsym = fsym[4];
        end else if (window_ext < lim[5]) begin
            huff_len = 4'd6; shifted_win = {4'd0, window[9:4]}; sel_fcode = fcode[5]; sel_fsym = fsym[5];
        end else if (window_ext < lim[6]) begin
            huff_len = 4'd7; shifted_win = {3'd0, window[9:3]}; sel_fcode = fcode[6]; sel_fsym = fsym[6];
        end else if (window_ext < lim[7]) begin
            huff_len = 4'd8; shifted_win = {2'd0, window[9:2]}; sel_fcode = fcode[7]; sel_fsym = fsym[7];
        end else if (window_ext < lim[8]) begin
            huff_len = 4'd9; shifted_win = {1'd0, window[9:1]}; sel_fcode = fcode[8]; sel_fsym = fsym[8];
        end else begin
            huff_len = 4'd10; shifted_win = window;             sel_fcode = fcode[9]; sel_fsym = fsym[9];
        end
    end

    wire [9:0]  code_diff      = shifted_win - sel_fcode;
    wire [5:0]  sym_idx        = sel_fsym + code_diff[5:0];
    wire [5:0]  dec_sym        = (sym_idx < 6'd34) ? symlut[sym_idx] : 6'd0;
    wire [95:0] after_huff_buf = bit_buf << huff_len;
    wire [15:0] raw16          = after_huff_buf[95:80];
    wire        s1_is_zero     = (dec_sym == 6'd0);
    wire        s1_is_esc      = (dec_sym == ESCAPE_SYM);

    reg [4:0] raw_consume, bypass_len;
    always @(*) begin
        raw_consume = 5'd0; bypass_len = 5'd8;
        case (fmt_r)
            4'd0, 4'd6:       begin raw_consume = 5'd0; bypass_len = 5'd4; end
            4'd1, 4'd2:       begin raw_consume = s1_is_zero ? 5'd0 : 5'd1; bypass_len = 5'd6; end
            4'd3, 4'd4, 4'd5: begin raw_consume = s1_is_zero ? 5'd0 : 5'd3; bypass_len = 5'd8; end
            4'd7:             begin raw_consume = s1_is_zero ? 5'd0 : (s1_is_esc ? 5'd8 : 5'd3); bypass_len = 5'd8; end
            4'd8:             begin raw_consume = s1_is_zero ? 5'd0 : 5'd5; bypass_len = 5'd10; end
            4'd9:             begin raw_consume = s1_is_zero ? 5'd0 : 5'd11; bypass_len = 5'd16; end
            default:          begin raw_consume = s1_is_zero ? 5'd0 : (s1_is_esc ? 5'd16 : 5'd8); bypass_len = 5'd16; end
        endcase
    end

    wire [4:0] huff_total_len = {1'b0, huff_len} + raw_consume;
    wire [4:0] dec_len        = bypass_r ? bypass_len : huff_total_len;

    wire s2_ready     = !out_valid || out_ready;
    wire s1_ready     = !s1_valid  || s2_ready;
    wire core_has_bit = (bit_cnt >= {2'd0, dec_len}) && (dec_len > 5'd0);
    wire can_decode   = decode_en && active && (elems_rem > 16'd0) && s1_ready && core_has_bit;
    wire do_refill    = in_valid && in_ready;

    reg [95:0] next_buf;
    reg [6:0]  next_cnt;
    always @(*) begin
        next_buf = bit_buf;
        next_cnt = bit_cnt;
        if (can_decode) begin
            next_buf = next_buf << dec_len;
            next_cnt = next_cnt - {2'd0, dec_len};
        end
        if (do_refill) begin
            next_buf = next_buf | ({64'd0, in_word} << (7'd64 - next_cnt));
            next_cnt = next_cnt + 7'd32;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 2: Format-Specific Reconstruction (expmap / ZP-INT8 / Bypass)
    // -------------------------------------------------------------------------
    wire        s2_is_zero  = (s1_dec_sym == 6'd0);
    wire        s2_is_esc   = (s1_dec_sym == ESCAPE_SYM);
    wire [4:0]  s2_pref5    = s1_dec_sym[4:0] - 5'd1;
    wire [7:0]  s2_bf16_e   = (s1_dec_sym >= 6'd1 && s1_dec_sym <= 6'd32) ? expmap[s2_pref5] : 8'd0;
    wire [7:0]  s2_zpi8_mag = {1'b0, s2_pref5, s1_raw16[14:13]};
    wire [7:0]  s2_zpi8_sd  = s1_raw16[15] ? (~s2_zpi8_mag + 8'd1) : s2_zpi8_mag;

    reg [15:0] s2_recon_elem, s2_bypass_elem;
    always @(*) begin
        s2_recon_elem  = 16'd0;
        s2_bypass_elem = 16'd0;
        case (s1_fmt)
            4'd0, 4'd6: begin
                s2_recon_elem  = {12'd0, s1_dec_sym[3:0]};
                s2_bypass_elem = {12'd0, s1_byp_raw16[15:12]};
            end
            4'd1, 4'd2: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : {10'd0, s1_raw16[15], s2_pref5};
                s2_bypass_elem = {10'd0, s1_byp_raw16[15:10]};
            end
            4'd3, 4'd4, 4'd5: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : {8'd0, s1_raw16[15], s2_pref5, s1_raw16[14:13]};
                s2_bypass_elem = {8'd0, s1_byp_raw16[15:8]};
            end
            4'd7: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : (s2_is_esc ? {8'd0, s1_raw16[15:8]} : {8'd0, s2_zpi8_sd});
                s2_bypass_elem = {8'd0, s1_byp_raw16[15:8]};
            end
            4'd8: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : {6'd0, s1_raw16[15], s2_pref5, s1_raw16[14:11]};
                s2_bypass_elem = {6'd0, s1_byp_raw16[15:6]};
            end
            4'd9: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : {s1_raw16[15], s2_pref5, s1_raw16[14:5]};
                s2_bypass_elem = s1_byp_raw16;
            end
            default: begin
                s2_recon_elem  = s2_is_zero ? 16'd0 : (s2_is_esc ? s1_raw16 : {s1_raw16[15], s2_bf16_e, s1_raw16[14:8]});
                s2_bypass_elem = s1_byp_raw16;
            end
        endcase
    end

    wire [15:0] s2_dec_elem = s1_bypass ? s2_bypass_elem : s2_recon_elem;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bit_buf <= 96'd0; bit_cnt <= 7'd0; active <= 1'b0;
            fmt_r <= 4'd0; bypass_r <= 1'b0; elems_rem <= 16'd0;
            s1_valid <= 1'b0; s1_dec_sym <= 6'd0; s1_raw16 <= 16'd0;
            s1_byp_raw16 <= 16'd0; s1_fmt <= 4'd0; s1_bypass <= 1'b0;
            out_valid <= 1'b0; out_elem <= 16'd0;
        end else if (tile_start) begin
            bit_buf <= 96'd0; bit_cnt <= 7'd0; active <= 1'b1;
            fmt_r <= fmt_sel; bypass_r <= bypass_mode; elems_rem <= total_elems;
            s1_valid <= 1'b0; s1_dec_sym <= 6'd0; s1_raw16 <= 16'd0;
            s1_byp_raw16 <= 16'd0; s1_fmt <= fmt_sel; s1_bypass <= bypass_mode;
            out_valid <= 1'b0; out_elem <= 16'd0;
        end else begin
            bit_buf <= next_buf;
            bit_cnt <= next_cnt;

            if (decode_en) begin
                // Stage 2 -> Output register
                if (s2_ready) begin
                    out_valid <= s1_valid;
                    if (s1_valid) out_elem <= s2_dec_elem;
                end

                // Stage 1 -> Stage 2 register
                if (can_decode) begin
                    s1_valid     <= 1'b1;
                    s1_dec_sym   <= dec_sym;
                    s1_raw16     <= raw16;
                    s1_byp_raw16 <= bit_buf[95:80];
                    s1_fmt       <= fmt_r;
                    s1_bypass    <= bypass_r;
                    elems_rem    <= elems_rem - 16'd1;
                    if (elems_rem == 16'd1) active <= 1'b0;
                end else if (s2_ready) begin
                    s1_valid <= 1'b0;
                end
            end
        end
    end
endmodule
