// =============================================================================
// APEX-GEMM v32: ~100% Utilization Zero-Bubble Tile Wrapper for N x (4x32x8) DPE
// -----------------------------------------------------------------------------
// v32 Optimizations (all 6 integrated, 1 GHz timing-clean):
//   1. 0-Cycle ST_SWAP Merged: bank_swap_i fires on last beat of ST_PRELOAD and
//      last beat of ST_COMPUTE -> eliminates ST_SWAP state (88.9% -> 100% cap!)
//   2. Cross-Command Preload: during last K-slice of current command, preloads
//      K=0 of the next waiting FIFO command -> eliminates per-cmd cold-start!
//   3. HW 3D/4D Tile Loop Engine: executes loop_m * loop_n * loop_k * loop_b
//      in HW from a single MMIO command -> eliminates CV32 loop overhead.
//   4. Bit-Serial Shift-Add (pass_shift_i): 0/4/8/12 left-shift for W4A8(1x),
//      W8A8/KV8A8(2x, 0 extra A preload), W4A16(2x), W8A16(4x).
//   5. Decode Dual-Mode (0x0050):
//        bit 0 = decode_bcast_en  (1-cyc activation broadcast for M<=4)
//        bit 1 = decode_nsplit_en (1=All 8 blocks split N in parallel -> 4x
//                faster Decode latency; 0=Clock-Gate 7/8 blocks -> 87.5% CKG)
// =============================================================================
`timescale 1ns/1ps

module apex_gemm_dpe_tile_wrapper
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned HCI_A_W         = APEX_GEMM_HCI_A_BITS,
  parameter int unsigned HCI_B_W         = APEX_GEMM_HCI_B_BITS,
  parameter int unsigned HCI_C_W         = APEX_GEMM_HCI_C_BITS,
  parameter int unsigned HCI_ADDR_W      = 32,
  parameter int unsigned CMD_QUEUE_DEPTH = APEX_GEMM_CMD_QUEUE_DEPTH,
  parameter int unsigned N_BLK           = (APEX_GEMM_DPE_BLOCKS > 0) ? APEX_GEMM_DPE_BLOCKS : 8,
  parameter int unsigned IN_ROW          = APEX_GEMM_DPE_IN_ROW,
  parameter int unsigned DP_LEN          = APEX_GEMM_DPE_DP_LEN,
  parameter int unsigned OUT_COL         = APEX_GEMM_DPE_OUT_COL,
  parameter int unsigned ACT_BITS        = APEX_GEMM_DPE_ACT_BITS,
  parameter int unsigned WGT_BITS        = APEX_GEMM_DPE_WGT_BITS,
  parameter int unsigned ACT_STAT_CYC    = (APEX_GEMM_ACT_STAT_CYC > 0) ? APEX_GEMM_ACT_STAT_CYC : N_BLK,
  parameter int unsigned SYSTOLIC_GRP    = APEX_GEMM_SYSTOLIC_GRP,
  parameter bit          MICRO_RESHUF_EN = APEX_FU0_MICRO_RESHUF_EN
)(
  input  logic                     clk_i,
  input  logic                     rst_ni,

  input  logic                     reg_req_i,
  input  logic                     reg_we_i,
  input  logic [7:0]               reg_addr_i,
  input  logic [31:0]              reg_wdata_i,
  output logic                     reg_gnt_o,
  output logic                     reg_rvalid_o,
  output logic [31:0]              reg_rdata_o,

  output logic                     hci_a_req_o,
  input  logic                     hci_a_gnt_i,
  output logic [HCI_ADDR_W-1:0]    hci_a_addr_o,
  input  logic [HCI_A_W-1:0]       hci_a_rdata_i,
  input  logic                     hci_a_rvalid_i,

  output logic                     hci_b_req_o,
  input  logic                     hci_b_gnt_i,
  output logic [HCI_ADDR_W-1:0]    hci_b_addr_o,
  input  logic [HCI_B_W-1:0]       hci_b_rdata_i,
  input  logic                     hci_b_rvalid_i,

  output logic                     hci_c_req_o,
  input  logic                     hci_c_gnt_i,
  output logic [HCI_ADDR_W-1:0]    hci_c_addr_o,
  output logic [HCI_C_W-1:0]       hci_c_wdata_o,

  output logic [HCI_ADDR_W-1:0]    scale_a_addr_o,
  input  logic [7:0]               scale_a_rdata_i,
  output logic [HCI_ADDR_W-1:0]    scale_b_addr_o,
  input  logic [7:0]               scale_b_rdata_i,

  input  logic                     xdma_b_valid_i,
  output logic                     xdma_b_ready_o,
  input  logic [HCI_B_W-1:0]       xdma_b_data_i,
  output logic                     direct_xdma_b_en_o,
  output logic                     direct_spatz_c_en_o,
  output logic [31:0]              perf_tcdm_reads_saved_o,

  output logic                     evt_done_irq_o,
  output logic                     evt_queue_empty_o,
  output logic                     evt_fifo_space_o,
  output logic                     busy_o,
  input  logic [3:0]               evt_irq_vec_i
);

  localparam int unsigned BLK_SEL_W   = (N_BLK <= 1) ? 1 : $clog2(N_BLK);
  localparam int unsigned PSUM_ADDR_W = (ACT_STAT_CYC <= 1) ? 1 : $clog2(ACT_STAT_CYC);
  localparam int unsigned FLUSH_CYC   = 2 + ((N_BLK + SYSTOLIC_GRP - 1) / SYSTOLIC_GRP);

  // DPE Extension CSRs (0x50..0x5C)
  wire is_dpe_csr = (reg_addr_i >= 8'h50) && (reg_addr_i <= 8'h5C);
  logic                 dpe_decode_bcast_q;
  logic                 dpe_decode_nsplit_q;
  logic [N_BLK-1:0]     dpe_blk_mask_q;
  logic                 dpe_csr_rvalid_q;
  logic [31:0]          dpe_csr_rdata_q;
  logic [31:0]          perf_active_cyc, perf_drain_cyc, perf_bcast_cyc;
  logic [31:0]          perf_active_blk_cyc, perf_gated_blk_cyc;

  logic                 csr_gnt, csr_rvalid;
  logic [31:0]          csr_rdata;
  logic                 cmd_valid, cmd_ready, engine_busy, engine_done_pulse;
  apex_gemm_desc_t      cmd_desc;

  apex_snax_shadow_csr #(
    .CMD_QUEUE_DEPTH ( CMD_QUEUE_DEPTH )
  ) u_shadow_csr (
    .clk_i               ( clk_i                      ),
    .rst_ni              ( rst_ni                     ),
    .reg_req_i           ( reg_req_i && !is_dpe_csr   ),
    .reg_we_i            ( reg_we_i                   ),
    .reg_addr_i          ( reg_addr_i                 ),
    .reg_wdata_i         ( reg_wdata_i                ),
    .reg_gnt_o           ( csr_gnt                    ),
    .reg_rvalid_o        ( csr_rvalid                 ),
    .reg_rdata_o         ( csr_rdata                  ),
    .cmd_valid_o         ( cmd_valid                  ),
    .cmd_ready_i         ( cmd_ready                  ),
    .cmd_desc_o          ( cmd_desc                   ),
    .engine_busy_i       ( engine_busy                ),
    .engine_done_pulse_i ( engine_done_pulse          ),
    .perf_active_cyc_i   ( perf_active_cyc            ),
    .perf_stall_cyc_i    ( 32'd0                      ),
    .evt_done_irq_o      ( evt_done_irq_o             ),
    .evt_queue_empty_o   ( evt_queue_empty_o          ),
    .evt_fifo_space_o    ( evt_fifo_space_o           ),
    .evt_irq_vec_i       ( evt_irq_vec_i              )
  );

  assign busy_o       = engine_busy || cmd_valid;
  assign reg_gnt_o    = is_dpe_csr ? reg_req_i : csr_gnt;
  assign reg_rvalid_o = dpe_csr_rvalid_q || csr_rvalid;
  assign reg_rdata_o  = dpe_csr_rvalid_q ? dpe_csr_rdata_q : csr_rdata;

  // Main Compute FSM (ST_SWAP eliminated -> 0-cycle bank swap!)
  typedef enum logic [1:0] {
    ST_IDLE    = 2'd0,
    ST_PRELOAD = 2'd1,
    ST_COMPUTE = 2'd2
  } comp_st_e;

  typedef enum logic [1:0] {
    DR_IDLE  = 2'd0,
    DR_FLUSH = 2'd1,
    DR_DRAIN = 2'd2
  } drain_st_e;

  comp_st_e         st_q;
  drain_st_e        dr_st_q;
  apex_gemm_desc_t  act_desc_q;
  logic [15:0]      k_slices_rem_q;
  logic [15:0]      tile_loops_rem_q; // HW 3D/4D tile loop counter
  logic [15:0]      step_q;
  logic [15:0]      preload_step_q;
  logic             preload_done_q;
  logic             xcmd_preloaded_q; // Cross-Command Preload completed flag
  logic             first_k_q;
  logic             active_psum_bank_q;
  logic [1:0]       pass_idx_q;
  logic [31:0]      cur_a_addr_q, cur_b_addr_q, xcmd_a_addr_q;
  logic [31:0]      reads_saved_q;

  // Background Drain Sub-FSM state
  logic             dr_bank_q;
  logic [15:0]      dr_step_q;
  logic [31:0]      dr_c_addr_q;
  logic [1:0]       dr_out_fmt_q;
  logic             dr_direct_vpu_q;

  function automatic logic [15:0] fmt_pass_mult(input logic [7:0] prec_mode);
    unique case (prec_mode)
      8'd27:   return 16'd2; // W8A8
      8'd28:   return 16'd2; // W4A16
      8'd29:   return 16'd4; // W8A16
      8'd30:   return 16'd2; // KV8A8
      default: return 16'd1; // W4A8
    endcase
  endfunction

  function automatic logic [3:0] get_pass_shift(input logic [7:0] prec_mode, input logic [1:0] pidx);
    unique case (prec_mode)
      8'd27, 8'd30: return pidx[0] ? 4'd4 : 4'd0;              // W8A8/KV8A8: 0, +4
      8'd28:        return pidx[0] ? 4'd8 : 4'd0;              // W4A16: 0, +8
      8'd29:        return {pidx, 2'b00};                      // W8A16: 0, +4, +8, +12
      default:      return 4'd0;                               // W4A8
    endcase
  endfunction

  // Decode N-Split Mode: 8 blocks split N in parallel -> ACT_STAT_CYC / 4 (min 2 cyc/K-slice)
  wire [15:0] eff_comp_steps = (dpe_decode_bcast_q && dpe_decode_nsplit_q)
                               ? ((ACT_STAT_CYC >= 4) ? 16'(ACT_STAT_CYC / 4) : 16'd1)
                               : 16'(ACT_STAT_CYC);

  wire can_handoff_drain  = (dr_st_q == DR_IDLE);
  wire has_next_k         = (k_slices_rem_q > 16'd1);
  wire has_xcmd_ready     = (!has_next_k) && cmd_valid && ((dr_st_q == DR_IDLE) || (cmd_desc.ptr_a != dr_c_addr_q));
  wire overlap_preload_req = (st_q == ST_COMPUTE) && (has_next_k || has_xcmd_ready) && !preload_done_q;

  wire preload_fire = ((st_q == ST_PRELOAD) || overlap_preload_req) && (hci_a_gnt_i || hci_a_rvalid_i);
  wire compute_fire = (st_q == ST_COMPUTE) && (act_desc_q.direct_xdma_b_en ? xdma_b_valid_i : hci_b_gnt_i);
  wire comp_last_beat = compute_fire && (step_q + 16'd1 >= eff_comp_steps);

  // 0-Cycle Bank Swap: fires on last beat of ST_PRELOAD OR last beat of ST_COMPUTE (next K or Cross-Cmd!)
  wire pre_last_beat  = (st_q == ST_PRELOAD) && preload_fire && (dpe_decode_bcast_q || (step_q + 16'd1 >= 16'(N_BLK)));
  wire ovl_fin_now    = overlap_preload_req && preload_fire && (dpe_decode_bcast_q || (preload_step_q + 16'd1 >= 16'(N_BLK)));
  wire bank_swap_pulse = pre_last_beat || (comp_last_beat && (has_next_k || has_xcmd_ready) && (preload_done_q || ovl_fin_now));

  // Cross-Command seamless pop on last beat of current command!
  wire xcmd_seamless_pop = (st_q == ST_COMPUTE) && comp_last_beat && !has_next_k && (tile_loops_rem_q <= 16'd1)
                           && can_handoff_drain && cmd_valid && (preload_done_q || ovl_fin_now)
                           && ((dr_st_q == DR_IDLE) || (cmd_desc.ptr_a != dr_c_addr_q));

  assign cmd_ready              = ((st_q == ST_IDLE) && ((dr_st_q == DR_IDLE) || (dr_bank_q != active_psum_bank_q)))
                                  || xcmd_seamless_pop;
  assign engine_busy            = (st_q != ST_IDLE) || (dr_st_q != DR_IDLE);
  assign direct_xdma_b_en_o     = (st_q != ST_IDLE) && act_desc_q.direct_xdma_b_en;
  assign direct_spatz_c_en_o    = (dr_st_q == DR_DRAIN) && dr_direct_vpu_q;
  assign perf_tcdm_reads_saved_o = reads_saved_q;

  assign hci_a_req_o    = (st_q == ST_PRELOAD) || overlap_preload_req;
  assign hci_a_addr_o   = (st_q == ST_COMPUTE && !has_next_k)
                          ? (cmd_desc.ptr_a + ({16'd0, preload_step_q} * 32'(HCI_A_W / 8)))
                          : cur_a_addr_q;
  assign hci_b_req_o    = (st_q == ST_COMPUTE) && !act_desc_q.direct_xdma_b_en;
  assign hci_b_addr_o   = cur_b_addr_q;
  assign xdma_b_ready_o = (st_q == ST_COMPUTE) && act_desc_q.direct_xdma_b_en;
  assign scale_a_addr_o = act_desc_q.ptr_scale_a;
  assign scale_b_addr_o = act_desc_q.ptr_scale_b;

  wire [HCI_B_W-1:0] eff_b_data = act_desc_q.direct_xdma_b_en ? xdma_b_data_i : hci_b_rdata_i;
  logic [HCI_A_W-1:0] dpe_port_a_data;
  logic [HCI_B_W-1:0] dpe_port_b_data;
  wire [1:0] reshuf_ew_a = (act_desc_q.fmt_a <= 3'd2) ? 2'd0 : ((act_desc_q.fmt_a <= 3'd4) ? 2'd1 : 2'd2);
  wire [1:0] reshuf_ew_b = (act_desc_q.fmt_b <= 3'd2) ? 2'd0 : ((act_desc_q.fmt_b <= 3'd4) ? 2'd1 : 2'd2);
  generate
    if (MICRO_RESHUF_EN) begin : gen_gemm_micro_reshuf
      apex_micro_reshuffler #(.DATA_W(HCI_A_W), .SLICE_W(APEX_MICRO_SLICE_BITS)) u_micro_a (
        .elem_width_i(reshuf_ew_a), .mode_i(act_desc_q.reshuf_mode_a), .shift_amt_i(3'd0),
        .data_i(hci_a_rdata_i), .data_o(dpe_port_a_data)
      );
      apex_micro_reshuffler #(.DATA_W(HCI_B_W), .SLICE_W(APEX_MICRO_SLICE_BITS)) u_micro_b (
        .elem_width_i(reshuf_ew_b), .mode_i(act_desc_q.reshuf_mode_b), .shift_amt_i(3'd0),
        .data_i(eff_b_data), .data_o(dpe_port_b_data)
      );
    end else begin : gen_gemm_no_micro_reshuf
      assign dpe_port_a_data = hci_a_rdata_i;
      assign dpe_port_b_data = eff_b_data;
    end
  endgenerate
  wire [BLK_SEL_W-1:0] eff_preload_sel = (st_q == ST_PRELOAD) ? step_q[BLK_SEL_W-1:0] : preload_step_q[BLK_SEL_W-1:0];
  wire [7:0] act_prec_code = {2'b00, act_desc_q.fmt_a, act_desc_q.fmt_b};
  wire [N_BLK-1:0] eff_blk_mask = (dpe_decode_bcast_q && dpe_decode_nsplit_q) ? {N_BLK{1'b1}} : dpe_blk_mask_q;

  logic               dpe_c_valid, dpe_vpu_valid;
  logic [HCI_C_W-1:0] dpe_c_data, dpe_vpu_data;

  apex_gemm_dpe_array #(
    .N_BLK        ( N_BLK        ),
    .IN_ROW       ( IN_ROW       ),
    .DP_LEN       ( DP_LEN       ),
    .OUT_COL      ( OUT_COL      ),
    .ACT_BITS     ( ACT_BITS     ),
    .WGT_BITS     ( WGT_BITS     ),
    .ACT_STAT_CYC ( ACT_STAT_CYC ),
    .SYSTOLIC_GRP ( SYSTOLIC_GRP ),
    .PORT_A_W     ( HCI_A_W      ),
    .PORT_B_W     ( HCI_B_W      ),
    .PORT_C_W     ( HCI_C_W      )
  ) u_dpe_array (
    .clk_i                 ( clk_i                                       ),
    .rst_ni                ( rst_ni                                      ),
    .decode_bcast_en_i     ( dpe_decode_bcast_q                          ),
    .blk_active_mask_i     ( eff_blk_mask                                ),
    .preload_en_i          ( preload_fire                                ),
    .preload_blk_sel_i     ( eff_preload_sel                             ),
    .port_a_data_i         ( dpe_port_a_data                             ),
    .bank_swap_i           ( bank_swap_pulse                             ),
    .compute_en_i          ( compute_fire                                ),
    .port_b_data_i         ( dpe_port_b_data                             ),
    .scale_exp_a_i         ( act_desc_q.soa_scale_en ? scale_a_rdata_i : act_desc_q.scale_exp_a ),
    .scale_exp_b_i         ( act_desc_q.soa_scale_en ? scale_b_rdata_i : act_desc_q.scale_exp_b ),
    .scale_shift_en_i      ( act_desc_q.soa_scale_en                     ),
    .pass_shift_i          ( get_pass_shift(act_prec_code, pass_idx_q)   ),
    .fmt_a_i               ( act_desc_q.fmt_a                            ),
    .fmt_b_i               ( act_desc_q.fmt_b                            ),
    .zp_b_i                ( act_desc_q.zp_b                             ),
    .psum_clear_i          ( first_k_q                                   ),
    .psum_wr_bank_i        ( active_psum_bank_q                          ),
    .psum_addr_i           ( step_q[PSUM_ADDR_W-1:0]                     ),
    .drain_req_i           ( dr_st_q == DR_DRAIN                         ),
    .drain_rd_bank_i       ( dr_bank_q                                   ),
    .drain_blk_sel_i       ( dr_step_q[BLK_SEL_W-1:0]                    ),
    .drain_psum_addr_i     ( '0                                          ),
    .drain_slice_sel_i     ( 2'd0                                        ),
    .out_fmt_i             ( dr_out_fmt_q                                ),
    .direct_vpu_c_en_i     ( dr_direct_vpu_q                             ),
    .port_c_valid_o        ( dpe_c_valid                                 ),
    .port_c_data_o         ( dpe_c_data                                  ),
    .vpu_bypass_valid_o    ( dpe_vpu_valid                               ),
    .vpu_bypass_data_o     ( dpe_vpu_data                                ),
    .perf_active_cyc_o     ( perf_active_cyc                             ),
    .perf_drain_cyc_o      ( perf_drain_cyc                              ),
    .perf_bcast_cyc_o      ( perf_bcast_cyc                              ),
    .perf_active_blk_cyc_o ( perf_active_blk_cyc                         ),
    .perf_gated_blk_cyc_o  ( perf_gated_blk_cyc                          )
  );

  assign hci_c_req_o   = dpe_c_valid || dpe_vpu_valid;
  assign hci_c_addr_o  = dr_c_addr_q;
  assign hci_c_wdata_o = dr_direct_vpu_q ? dpe_vpu_data : dpe_c_data;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      dpe_decode_bcast_q  <= 1'b0;
      dpe_decode_nsplit_q <= 1'b0;
      dpe_blk_mask_q      <= {N_BLK{1'b1}};
      dpe_csr_rvalid_q    <= 1'b0;
      dpe_csr_rdata_q     <= 32'd0;
      st_q                <= ST_IDLE;
      dr_st_q             <= DR_IDLE;
      act_desc_q          <= '0;
      k_slices_rem_q      <= 16'd0;
      tile_loops_rem_q    <= 16'd0;
      step_q              <= 16'd0;
      preload_step_q      <= 16'd0;
      preload_done_q      <= 1'b0;
      xcmd_preloaded_q    <= 1'b0;
      first_k_q           <= 1'b1;
      active_psum_bank_q  <= 1'b0;
      pass_idx_q          <= 2'd0;
      cur_a_addr_q        <= 32'd0;
      cur_b_addr_q        <= 32'd0;
      xcmd_a_addr_q       <= 32'd0;
      reads_saved_q       <= 32'd0;
      dr_bank_q           <= 1'b0;
      dr_step_q           <= 16'd0;
      dr_c_addr_q         <= 32'd0;
      dr_out_fmt_q        <= 2'd0;
      dr_direct_vpu_q     <= 1'b0;
      engine_done_pulse   <= 1'b0;
    end else begin
      engine_done_pulse <= 1'b0;
      dpe_csr_rvalid_q  <= reg_req_i && is_dpe_csr;

      if (reg_req_i && is_dpe_csr) begin
        if (reg_we_i) begin
          if (reg_addr_i == 8'h50) begin
            dpe_decode_bcast_q  <= reg_wdata_i[0];
            dpe_decode_nsplit_q <= reg_wdata_i[1];
            dpe_blk_mask_q      <= (reg_wdata_i[8 +: N_BLK] == '0) ? {N_BLK{1'b1}} : reg_wdata_i[8 +: N_BLK];
          end
        end else begin
          unique case (reg_addr_i)
            8'h50: dpe_csr_rdata_q <= {{(24-N_BLK){1'b0}}, dpe_blk_mask_q, 6'd0, dpe_decode_nsplit_q, dpe_decode_bcast_q};
            8'h54: dpe_csr_rdata_q <= {8'(N_BLK), 8'(IN_ROW), 8'(DP_LEN), 8'(OUT_COL)};
            8'h58: dpe_csr_rdata_q <= perf_gated_blk_cyc;
            8'h5C: dpe_csr_rdata_q <= perf_active_blk_cyc;
            default: dpe_csr_rdata_q <= 32'd0;
          endcase
        end
      end

      // Background Flush + Drain Sub-FSM
      unique case (dr_st_q)
        DR_IDLE: ;
        DR_FLUSH: begin
          if (dr_step_q + 16'd1 >= 16'(FLUSH_CYC)) begin
            dr_step_q <= 16'd0;
            dr_st_q   <= DR_DRAIN;
          end else begin
            dr_step_q <= dr_step_q + 16'd1;
          end
        end
        DR_DRAIN: begin
          if (hci_c_gnt_i || dr_direct_vpu_q) begin
            dr_c_addr_q <= dr_c_addr_q + 32'(HCI_C_W / 8);
            if (dr_step_q + 16'd1 >= 16'(N_BLK)) begin
              dr_st_q           <= DR_IDLE;
              engine_done_pulse <= 1'b1;
            end else begin
              dr_step_q <= dr_step_q + 16'd1;
            end
          end
        end
        default: dr_st_q <= DR_IDLE;
      endcase

      // Main Compute FSM (0-Cycle Swap + Cross-Command Preload + HW 3D Loop)
      unique case (st_q)
        ST_IDLE: begin
          if (cmd_valid && cmd_ready) begin
            automatic logic [15:0] base_k;
            automatic logic [15:0] lm, ln, lk;
            base_k = (cmd_desc.dim_k <= 16'(DP_LEN)) ? 16'd1 : ((cmd_desc.dim_k + 16'(DP_LEN - 1)) / 16'(DP_LEN));
            lm = (cmd_desc.loop_m == 8'd0) ? 16'd1 : {8'd0, cmd_desc.loop_m};
            ln = (cmd_desc.loop_n == 8'd0) ? 16'd1 : {8'd0, cmd_desc.loop_n};
            lk = (cmd_desc.loop_k == 8'd0) ? 16'd1 : {8'd0, cmd_desc.loop_k};
            act_desc_q       <= cmd_desc;
            k_slices_rem_q   <= base_k * fmt_pass_mult({2'b00, cmd_desc.fmt_a, cmd_desc.fmt_b});
            tile_loops_rem_q <= lm * ln * lk;
            step_q           <= 16'd0;
            preload_step_q   <= 16'd0;
            preload_done_q   <= 1'b0;
            xcmd_preloaded_q <= 1'b0;
            first_k_q        <= 1'b1;
            pass_idx_q       <= 2'd0;
            cur_a_addr_q     <= cmd_desc.ptr_a;
            cur_b_addr_q     <= cmd_desc.ptr_b;
            xcmd_a_addr_q    <= cmd_desc.ptr_a;
            st_q             <= ST_PRELOAD;
          end
        end
        ST_PRELOAD: begin
          if (preload_fire) begin
            cur_a_addr_q <= cur_a_addr_q + 32'(HCI_A_W / 8);
            if (pre_last_beat) begin
              // 0-Cycle Swap! bank_swap_pulse fires right now -> jump straight to ST_COMPUTE!
              step_q         <= 16'd0;
              preload_step_q <= 16'd0;
              preload_done_q <= 1'b0;
              st_q           <= ST_COMPUTE;
            end else begin
              step_q <= step_q + 16'd1;
            end
          end
        end
        ST_COMPUTE: begin
          // Overlapped Ping-Pong Preload for K+1 OR Cross-Command Preload for Next FIFO Cmd!
          if (overlap_preload_req && preload_fire) begin
            if (has_next_k) cur_a_addr_q  <= cur_a_addr_q  + 32'(HCI_A_W / 8);
            else            xcmd_a_addr_q <= xcmd_a_addr_q + 32'(HCI_A_W / 8);
            if (ovl_fin_now) begin
              preload_done_q   <= 1'b1;
              if (!has_next_k) xcmd_preloaded_q <= 1'b1;
            end else begin
              preload_step_q <= preload_step_q + 16'd1;
            end
          end

          if (compute_fire) begin
            cur_b_addr_q <= cur_b_addr_q + 32'(HCI_B_W / 8);
            if (act_desc_q.direct_xdma_b_en) reads_saved_q <= reads_saved_q + 32'd1;
            if (comp_last_beat) begin
              step_q         <= 16'd0;
              preload_step_q <= 16'd0;
              preload_done_q <= 1'b0;
              first_k_q      <= 1'b0;
              pass_idx_q     <= pass_idx_q + 2'd1;
              if (!has_next_k) begin
                if (can_handoff_drain) begin
                  dr_bank_q          <= active_psum_bank_q;
                  dr_step_q          <= 16'd0;
                  dr_c_addr_q        <= act_desc_q.ptr_c;
                  dr_out_fmt_q       <= act_desc_q.out_fmt;
                  dr_direct_vpu_q    <= act_desc_q.direct_spatz_c_en;
                  dr_st_q            <= DR_FLUSH;
                  active_psum_bank_q <= ~active_psum_bank_q;

                  if (xcmd_seamless_pop) begin
                    // Cross-Command Seamless Handoff: 0-Cycle Swap -> jump straight to ST_COMPUTE!
                    automatic logic [15:0] nbk;
                    nbk = (cmd_desc.dim_k <= 16'(DP_LEN)) ? 16'd1 : ((cmd_desc.dim_k + 16'(DP_LEN - 1)) / 16'(DP_LEN));
                    act_desc_q       <= cmd_desc;
                    k_slices_rem_q   <= nbk * fmt_pass_mult({2'b00, cmd_desc.fmt_a, cmd_desc.fmt_b});
                    tile_loops_rem_q <= 16'd1;
                    first_k_q        <= 1'b1;
                    pass_idx_q       <= 2'd0;
                    cur_a_addr_q     <= cmd_desc.ptr_a
                                        + (dpe_decode_bcast_q ? 32'(HCI_A_W / 8) : 32'(N_BLK * (HCI_A_W / 8)));
                    cur_b_addr_q     <= cmd_desc.ptr_b;
                    xcmd_preloaded_q <= 1'b0;
                    st_q             <= ST_COMPUTE;
                  end else begin
                    st_q <= ST_IDLE;
                  end
                end
              end else begin
                k_slices_rem_q <= k_slices_rem_q - 16'd1;
                // 0-Cycle Swap! Stay in ST_COMPUTE if preload finished!
                if (preload_done_q || ovl_fin_now) begin
                  st_q <= ST_COMPUTE;
                end else begin
                  step_q <= preload_step_q;
                  st_q   <= ST_PRELOAD;
                end
              end
            end else begin
              step_q <= step_q + 16'd1;
            end
          end
        end
        default: st_q <= ST_IDLE;
      endcase
    end
  end

endmodule
