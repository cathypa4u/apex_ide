// =============================================================================
// APEX-LLM v38 Standardized FU Socket Wrapper #1: APEX-xDMA (11-Fmt MXFP + 2D)
// =============================================================================
`timescale 1ns/1ps

module apex_fu_xdma_socket_wrap
  import apex_hybrid_cfg_pkg::*;
  import apex_fu_socket_pkg::*;
#(
  parameter bit BYP_TX_EN       = APEX_BYPASS_XDMA_GEMM_EN,
  parameter bit DEC_EN          = APEX_XDMA_DEC_EN,
  parameter bit MACRO_RESHUF_EN = APEX_XDMA_MACRO_EN,
  parameter bit MICRO_RESHUF_EN = APEX_FU1_MICRO_RESHUF_EN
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

  input  logic                          cmd_req_i,
  input  logic [7:0]                    cmd_addr_i,
  input  logic [31:0]                   cmd_wdata_i,

  input  logic [3:0]                    evt_irq_vec_i,
  output logic                          fu_busy_o,
  output logic                          fu_fifo_space_o,
  output logic                          fu_done_pulse_o,

  input  logic                          l2_rx_valid_i,
  output logic                          l2_rx_ready_o,
  input  logic [APEX_XDMA_L2_BITS-1:0]  l2_rx_data_i,

  output logic                          tcdm_tx_valid_o,
  input  logic                          tcdm_tx_ready_i,
  output logic                          tcdm_tx_we_o,
  output logic [31:0]                   tcdm_tx_addr_o,
  output logic [APEX_XDMA_TCDM_BITS-1:0] tcdm_tx_data_o,
  input  logic [APEX_XDMA_TCDM_BITS-1:0] tcdm_rx_rdata_i,
  input  logic                          tcdm_rx_rvalid_i,

  output logic                          scale_tx_valid_o,
  output logic [31:0]                   scale_tx_addr_o,
  output logic [31:0]                   scale_tx_word_o,

  input  logic                          byp_tx_en_i,
  input  logic                          byp_tx_ready_i,
  output logic                          byp_tx_valid_o,
  output logic [APEX_GEMM_HCI_B_BITS-1:0] byp_tx_data_o
);

  wire        reg_req   = cmd_req_i ? 1'b1        : mmio_req_i;
  wire        reg_we    = cmd_req_i ? 1'b1        : mmio_we_i;
  wire [7:0]  reg_addr  = cmd_req_i ? cmd_addr_i  : mmio_addr_i;
  wire [31:0] reg_wdata = cmd_req_i ? cmd_wdata_i : mmio_wdata_i;

  logic raw_gnt, raw_tx_valid, raw_tx_we, xdma_byp_self_en, cmd_mode_q;
  logic [APEX_XDMA_TCDM_BITS-1:0] raw_tx_data, eff_tx_data;
  logic        byp_wide_valid;
  logic [1023:0] byp_wide_data;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cmd_mode_q <= 1'b0;
    end else if (reg_req && reg_we && (reg_addr == 8'h20) && reg_wdata[1]) begin
      cmd_mode_q <= 1'b0;
    end else if (cmd_req_i) begin
      cmd_mode_q <= 1'b1;
    end
  end

  generate
    if (MICRO_RESHUF_EN) begin : gen_xdma_micro_reshuf
      apex_micro_reshuffler #(.DATA_W(APEX_XDMA_TCDM_BITS), .SLICE_W(APEX_MICRO_SLICE_BITS)) u_xdma_micro (
        .elem_width_i(2'd1), .mode_i(3'd0), .shift_amt_i(3'd0),
        .data_i(raw_tx_data), .data_o(eff_tx_data)
      );
    end else begin : gen_xdma_no_micro_reshuf
      assign eff_tx_data = raw_tx_data;
    end
  endgenerate

  wire use_bypass     = BYP_TX_EN && (cmd_mode_q ? xdma_byp_self_en : (byp_tx_en_i || xdma_byp_self_en)) && raw_tx_we;
  assign mmio_gnt_o   = !cmd_req_i && raw_gnt;

  assign tcdm_tx_valid_o = raw_tx_valid && !use_bypass;
  assign tcdm_tx_we_o    = raw_tx_we;
  assign tcdm_tx_data_o  = eff_tx_data;
  assign byp_tx_valid_o  = (use_bypass && byp_wide_valid) || (raw_tx_valid && use_bypass && !byp_wide_valid);

  logic [APEX_GEMM_HCI_B_BITS-1:0] byp_legacy_data;
  generate
    if (APEX_GEMM_HCI_B_BITS >= APEX_XDMA_TCDM_BITS) begin : gen_byp_pad
      localparam int unsigned PAD_W = APEX_GEMM_HCI_B_BITS - APEX_XDMA_TCDM_BITS;
      if (PAD_W > 0) assign byp_legacy_data = {{PAD_W{1'b0}}, eff_tx_data};
      else           assign byp_legacy_data = eff_tx_data;
    end else begin : gen_byp_trunc
      assign byp_legacy_data = eff_tx_data[APEX_GEMM_HCI_B_BITS-1:0];
    end
  endgenerate

  // Full 1024b Bypass #1 when Fixed-Fast 3:4 gearbox packs 2x512b -> 1x1024b (85.3 GB/s)
  assign byp_tx_data_o = (byp_wide_valid && APEX_GEMM_HCI_B_BITS >= 1024)
                         ? byp_wide_data[APEX_GEMM_HCI_B_BITS-1:0]
                         : byp_legacy_data;

  wire eff_tx_ready = use_bypass ? byp_tx_ready_i : tcdm_tx_ready_i;

  apex_xdma_reshuffler_shell #(.DEC_EN(DEC_EN), .MACRO_RESHUF_EN(MACRO_RESHUF_EN)) u_core (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .reg_req_i(reg_req), .reg_we_i(reg_we), .reg_addr_i(reg_addr), .reg_wdata_i(reg_wdata),
    .reg_gnt_o(raw_gnt), .reg_rvalid_o(mmio_rvalid_o), .reg_rdata_o(mmio_rdata_o),
    .l2_rx_valid_i(l2_rx_valid_i), .l2_rx_ready_o(l2_rx_ready_o), .l2_rx_data_i(l2_rx_data_i),
    .tcdm_tx_valid_o(raw_tx_valid), .tcdm_tx_ready_i(eff_tx_ready),
    .tcdm_tx_we_o(raw_tx_we), .tcdm_tx_addr_o(tcdm_tx_addr_o), .tcdm_tx_data_o(raw_tx_data),
    .tcdm_rx_rdata_i(tcdm_rx_rdata_i), .tcdm_rx_rvalid_i(tcdm_rx_rvalid_i),
    .scale_tx_valid_o(scale_tx_valid_o), .scale_tx_addr_o(scale_tx_addr_o), .scale_tx_word_o(scale_tx_word_o),
    .m_axi_arvalid_o(), .m_axi_arready_i(1'b0), .m_axi_arid_o(), .m_axi_araddr_o(), .m_axi_arlen_o(), .m_axi_arsize_o(), .m_axi_arburst_o(),
    .m_axi_rvalid_i(1'b0), .m_axi_rready_o(), .m_axi_rdata_i('0), .m_axi_rlast_i(1'b0),
    .m_axi_awvalid_o(), .m_axi_awready_i(1'b0), .m_axi_awid_o(), .m_axi_awaddr_o(), .m_axi_awlen_o(), .m_axi_awsize_o(), .m_axi_awburst_o(),
    .m_axi_wvalid_o(), .m_axi_wready_i(1'b0), .m_axi_wdata_o(), .m_axi_wstrb_o(), .m_axi_wlast_o(),
    .m_axi_bvalid_i(1'b0), .m_axi_bready_o(),
    .busy_o(fu_busy_o), .evt_done_irq_o(fu_done_pulse_o), .fifo_space_o(fu_fifo_space_o),
    .byp_gemm_en_o(xdma_byp_self_en),
    .byp_wide_valid_o(byp_wide_valid),
    .byp_wide_data_o(byp_wide_data),
    .evt_irq_vec_i(evt_irq_vec_i)
  );

endmodule
