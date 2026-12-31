// =============================================================================
// APEX-LLM v38 Standardized FU Socket Wrapper #2: APEX-VPU (Mode-B SSR + LUT)
// =============================================================================
`timescale 1ns/1ps

module apex_fu_vpu_socket_wrap
  import apex_hybrid_cfg_pkg::*;
  import apex_fu_socket_pkg::*;
#(
  parameter bit BYP_RX_EN         = APEX_BYPASS_GEMM_VPU_EN,
  parameter bit MICRO_RESHUF_EN   = APEX_FU2_MICRO_RESHUF_EN,
  parameter bit LUT_SFU_EN        = APEX_VPU_LUT_SFU_EN,
  parameter bit FUSED_EPILOGUE_EN = APEX_VPU_FUSED_EPILOGUE_EN
)(
  input  logic                          clk_i,
  input  logic                          rst_ni,

  input  logic                          mmio_req_i,
  input  logic                          mmio_we_i,
  input  logic [7:0]                    mmio_addr_i,
  input  logic [31:0]                   mmio_wdata_i,
  output logic                          mmio_gnt_o,
  output logic                          mmio_rvalid_o,
  output logic [31:0]                   mmio_rdata_o,

  input  logic                          lut_cfg_we_i,
  input  logic [7:0]                    lut_cfg_addr_i,
  input  logic [31:0]                   lut_cfg_wdata_i,

  input  logic                          cmd_req_i,
  input  logic [7:0]                    cmd_addr_i,
  input  logic [31:0]                   cmd_wdata_i,

  input  logic [1:0]                    sfu_op_i,
  input  logic                          ssr_auto_sfu_en_i,
  input  logic                          bypass_pack_en_i,

  input  logic [3:0]                    evt_irq_vec_i,
  output logic                          fu_busy_o,
  output logic                          fu_fifo_space_o,
  output logic                          fu_done_pulse_o,
  output logic                          ssr_fence_done_o,

  input  logic                          rvv_req_i,
  output logic                          rvv_gnt_o,
  input  logic                          rvv_we_i,
  input  logic [31:0]                   rvv_addr_i,
  input  logic [APEX_SPATZ_DLEN-1:0]    rvv_wdata_i,
  output logic [APEX_SPATZ_DLEN-1:0]    rvv_rdata_o,
  output logic                          rvv_rvalid_o,

  input  logic                          rvv_lut_valid_i,
  output logic                          rvv_lut_ready_o,
  input  logic [1:0]                    rvv_lut_op_i,
  input  logic [2:0]                    rvv_lut_fmt_i,
  input  logic [APEX_SPATZ_DLEN-1:0]    rvv_lut_data_i,
  output logic                          rvv_lut_rvalid_o,
  output logic [APEX_SPATZ_DLEN-1:0]    rvv_lut_res_o,

  output logic                          tcdm_req_o,
  input  logic                          tcdm_gnt_i,
  output logic                          tcdm_we_o,
  output logic [31:0]                   tcdm_addr_o,
  output logic [APEX_SPATZ_DLEN-1:0]    tcdm_wdata_o,
  input  logic [APEX_SPATZ_DLEN-1:0]    tcdm_rdata_i,
  input  logic                          tcdm_rvalid_i,

  input  logic                          byp_rx_en_i,
  input  logic                          byp_rx_valid_i,
  output logic                          byp_rx_ready_o,
  input  logic [APEX_GEMM_HCI_C_BITS-1:0] byp_rx_data_i,
  input  logic                          byp_rx_flush_i
);

  wire        reg_req   = cmd_req_i ? 1'b1        : mmio_req_i;
  wire        reg_we    = cmd_req_i ? 1'b1        : mmio_we_i;
  wire [7:0]  reg_addr  = cmd_req_i ? cmd_addr_i  : mmio_addr_i;
  wire [31:0] reg_wdata = cmd_req_i ? cmd_wdata_i : mmio_wdata_i;

  logic raw_gnt;
  assign mmio_gnt_o = !cmd_req_i && raw_gnt;

  logic                       ssr_rd0_valid, ssr_rd0_pop, ssr_wr0_ready, ssr_wr0_push;
  logic [APEX_SPATZ_DLEN-1:0] ssr_rd0_data, lut_res_out;
  logic                       lut_in_ready, lut_out_valid, lut_owner_is_a_q;
  logic [2:0]                 spatz_in_fmt;

  wire mode_a_lut_req = rvv_lut_valid_i;
  wire mode_b_lut_req = ssr_auto_sfu_en_i && ssr_rd0_valid;
  wire lut_sel_mode_a = mode_a_lut_req;
  wire lut_in_valid   = mode_a_lut_req || mode_b_lut_req;

  wire [1:0]                  lut_op_mux  = lut_sel_mode_a ? rvv_lut_op_i   : sfu_op_i;
  wire [2:0]                  lut_fmt_mux = lut_sel_mode_a ? rvv_lut_fmt_i  : spatz_in_fmt;
  wire [APEX_SPATZ_DLEN-1:0]  lut_dat_mux = lut_sel_mode_a ? rvv_lut_data_i : ssr_rd0_data;
  wire                        lut_out_rdy = lut_owner_is_a_q ? 1'b1 : ssr_wr0_ready;

  assign rvv_lut_ready_o  = lut_in_ready;
  assign ssr_rd0_pop      = !lut_sel_mode_a && mode_b_lut_req && lut_in_ready;
  assign rvv_lut_rvalid_o = lut_out_valid && lut_owner_is_a_q;
  assign rvv_lut_res_o    = lut_res_out;
  assign ssr_wr0_push     = lut_out_valid && !lut_owner_is_a_q && ssr_wr0_ready;

  apex_spatz_vlsu_streamer #(.MICRO_RESHUF_EN(MICRO_RESHUF_EN)) u_spatz_vlsu (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .reg_req_i(reg_req), .reg_we_i(reg_we), .reg_addr_i(reg_addr), .reg_wdata_i(reg_wdata),
    .reg_gnt_o(raw_gnt), .reg_rvalid_o(mmio_rvalid_o), .reg_rdata_o(mmio_rdata_o),
    .rvv_req_i(rvv_req_i), .rvv_gnt_o(rvv_gnt_o), .rvv_we_i(rvv_we_i), .rvv_addr_i(rvv_addr_i),
    .rvv_wdata_i(rvv_wdata_i), .rvv_rdata_o(rvv_rdata_o), .rvv_rvalid_o(rvv_rvalid_o),
    .ssr_rd0_pop_i(ssr_rd0_pop), .ssr_rd0_valid_o(ssr_rd0_valid), .ssr_rd0_data_o(ssr_rd0_data),
    .ssr_wr0_push_i(ssr_wr0_push), .ssr_wr0_ready_o(ssr_wr0_ready), .ssr_wr0_data_i(lut_res_out),
    .tcdm_req_o(tcdm_req_o), .tcdm_gnt_i(tcdm_gnt_i), .tcdm_we_o(tcdm_we_o), .tcdm_addr_o(tcdm_addr_o),
    .tcdm_wdata_o(tcdm_wdata_o), .tcdm_rdata_i(tcdm_rdata_i), .tcdm_rvalid_i(tcdm_rvalid_i),
    .spatz_in_fmt_o(spatz_in_fmt), .ssr_active_o(fu_busy_o), .stream_fence_done_o(ssr_fence_done_o),
    .fifo_space_o(fu_fifo_space_o), .cmd_done_pulse_o(fu_done_pulse_o), .evt_irq_vec_i(evt_irq_vec_i)
  );

  generate
    if (LUT_SFU_EN) begin : gen_lut_sfu
      apex_spatz32_lut_hook u_spatz_lut (
        .clk_i(clk_i), .rst_ni(rst_ni),
        .lut_cfg_we_i(lut_cfg_we_i), .lut_cfg_addr_i(lut_cfg_addr_i), .lut_cfg_wdata_i(lut_cfg_wdata_i),
        .in_valid_i(lut_in_valid), .in_ready_o(lut_in_ready), .in_owner_i(lut_sel_mode_a),
        .sfu_op_i(lut_op_mux), .in_fmt_i(lut_fmt_mux), .op_a_i(lut_dat_mux),
        .out_valid_o(lut_out_valid), .out_ready_i(lut_out_rdy), .out_owner_o(lut_owner_is_a_q), .res_o(lut_res_out)
      );
    end else begin : gen_no_lut_sfu
      assign lut_in_ready     = lut_out_rdy;
      assign lut_out_valid    = lut_in_valid;
      assign lut_owner_is_a_q = lut_sel_mode_a;
      assign lut_res_out      = lut_dat_mux;
    end
  endgenerate

  logic                       fused_in_ready, fused_out_valid;
  logic [APEX_SPATZ_DLEN-1:0] fused_out_data, gemm_c_to_spatz_data;
  logic [7:0]                 fused_out_e8m0;
  logic [31:0]                fused_perf_beats, gemm_c_packed_beats;
  logic                       gemm_c_pack_valid, gemm_c_pack_ready;

  wire eff_byp_en = BYP_RX_EN && byp_rx_en_i;

  // 16-deep Bypass #2 decoupling FIFO (prevents GEMM DR_DRAIN stalls on VPU backpressure)
  localparam int unsigned BYP2_DEPTH = 16;
  localparam int unsigned BYP2_PTR_W = $clog2(BYP2_DEPTH);
  logic [APEX_GEMM_HCI_C_BITS-1:0] byp2_mem_q [0:BYP2_DEPTH-1];
  logic [BYP2_PTR_W-1:0]           byp2_wr_ptr_q, byp2_rd_ptr_q;
  logic [BYP2_PTR_W:0]             byp2_cnt_q;
  wire byp2_fifo_full  = (byp2_cnt_q == BYP2_DEPTH[BYP2_PTR_W:0]);
  wire byp2_fifo_empty = (byp2_cnt_q == '0);
  wire byp2_fifo_push  = eff_byp_en && byp_rx_valid_i && !byp2_fifo_full;
  wire byp2_fifo_pop   = !byp2_fifo_empty && gemm_c_pack_ready;
  assign byp_rx_ready_o = BYP_RX_EN ? !byp2_fifo_full : 1'b0;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      byp2_wr_ptr_q <= '0;
      byp2_rd_ptr_q <= '0;
      byp2_cnt_q    <= '0;
    end else if (byp_rx_flush_i) begin
      byp2_wr_ptr_q <= '0;
      byp2_rd_ptr_q <= '0;
      byp2_cnt_q    <= '0;
    end else begin
      if (byp2_fifo_push) begin
        byp2_mem_q[byp2_wr_ptr_q] <= byp_rx_data_i;
        byp2_wr_ptr_q             <= byp2_wr_ptr_q + BYP2_PTR_W'(1);
      end
      if (byp2_fifo_pop) begin
        byp2_rd_ptr_q <= byp2_rd_ptr_q + BYP2_PTR_W'(1);
      end
      unique case ({byp2_fifo_push, byp2_fifo_pop})
        2'b10:   byp2_cnt_q <= byp2_cnt_q + (BYP2_PTR_W+1)'(1);
        2'b01:   byp2_cnt_q <= byp2_cnt_q - (BYP2_PTR_W+1)'(1);
        default: byp2_cnt_q <= byp2_cnt_q;
      endcase
    end
  end

  apex_bypass_c_packer #(
    .IN_W  ( APEX_GEMM_HCI_C_BITS ),
    .OUT_W ( APEX_SPATZ_DLEN      )
  ) u_bypass_c_packer (
    .clk_i               ( clk_i                           ),
    .rst_ni              ( rst_ni                          ),
    .pack_2beat_en_i     ( bypass_pack_en_i                ),
    .flush_i             ( byp_rx_flush_i                  ),
    .in_valid_i          ( !byp2_fifo_empty                ),
    .in_ready_o          ( gemm_c_pack_ready               ),
    .in_data_i           ( byp2_mem_q[byp2_rd_ptr_q]       ),
    .out_valid_o         ( gemm_c_pack_valid               ),
    .out_ready_i         ( fused_in_ready                  ),
    .out_data_o          ( gemm_c_to_spatz_data            ),
    .perf_packed_beats_o ( gemm_c_packed_beats             )
  );

  generate
    if (FUSED_EPILOGUE_EN) begin : gen_fused_epilogue
      apex_fused_epilogue_pipe #(.DATA_W(APEX_SPATZ_DLEN)) u_fused_epilogue (
        .clk_i              ( clk_i                         ),
        .rst_ni             ( rst_ni                        ),
        .fused_mode_i       ( eff_byp_en ? 3'd2 : 3'd0      ),
        .scale_gamma_i      ( 16'h3F80                      ),
        .tile_start_i       ( 1'b0                          ),
        .direct_from_gemm_i ( eff_byp_en                    ),
        .row_reuse_en_i     ( 1'b0                          ),
        .in_valid_i         ( lut_out_valid && !lut_owner_is_a_q ),
        .in_ready_o         ( fused_in_ready                ),
        .in_data_i          ( lut_res_out                   ),
        .in_aux_i           ( ssr_rd0_data                  ),
        .gemm_c_valid_i     ( gemm_c_pack_valid             ),
        .gemm_c_data_i      ( gemm_c_to_spatz_data          ),
        .out_valid_o        ( fused_out_valid               ),
        .out_ready_i        ( ssr_wr0_ready                 ),
        .out_data_o         ( fused_out_data                ),
        .out_blk_e8m0_o     ( fused_out_e8m0                ),
        .perf_fused_beats_o ( fused_perf_beats              )
      );
    end else begin : gen_no_fused_epilogue
      assign fused_in_ready   = ssr_wr0_ready;
      assign fused_out_valid  = gemm_c_pack_valid;
      assign fused_out_data   = gemm_c_to_spatz_data;
      assign fused_out_e8m0   = 8'h7F;
      assign fused_perf_beats = 32'd0;
    end
  endgenerate

endmodule
