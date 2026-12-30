// =============================================================================
// APEX-LLM v49: Hardware Event Unit (Wraps Upstream `event_unit_flex`)
// -----------------------------------------------------------------------------
// - Provides the APEX MBOX+0xD0..0xDC mask/pending/W1C/WFE MMIO register bank.
// - When `USE_UPSTREAM_EVENT_UNIT` is defined, additionally binds the REAL
//   upstream PULP/MAGIA `event_unit_top` (`event_unit_flex` via
//   `XBAR_PERIPH_BUS`) and merges its hardware IRQ / clock-enable wakeup outputs
//   with the APEX fast-path event lines.
//   - 16-bit Event Input Vector `evt_i`:
//       [0] GEMM_DONE    [1] XDMA_DONE    [2] VPU_DONE       [3] RVV_CC_DONE
//       [4] FSYNC_ACK    [5] KV_COMP_DONE [6] VENT_DONE      [7] CMD_RING_DONE
//       [15:8] SW / Host / Multi-Tile Events
// =============================================================================
`timescale 1ns/1ps

module apex_event_unit #(
  parameter int unsigned NUM_EVENTS = 16
)(
  input  logic                  clk_i,
  input  logic                  rst_ni,

  // MMIO Register Port (MBOX+0xD0..0xDC)
  input  logic                  cfg_req_i,
  input  logic                  cfg_we_i,
  input  logic [3:0]            cfg_addr_i,
  input  logic [31:0]           cfg_wdata_i,
  output logic [31:0]           cfg_rdata_o,

  // Hardware Event Pulse Inputs (FU Done, FractalSync Ack, KV/Ventaglio, Host)
  input  logic [NUM_EVENTS-1:0] evt_i,

  // Core 0 / Core 1 IRQ & WFE Wakeup Outputs
  output logic [31:0]           core0_irq_o,
  output logic                  core0_wfe_wake_o,
  output logic                  core1_wfe_wake_o,
  output logic [NUM_EVENTS-1:0] evt_pending_o
);

  logic [NUM_EVENTS-1:0] evt_mask_q;
  logic [NUM_EVENTS-1:0] evt_pending_q;
  logic                  core0_wfe_armed_q;
  logic                  core1_wfe_armed_q;
  logic [15:0]           evt_total_cnt_q;

`ifdef USE_UPSTREAM_EVENT_UNIT
  // Real upstream `pulp-platform/event_unit_flex` (`event_unit_top`)
  XBAR_PERIPH_BUS #(.ID_WIDTH(2)) eu_speriph_if ();
  XBAR_PERIPH_BUS #(.ID_WIDTH(2)) eu_direct_if [0:0] ();

  logic [0:0]       eu_core_irq_req;
  logic [0:0][4:0]  eu_core_irq_id;
  logic [0:0]       eu_core_clk_en;
  logic [0:0]       eu_core_dbg_req;
  logic             eu_soc_ready;

  assign eu_speriph_if.req   = 1'b0;
  assign eu_speriph_if.add   = 32'd0;
  assign eu_speriph_if.wen   = 1'b1;
  assign eu_speriph_if.wdata = 32'd0;
  assign eu_speriph_if.be    = 4'd0;
  assign eu_speriph_if.id    = '0;

  assign eu_direct_if[0].req   = 1'b0;
  assign eu_direct_if[0].add   = 32'd0;
  assign eu_direct_if[0].wen   = 1'b1;
  assign eu_direct_if[0].wdata = 32'd0;
  assign eu_direct_if[0].be    = 4'd0;
  assign eu_direct_if[0].id    = '0;

  event_unit_top #(
    .NB_CORES        ( 1  ),
    .NB_SW_EVT       ( 1  ),
    .NB_BARR         ( 2  ),
    .NB_HW_MUT       ( 2  ),
    .MUTEX_MSG_W     ( 32 ),
    .DISP_FIFO_DEPTH ( 1  ),
    .PER_ID_WIDTH    ( 2  ),
    .EVNT_WIDTH      ( 8  ),
    .SOC_FIFO_DEPTH  ( 4  )
  ) u_upstream_event_unit (
    .clk_i                  ( clk_i                                  ),
    .rst_ni                 ( rst_ni                                 ),
    .test_mode_i            ( 1'b0                                   ),
    .acc_events_i           ( evt_i[3:0]                             ),
    .dma_events_i           ( {evt_i[5], evt_i[1]}                   ),
    .timer_events_i         ( 2'b00                                  ),
    .cluster_events_i       ( {{(32-NUM_EVENTS){1'b0}}, evt_i}       ),
    .core_irq_req_o         ( eu_core_irq_req                        ),
    .core_irq_id_o          ( eu_core_irq_id                         ),
    .core_irq_ack_i         ( 1'b0                                   ),
    .core_irq_ack_id_i      ( 5'd0                                   ),
    .core_busy_i            ( 1'b1                                   ),
    .core_clock_en_o        ( eu_core_clk_en                         ),
    .dbg_req_i              ( 1'b0                                   ),
    .core_dbg_req_o         ( eu_core_dbg_req                        ),
    .soc_periph_evt_valid_i ( evt_i[4]                               ),
    .soc_periph_evt_ready_o ( eu_soc_ready                           ),
    .soc_periph_evt_data_i  ( {4'd0, evt_i[4], evt_i[6], evt_i[7], 1'b0} ),
    .speriph_slave          ( eu_speriph_if                          ),
    .eu_direct_link         ( eu_direct_if                           )
  );
  wire up_eu_irq = eu_core_irq_req[0];
`else
  wire up_eu_irq = 1'b0;
`endif

  wire [NUM_EVENTS-1:0] masked_pending = evt_pending_q & evt_mask_q;
  wire                  any_masked_evt = |masked_pending | up_eu_irq;

  assign evt_pending_o    = evt_pending_q;
  assign core0_wfe_wake_o = any_masked_evt;
  assign core1_wfe_wake_o = masked_pending[3] || masked_pending[6] || masked_pending[8];
  // Map masked events to CV32E40X fast interrupt lines [31:16]
  assign core0_irq_o      = {masked_pending, 16'd0};

  always_comb begin
    case (cfg_addr_i)
      4'h0: cfg_rdata_o = {{(32-NUM_EVENTS){1'b0}}, evt_mask_q};
      4'h4: cfg_rdata_o = {{(32-NUM_EVENTS){1'b0}}, evt_pending_q};
      4'h8: cfg_rdata_o = {{(32-NUM_EVENTS){1'b0}}, masked_pending};
      4'hC: cfg_rdata_o = {evt_total_cnt_q, 14'd0, core1_wfe_armed_q, core0_wfe_armed_q};
      default: cfg_rdata_o = 32'd0;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      evt_mask_q        <= 16'h00FF; // Default: enable HW FU + FractalSync events [7:0]
      evt_pending_q     <= '0;
      core0_wfe_armed_q <= 1'b0;
      core1_wfe_armed_q <= 1'b0;
      evt_total_cnt_q   <= 16'd0;
    end else begin
      logic [NUM_EVENTS-1:0] next_pend;
      logic [NUM_EVENTS-1:0] sw_trig;
      sw_trig   = (cfg_req_i && cfg_we_i && (cfg_addr_i == 4'h8)) ? cfg_wdata_i[NUM_EVENTS-1:0] : '0;
      next_pend = evt_pending_q | evt_i | sw_trig;

      // W1C (Write-1-to-Clear) on 0x4
      if (cfg_req_i && cfg_we_i && (cfg_addr_i == 4'h4)) begin
        next_pend = (next_pend & ~cfg_wdata_i[NUM_EVENTS-1:0]) | evt_i;
      end
      evt_pending_q <= next_pend;

      if (|(evt_i | sw_trig)) begin
        evt_total_cnt_q <= evt_total_cnt_q + 16'd1;
      end

      if (cfg_req_i && cfg_we_i) begin
        case (cfg_addr_i)
          4'h0: evt_mask_q <= cfg_wdata_i[NUM_EVENTS-1:0];
          4'hC: begin
            core0_wfe_armed_q <= cfg_wdata_i[0];
            core1_wfe_armed_q <= cfg_wdata_i[1];
          end
          default: ;
        endcase
      end

      // Auto-clear WFE armed flags upon wake
      if (any_masked_evt) core0_wfe_armed_q <= 1'b0;
      if (core1_wfe_wake_o) core1_wfe_armed_q <= 1'b0;
    end
  end

endmodule
