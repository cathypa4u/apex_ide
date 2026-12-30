// =============================================================================
// APEX Spatz-32 Concurrent Dual-Mode VLSU & 4-Deep Shadow-FIFO SSR Streamer (v17)
// -----------------------------------------------------------------------------
// Supports TRUE CONCURRENT Mode A (Std RVV VLSU) & Mode B (SSR Streamer)
// with 0-CYCLE DYNAMIC SWITCHING + 4-Deep Command Queue:
//   - Per-cycle arbiter shares the 1024-bit TCDM port between Mode A & Mode B
//     (Priority: SSR Write Drain > Mode A Std RVV > SSR Read Prefetch).
//   - 4-Deep Shadow-FIFO (CMD_QUEUE_DEPTH=4): Fire-and-Forget epilogue queuing
//     consistent with GEMM & xDMA (`0x40[2]` = PUSH_AND_RESET_SHADOW,
//     `0x40[3]` = SOFT_RESET, `0x44[12]` = can_push, `0x44[15:13]` = qcnt).
// =============================================================================
module apex_spatz_vlsu_streamer
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned DATA_W          = APEX_SPATZ_DLEN,
  parameter int unsigned ADDR_W          = 32,
  parameter int unsigned FIFO_DEPTH      = APEX_SPATZ_SSR_FIFO,
  parameter int unsigned CMD_QUEUE_DEPTH = 4,
  parameter bit          MICRO_RESHUF_EN = APEX_FU2_MICRO_RESHUF_EN
)(
  input  logic                  clk_i,
  input  logic                  rst_ni,

  input  logic                  reg_req_i,
  input  logic                  reg_we_i,
  input  logic [7:0]            reg_addr_i,
  input  logic [31:0]           reg_wdata_i,
  output logic                  reg_gnt_o,
  output logic                  reg_rvalid_o,
  output logic [31:0]           reg_rdata_o,

  // Mode A: Standard RVV VLSU Port (concurrently active with Mode B!)
  input  logic                  rvv_req_i,
  output logic                  rvv_gnt_o,
  input  logic                  rvv_we_i,
  input  logic [ADDR_W-1:0]     rvv_addr_i,
  input  logic [DATA_W-1:0]     rvv_wdata_i,
  output logic [DATA_W-1:0]     rvv_rdata_o,
  output logic                  rvv_rvalid_o,

  // Mode B: VRF-Bypass SSR Ports (v28 RD0, v30 WR0)
  input  logic                  ssr_rd0_pop_i,
  output logic                  ssr_rd0_valid_o,
  output logic [DATA_W-1:0]     ssr_rd0_data_o,

  input  logic                  ssr_wr0_push_i,
  output logic                  ssr_wr0_ready_o,
  input  logic [DATA_W-1:0]     ssr_wr0_data_i,

  // Unified 1024-bit Wide Port to Superbank L1 TCDM
  output logic                  tcdm_req_o,
  input  logic                  tcdm_gnt_i,
  output logic                  tcdm_we_o,
  output logic [ADDR_W-1:0]     tcdm_addr_o,
  output logic [DATA_W-1:0]     tcdm_wdata_o,
  input  logic [DATA_W-1:0]     tcdm_rdata_i,
  input  logic                  tcdm_rvalid_i,

  output logic [2:0]            spatz_in_fmt_o,
  output logic                  ssr_active_o,
  output logic                  stream_fence_done_o,
  output logic                  fifo_space_o,
  output logic                  cmd_done_pulse_o,
  input  logic [3:0]            evt_irq_vec_i
);

  localparam int unsigned PTR_W     = (FIFO_DEPTH > 1) ? $clog2(FIFO_DEPTH) : 1;
  localparam int unsigned LINE_B    = DATA_W / 8;
  localparam int unsigned TAG_D     = 16;
  localparam int unsigned TAG_W     = 4;
  localparam int unsigned EFF_DEPTH = (CMD_QUEUE_DEPTH < 1) ? 1 : CMD_QUEUE_DEPTH;
  localparam int unsigned QPTR_W    = (EFF_DEPTH > 1) ? $clog2(EFF_DEPTH) : 1;
  localparam int unsigned QCNT_W    = $clog2(EFF_DEPTH + 1);

  typedef struct packed {
    logic [ADDR_W-1:0] rd0_base;
    logic [15:0]       rd0_stride;
    logic [15:0]       rd0_bound;
    logic [ADDR_W-1:0] wr0_base;
    logic [15:0]       wr0_stride;
    logic [15:0]       wr0_bound;
    logic [2:0]        in_fmt;
    logic [2:0]        micro_mode;
    logic [1:0]        micro_elem_w;
    logic [2:0]        micro_shift;
  } apex_ssr_desc_t;

  function automatic apex_ssr_desc_t ssr_default_desc();
    apex_ssr_desc_t d;
    d = '0;
    d.rd0_stride   = LINE_B[15:0];
    d.wr0_stride   = LINE_B[15:0];
    d.micro_elem_w = 2'd3;
    return d;
  endfunction

  apex_ssr_desc_t    shadow_q, act_q;
  apex_ssr_desc_t    cmd_fifo_q  [0:EFF_DEPTH-1];
  logic [3:0]        fifo_wait_q [0:EFF_DEPTH-1];
  logic [3:0]        evt_seen_q;
  logic [QPTR_W-1:0] q_wptr_q, q_rptr_q;
  logic [QCNT_W-1:0] q_cnt_q;

  logic              ssr_en_q, rd0_run_q, wr0_run_q, rvalid_q;
  logic [ADDR_W-1:0] rd0_addr_q, wr0_addr_q;
  logic [15:0]       rd0_rem_q, wr0_rem_q;
  logic [31:0]       rdata_q, perf_ssr_beats_q;

  logic [DATA_W-1:0] rd0_fifo_q [0:FIFO_DEPTH-1];
  logic [PTR_W-1:0]  rd0_wptr_q, rd0_rptr_q;
  logic [PTR_W:0]    rd0_cnt_q, inflight_ssr_rd_q;

  logic [DATA_W-1:0] wr0_fifo_q [0:FIFO_DEPTH-1];
  logic [PTR_W-1:0]  wr0_wptr_q, wr0_rptr_q;
  logic [PTR_W:0]    wr0_cnt_q;

  // Owner-Tag FIFO: 0 = Mode A (Std RVV), 1 = Mode B (SSR RD0)
  logic [TAG_D-1:0]  rd_owner_fifo_q;
  logic [TAG_W-1:0]  tag_wptr_q, tag_rptr_q;
  logic [TAG_W:0]    tag_cnt_q;

  wire tag_full  = (tag_cnt_q == (TAG_W+1)'(TAG_D));
  wire tag_empty = (tag_cnt_q == '0);
  wire rd0_full  = ((rd0_cnt_q + inflight_ssr_rd_q) >= (PTR_W+1)'(FIFO_DEPTH));
  wire rd0_empty = (rd0_cnt_q == '0);
  wire wr0_full  = (wr0_cnt_q >= (PTR_W+1)'(FIFO_DEPTH));
  wire wr0_empty = (wr0_cnt_q == '0);

  wire q_empty     = (q_cnt_q == QCNT_W'(0));
  wire q_full      = (q_cnt_q == QCNT_W'(EFF_DEPTH));
  wire engine_busy = rd0_run_q || wr0_run_q || !wr0_empty || (inflight_ssr_rd_q != '0);
  wire do_soft_rst = reg_req_i && reg_we_i && (reg_addr_i == 8'h40) && reg_wdata_i[3];
  wire head_evt_met = ((fifo_wait_q[q_rptr_q] & ~(evt_seen_q | evt_irq_vec_i)) == 4'b0000);
  wire do_pop       = !do_soft_rst && !engine_busy && !q_empty && head_evt_met;
  wire can_push    = !q_full || do_pop;
  wire do_push     = !do_soft_rst && reg_req_i && reg_we_i && (reg_addr_i == 8'h40) &&
                     (reg_wdata_i[1] || reg_wdata_i[2]) && can_push &&
                     ((shadow_q.rd0_bound != 16'd0) || (shadow_q.wr0_bound != 16'd0));
  wire do_push_rst = do_push && reg_wdata_i[2];
  wire [2:0] qcnt3 = q_cnt_q[2:0];

  wire ssr_wr_req = ssr_en_q && wr0_run_q && !wr0_empty;
  wire ssr_rd_req = ssr_en_q && rd0_run_q && !rd0_full && !tag_full;
  wire rvv_ok     = rvv_req_i && (rvv_we_i || !tag_full);

  // Per-cycle priority arbiter: SSR WR Drain > Mode A Std RVV > SSR RD Prefetch
  wire grant_ssr_wr = ssr_wr_req;
  wire grant_rvv    = !grant_ssr_wr && rvv_ok;
  wire grant_ssr_rd = !grant_ssr_wr && !grant_rvv && ssr_rd_req;

  logic [DATA_W-1:0] rd0_reshuf_data;
  generate
    if (MICRO_RESHUF_EN) begin : gen_vpu_micro_reshuf
      apex_micro_reshuffler #(.DATA_W(DATA_W), .SLICE_W(APEX_MICRO_SLICE_BITS)) u_micro_reshuf (
        .mode_i(act_q.micro_mode), .elem_width_i(act_q.micro_elem_w), .shift_amt_i(act_q.micro_shift),
        .data_i(rd0_fifo_q[rd0_rptr_q]), .data_o(rd0_reshuf_data)
      );
    end else begin : gen_vpu_no_micro_reshuf
      assign rd0_reshuf_data = rd0_fifo_q[rd0_rptr_q];
    end
  endgenerate

  assign reg_gnt_o           = reg_req_i;
  assign reg_rvalid_o        = rvalid_q;
  assign reg_rdata_o         = rdata_q;
  assign spatz_in_fmt_o      = act_q.in_fmt;

  assign tcdm_req_o          = grant_ssr_wr || grant_rvv || grant_ssr_rd;
  assign tcdm_we_o           = grant_ssr_wr ? 1'b1 : (grant_rvv ? rvv_we_i : 1'b0);
  assign tcdm_addr_o         = grant_ssr_wr ? wr0_addr_q : (grant_rvv ? rvv_addr_i : rd0_addr_q);
  assign tcdm_wdata_o        = grant_ssr_wr ? wr0_fifo_q[wr0_rptr_q] : rvv_wdata_i;

  assign rvv_gnt_o           = grant_rvv && tcdm_gnt_i;
  assign rvv_rdata_o         = tcdm_rdata_i;
  assign rvv_rvalid_o        = tcdm_rvalid_i && !tag_empty && (rd_owner_fifo_q[tag_rptr_q] == 1'b0);

  assign ssr_rd0_valid_o     = !rd0_empty;
  assign ssr_rd0_data_o      = rd0_reshuf_data;
  assign ssr_wr0_ready_o     = !wr0_full;
  assign ssr_active_o        = engine_busy || !q_empty;
  logic engine_busy_d1_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) engine_busy_d1_q <= 1'b0;
    else         engine_busy_d1_q <= engine_busy;
  end
  assign cmd_done_pulse_o    = engine_busy_d1_q && !engine_busy;
  assign stream_fence_done_o = !ssr_active_o;
  assign fifo_space_o        = can_push;

  wire ssr_wr_fire = grant_ssr_wr && tcdm_gnt_i;
  wire ssr_rd_fire = grant_ssr_rd && tcdm_gnt_i;
  wire rvv_rd_fire = grant_rvv && !rvv_we_i && tcdm_gnt_i;
  wire any_rd_fire = ssr_rd_fire || rvv_rd_fire;

  wire rd0_push    = tcdm_rvalid_i && !tag_empty && (rd_owner_fifo_q[tag_rptr_q] == 1'b1);
  wire rd0_pop     = ssr_rd0_pop_i && !rd0_empty;
  wire wr0_push    = ssr_wr0_push_i && !wr0_full;
  wire wr0_pop     = ssr_wr_fire;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      shadow_q <= ssr_default_desc();
      act_q    <= ssr_default_desc();
      for (int i = 0; i < EFF_DEPTH; i++) begin
        cmd_fifo_q[i]  <= '0;
        fifo_wait_q[i] <= 4'b0000;
      end
      evt_seen_q <= 4'b0000;
      q_wptr_q <= '0; q_rptr_q <= '0; q_cnt_q <= '0;
      ssr_en_q <= 1'b0;
      rd0_addr_q <= '0; rd0_rem_q <= 16'd0; rd0_run_q <= 1'b0;
      wr0_addr_q <= '0; wr0_rem_q <= 16'd0; wr0_run_q <= 1'b0;
      rd0_wptr_q <= '0; rd0_rptr_q <= '0; rd0_cnt_q <= '0; inflight_ssr_rd_q <= '0;
      wr0_wptr_q <= '0; wr0_rptr_q <= '0; wr0_cnt_q <= '0;
      rd_owner_fifo_q <= '0; tag_wptr_q <= '0; tag_rptr_q <= '0; tag_cnt_q <= '0;
      perf_ssr_beats_q <= 32'd0; rvalid_q <= 1'b0; rdata_q <= 32'd0;
    end else begin
      rvalid_q <= reg_req_i && reg_gnt_o;

      if (do_soft_rst) begin
        shadow_q <= ssr_default_desc();
        act_q    <= ssr_default_desc();
        q_wptr_q <= '0; q_rptr_q <= '0; q_cnt_q <= '0;
        ssr_en_q <= 1'b0;
        rd0_addr_q <= '0; rd0_rem_q <= 16'd0; rd0_run_q <= 1'b0;
        wr0_addr_q <= '0; wr0_rem_q <= 16'd0; wr0_run_q <= 1'b0;
        rd0_wptr_q <= '0; rd0_rptr_q <= '0; rd0_cnt_q <= '0; inflight_ssr_rd_q <= '0;
        wr0_wptr_q <= '0; wr0_rptr_q <= '0; wr0_cnt_q <= '0;
        rd_owner_fifo_q <= '0; tag_wptr_q <= '0; tag_rptr_q <= '0; tag_cnt_q <= '0;
        evt_seen_q <= 4'b0000;
      end else begin
        // Owner-Tag FIFO update
        if (any_rd_fire) begin
          rd_owner_fifo_q[tag_wptr_q] <= ssr_rd_fire;
          tag_wptr_q <= tag_wptr_q + TAG_W'(1);
        end
        if (tcdm_rvalid_i && !tag_empty) begin
          tag_rptr_q <= tag_rptr_q + TAG_W'(1);
        end
        tag_cnt_q <= tag_cnt_q + (any_rd_fire ? {{TAG_W{1'b0}}, 1'b1} : '0)
                               - ((tcdm_rvalid_i && !tag_empty) ? {{TAG_W{1'b0}}, 1'b1} : '0);

        inflight_ssr_rd_q <= inflight_ssr_rd_q + (ssr_rd_fire ? {{PTR_W{1'b0}}, 1'b1} : '0)
                                               - (rd0_push    ? {{PTR_W{1'b0}}, 1'b1} : '0);

        if (rd0_push) begin rd0_fifo_q[rd0_wptr_q] <= tcdm_rdata_i; rd0_wptr_q <= rd0_wptr_q + 1'b1; end
        if (rd0_pop)  rd0_rptr_q <= rd0_rptr_q + 1'b1;
        rd0_cnt_q <= rd0_cnt_q + (rd0_push ? {{PTR_W{1'b0}}, 1'b1} : '0) - (rd0_pop ? {{PTR_W{1'b0}}, 1'b1} : '0);

        if (wr0_push) begin wr0_fifo_q[wr0_wptr_q] <= ssr_wr0_data_i; wr0_wptr_q <= wr0_wptr_q + 1'b1; end
        if (wr0_pop)  wr0_rptr_q <= wr0_rptr_q + 1'b1;
        wr0_cnt_q <= wr0_cnt_q + (wr0_push ? {{PTR_W{1'b0}}, 1'b1} : '0) - (wr0_pop ? {{PTR_W{1'b0}}, 1'b1} : '0);

        if (ssr_rd_fire) begin
          perf_ssr_beats_q <= perf_ssr_beats_q + 32'd1;
          rd0_addr_q <= rd0_addr_q + {16'd0, act_q.rd0_stride};
          if (rd0_rem_q == 16'd1) begin rd0_run_q <= 1'b0; rd0_rem_q <= 16'd0; end
          else rd0_rem_q <= rd0_rem_q - 16'd1;
        end
        if (ssr_wr_fire) begin
          perf_ssr_beats_q <= perf_ssr_beats_q + 32'd1;
          wr0_addr_q <= wr0_addr_q + {16'd0, act_q.wr0_stride};
          if (wr0_rem_q == 16'd1) begin wr0_run_q <= 1'b0; wr0_rem_q <= 16'd0; end
          else wr0_rem_q <= wr0_rem_q - 16'd1;
        end

        // 4-Deep Command Queue Push / Pop
        if (do_push) begin
          cmd_fifo_q[q_wptr_q]  <= shadow_q;
          fifo_wait_q[q_wptr_q] <= reg_wdata_i[11:8];
          if (EFF_DEPTH > 1) q_wptr_q <= q_wptr_q + QPTR_W'(1);
          if (do_push_rst) shadow_q <= ssr_default_desc();
        end
        if (!do_pop) evt_seen_q <= evt_seen_q | evt_irq_vec_i;
        if (do_pop) begin
          evt_seen_q <= 4'b0000;
          act_q <= cmd_fifo_q[q_rptr_q];
          if (cmd_fifo_q[q_rptr_q].rd0_bound != 16'd0) begin
            rd0_addr_q <= cmd_fifo_q[q_rptr_q].rd0_base;
            rd0_rem_q  <= cmd_fifo_q[q_rptr_q].rd0_bound;
            rd0_run_q  <= 1'b1;
          end
          if (cmd_fifo_q[q_rptr_q].wr0_bound != 16'd0) begin
            wr0_addr_q <= cmd_fifo_q[q_rptr_q].wr0_base;
            wr0_rem_q  <= cmd_fifo_q[q_rptr_q].wr0_bound;
            wr0_run_q  <= 1'b1;
          end
          if (EFF_DEPTH > 1) q_rptr_q <= q_rptr_q + QPTR_W'(1);
        end
        unique case ({do_push, do_pop})
          2'b10:   q_cnt_q <= q_cnt_q + QCNT_W'(1);
          2'b01:   q_cnt_q <= q_cnt_q - QCNT_W'(1);
          default: q_cnt_q <= q_cnt_q;
        endcase

        if (reg_req_i && reg_we_i) begin
          unique case (reg_addr_i)
            8'h00: shadow_q.rd0_base   <= reg_wdata_i;
            8'h04: shadow_q.rd0_stride <= reg_wdata_i[15:0];
            8'h08: shadow_q.rd0_bound  <= reg_wdata_i[15:0];
            8'h10: shadow_q.wr0_base   <= reg_wdata_i;
            8'h14: shadow_q.wr0_stride <= reg_wdata_i[15:0];
            8'h18: shadow_q.wr0_bound  <= reg_wdata_i[15:0];
            8'h3C: begin
              shadow_q.in_fmt       <= reg_wdata_i[2:0];
              shadow_q.micro_mode   <= reg_wdata_i[5:3];
              shadow_q.micro_elem_w <= reg_wdata_i[7:6];
              shadow_q.micro_shift  <= reg_wdata_i[10:8];
            end
            8'h40: ssr_en_q <= reg_wdata_i[0];
            default: ;
          endcase
        end else if (reg_req_i && !reg_we_i) begin
          unique case (reg_addr_i)
            8'h44: rdata_q <= {16'd0, qcnt3, can_push, 9'd0, stream_fence_done_o, ssr_active_o, ssr_en_q};
            8'h48: rdata_q <= perf_ssr_beats_q;
            default: rdata_q <= 32'd0;
          endcase
        end
      end
    end
  end

endmodule
