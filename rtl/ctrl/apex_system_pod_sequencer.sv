// =============================================================================
// APEX-LLM v52 System Pod Sequencer & Host CPU Offload Controller
// -----------------------------------------------------------------------------
// Sits between the System Top Control CPU (CV64A6 / CV32E40X) and N_PODS Pods:
//   - Single Host kick dispatches `layer_cnt_i` consecutive LLM layers across
//     `pod_mask_i` without per-layer Host CPU polling/interrupt overhead.
//   - Coordinates optional HeMAiA-style xDMA Collective/AllReduce sync AND
//     configurable inter-chiplet D2D (UCIe) barrier latency.
//   - Emits a single `irq_done_o` event (for MAGIA WFE / Host IRQ) on completion.
// =============================================================================
`timescale 1ns/1ps
module apex_system_pod_sequencer #(
  parameter int unsigned N_PODS       = 4,
  parameter int unsigned D2D_UCIE_EN  = 0,
  parameter int unsigned D2D_LAT_CYC  = 12
)(
  input  logic                  clk_i,
  input  logic                  rst_ni,

  // Host Control CPU Kick Interface
  input  logic                  cmd_valid_i,
  output logic                  cmd_ready_o,
  input  logic [N_PODS-1:0]     cmd_pod_mask_i,
  input  logic [15:0]           cmd_layer_cnt_i,
  input  logic                  cmd_coll_en_i,

  // Per-Pod Dispatch & Completion Handshake
  output logic [N_PODS-1:0]     pod_start_o,
  input  logic [N_PODS-1:0]     pod_done_i,

  // HeMAiA xDMA Collective Offload Trigger
  output logic                  coll_start_o,
  input  logic                  coll_done_i,

  // Completion IRQ (connects to Host CPU / Event Unit WFE)
  output logic                  irq_done_o,
  output logic                  busy_o,

  // Telemetry Counters
  output logic [15:0]           perf_layers_done_o,
  output logic [31:0]           perf_total_cyc_o,
  output logic [15:0]           perf_coll_sync_cnt_o,
  output logic [2:0]            dbg_state_o
);

  typedef enum logic [2:0] {
    ST_IDLE       = 3'd0,
    ST_DISPATCH   = 3'd1,
    ST_WAIT_PODS  = 3'd2,
    ST_COLL_SYNC  = 3'd3,
    ST_D2D_WAIT   = 3'd4,
    ST_DONE       = 3'd5
  } state_e;

  state_e state_q, state_d;
  logic [N_PODS-1:0] pod_mask_q, pod_seen_q;
  logic [15:0]       layer_target_q, layer_done_q, coll_cnt_q;
  logic              coll_en_q;
  logic [31:0]       cyc_cnt_q;
  logic [7:0]        d2d_cnt_q;

  assign cmd_ready_o          = (state_q == ST_IDLE);
  assign busy_o               = (state_q != ST_IDLE);
  assign irq_done_o           = (state_q == ST_DONE);
  assign perf_layers_done_o   = layer_done_q;
  assign perf_total_cyc_o     = cyc_cnt_q;
  assign perf_coll_sync_cnt_o = coll_cnt_q;
  assign dbg_state_o          = state_q;

  always_comb begin
    state_d      = state_q;
    pod_start_o  = '0;
    coll_start_o = 1'b0;

    unique case (state_q)
      ST_IDLE: begin
        if (cmd_valid_i && (cmd_layer_cnt_i != 16'd0) && (cmd_pod_mask_i != '0))
          state_d = ST_DISPATCH;
      end
      ST_DISPATCH: begin
        pod_start_o = pod_mask_q;
        state_d     = ST_WAIT_PODS;
      end
      ST_WAIT_PODS: begin
        if (((pod_seen_q | pod_done_i) & pod_mask_q) == pod_mask_q) begin
          if (coll_en_q)
            state_d = ST_COLL_SYNC;
          else if (D2D_UCIE_EN != 0)
            state_d = ST_D2D_WAIT;
          else if ((layer_done_q + 16'd1) >= layer_target_q)
            state_d = ST_DONE;
          else
            state_d = ST_DISPATCH;
        end
      end
      ST_COLL_SYNC: begin
        coll_start_o = 1'b1;
        if (coll_done_i) begin
          if (D2D_UCIE_EN != 0)
            state_d = ST_D2D_WAIT;
          else if ((layer_done_q + 16'd1) >= layer_target_q)
            state_d = ST_DONE;
          else
            state_d = ST_DISPATCH;
        end
      end
      ST_D2D_WAIT: begin
        if (d2d_cnt_q + 8'd1 >= D2D_LAT_CYC[7:0]) begin
          if ((layer_done_q + 16'd1) >= layer_target_q)
            state_d = ST_DONE;
          else
            state_d = ST_DISPATCH;
        end
      end
      ST_DONE: begin
        state_d = ST_IDLE;
      end
      default: state_d = ST_IDLE;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q        <= ST_IDLE;
      pod_mask_q     <= '0;
      pod_seen_q     <= '0;
      layer_target_q <= '0;
      layer_done_q   <= '0;
      coll_cnt_q     <= '0;
      coll_en_q      <= 1'b0;
      cyc_cnt_q      <= '0;
      d2d_cnt_q      <= '0;
    end else begin
      state_q <= state_d;

      if (state_q == ST_IDLE && cmd_valid_i && (cmd_layer_cnt_i != 16'd0) && (cmd_pod_mask_i != '0)) begin
        pod_mask_q     <= cmd_pod_mask_i;
        pod_seen_q     <= '0;
        layer_target_q <= cmd_layer_cnt_i;
        layer_done_q   <= '0;
        coll_cnt_q     <= '0;
        coll_en_q      <= cmd_coll_en_i;
        cyc_cnt_q      <= '0;
        d2d_cnt_q      <= '0;
      end else if (state_q != ST_IDLE) begin
        cyc_cnt_q <= cyc_cnt_q + 32'd1;
      end

      if (state_q == ST_DISPATCH) begin
        pod_seen_q <= '0;
        d2d_cnt_q  <= '0;
      end else if (state_q == ST_WAIT_PODS) begin
        pod_seen_q <= pod_seen_q | pod_done_i;
      end

      if (state_q == ST_COLL_SYNC && coll_done_i) begin
        coll_cnt_q <= coll_cnt_q + 16'd1;
      end

      if (state_q == ST_D2D_WAIT) begin
        d2d_cnt_q <= d2d_cnt_q + 8'd1;
      end

      // Increment completed layer counter on every transition out of layer tail
      if ((state_q == ST_WAIT_PODS && (((pod_seen_q | pod_done_i) & pod_mask_q) == pod_mask_q) && !coll_en_q && (D2D_UCIE_EN == 0)) ||
          (state_q == ST_COLL_SYNC && coll_done_i && (D2D_UCIE_EN == 0)) ||
          (state_q == ST_D2D_WAIT  && (d2d_cnt_q + 8'd1 >= D2D_LAT_CYC[7:0]))) begin
        layer_done_q <= layer_done_q + 16'd1;
      end
    end
  end

endmodule
