// =============================================================================
// APEX-SNAX Hybrid Shadow-FIFO CSR + Event-Driven WFE/Watermark IRQ (v11-v7)
// -----------------------------------------------------------------------------
// Combines the best of SNAX Shadow CSR & v7 Command Queue:
//   1. Shadow Staging (shadow_q): Delta-Write + 1-write COMMIT (0x20)
//   2. Parameterized Command FIFO (CMD_QUEUE_DEPTH = 1/2/4/8): Fire-and-Forget
//      multi-tile burst (e.g., Q/K/V/O or 4-Head Attention) with ZERO polling
//   3. Event-Driven WFE / Watermark IRQs:
//      - evt_queue_empty_o (Batch Complete: engine idle & FIFO empty)
//      - evt_fifo_space_o  (FIFO Not Full: >= 1 slot free)
//      - evt_done_irq_o    (Masked combined IRQ -> MAGIA Event Unit WFE)
//   4. 100% Backward Compatible with existing v10/v11 MMIO register map
// =============================================================================
module apex_snax_shadow_csr
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned CMD_QUEUE_DEPTH = APEX_GEMM_CMD_QUEUE_DEPTH
)(
  input  logic            clk_i,
  input  logic            rst_ni,

  input  logic            reg_req_i,
  input  logic            reg_we_i,
  input  logic [7:0]      reg_addr_i,
  input  logic [31:0]     reg_wdata_i,
  output logic            reg_gnt_o,
  output logic            reg_rvalid_o,
  output logic [31:0]     reg_rdata_o,

  output logic            cmd_valid_o,
  input  logic            cmd_ready_i,
  output apex_gemm_desc_t cmd_desc_o,

  input  logic            engine_busy_i,
  input  logic            engine_done_pulse_i,
  input  logic [31:0]     perf_active_cyc_i,
  input  logic [31:0]     perf_stall_cyc_i,

  output logic            evt_done_irq_o,
  output logic            evt_queue_empty_o,
  output logic            evt_fifo_space_o,
  input  logic [3:0]      evt_irq_vec_i // v29 HW Event Chaining [3]=Spatz,[2]=VPU,[1]=xDMA,[0]=GEMM
);

  localparam int unsigned EFF_DEPTH = (CMD_QUEUE_DEPTH < 1) ? 1 : CMD_QUEUE_DEPTH;
  localparam int unsigned PTR_W     = (EFF_DEPTH > 1) ? $clog2(EFF_DEPTH) : 1;
  localparam int unsigned CNT_W     = $clog2(EFF_DEPTH + 1);

  apex_gemm_desc_t shadow_q;
  apex_gemm_desc_t fifo_mem_q  [0:EFF_DEPTH-1];
  logic [3:0]      fifo_wait_q [0:EFF_DEPTH-1];
  logic [3:0]      evt_seen_q;
  logic [PTR_W-1:0] wr_ptr_q, rd_ptr_q;
  logic [CNT_W-1:0] cnt_q;

  logic        irq_en_done_q, irq_en_empty_q, irq_en_space_q;
  logic        pend_done_q, pend_empty_q, pend_space_q;
  logic        prev_busy_q, prev_full_q;
  logic        rvalid_q;
  logic [31:0] rdata_q;

  function automatic apex_gemm_desc_t gemm_default_desc();
    apex_gemm_desc_t d;
    d = '0;
    d.ptr_scale_a   = 32'h000E_0000;
    d.ptr_scale_b   = 32'h000E_4000;
    d.scale_exp_a   = 8'd127;
    d.scale_exp_b   = 8'd127;
    d.stride_a      = 16'(APEX_GEMM_HCI_A_BITS / 8);
    d.stride_b      = 16'(APEX_GEMM_HCI_B_BITS / 8);
    d.stride_c      = 16'(APEX_GEMM_HCI_C_BITS / 8);
    d.loop_m        = 8'd1;
    d.loop_n        = 8'd1;
    d.loop_k        = 8'd1;
    d.loop_batch    = 8'd1;
    return d;
  endfunction

  wire fifo_empty = (cnt_q == CNT_W'(0));
  wire fifo_full  = (cnt_q == CNT_W'(EFF_DEPTH));
  wire head_evt_met = ((fifo_wait_q[rd_ptr_q] & ~(evt_seen_q | evt_irq_vec_i)) == 4'b0000);
  wire do_pop       = !fifo_empty && head_evt_met && cmd_ready_i;
  wire can_push   = !fifo_full || do_pop;
  wire do_soft_rst = reg_req_i && reg_we_i && (reg_addr_i == 8'h20) && reg_wdata_i[1];
  wire do_push     = !do_soft_rst && reg_req_i && reg_we_i && (reg_addr_i == 8'h20) && (reg_wdata_i[0] || reg_wdata_i[2]) && can_push;
  wire do_push_rst = do_push && reg_wdata_i[2];

  wire sys_busy   = engine_busy_i || !fifo_empty;
  wire [3:0] qcnt4 = 4'(cnt_q);

  assign reg_gnt_o         = reg_req_i;
  assign reg_rvalid_o      = rvalid_q;
  assign reg_rdata_o       = rdata_q;
  assign cmd_valid_o       = !fifo_empty && head_evt_met;
  assign cmd_desc_o        = fifo_mem_q[rd_ptr_q];
  assign evt_queue_empty_o = !sys_busy;
  assign evt_fifo_space_o  = can_push;
  assign evt_done_irq_o    = (irq_en_done_q  && (engine_done_pulse_i || pend_done_q)) ||
                             (irq_en_empty_q && pend_empty_q) ||
                             (irq_en_space_q && pend_space_q);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      shadow_q               <= '0;
      shadow_q.ptr_scale_a   <= 32'h000E_0000;
      shadow_q.ptr_scale_b   <= 32'h000E_4000;
      shadow_q.scale_exp_a   <= 8'd127;
      shadow_q.scale_exp_b   <= 8'd127;
      shadow_q.stride_a      <= 16'(APEX_GEMM_HCI_A_BITS / 8);
      shadow_q.stride_b      <= 16'(APEX_GEMM_HCI_B_BITS / 8);
      shadow_q.stride_c      <= 16'(APEX_GEMM_HCI_C_BITS / 8);
      shadow_q.loop_m        <= 8'd1;
      shadow_q.loop_n        <= 8'd1;
      shadow_q.loop_k        <= 8'd1;
      shadow_q.loop_order    <= 1'b0;
      shadow_q.reshuf_mode_a <= 3'd0;
      shadow_q.reshuf_mode_b <= 3'd0;
      shadow_q.zp_a          <= 8'sd0;
      shadow_q.zp_b          <= 8'sd0;
      shadow_q.soa_scale_en  <= 1'b0;
      shadow_q.out_fmt       <= 2'd0;
      shadow_q.c_preload_en  <= 1'b0;
      shadow_q.c_bias        <= 32'd0;
      shadow_q.loop_batch    <= 8'd1;
      shadow_q.batch_stride_a <= 16'd0;
      shadow_q.batch_stride_b <= 16'd0;
      shadow_q.batch_stride_c    <= 16'd0;
      shadow_q.direct_xdma_b_en  <= 1'b0;
      shadow_q.reuse_b_en        <= 1'b0;
      shadow_q.reuse_a_en        <= 1'b0;
      shadow_q.reuse_factor      <= 2'd0;
      shadow_q.temporal_fold_en  <= 1'b0;
      shadow_q.direct_spatz_c_en <= 1'b0;

      for (int i = 0; i < EFF_DEPTH; i++) begin
        fifo_mem_q[i]  <= '0;
        fifo_wait_q[i] <= 4'b0000;
      end
      evt_seen_q <= 4'b0000;
      wr_ptr_q       <= '0;
      rd_ptr_q       <= '0;
      cnt_q          <= '0;

      irq_en_done_q  <= 1'b1;
      irq_en_empty_q <= 1'b0;
      irq_en_space_q <= 1'b0;
      pend_done_q    <= 1'b0;
      pend_empty_q   <= 1'b0;
      pend_space_q   <= 1'b0;
      prev_busy_q    <= 1'b0;
      prev_full_q    <= 1'b0;
      rvalid_q       <= 1'b0;
      rdata_q        <= 32'd0;
    end else begin
      rvalid_q    <= reg_req_i && reg_gnt_o;
      prev_busy_q <= sys_busy;
      prev_full_q <= fifo_full;
      if (!do_soft_rst && !do_pop) evt_seen_q <= evt_seen_q | evt_irq_vec_i;

      // Soft-Reset / Atomic Push-and-Reset-Shadow (Zero Sticky State)
      if (do_soft_rst) begin
        evt_seen_q <= 4'b0000;
        shadow_q     <= gemm_default_desc();
        wr_ptr_q     <= '0;
        rd_ptr_q     <= '0;
        cnt_q        <= '0;
        pend_done_q  <= 1'b0;
        pend_empty_q <= 1'b0;
        pend_space_q <= 1'b0;
      end else begin
      // Command FIFO push / pop
      if (do_push) begin
        fifo_mem_q[wr_ptr_q] <= shadow_q;
        if (EFF_DEPTH > 1) wr_ptr_q <= wr_ptr_q + PTR_W'(1);
        if (do_push_rst) shadow_q <= gemm_default_desc();
      end
      if (do_pop) begin
        if (EFF_DEPTH > 1) rd_ptr_q <= rd_ptr_q + PTR_W'(1);
      end
      unique case ({do_push, do_pop})
        2'b10:   cnt_q <= cnt_q + CNT_W'(1);
        2'b01:   cnt_q <= cnt_q - CNT_W'(1);
        default: cnt_q <= cnt_q;
      endcase

      // Event / Watermark IRQ Latching
      if (engine_done_pulse_i)       pend_done_q  <= 1'b1;
      if (prev_busy_q && !sys_busy)  pend_empty_q <= 1'b1;
      if (prev_full_q && !fifo_full) pend_space_q <= 1'b1;

      // MMIO Writes (Delta-Write to shadow_q + Control)
      if (reg_req_i && reg_we_i) begin
        unique case (reg_addr_i)
          8'h00: shadow_q.ptr_a <= reg_wdata_i;
          8'h04: shadow_q.ptr_b <= reg_wdata_i;
          8'h08: shadow_q.ptr_c <= reg_wdata_i;
          8'h0C: begin
            shadow_q.dim_m <= reg_wdata_i[31:16];
            shadow_q.dim_n <= reg_wdata_i[15:0];
          end
          8'h10: begin
            shadow_q.dim_k <= reg_wdata_i[31:16];
            shadow_q.fmt_a <= reg_wdata_i[5:3];
            shadow_q.fmt_b <= reg_wdata_i[2:0];
          end
          8'h14: begin
            shadow_q.stride_a <= reg_wdata_i[31:16];
            shadow_q.stride_b <= reg_wdata_i[15:0];
          end
          8'h18: begin
            shadow_q.stride_c    <= reg_wdata_i[31:16];
            shadow_q.scale_exp_a <= reg_wdata_i[15:8];
            shadow_q.scale_exp_b <= reg_wdata_i[7:0];
          end
          8'h1C: begin
            shadow_q.reshuf_mode_b <= reg_wdata_i[31:29];
            shadow_q.reshuf_mode_a <= reg_wdata_i[28:26];
            shadow_q.loop_order    <= reg_wdata_i[24];
            shadow_q.loop_m        <= reg_wdata_i[23:16];
            shadow_q.loop_n        <= reg_wdata_i[15:8];
            shadow_q.loop_k        <= reg_wdata_i[7:0];
          end
          8'h20: ; // Handled by do_push above
          8'h28: begin
            irq_en_done_q  <= reg_wdata_i[0];
            if (reg_wdata_i[1]) begin
              pend_done_q  <= 1'b0;
              pend_empty_q <= 1'b0;
              pend_space_q <= 1'b0;
            end
            irq_en_empty_q <= reg_wdata_i[2];
            irq_en_space_q <= reg_wdata_i[3];
          end
          8'h2C: begin // W1C per-event pending status
            if (reg_wdata_i[0]) pend_done_q  <= 1'b0;
            if (reg_wdata_i[1]) pend_empty_q <= 1'b0;
            if (reg_wdata_i[2]) pend_space_q <= 1'b0;
          end
          8'h38: shadow_q.ptr_scale_a <= reg_wdata_i;
          8'h3C: shadow_q.ptr_scale_b <= reg_wdata_i;
          8'h40: begin
            shadow_q.zp_a         <= $signed(reg_wdata_i[7:0]);
            shadow_q.zp_b         <= $signed(reg_wdata_i[15:8]);
            shadow_q.soa_scale_en <= reg_wdata_i[16];
            shadow_q.out_fmt      <= reg_wdata_i[18:17];
            shadow_q.c_preload_en <= reg_wdata_i[19];
          end
          8'h44: begin
            shadow_q.batch_stride_a <= reg_wdata_i[31:16];
            shadow_q.batch_stride_b <= reg_wdata_i[15:0];
          end
          8'h48: begin
            shadow_q.batch_stride_c <= reg_wdata_i[31:16];
            shadow_q.loop_batch     <= reg_wdata_i[7:0];
          end
          8'h4C: shadow_q.c_bias <= reg_wdata_i;
          8'h50,
          8'h60: begin
            shadow_q.direct_xdma_b_en  <= reg_wdata_i[0];
            shadow_q.reuse_b_en        <= reg_wdata_i[1];
            shadow_q.reuse_a_en        <= reg_wdata_i[2];
            shadow_q.reuse_factor      <= reg_wdata_i[4:3];
            shadow_q.temporal_fold_en  <= reg_wdata_i[5];
            shadow_q.direct_spatz_c_en <= reg_wdata_i[6];
          end
          default: ;
        endcase
      end else if (reg_req_i && !reg_we_i) begin
        unique case (reg_addr_i)
          8'h00: rdata_q <= shadow_q.ptr_a;
          8'h04: rdata_q <= shadow_q.ptr_b;
          8'h08: rdata_q <= shadow_q.ptr_c;
          8'h1C: rdata_q <= {shadow_q.reshuf_mode_b, shadow_q.reshuf_mode_a, 1'b0,
                             shadow_q.loop_order, shadow_q.loop_m, shadow_q.loop_n, shadow_q.loop_k};
          8'h24: rdata_q <= {24'd0, qcnt4, 1'b0, !sys_busy, can_push, sys_busy};
          8'h28: rdata_q <= {28'd0, irq_en_space_q, irq_en_empty_q, pend_done_q, irq_en_done_q};
          8'h2C: rdata_q <= {29'd0, pend_space_q, pend_empty_q, pend_done_q};
          8'h30: rdata_q <= perf_active_cyc_i;
          8'h34: rdata_q <= perf_stall_cyc_i;
          8'h40: rdata_q <= {12'd0, shadow_q.c_preload_en, shadow_q.out_fmt, shadow_q.soa_scale_en,
                             shadow_q.zp_b, shadow_q.zp_a};
          8'h44: rdata_q <= {shadow_q.batch_stride_a, shadow_q.batch_stride_b};
          8'h48: rdata_q <= {shadow_q.batch_stride_c, 8'd0, shadow_q.loop_batch};
          8'h4C: rdata_q <= shadow_q.c_bias;
          8'h50,
          8'h60: rdata_q <= {25'd0, shadow_q.direct_spatz_c_en, shadow_q.temporal_fold_en,
                             shadow_q.reuse_factor, shadow_q.reuse_a_en, shadow_q.reuse_b_en,
                             shadow_q.direct_xdma_b_en};
          default: rdata_q <= 32'd0;
        endcase
      end
      end // !do_soft_rst
    end
  end

endmodule
