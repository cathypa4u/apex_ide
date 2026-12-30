// =============================================================================
// APEX-LLM v38 Standardized FU Socket Wrapper #0: APEX-GEMM (Block-DPE Only)
//   - Control Socket : MMIO + Parallel APEX-CMD Fast-Issue Mux + Uniform Status
//   - Data Streamer  : TCDM HCI A(1024b), B(1024b), C(512b) + SoA Scale SRAM
//   - Bypass Options : BYP_RX_EN (Bypass #1 xDMA->B), BYP_TX_EN (Bypass #2 C->VPU)
// =============================================================================
`timescale 1ns/1ps

module apex_fu_gemm_socket_wrap
  import apex_hybrid_cfg_pkg::*;
  import apex_fu_socket_pkg::*;
#(
  parameter bit BYP_RX_EN = APEX_BYPASS_XDMA_GEMM_EN,
  parameter bit BYP_TX_EN       = APEX_BYPASS_GEMM_VPU_EN,
  parameter bit MICRO_RESHUF_EN = APEX_FU0_MICRO_RESHUF_EN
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

  output logic                          hci_a_req_o,
  input  logic                          hci_a_gnt_i,
  output logic [31:0]                   hci_a_addr_o,
  input  logic [APEX_GEMM_HCI_A_BITS-1:0] hci_a_rdata_i,
  input  logic                          hci_a_rvalid_i,

  output logic                          hci_b_req_o,
  input  logic                          hci_b_gnt_i,
  output logic [31:0]                   hci_b_addr_o,
  input  logic [APEX_GEMM_HCI_B_BITS-1:0] hci_b_rdata_i,
  input  logic                          hci_b_rvalid_i,

  output logic                          hci_c_req_o,
  input  logic                          hci_c_gnt_i,
  output logic [31:0]                   hci_c_addr_o,
  output logic [APEX_GEMM_HCI_C_BITS-1:0] hci_c_wdata_o,

  output logic [31:0]                   scale_a_addr_o,
  input  logic [7:0]                    scale_a_rdata_i,
  output logic [31:0]                   scale_b_addr_o,
  input  logic [7:0]                    scale_b_rdata_i,

  input  logic                          byp_rx_valid_i,
  output logic                          byp_rx_ready_o,
  input  logic [APEX_GEMM_HCI_B_BITS-1:0] byp_rx_data_i,
  output logic                          byp_rx_active_o,

  output logic                          byp_tx_active_o,
  output logic [31:0]                   perf_tcdm_reads_saved_o
);

  wire        reg_req   = cmd_req_i ? 1'b1        : mmio_req_i;
  wire        reg_we    = cmd_req_i ? 1'b1        : mmio_we_i;
  wire [7:0]  reg_addr  = cmd_req_i ? cmd_addr_i  : mmio_addr_i;
  wire [31:0] reg_wdata = cmd_req_i ? cmd_wdata_i : mmio_wdata_i;

  logic raw_gnt, raw_q_empty, raw_byp_rx_en, raw_byp_tx_en, raw_byp_rx_rdy;
  assign mmio_gnt_o      = !cmd_req_i && raw_gnt;
  assign byp_rx_active_o = BYP_RX_EN && raw_byp_rx_en;
  assign byp_tx_active_o = BYP_TX_EN && raw_byp_tx_en;
  assign byp_rx_ready_o  = BYP_RX_EN ? raw_byp_rx_rdy : 1'b0;

  wire eff_byp_rx_valid  = BYP_RX_EN && byp_rx_valid_i && raw_byp_rx_en;

  apex_gemm_dpe_tile_wrapper #(.MICRO_RESHUF_EN(MICRO_RESHUF_EN)) u_core (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .reg_req_i(reg_req), .reg_we_i(reg_we), .reg_addr_i(reg_addr), .reg_wdata_i(reg_wdata),
    .reg_gnt_o(raw_gnt), .reg_rvalid_o(mmio_rvalid_o), .reg_rdata_o(mmio_rdata_o),
    .hci_a_req_o(hci_a_req_o), .hci_a_gnt_i(hci_a_gnt_i), .hci_a_addr_o(hci_a_addr_o),
    .hci_a_rdata_i(hci_a_rdata_i), .hci_a_rvalid_i(hci_a_rvalid_i),
    .hci_b_req_o(hci_b_req_o), .hci_b_gnt_i(hci_b_gnt_i), .hci_b_addr_o(hci_b_addr_o),
    .hci_b_rdata_i(hci_b_rdata_i), .hci_b_rvalid_i(hci_b_rvalid_i),
    .hci_c_req_o(hci_c_req_o), .hci_c_gnt_i(hci_c_gnt_i), .hci_c_addr_o(hci_c_addr_o),
    .hci_c_wdata_o(hci_c_wdata_o),
    .scale_a_addr_o(scale_a_addr_o), .scale_a_rdata_i(scale_a_rdata_i),
    .scale_b_addr_o(scale_b_addr_o), .scale_b_rdata_i(scale_b_rdata_i),
    .xdma_b_valid_i(eff_byp_rx_valid), .xdma_b_ready_o(raw_byp_rx_rdy), .xdma_b_data_i(byp_rx_data_i),
    .direct_xdma_b_en_o(raw_byp_rx_en), .direct_spatz_c_en_o(raw_byp_tx_en),
    .perf_tcdm_reads_saved_o(perf_tcdm_reads_saved_o),
    .evt_done_irq_o(fu_done_pulse_o), .evt_queue_empty_o(raw_q_empty),
    .evt_fifo_space_o(fu_fifo_space_o), .busy_o(fu_busy_o), .evt_irq_vec_i(evt_irq_vec_i)
  );

endmodule
