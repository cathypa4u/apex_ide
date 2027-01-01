// =============================================================================
// APEX-GEMM v26: Configurable N x (IN_ROW x DP_LEN x OUT_COL) Systolic DPE Array
//   - Zero TCDM BW Increase: Port A = R*K_blk*ACT_BITS, Port B = C*K_blk*WGT_BITS
//   - 8x(4x32x8) = 16.38 TOPS | 16x(4x32x8) = 32.77 TOPS (W4A8 @ 1 GHz)
//   - Dual-Mode: Prefill Activation-Stationary (Seq Preload) & Decode Act-Broadcast
//   - 1D Systolic Weight Chain (1-cycle register every SYSTOLIC_GRP blocks)
//   - Output Drain-Time Precision Reduction (out_fmt: 0=32b, 1=16b, 2=8b)
// =============================================================================
`timescale 1ns/1ps

module apex_gemm_dpe_array #(
  parameter int unsigned N_BLK        = 16,
  parameter int unsigned IN_ROW       = 4,
  parameter int unsigned DP_LEN       = 32,
  parameter int unsigned OUT_COL      = 8,
  parameter int unsigned ACT_BITS     = 8,
  parameter int unsigned WGT_BITS     = 4,
  parameter int unsigned ACT_STAT_CYC = N_BLK,
  parameter int unsigned SYSTOLIC_GRP = 4,
  parameter int unsigned PORT_A_W     = IN_ROW  * DP_LEN * ACT_BITS,
  parameter int unsigned PORT_B_W     = OUT_COL * DP_LEN * WGT_BITS,
  parameter int unsigned PORT_C_W     = 512,
  parameter int unsigned BLK_SEL_W    = (N_BLK <= 1) ? 1 : $clog2(N_BLK),
  parameter int unsigned PSUM_ADDR_W  = (ACT_STAT_CYC <= 1) ? 1 : $clog2(ACT_STAT_CYC)
)(
  input  logic                        clk_i,
  input  logic                        rst_ni,

  // Dual-Mode Switch: 0 = Prefill/Batched (Seq Preload), 1 = Decode GEMV (Act-Broadcast)
  input  logic                        decode_bcast_en_i,
  input  logic [N_BLK-1:0]            blk_active_mask_i,  // v27 Per-block Clock-Gating mask (e.g., 8'h01 for Decode M<=4)

  // TCDM Port A (Sequential Ping-Pong Preload or Decode Broadcast)
  input  logic                        preload_en_i,
  input  logic [BLK_SEL_W-1:0]        preload_blk_sel_i,
  input  logic [PORT_A_W-1:0]         port_a_data_i,
  input  logic                        bank_swap_i,

  // TCDM Port B / Direct Bypass #1 (1D Systolic Weight + Control Feed)
  input  logic                        compute_en_i,
  input  logic [PORT_B_W-1:0]         port_b_data_i,
  input  logic [7:0]                  scale_exp_a_i,
  input  logic [7:0]                  scale_exp_b_i,
  input  logic                        scale_shift_en_i,
  input  logic [3:0]                  pass_shift_i,
  input  logic [2:0]                  fmt_a_i,
  input  logic [2:0]                  fmt_b_i,
  input  logic [7:0]                  zp_b_i,
  input  logic                        psum_clear_i,
  input  logic                        psum_wr_bank_i,
  input  logic [PSUM_ADDR_W-1:0]      psum_addr_i,

  // Output Drain & Precision Reduction Control
  input  logic                        drain_req_i,
  input  logic                        drain_rd_bank_i,
  input  logic [BLK_SEL_W-1:0]        drain_blk_sel_i,
  input  logic [PSUM_ADDR_W-1:0]      drain_psum_addr_i,
  input  logic [1:0]                  drain_slice_sel_i,  // selects 512b slice when line > PORT_C_W
  input  logic [1:0]                  out_fmt_i,          // 0=32b, 1=16b (BF16/INT16), 2=8b (FP8/INT8)
  input  logic                        direct_vpu_c_en_i,  // 1=Direct Bypass #2 to APEX-VPU

  // TCDM Port C Output & Direct Bypass #2 Output
  output logic                        port_c_valid_o,
  output logic [PORT_C_W-1:0]         port_c_data_o,
  output logic                        vpu_bypass_valid_o,
  output logic [PORT_C_W-1:0]         vpu_bypass_data_o,

  // Performance Counters
  output logic [31:0]                 perf_active_cyc_o,
  output logic [31:0]                 perf_drain_cyc_o,
  output logic [31:0]                 perf_bcast_cyc_o,
  output logic [31:0]                 perf_active_blk_cyc_o,
  output logic [31:0]                 perf_gated_blk_cyc_o
);

  /* verilator no_inline_module */

  localparam int unsigned PSUM_WORDS = IN_ROW * OUT_COL;
  localparam int unsigned NUM_STAGES = (N_BLK + SYSTOLIC_GRP - 1) / SYSTOLIC_GRP;

  // ---------------------------------------------------------------------------
  // 1. 1D Systolic Weight & Control Pipeline (1-cycle hop every SYSTOLIC_GRP blocks)
  //    Ensures fanout <= SYSTOLIC_GRP (default 4) for 1 GHz timing closure
  // ---------------------------------------------------------------------------
  logic [PORT_B_W-1:0]    sys_wgt      [0:NUM_STAGES-1];
  logic                   sys_comp_en  [0:NUM_STAGES-1];
  logic                   sys_clear    [0:NUM_STAGES-1];
  logic                   sys_swap     [0:NUM_STAGES-1];
  logic [PSUM_ADDR_W-1:0] sys_addr     [0:NUM_STAGES-1];
  logic                   sys_bank     [0:NUM_STAGES-1];
  logic [7:0]             sys_scale_a  [0:NUM_STAGES-1];
  logic [7:0]             sys_scale_b  [0:NUM_STAGES-1];
  logic                   sys_scale_en [0:NUM_STAGES-1];
  logic [3:0]             sys_pshift   [0:NUM_STAGES-1];
  logic [2:0]             sys_fmt_a    [0:NUM_STAGES-1];
  logic [2:0]             sys_fmt_b    [0:NUM_STAGES-1];
  logic [7:0]             sys_zp_b     [0:NUM_STAGES-1];
  logic [N_BLK-1:0]       sys_blk_mask [0:NUM_STAGES-1];

  assign sys_wgt[0]      = port_b_data_i;
  assign sys_comp_en[0]  = compute_en_i;
  assign sys_clear[0]    = psum_clear_i;
  assign sys_swap[0]     = bank_swap_i;
  assign sys_addr[0]     = psum_addr_i;
  assign sys_bank[0]     = psum_wr_bank_i;
  assign sys_scale_a[0]  = scale_exp_a_i;
  assign sys_scale_b[0]  = scale_exp_b_i;
  assign sys_scale_en[0] = scale_shift_en_i;
  assign sys_pshift[0]   = pass_shift_i;
  assign sys_fmt_a[0]    = fmt_a_i;
  assign sys_fmt_b[0]    = fmt_b_i;
  assign sys_zp_b[0]     = zp_b_i;
  assign sys_blk_mask[0] = (blk_active_mask_i == '0) ? {N_BLK{1'b1}} : blk_active_mask_i;

  genvar s;
  generate
    for (s = 1; s < NUM_STAGES; s++) begin : gen_sys_pipe
      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          sys_wgt[s]      <= '0;
          sys_comp_en[s]  <= 1'b0;
          sys_clear[s]    <= 1'b0;
          sys_swap[s]     <= 1'b0;
          sys_addr[s]     <= '0;
          sys_bank[s]     <= 1'b0;
          sys_scale_a[s]  <= 8'd127;
          sys_scale_b[s]  <= 8'd127;
          sys_scale_en[s] <= 1'b0;
          sys_pshift[s]   <= 4'd0;
          sys_fmt_a[s]    <= 3'd0;
          sys_fmt_b[s]    <= 3'd1;
          sys_zp_b[s]     <= 8'd0;
          sys_blk_mask[s] <= {N_BLK{1'b1}};
        end else begin
          sys_wgt[s]      <= sys_wgt[s-1];
          sys_comp_en[s]  <= sys_comp_en[s-1];
          sys_clear[s]    <= sys_clear[s-1];
          sys_swap[s]     <= sys_swap[s-1];
          sys_addr[s]     <= sys_addr[s-1];
          sys_bank[s]     <= sys_bank[s-1];
          sys_scale_a[s]  <= sys_scale_a[s-1];
          sys_scale_b[s]  <= sys_scale_b[s-1];
          sys_scale_en[s] <= sys_scale_en[s-1];
          sys_pshift[s]   <= sys_pshift[s-1];
          sys_fmt_a[s]    <= sys_fmt_a[s-1];
          sys_fmt_b[s]    <= sys_fmt_b[s-1];
          sys_zp_b[s]     <= sys_zp_b[s-1];
          sys_blk_mask[s] <= sys_blk_mask[s-1];
        end
      end
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // 2. N_BLK Configurable Block DPE Instances
  // ---------------------------------------------------------------------------
  logic [PSUM_WORDS*32-1:0] blk_drain_data  [0:N_BLK-1];
  logic                     blk_drain_valid [0:N_BLK-1];

  genvar b;
  generate
    for (b = 0; b < N_BLK; b++) begin : gen_dpe_blk
      localparam int unsigned STG = b / SYSTOLIC_GRP;

      logic blk_preload_en;
      assign blk_preload_en = preload_en_i && (decode_bcast_en_i || (preload_blk_sel_i == BLK_SEL_W'(b)));

      logic blk_drain_req;
      assign blk_drain_req = drain_req_i && (drain_blk_sel_i == BLK_SEL_W'(b));

      apex_blk_dpe_unit #(
        .IN_ROW       (IN_ROW),
        .DP_LEN       (DP_LEN),
        .OUT_COL      (OUT_COL),
        .ACT_BITS     (ACT_BITS),
        .WGT_BITS     (WGT_BITS),
        .ACT_STAT_CYC (ACT_STAT_CYC),
        .PORT_A_W     (PORT_A_W),
        .PORT_B_W     (PORT_B_W),
        .PSUM_ADDR_W  (PSUM_ADDR_W),
        .PSUM_WORDS   (PSUM_WORDS)
      ) u_dpe_blk (
        .clk_i            (clk_i),
        .rst_ni           (rst_ni),
        .blk_en_i         (sys_blk_mask[STG][b]),
        .fmt_a_i          (sys_fmt_a[STG]),
        .fmt_b_i          (sys_fmt_b[STG]),
        .zp_b_i           (sys_zp_b[STG]),
        .preload_en_i     (blk_preload_en),
        .preload_data_i   (port_a_data_i),
        .bank_swap_i      (sys_swap[STG]),
        .compute_en_i     (sys_comp_en[STG]),
        .weight_data_i    (sys_wgt[STG]),
        .scale_exp_a_i    (sys_scale_a[STG]),
        .scale_exp_b_i    (sys_scale_b[STG]),
        .scale_shift_en_i (sys_scale_en[STG]),
        .pass_shift_i     (sys_pshift[STG]),
        .psum_clear_i     (sys_clear[STG]),
        .psum_wr_bank_i   (sys_bank[STG]),
        .psum_addr_i      (sys_addr[STG]),
        .drain_rd_en_i    (blk_drain_req),
        .drain_rd_bank_i  (drain_rd_bank_i),
        .drain_rd_addr_i  (drain_psum_addr_i),
        .drain_rd_data_o  (blk_drain_data[b]),
        .drain_rd_valid_o (blk_drain_valid[b])
      );
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // 3. Output Drain-Time Precision Reduction & Config-Driven C-Packer
  // ---------------------------------------------------------------------------
  logic [BLK_SEL_W-1:0] drain_blk_d1_q;
  logic [1:0]           drain_slice_d1_q;
  logic [1:0]           out_fmt_d1_q;
  logic                 direct_vpu_d1_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      drain_blk_d1_q   <= '0;
      drain_slice_d1_q <= 2'd0;
      out_fmt_d1_q     <= 2'd0;
      direct_vpu_d1_q  <= 1'b0;
    end else begin
      drain_blk_d1_q   <= drain_blk_sel_i;
      drain_slice_d1_q <= drain_slice_sel_i;
      out_fmt_d1_q     <= out_fmt_i;
      direct_vpu_d1_q  <= direct_vpu_c_en_i;
    end
  end

  logic [PSUM_WORDS*32-1:0] sel_raw_line;
  logic                     sel_raw_valid;
  logic [PORT_C_W-1:0]      packed_c_line;

  assign sel_raw_line  = blk_drain_data[drain_blk_d1_q];
  assign sel_raw_valid = blk_drain_valid[drain_blk_d1_q];

  // Clamp/Pack helper: 0=32b raw slice, 1=16b saturating (BF16/INT16), 2=8b saturating (FP8/INT8)
  always_comb begin
    int src_idx;
    logic signed [31:0] v32;
    logic signed [15:0] v16;
    logic signed [7:0]  v8;
    packed_c_line = '0;
    src_idx = 0;
    v32     = 32'sd0;
    v16     = 16'sd0;
    v8      = 8'sd0;
    if (out_fmt_d1_q == 2'd0) begin
      for (int w = 0; w < PORT_C_W / 32; w++) begin
        src_idx = {30'd0, drain_slice_d1_q} * (PORT_C_W / 32) + w;
        if (src_idx < PSUM_WORDS) begin
          packed_c_line[w*32 +: 32] = sel_raw_line[src_idx*32 +: 32];
        end
      end
    end else if (out_fmt_d1_q == 2'd1) begin
      for (int w = 0; w < PORT_C_W / 16; w++) begin
        src_idx = {30'd0, drain_slice_d1_q} * (PORT_C_W / 16) + w;
        if (src_idx < PSUM_WORDS) begin
          v32 = $signed(sel_raw_line[src_idx*32 +: 32]);
          if (v32 > 32'sd32767)       v16 = 16'sd32767;
          else if (v32 < -32'sd32768) v16 = -16'sd32768;
          else                        v16 = v32[15:0];
          packed_c_line[w*16 +: 16] = v16;
        end
      end
    end else begin
      for (int w = 0; w < PORT_C_W / 8; w++) begin
        src_idx = {30'd0, drain_slice_d1_q} * (PORT_C_W / 8) + w;
        if (src_idx < PSUM_WORDS) begin
          v32 = $signed(sel_raw_line[src_idx*32 +: 32]);
          if (v32 > 32'sd127)       v8 = 8'sd127;
          else if (v32 < -32'sd128) v8 = -8'sd128;
          else                      v8 = v32[7:0];
          packed_c_line[w*8 +: 8] = v8;
        end
      end
    end
  end

  assign port_c_valid_o     = sel_raw_valid && !direct_vpu_d1_q;
  assign port_c_data_o      = packed_c_line;
  assign vpu_bypass_valid_o = sel_raw_valid && direct_vpu_d1_q;
  assign vpu_bypass_data_o  = packed_c_line;

  // ---------------------------------------------------------------------------
  // 4. Performance Counters
  // ---------------------------------------------------------------------------
  localparam logic [31:0] N_BLK_U32 = N_BLK;
  logic [31:0] act_blk_cnt;
  always_comb begin
    act_blk_cnt = 32'd0;
    for (int bi = 0; bi < N_BLK; bi++) begin
      act_blk_cnt = act_blk_cnt + {31'd0, sys_blk_mask[0][bi]};
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      perf_active_cyc_o     <= 32'd0;
      perf_drain_cyc_o      <= 32'd0;
      perf_bcast_cyc_o      <= 32'd0;
      perf_active_blk_cyc_o <= 32'd0;
      perf_gated_blk_cyc_o  <= 32'd0;
    end else begin
      if (compute_en_i)                      perf_active_cyc_o <= perf_active_cyc_o + 32'd1;
      if (sel_raw_valid)                     perf_drain_cyc_o  <= perf_drain_cyc_o + 32'd1;
      if (preload_en_i && decode_bcast_en_i) perf_bcast_cyc_o  <= perf_bcast_cyc_o + 32'd1;
      if (compute_en_i) begin
        perf_active_blk_cyc_o <= perf_active_blk_cyc_o + act_blk_cnt;
        perf_gated_blk_cyc_o  <= perf_gated_blk_cyc_o  + (N_BLK_U32 - act_blk_cnt);
      end
    end
  end

endmodule
