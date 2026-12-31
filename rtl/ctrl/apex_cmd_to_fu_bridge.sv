// =============================================================================
// APEX-CMD v47: 4-Way Parallel Per-FU Socket Bridge + Central Base Register Bank
// -----------------------------------------------------------------------------
// - 4 COMPLETELY INDEPENDENT parallel FU socket emitters (GEMM, xDMA, VPU, RVV-CC)
// - Central 8-Entry Base Register Bank (`BASE[0..7]`, MMIO MBOX+0xB0..0xCC):
//     * BASE[0] = hardwired 32'd0 (100% absolute-address backward compatibility)
//     * BASE[1..7] = software-writable TCDM / DRAM segment base registers
//     * Resolution (`BASE[id] + offset[28:0]`) occurs ONCE at command acceptance
//       BEFORE pushing into FU 4-Deep FIFOs -> ZERO race condition when updating
//       Base CSRs for the next Transformer layer, and ZERO changes to FU streamers!
// =============================================================================
`timescale 1ns/1ps

module apex_cmd_to_fu_bridge (
  input  logic         clk_i,
  input  logic         rst_ni,

  // Central Base Register Bank MMIO Config Port (MBOX+0xB0..0xCC)
  input  logic         base_cfg_req_i,
  input  logic         base_cfg_we_i,
  input  logic [2:0]   base_cfg_idx_i,
  input  logic [31:0]  base_cfg_wdata_i,
  output logic [31:0]  base_cfg_rdata_o,

  // From apex_cmd_fetcher (4-Way Superscalar Split Queues)
  input  logic         gemm_cmd_valid_i,
  output logic         gemm_cmd_ready_o,
  input  logic [255:0] gemm_cmd_i,

  input  logic         xdma_cmd_valid_i,
  output logic         xdma_cmd_ready_o,
  input  logic [255:0] xdma_cmd_i,

  input  logic         vpu_cmd_valid_i,
  output logic         vpu_cmd_ready_o,
  input  logic [255:0] vpu_cmd_i,

  input  logic         rvv_cc_cmd_valid_i,
  output logic         rvv_cc_cmd_ready_o,
  input  logic [255:0] rvv_cc_cmd_i,

  // 0-Cycle Hardware FIFO Space Backpressure from FUs: [2]=VPU, [1]=xDMA, [0]=GEMM
  input  logic [2:0]   fu_fifo_space_i,
  input  logic         rvv_cc_ready_i,

  // 3 Independent Parallel Fast-Issue Control Ports -> apex_hybrid_tile_top
  output logic         gemm_ctrl_req_o,
  output logic [7:0]   gemm_ctrl_addr_o,
  output logic [31:0]  gemm_ctrl_wdata_o,

  output logic         xdma_ctrl_req_o,
  output logic [7:0]   xdma_ctrl_addr_o,
  output logic [31:0]  xdma_ctrl_wdata_o,

  output logic         vpu_ctrl_req_o,
  output logic [7:0]   vpu_ctrl_addr_o,
  output logic [31:0]  vpu_ctrl_wdata_o,

  // Direct APEX-VPU SFU Op update & 1-Cycle RVV-CC WFE Trigger
  output logic         sfu_cfg_wr_o,
  output logic [1:0]   sfu_op_o,
  output logic         rvv_cc_fire_o,
  output logic [15:0]  rvv_cc_addr_o,
  output logic [1:0]   rvv_cc_op_o,
  output logic [7:0]   rvv_cc_beats_o,
  output logic [7:0]   rvv_cc_fn_id_o,

  output logic         bridge_busy_o
);

  // Central Base Register Bank (BASE[0] == 0 hardwired for absolute-address compat)
  logic [31:0] base_reg_q [0:7];
  assign base_cfg_rdata_o = (base_cfg_idx_i == 3'd0) ? 32'd0 : base_reg_q[base_cfg_idx_i];

  function automatic logic [31:0] resolve_addr(input logic [2:0] bid, input logic [31:0] raw_addr);
    if (bid == 3'd0) return raw_addr;
    else             return base_reg_q[bid] + {3'b000, raw_addr[28:0]};
  endfunction

  // Independent lane states (latched with ALREADY-RESOLVED absolute addresses!)
  logic         gemm_act_q, xdma_act_q, vpu_act_q;
  logic [2:0]   gemm_step_q, xdma_step_q, vpu_step_q;
  logic [255:0] gemm_cmd_q, xdma_cmd_q, vpu_cmd_q;
  logic [31:0]  gemm_a_q, gemm_b_q, gemm_c_q;
  logic [31:0]  xdma_a_q, xdma_c_q;
  logic [31:0]  vpu_a_q,  vpu_c_q;

  assign bridge_busy_o      = gemm_act_q || xdma_act_q || vpu_act_q;
  assign gemm_cmd_ready_o   = !gemm_act_q && fu_fifo_space_i[0];
  assign xdma_cmd_ready_o   = !xdma_act_q && fu_fifo_space_i[1];
  assign vpu_cmd_ready_o    = !vpu_act_q  && fu_fifo_space_i[2];
  assign rvv_cc_cmd_ready_o = rvv_cc_ready_i;

  // Immediate 1-cycle RVV-CC WFE trigger (with Base + Offset resolution!)
  wire [31:0] rvv_addr_res = resolve_addr(rvv_cc_cmd_i[95:93], rvv_cc_cmd_i[63:32]);
  assign rvv_cc_fire_o  = rvv_cc_cmd_valid_i && rvv_cc_ready_i;
  assign rvv_cc_addr_o  = rvv_addr_res[15:0];
  assign rvv_cc_op_o    = rvv_cc_cmd_i[5:4];
  assign rvv_cc_beats_o = (rvv_cc_cmd_i[187:180] == 8'd0) ? 8'd4 : rvv_cc_cmd_i[187:180];
  assign rvv_cc_fn_id_o = rvv_cc_cmd_i[167:160];

  // Update VPU SFU op when VPU lane accepts a command
  assign sfu_cfg_wr_o  = !vpu_act_q && vpu_cmd_valid_i && fu_fifo_space_i[2];
  assign sfu_op_o      = vpu_cmd_i[5:4];

  // Lane 0: GEMM Parallel Emitter
  always_comb begin
    logic [15:0] dim_k_val;
    logic [5:0]  prec_val;
    dim_k_val = (gemm_cmd_q[167:160] == 8'd0) ? 16'd32 : {3'd0, gemm_cmd_q[167:160], 5'd0};
    prec_val  = 6'd26 + {2'd0, gemm_cmd_q[7:4]};
    gemm_ctrl_req_o   = gemm_act_q;
    gemm_ctrl_addr_o  = 8'h00;
    gemm_ctrl_wdata_o = 32'd0;
    case (gemm_step_q)
      3'd0: begin gemm_ctrl_addr_o = 8'h00; gemm_ctrl_wdata_o = gemm_a_q; end
      3'd1: begin gemm_ctrl_addr_o = 8'h04; gemm_ctrl_wdata_o = gemm_b_q; end
      3'd2: begin gemm_ctrl_addr_o = 8'h08; gemm_ctrl_wdata_o = gemm_c_q; end
      3'd3: begin gemm_ctrl_addr_o = 8'h0C; gemm_ctrl_wdata_o = {4'd0, gemm_cmd_q[191:180], 4'd0, gemm_cmd_q[179:168]}; end
      3'd4: begin gemm_ctrl_addr_o = 8'h10; gemm_ctrl_wdata_o = {dim_k_val, 6'd0, 2'd1, 2'd0, prec_val}; end
      3'd5: begin gemm_ctrl_addr_o = 8'h4C; gemm_ctrl_wdata_o = {26'd0, (gemm_cmd_q[25:24] == 2'd2), 4'd0, (gemm_cmd_q[23:22] == 2'd1)}; end
      default: begin gemm_ctrl_addr_o = 8'h20; gemm_ctrl_wdata_o = 32'h0000_0001; end
    endcase
  end

  // Lane 1: xDMA Parallel Emitter
  always_comb begin
    logic [11:0] beats_val;
    logic [31:0] xdma_ctrl_val;
    beats_val     = (xdma_cmd_q[191:180] == 12'd0) ? 12'd1 : xdma_cmd_q[191:180];
    xdma_ctrl_val = ((xdma_cmd_q[7:4] == 4'hF)
                    ? (32'd1 << 10)
                    : ((32'd1 << 10) | ({28'd0, xdma_cmd_q[7:4]} << 6) | (32'd1 << 5) | (32'd2 << 2)))
                    | ((xdma_cmd_q[25:24] == 2'd1) ? (32'd1 << 13) : 32'd0);
    xdma_ctrl_req_o   = xdma_act_q;
    xdma_ctrl_addr_o  = 8'h00;
    xdma_ctrl_wdata_o = 32'd0;
    case (xdma_step_q)
      3'd0: begin xdma_ctrl_addr_o = 8'h00; xdma_ctrl_wdata_o = xdma_a_q; end
      3'd1: begin xdma_ctrl_addr_o = 8'h04; xdma_ctrl_wdata_o = xdma_c_q; end
      3'd2: begin xdma_ctrl_addr_o = 8'h08; xdma_ctrl_wdata_o = {20'd0, beats_val}; end
      3'd3: begin xdma_ctrl_addr_o = 8'h18; xdma_ctrl_wdata_o = xdma_ctrl_val; end
      default: begin xdma_ctrl_addr_o = 8'h20; xdma_ctrl_wdata_o = 32'h0000_0001; end
    endcase
  end

  // Lane 2: VPU Parallel Emitter
  always_comb begin
    logic [11:0] beats_val;
    beats_val        = (vpu_cmd_q[191:180] == 12'd0) ? 12'd1 : vpu_cmd_q[191:180];
    vpu_ctrl_req_o   = vpu_act_q;
    vpu_ctrl_addr_o  = 8'h00;
    vpu_ctrl_wdata_o = 32'd0;
    case (vpu_step_q)
      3'd0: begin vpu_ctrl_addr_o = 8'h00; vpu_ctrl_wdata_o = vpu_a_q; end
      3'd1: begin vpu_ctrl_addr_o = 8'h08; vpu_ctrl_wdata_o = {20'd0, beats_val}; end
      3'd2: begin vpu_ctrl_addr_o = 8'h10; vpu_ctrl_wdata_o = vpu_c_q; end
      3'd3: begin vpu_ctrl_addr_o = 8'h18; vpu_ctrl_wdata_o = {20'd0, beats_val}; end
      default: begin vpu_ctrl_addr_o = 8'h40; vpu_ctrl_wdata_o = 32'h0000_0003; end
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      gemm_act_q  <= 1'b0; xdma_act_q  <= 1'b0; vpu_act_q  <= 1'b0;
      gemm_step_q <= 3'd0; xdma_step_q <= 3'd0; vpu_step_q <= 3'd0;
      gemm_cmd_q  <= '0;   xdma_cmd_q  <= '0;   vpu_cmd_q  <= '0;
      gemm_a_q    <= 32'd0; gemm_b_q   <= 32'd0; gemm_c_q  <= 32'd0;
      xdma_a_q    <= 32'd0; xdma_c_q   <= 32'd0;
      vpu_a_q     <= 32'd0; vpu_c_q    <= 32'd0;
      for (int i = 0; i < 8; i++) base_reg_q[i] <= 32'd0;
    end else begin
      // MMIO Base Register Bank writes (BASE[0] stays 0)
      if (base_cfg_req_i && base_cfg_we_i && (base_cfg_idx_i != 3'd0)) begin
        base_reg_q[base_cfg_idx_i] <= base_cfg_wdata_i;
      end

      // Lane 0: GEMM (resolve A/B/C once on accept!)
      if (!gemm_act_q) begin
        if (gemm_cmd_valid_i && fu_fifo_space_i[0]) begin
          gemm_act_q  <= 1'b1;
          gemm_step_q <= 3'd0;
          gemm_cmd_q  <= gemm_cmd_i;
          gemm_a_q    <= resolve_addr(gemm_cmd_i[95:93],   gemm_cmd_i[63:32]);
          gemm_b_q    <= resolve_addr(gemm_cmd_i[127:125], gemm_cmd_i[127:96]);
          gemm_c_q    <= resolve_addr(gemm_cmd_i[159:157], gemm_cmd_i[159:128]);
        end
      end else begin
        if (gemm_step_q == 3'd6) gemm_act_q <= 1'b0;
        else                     gemm_step_q <= gemm_step_q + 3'd1;
      end

      // Lane 1: xDMA (resolve L2/DRAM src A & L1 dst C once on accept!)
      if (!xdma_act_q) begin
        if (xdma_cmd_valid_i && fu_fifo_space_i[1]) begin
          xdma_act_q  <= 1'b1;
          xdma_step_q <= 3'd0;
          xdma_cmd_q  <= xdma_cmd_i;
          xdma_a_q    <= resolve_addr(xdma_cmd_i[95:93],   xdma_cmd_i[63:32]);
          xdma_c_q    <= resolve_addr(xdma_cmd_i[159:157], xdma_cmd_i[159:128]);
        end
      end else begin
        if (xdma_step_q == 3'd4) xdma_act_q <= 1'b0;
        else                     xdma_step_q <= xdma_step_q + 3'd1;
      end

      // Lane 2: VPU (resolve L1 src A & L1 dst C once on accept!)
      if (!vpu_act_q) begin
        if (vpu_cmd_valid_i && fu_fifo_space_i[2]) begin
          vpu_act_q  <= 1'b1;
          vpu_step_q <= 3'd0;
          vpu_cmd_q  <= vpu_cmd_i;
          vpu_a_q    <= resolve_addr(vpu_cmd_i[95:93],   vpu_cmd_i[63:32]);
          vpu_c_q    <= resolve_addr(vpu_cmd_i[159:157], vpu_cmd_i[159:128]);
        end
      end else begin
        if (vpu_step_q == 3'd4) vpu_act_q <= 1'b0;
        else                    vpu_step_q <= vpu_step_q + 3'd1;
      end
    end
  end

endmodule
