// =============================================================================
// APEX-CMD v35: Zero-Multiplier Dynamic Hardware Sequencer (Yosys/Verilator Clean)
// -----------------------------------------------------------------------------
// - 3D/4D HW Tile Loop Unroller (running accumulators -> 0 $mul cells!)
// - PagedAttention Block-Table Page-Walker (64-bit physical KV address)
// - MoE Top-K Indirect Dispatcher + Zero-Skip (atomic xDMA->GEMM->VPU chain)
// - Speculative Decoding / EOS 16-bit Predicated Skip (1-cycle drop)
// =============================================================================
`timescale 1ns/1ps

module apex_cmd_sequencer (
  input  logic         clk_i,
  input  logic         rst_ni,

  input  logic         in_valid_i,
  output logic         in_ready_o,
  input  logic [255:0] in_cmd_i,

  output logic         tbl_rd_req_o,
  output logic [31:0]  tbl_rd_addr_o,
  input  logic         tbl_rd_rvalid_i,
  input  logic [31:0]  tbl_rd_rdata_i,

  input  logic         pred_wr_en_i,
  input  logic [15:0]  pred_wr_mask_i,
  output logic [15:0]  pred_mask_o,

  output logic         out_valid_o,
  input  logic         out_ready_i,
  output logic [255:0] out_cmd_o,

  output logic [31:0]  perf_cmds_in_o,
  output logic [31:0]  perf_cmds_out_o,
  output logic [31:0]  perf_cmds_skipped_o,
  output logic [31:0]  perf_paged_pages_o,
  output logic [31:0]  perf_moe_experts_o
);

  localparam logic [3:0] FU_GEMM              = 4'd0;
  localparam logic [3:0] FU_XDMA              = 4'd1;
  localparam logic [3:0] FU_VPU_SSR           = 4'd2;
  localparam logic [3:0] FU_SEQ               = 4'd4;
  localparam logic [1:0] CH_TCDM              = 2'd0;
  localparam logic [1:0] CH_BYPASS_XDMA_B     = 2'd1;
  localparam logic [1:0] CH_BYPASS_GEMM_C     = 2'd2;
  localparam logic [3:0] SEQ_OP_PAGED_KV      = 4'd1;
  localparam logic [3:0] SEQ_OP_MOE_DISPATCH  = 4'd2;
  localparam logic [3:0] SEQ_OP_SET_PRED_MASK = 4'd3;
  localparam logic [3:0] SEQ_OP_WEIGHT_SEG    = 4'd4; // v47 Coarse-Grained Weight Segment Table

  localparam logic [2:0] SEQ_IDLE       = 3'd0;
  localparam logic [2:0] SEQ_LOOP_EMIT  = 3'd1;
  localparam logic [2:0] SEQ_PAGED_RD   = 3'd2;
  localparam logic [2:0] SEQ_PAGED_EMIT = 3'd3;
  localparam logic [2:0] SEQ_MOE_RD     = 3'd4;
  localparam logic [2:0] SEQ_MOE_EMIT_W = 3'd5;
  localparam logic [2:0] SEQ_MOE_EMIT_G = 3'd6;
  localparam logic [2:0] SEQ_MOE_EMIT_V = 3'd7;

  logic [2:0]   st_q;
  logic [255:0] cur_cmd_q;
  logic [15:0]  pred_mask_q;
  logic [7:0]   idx_b_q, idx_m_q, idx_n_q;
  logic [7:0]   bnd_b_q, bnd_m_q, bnd_n_q;
  logic [1:0]   slot_cnt_q;
  logic [63:0]  run_a_q;
  logic [31:0]  run_b_q;
  logic [31:0]  run_c_q;
  logic [31:0]  tbl_val_q;
  logic         tbl_wait_q;
  logic         moe_first_q;
  logic         wseg_mode_q;

  assign pred_mask_o = pred_mask_q;

  wire [3:0] in_fu_id   = in_cmd_i[3:0];
  wire [3:0] in_opcode  = in_cmd_i[7:4];
  wire [3:0] in_pred_id = in_cmd_i[19:16];
  wire [7:0] in_loop_n  = in_cmd_i[207:200];
  wire [7:0] in_loop_m  = in_cmd_i[215:208];
  wire [7:0] in_loop_b  = in_cmd_i[223:216];

  wire cmd_pred_pass = (in_pred_id == 4'd0) || pred_mask_q[in_pred_id];
  wire is_seq_op     = (in_fu_id == FU_SEQ);
  wire has_hw_loop   = (in_loop_b > 8'd1) || (in_loop_m > 8'd1) || (in_loop_n > 8'd1);

  always_comb begin
    logic [63:0] page_off;
    logic [15:0] exp_id;
    logic [63:0] exp_off;
    logic        moe_byp1_ok;
    page_off      = 64'd0;
    exp_id        = 16'd0;
    exp_off       = 64'd0;
    moe_byp1_ok   = (cur_cmd_q[191:180] >= ({4'd0, cur_cmd_q[167:160]} << 3));
    in_ready_o    = 1'b0;
    out_valid_o   = 1'b0;
    out_cmd_o     = cur_cmd_q;
    tbl_rd_req_o  = 1'b0;
    tbl_rd_addr_o = 32'd0;

    case (st_q)
      SEQ_IDLE: begin
        if (in_valid_i) begin
          if (!cmd_pred_pass || is_seq_op || has_hw_loop) begin
            in_ready_o = 1'b1;
          end else begin
            out_valid_o = 1'b1;
            out_cmd_o   = in_cmd_i;
            in_ready_o  = out_ready_i;
          end
        end
      end

      SEQ_LOOP_EMIT: begin
        out_valid_o        = 1'b1;
        out_cmd_o          = cur_cmd_q;
        out_cmd_o[223:216] = 8'd1;
        out_cmd_o[215:208] = 8'd1;
        out_cmd_o[207:200] = 8'd1;
        out_cmd_o[95:32]   = run_a_q;
        out_cmd_o[127:96]  = run_b_q;
        out_cmd_o[159:128] = run_c_q;
        out_cmd_o[27:26]   = slot_cnt_q;
        out_cmd_o[31]      = 1'b1;
        out_cmd_o[11:8]    = (idx_b_q == 8'd0 && idx_m_q == 8'd0 && idx_n_q == 8'd0) ? cur_cmd_q[11:8] : 4'b0000;
      end

      SEQ_PAGED_RD: begin
        tbl_rd_req_o  = !tbl_wait_q;
        tbl_rd_addr_o = cur_cmd_q[127:96] + {22'd0, idx_b_q, 2'b00};
      end

      SEQ_PAGED_EMIT: begin
        page_off           = {32'd0, tbl_val_q} << cur_cmd_q[172:168];
        out_valid_o        = 1'b1;
        out_cmd_o          = cur_cmd_q;
        out_cmd_o[3:0]     = FU_XDMA;
        if (wseg_mode_q) begin
          // v47 Coarse-Grained Weight Segment Entry: [31:28]=fmt_sel, [27:20]=meta_beats, [19:0]=dram_base_4kb
          out_cmd_o[7:4]     = tbl_val_q[31:28];
          out_cmd_o[95:32]   = {32'd0, tbl_val_q[19:0], 12'd0} + cur_cmd_q[95:32];
        end else begin
          // v46 Dynamic PagedKV PTE: [29]=evicted, [28:25]=dynamic_fmt, [24:17]=comp_beats, [15:0]=phys_page_id
          out_cmd_o[7:4]     = (tbl_val_q[28:25] != 4'd0) ? tbl_val_q[28:25] : 4'd1;
          out_cmd_o[191:180] = (tbl_val_q[24:17] != 8'd0) ? {4'd0, tbl_val_q[24:17]} : cur_cmd_q[191:180];
          out_cmd_o[95:32]   = cur_cmd_q[95:32] + ({48'd0, tbl_val_q[15:0]} << cur_cmd_q[179:168]);
        end
        out_cmd_o[159:128] = run_c_q;
        out_cmd_o[223:216] = 8'd1;
        out_cmd_o[27:26]   = idx_b_q[1:0];
        out_cmd_o[31]      = 1'b1;
        out_cmd_o[11:8]    = (idx_b_q == 8'd0) ? cur_cmd_q[11:8] : 4'b0000;
        out_cmd_o[15:12]   = 4'b0010;
      end

      SEQ_MOE_RD: begin
        tbl_rd_req_o  = !tbl_wait_q;
        tbl_rd_addr_o = cur_cmd_q[127:96] + {22'd0, idx_b_q, 2'b00};
      end

      SEQ_MOE_EMIT_W: begin
        exp_id            = tbl_val_q[15:0];
        exp_off           = {48'd0, exp_id} << cur_cmd_q[172:168];
        out_valid_o       = 1'b1;
        out_cmd_o         = cur_cmd_q;
        out_cmd_o[3:0]    = FU_XDMA;
        out_cmd_o[7:4]    = 4'd0;
        out_cmd_o[95:32]  = cur_cmd_q[95:32] + exp_off;
        out_cmd_o[25:24]  = moe_byp1_ok ? CH_BYPASS_XDMA_B : CH_TCDM;
        out_cmd_o[27:26]  = idx_b_q[1:0];
        out_cmd_o[31]     = 1'b1;
        out_cmd_o[11:8]   = moe_first_q ? cur_cmd_q[11:8] : 4'b0000;
        out_cmd_o[15:12]  = 4'b0010;
      end

      SEQ_MOE_EMIT_G: begin
        out_valid_o       = 1'b1;
        out_cmd_o         = cur_cmd_q;
        out_cmd_o[3:0]    = FU_GEMM;
        out_cmd_o[7:4]    = 4'd0;
        out_cmd_o[95:32]  = {32'd0, cur_cmd_q[159:128]};
        out_cmd_o[23:22]  = moe_byp1_ok ? CH_BYPASS_XDMA_B : CH_TCDM;
        out_cmd_o[25:24]  = CH_BYPASS_GEMM_C;
        out_cmd_o[27:26]  = idx_b_q[1:0];
        out_cmd_o[31]     = 1'b1;
        out_cmd_o[11:8]   = moe_byp1_ok ? 4'b0000 : 4'b0010;
        out_cmd_o[15:12]  = 4'b0001;
      end

      SEQ_MOE_EMIT_V: begin
        out_valid_o       = 1'b1;
        out_cmd_o         = cur_cmd_q;
        out_cmd_o[3:0]    = FU_VPU_SSR;
        out_cmd_o[7:4]    = 4'd2;
        out_cmd_o[127:96] = {16'd0, tbl_val_q[31:16]};
        out_cmd_o[21:20]  = CH_BYPASS_GEMM_C;
        out_cmd_o[25:24]  = CH_TCDM;
        out_cmd_o[27:26]  = idx_b_q[1:0];
        out_cmd_o[31]     = 1'b1;
        out_cmd_o[11:8]   = 4'b0000;
        out_cmd_o[15:12]  = 4'b0100;
      end

      default: ;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q                <= SEQ_IDLE;
      cur_cmd_q           <= 256'd0;
      pred_mask_q         <= 16'hFFFF;
      idx_b_q             <= 8'd0;
      idx_m_q             <= 8'd0;
      idx_n_q             <= 8'd0;
      bnd_b_q             <= 8'd1;
      bnd_m_q             <= 8'd1;
      bnd_n_q             <= 8'd1;
      slot_cnt_q          <= 2'd0;
      run_a_q             <= 64'd0;
      run_b_q             <= 32'd0;
      run_c_q             <= 32'd0;
      tbl_val_q           <= 32'd0;
      tbl_wait_q          <= 1'b0;
      moe_first_q         <= 1'b0;
      wseg_mode_q         <= 1'b0;
      perf_cmds_in_o      <= 32'd0;
      perf_cmds_out_o     <= 32'd0;
      perf_cmds_skipped_o <= 32'd0;
      perf_paged_pages_o  <= 32'd0;
      perf_moe_experts_o  <= 32'd0;
    end else begin
      if (pred_wr_en_i) pred_mask_q <= pred_wr_mask_i;
      if (out_valid_o && out_ready_i) perf_cmds_out_o <= perf_cmds_out_o + 32'd1;

      case (st_q)
        SEQ_IDLE: begin
          if (in_valid_i && in_ready_o) begin
            perf_cmds_in_o <= perf_cmds_in_o + 32'd1;
            if (!cmd_pred_pass) begin
              perf_cmds_skipped_o <= perf_cmds_skipped_o + 32'd1;
            end else if (is_seq_op) begin
              cur_cmd_q   <= in_cmd_i;
              idx_b_q     <= 8'd0;
              bnd_b_q     <= (in_loop_b == 8'd0) ? 8'd1 : in_loop_b;
              run_c_q     <= in_cmd_i[159:128];
              tbl_wait_q  <= 1'b0;
              moe_first_q <= 1'b1;
              if (in_opcode == SEQ_OP_SET_PRED_MASK) pred_mask_q <= in_cmd_i[47:32];
              else if (in_opcode == SEQ_OP_PAGED_KV) st_q <= SEQ_PAGED_RD;
              else if (in_opcode == SEQ_OP_MOE_DISPATCH) st_q <= SEQ_MOE_RD;
            end else if (has_hw_loop) begin
              cur_cmd_q  <= in_cmd_i;
              idx_b_q    <= 8'd0; idx_m_q <= 8'd0; idx_n_q <= 8'd0;
              bnd_b_q    <= (in_loop_b == 8'd0) ? 8'd1 : in_loop_b;
              bnd_m_q    <= (in_loop_m == 8'd0) ? 8'd1 : in_loop_m;
              bnd_n_q    <= (in_loop_n == 8'd0) ? 8'd1 : in_loop_n;
              slot_cnt_q <= 2'd0;
              run_a_q    <= in_cmd_i[95:32];
              run_b_q    <= in_cmd_i[127:96];
              run_c_q    <= in_cmd_i[159:128];
              st_q       <= SEQ_LOOP_EMIT;
            end
          end
        end

        SEQ_LOOP_EMIT: begin
          if (out_ready_i) begin
            run_a_q    <= run_a_q + {48'd0, cur_cmd_q[255:246], 6'd0};
            run_b_q    <= run_b_q + {15'd0, cur_cmd_q[245:235], 6'd0};
            run_c_q    <= run_c_q + {15'd0, cur_cmd_q[234:224], 6'd0};
            slot_cnt_q <= slot_cnt_q + 2'd1;
            if (idx_n_q + 8'd1 < bnd_n_q) idx_n_q <= idx_n_q + 8'd1;
            else begin
              idx_n_q <= 8'd0;
              if (idx_m_q + 8'd1 < bnd_m_q) idx_m_q <= idx_m_q + 8'd1;
              else begin
                idx_m_q <= 8'd0;
                if (idx_b_q + 8'd1 < bnd_b_q) idx_b_q <= idx_b_q + 8'd1;
                else st_q <= SEQ_IDLE;
              end
            end
          end
        end

        SEQ_PAGED_RD: begin
          if (!tbl_wait_q) tbl_wait_q <= 1'b1;
          else if (tbl_rd_rvalid_i) begin
            tbl_val_q <= tbl_rd_rdata_i; tbl_wait_q <= 1'b0; st_q <= SEQ_PAGED_EMIT;
          end
        end

        SEQ_PAGED_EMIT: begin
          if (out_ready_i) begin
            perf_paged_pages_o <= perf_paged_pages_o + 32'd1;
            run_c_q            <= run_c_q + {15'd0, cur_cmd_q[234:224], 6'd0};
            if (idx_b_q + 8'd1 < bnd_b_q) begin idx_b_q <= idx_b_q + 8'd1; st_q <= SEQ_PAGED_RD; end
            else st_q <= SEQ_IDLE;
          end
        end

        SEQ_MOE_RD: begin
          if (!tbl_wait_q) tbl_wait_q <= 1'b1;
          else if (tbl_rd_rvalid_i) begin
            tbl_val_q <= tbl_rd_rdata_i; tbl_wait_q <= 1'b0;
            if (tbl_rd_rdata_i[31:16] == 16'd0) begin
              perf_cmds_skipped_o <= perf_cmds_skipped_o + 32'd1;
              if (idx_b_q + 8'd1 < bnd_b_q) begin idx_b_q <= idx_b_q + 8'd1; st_q <= SEQ_MOE_RD; end
              else st_q <= SEQ_IDLE;
            end else begin
              perf_moe_experts_o <= perf_moe_experts_o + 32'd1;
              st_q <= SEQ_MOE_EMIT_W;
            end
          end
        end

        SEQ_MOE_EMIT_W: begin
          if (out_ready_i) begin
            moe_first_q <= 1'b0;
            st_q        <= SEQ_MOE_EMIT_G;
          end
        end
        SEQ_MOE_EMIT_G: if (out_ready_i) st_q <= SEQ_MOE_EMIT_V;
        SEQ_MOE_EMIT_V: begin
          if (out_ready_i) begin
            if (idx_b_q + 8'd1 < bnd_b_q) begin idx_b_q <= idx_b_q + 8'd1; st_q <= SEQ_MOE_RD; end
            else st_q <= SEQ_IDLE;
          end
        end

        default: st_q <= SEQ_IDLE;
      endcase
    end
  end
endmodule
