// =============================================================================
// APEX-LLM v62: CVA6 Host AXI4-Lite MMIO Bridge -> HW Pod Sequencer CSRs
// -----------------------------------------------------------------------------
// Standard AXI4-Lite Subordinate peripheral interface for openhwgroup/cva6.
// Register Map (base offset):
//   0x00 CTRL             [0]=kick (W1P), [1]=coll_en
//   0x04 POD_MASK         [N_PODS-1:0]
//   0x08 LAYER_CNT        [15:0]
//   0x0C TX_BEATS         [15:0] wide 64B beats per tile per launch
//   0x10 STATUS           [0]=busy, [1]=irq_done, [15:8]=seq_ready
//   0x14 PERF_LAYERS_DONE [15:0]
//   0x18 PERF_TOTAL_CYC   [31:0]
//   0x1C PERF_COLL_CNT    [15:0]
//   0x20 NOC_RX_BEATS     [31:0]
// =============================================================================
`timescale 1ns/1ps

module apex_cva6_axi_lite_bridge #(
  parameter int unsigned N_PODS = 1,
  parameter int unsigned ADDR_W = 32,
  parameter int unsigned DATA_W = 32
)(
  input  logic                clk_i,
  input  logic                rst_ni,

  // AXI4-Lite Subordinate (from CVA6 Host CPU)
  input  logic                s_axil_awvalid_i,
  output logic                s_axil_awready_o,
  input  logic [ADDR_W-1:0]   s_axil_awaddr_i,
  input  logic                s_axil_wvalid_i,
  output logic                s_axil_wready_o,
  input  logic [DATA_W-1:0]   s_axil_wdata_i,
  input  logic [DATA_W/8-1:0] s_axil_wstrb_i,
  output logic                s_axil_bvalid_o,
  input  logic                s_axil_bready_i,
  output logic [1:0]          s_axil_bresp_o,

  input  logic                s_axil_arvalid_i,
  output logic                s_axil_arready_o,
  input  logic [ADDR_W-1:0]   s_axil_araddr_i,
  output logic                s_axil_rvalid_o,
  input  logic                s_axil_rready_i,
  output logic [DATA_W-1:0]   s_axil_rdata_o,
  output logic [1:0]          s_axil_rresp_o,

  // HW Pod Sequencer Command & Telemetry
  output logic                cmd_valid_o,
  input  logic                cmd_ready_i,
  output logic [N_PODS-1:0]   cmd_pod_mask_o,
  output logic [15:0]         cmd_layer_cnt_o,
  output logic                cmd_coll_en_o,
  output logic [15:0]         cfg_tx_beats_o,

  input  logic                seq_busy_i,
  input  logic                seq_irq_done_i,
  input  logic [15:0]         perf_layers_done_i,
  input  logic [31:0]         perf_total_cyc_i,
  input  logic [15:0]         perf_coll_cnt_i,
  input  logic [31:0]         noc_rx_beats_i
);

  logic [N_PODS-1:0] pod_mask_q;
  logic [15:0]       layer_cnt_q;
  logic              coll_en_q;
  logic [15:0]       tx_beats_q;
  logic              cmd_valid_q;
  logic              irq_sticky_q;

  logic aw_hs, w_hs, ar_hs;
  assign s_axil_awready_o = ~s_axil_bvalid_o;
  assign s_axil_wready_o  = ~s_axil_bvalid_o;
  assign s_axil_arready_o = ~s_axil_rvalid_o;
  assign aw_hs = s_axil_awvalid_i && s_axil_awready_o;
  assign w_hs  = s_axil_wvalid_i  && s_axil_wready_o;
  assign ar_hs = s_axil_arvalid_i && s_axil_arready_o;

  assign cmd_valid_o     = cmd_valid_q;
  assign cmd_pod_mask_o  = pod_mask_q;
  assign cmd_layer_cnt_o = layer_cnt_q;
  assign cmd_coll_en_o   = coll_en_q;
  assign cfg_tx_beats_o  = tx_beats_q;

  assign s_axil_bresp_o = 2'b00;
  assign s_axil_rresp_o = 2'b00;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pod_mask_q      <= {{(N_PODS-1){1'b0}}, 1'b1};
      layer_cnt_q     <= 16'd1;
      coll_en_q       <= 1'b1;
      tx_beats_q      <= 16'd16;
      cmd_valid_q     <= 1'b0;
      irq_sticky_q    <= 1'b0;
      s_axil_bvalid_o <= 1'b0;
      s_axil_rvalid_o <= 1'b0;
      s_axil_rdata_o  <= '0;
    end else begin
      if (seq_irq_done_i) irq_sticky_q <= 1'b1;
      if (cmd_valid_q && cmd_ready_i) cmd_valid_q <= 1'b0;

      if (s_axil_bvalid_o && s_axil_bready_i) s_axil_bvalid_o <= 1'b0;
      if (aw_hs && w_hs) begin
        unique case (s_axil_awaddr_i[7:0])
          8'h00: begin
            if (s_axil_wstrb_i[0]) begin
              coll_en_q <= s_axil_wdata_i[1];
              if (s_axil_wdata_i[0]) begin
                cmd_valid_q  <= 1'b1;
                irq_sticky_q <= 1'b0;
              end
            end
          end
          8'h04: pod_mask_q  <= s_axil_wdata_i[N_PODS-1:0];
          8'h08: layer_cnt_q <= s_axil_wdata_i[15:0];
          8'h0C: tx_beats_q  <= s_axil_wdata_i[15:0];
          default: ;
        endcase
        s_axil_bvalid_o <= 1'b1;
      end

      if (s_axil_rvalid_o && s_axil_rready_i) s_axil_rvalid_o <= 1'b0;
      if (ar_hs) begin
        unique case (s_axil_araddr_i[7:0])
          8'h00: s_axil_rdata_o <= {30'd0, coll_en_q, cmd_valid_q};
          8'h04: s_axil_rdata_o <= {{(32-N_PODS){1'b0}}, pod_mask_q};
          8'h08: s_axil_rdata_o <= {16'd0, layer_cnt_q};
          8'h0C: s_axil_rdata_o <= {16'd0, tx_beats_q};
          8'h10: s_axil_rdata_o <= {23'd0, cmd_ready_i, 6'd0, irq_sticky_q, seq_busy_i};
          8'h14: s_axil_rdata_o <= {16'd0, perf_layers_done_i};
          8'h18: s_axil_rdata_o <= perf_total_cyc_i;
          8'h1C: s_axil_rdata_o <= {16'd0, perf_coll_cnt_i};
          8'h20: s_axil_rdata_o <= noc_rx_beats_i;
          default: s_axil_rdata_o <= 32'hDEAD_BEEF;
        endcase
        s_axil_rvalid_o <= 1'b1;
      end
    end
  end

endmodule
