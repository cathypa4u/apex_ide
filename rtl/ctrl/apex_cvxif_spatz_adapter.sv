// =============================================================================
// APEX-LLM v39: CV-X-IF -> Spatz VPU Adapter (1 GHz Timing-Closed, No FP64)
// -----------------------------------------------------------------------------
// Connects RVV-CC's dedicated `cv32e40x_core` (X_EXT=1) to the Spatz VPU:
//   1. 1-Cycle `vsetvli` / `vsetivli` / `vsetvl` Fast-Path (`FAST_VSETVL_EN=1`):
//      Computes `vl = min(avl, VLMAX)` in 1 cycle and returns `xif_result`
//      immediately -> 0 RAW scalar stall!
//   2. 16-Entry Decoupled Issue Queue (`ISSUE_Q_DEPTH=16`):
//      Buffers RVV 1.0 OP-V, LOAD-FP, STORE-FP, and Custom LUT-SFU opcodes so
//      CV32E40X executes scalar loop control 100% in the background (`LMUL=4/8`).
//   3. 1-Stage 1 GHz Decoupling Register Slice (`ACC_REG_SLICE_EN=1`):
//      Breaks timing path between CV32E40X XIF and Spatz VPU datapath.
// =============================================================================
`timescale 1ns/1ps

module apex_cvxif_spatz_adapter #(
  parameter int unsigned ISSUE_Q_DEPTH    = 16,
  parameter bit          FAST_VSETVL_EN   = 1'b1,
  parameter bit          ACC_REG_SLICE_EN = 1'b1,
  parameter int unsigned VLEN_BITS        = 1024,
  parameter int unsigned X_ID_WIDTH       = 4
)(
  input  logic                  clk_i,
  input  logic                  rst_ni,

  // CV-X-IF Issue Interface (from RVV-CC cv32e40x_core)
  input  logic                  xif_issue_valid_i,
  output logic                  xif_issue_ready_o,
  input  logic [31:0]           xif_issue_instr_i,
  input  logic [X_ID_WIDTH-1:0] xif_issue_id_i,
  input  logic [31:0]           xif_issue_rs1_i,
  input  logic [31:0]           xif_issue_rs2_i,
  output logic                  xif_issue_accept_o,
  output logic                  xif_issue_writeback_o,
  output logic                  xif_issue_loadstore_o,

  // CV-X-IF Commit Interface
  input  logic                  xif_commit_valid_i,
  input  logic [X_ID_WIDTH-1:0] xif_commit_id_i,
  input  logic                  xif_commit_kill_i,

  // CV-X-IF Result Writeback Interface (to RVV-CC cv32e40x_core)
  output logic                  xif_result_valid_o,
  input  logic                  xif_result_ready_i,
  output logic [X_ID_WIDTH-1:0] xif_result_id_o,
  output logic [31:0]           xif_result_data_o,
  output logic [4:0]            xif_result_rd_o,
  output logic                  xif_result_we_o,

  // Downstream Spatz VPU Decoupled Issue Interface (1-Stage 1 GHz Reg-Slice)
  output logic                  spatz_req_valid_o,
  input  logic                  spatz_req_ready_i,
  output logic [31:0]           spatz_req_insn_o,
  output logic [31:0]           spatz_req_rs1_o,
  output logic [31:0]           spatz_req_rs2_o,
  output logic [15:0]           spatz_req_vl_o,
  output logic [10:0]           spatz_req_vtype_o,
  output logic                  spatz_req_is_vlsu_o,
  output logic                  spatz_req_is_lut_o,
  output logic [1:0]            spatz_req_lut_op_o,

  // Status & Telemetry
  output logic                  adapter_busy_o,
  output logic [31:0]           perf_xif_issued_o,
  output logic [31:0]           perf_vsetvl_fast_o
);

  localparam int unsigned Q_PTR_W = $clog2(ISSUE_Q_DEPTH);

  // RISC-V Vector 1.0 & Custom LUT-SFU Opcode Decode
  wire [6:0] opcode  = xif_issue_instr_i[6:0];
  wire [2:0] funct3  = xif_issue_instr_i[14:12];
  wire [4:0] rd_idx  = xif_issue_instr_i[11:7];
  wire [4:0] rs1_idx = xif_issue_instr_i[19:15];

  wire is_op_v      = (opcode == 7'b1010111);
  wire is_vset      = is_op_v && (funct3 == 3'b111);
  wire is_vsetivli  = is_vset && (xif_issue_instr_i[31:30] == 2'b11);
  wire is_vsetvli   = is_vset && (xif_issue_instr_i[31] == 1'b0);
  wire is_vload     = (opcode == 7'b0000111); // VLE / VLSE / VLXE
  wire is_vstore    = (opcode == 7'b0100111); // VSE / VSSE / VSXE
  wire is_lut_cust  = (opcode == 7'b0001011); // custom-0: vexp2/vrsqrt/vsilu/vgelu
  wire is_rvv_vec   = (is_op_v && !is_vset) || is_vload || is_vstore || is_lut_cust;

  // Current Vector CSR state (vl, vtype)
  logic [15:0] vl_q;
  logic [10:0] vtype_q;

  // 1-Cycle Fast-Path VLMAX & VL Calculation (FP32/BF16/FP16/FP8/INT8/INT16, NO FP64)
  wire [10:0] req_vtype = is_vsetivli ? {1'b0, xif_issue_instr_i[29:20]} :
                          is_vsetvli  ? xif_issue_instr_i[30:20] :
                                        xif_issue_rs2_i[10:0];
  wire [2:0]  req_vsew  = req_vtype[5:3]; // 0:8b, 1:16b, 2:32b (3:64b rejected -> NO FP64)
  wire [2:0]  req_vlmul = req_vtype[2:0]; // 0:m1, 1:m2, 2:m4, 3:m8

  logic [15:0] base_vlmax, calc_vlmax, calc_avl, calc_vl;
  always_comb begin
    case (req_vsew)
      3'd0: base_vlmax = 16'(VLEN_BITS / 8);   // e8  -> 128
      3'd1: base_vlmax = 16'(VLEN_BITS / 16);  // e16 -> 64
      default: base_vlmax = 16'(VLEN_BITS / 32); // e32 -> 32
    endcase
    case (req_vlmul)
      3'd0: calc_vlmax = base_vlmax;
      3'd1: calc_vlmax = base_vlmax << 1;
      3'd2: calc_vlmax = base_vlmax << 2;
      3'd3: calc_vlmax = base_vlmax << 3;
      default: calc_vlmax = base_vlmax;
    endcase
    calc_avl = is_vsetivli ? {11'd0, rs1_idx} :
               (rs1_idx == 5'd0) ? calc_vlmax : xif_issue_rs1_i[15:0];
    calc_vl  = (calc_avl < calc_vlmax) ? calc_avl : calc_vlmax;
  end

  // Reject SEW=64 (FP64 excluded by v38/v39 spec)
  wire vset_valid_sew = (req_vsew <= 3'd2);

  // 16-Entry Decoupled Issue Queue
  typedef struct packed {
    logic [31:0] insn;
    logic [31:0] rs1;
    logic [31:0] rs2;
    logic [15:0] vl;
    logic [10:0] vtype;
    logic        is_vlsu;
    logic        is_lut;
    logic [1:0]  lut_op;
  } issue_entry_t;

  issue_entry_t       iq_q [0:ISSUE_Q_DEPTH-1];
  logic [Q_PTR_W-1:0] iq_wptr_q, iq_rptr_q;
  logic [Q_PTR_W:0]   iq_cnt_q;

  wire iq_full  = (iq_cnt_q == (Q_PTR_W+1)'(ISSUE_Q_DEPTH));
  wire iq_empty = (iq_cnt_q == '0);

  // 1-Cycle vsetvl Result Buffer
  logic                  res_valid_q;
  logic [X_ID_WIDTH-1:0] res_id_q;
  logic [31:0]           res_data_q;
  logic [4:0]            res_rd_q;

  // Issue Handshake
  wire accept_vset = xif_issue_valid_i && is_vset && vset_valid_sew && FAST_VSETVL_EN && (!res_valid_q || xif_result_ready_i);
  wire res_can_acc = !res_valid_q || xif_result_ready_i;
  wire accept_vec  = xif_issue_valid_i && is_rvv_vec && !iq_full && res_can_acc;

  assign xif_issue_ready_o     = (is_vset && vset_valid_sew) ? res_can_acc :
                                 is_rvv_vec                  ? (!iq_full && res_can_acc) : 1'b1;
  assign xif_issue_accept_o    = accept_vset || accept_vec;
  assign xif_issue_writeback_o = accept_vset && (rd_idx != 5'd0);
  assign xif_issue_loadstore_o = 1'b0; // Spatz uses dedicated 1024b VLSU, not 32b xif_mem_if

  logic res_we_q;
  assign xif_result_valid_o = res_valid_q;
  assign xif_result_id_o    = res_id_q;
  assign xif_result_data_o  = res_data_q;
  assign xif_result_rd_o    = res_rd_q;
  assign xif_result_we_o    = res_we_q;

  // Optional 1-Stage 1 GHz Decoupling Register Slice on Spatz VPU Output
  logic         slice_valid_q;
  issue_entry_t slice_ent_q;

  wire iq_pop = !iq_empty && (ACC_REG_SLICE_EN ? (!slice_valid_q || spatz_req_ready_i) : spatz_req_ready_i);

  generate
    if (ACC_REG_SLICE_EN) begin : gen_reg_slice
      assign spatz_req_valid_o   = slice_valid_q;
      assign spatz_req_insn_o    = slice_ent_q.insn;
      assign spatz_req_rs1_o     = slice_ent_q.rs1;
      assign spatz_req_rs2_o     = slice_ent_q.rs2;
      assign spatz_req_vl_o      = slice_ent_q.vl;
      assign spatz_req_vtype_o   = slice_ent_q.vtype;
      assign spatz_req_is_vlsu_o = slice_ent_q.is_vlsu;
      assign spatz_req_is_lut_o  = slice_ent_q.is_lut;
      assign spatz_req_lut_op_o  = slice_ent_q.lut_op;
    end else begin : gen_no_reg_slice
      assign spatz_req_valid_o   = !iq_empty;
      assign spatz_req_insn_o    = iq_q[iq_rptr_q].insn;
      assign spatz_req_rs1_o     = iq_q[iq_rptr_q].rs1;
      assign spatz_req_rs2_o     = iq_q[iq_rptr_q].rs2;
      assign spatz_req_vl_o      = iq_q[iq_rptr_q].vl;
      assign spatz_req_vtype_o   = iq_q[iq_rptr_q].vtype;
      assign spatz_req_is_vlsu_o = iq_q[iq_rptr_q].is_vlsu;
      assign spatz_req_is_lut_o  = iq_q[iq_rptr_q].is_lut;
      assign spatz_req_lut_op_o  = iq_q[iq_rptr_q].lut_op;
    end
  endgenerate

  assign adapter_busy_o = !iq_empty || (ACC_REG_SLICE_EN && slice_valid_q) || res_valid_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      vl_q               <= 16'd64;
      vtype_q            <= 11'h009; // e16, m2 default
      iq_wptr_q          <= '0;
      iq_rptr_q          <= '0;
      iq_cnt_q           <= '0;
      res_valid_q        <= 1'b0;
      res_id_q           <= '0;
      res_data_q         <= 32'd0;
      res_rd_q           <= 5'd0;
      res_we_q           <= 1'b0;
      slice_valid_q      <= 1'b0;
      slice_ent_q        <= '0;
      perf_xif_issued_o  <= 32'd0;
      perf_vsetvl_fast_o <= 32'd0;
    end else begin
      // 1-Cycle vsetvl Result Handling
      if (res_valid_q && xif_result_ready_i) res_valid_q <= 1'b0;
      if (accept_vset && !(xif_commit_valid_i && xif_commit_kill_i)) begin
        vl_q               <= calc_vl;
        vtype_q            <= req_vtype;
        res_valid_q        <= 1'b1;
        res_id_q           <= xif_issue_id_i;
        res_data_q         <= {16'd0, calc_vl};
        res_rd_q           <= rd_idx;
        res_we_q           <= (rd_idx != 5'd0);
        perf_vsetvl_fast_o <= perf_vsetvl_fast_o + 32'd1;
      end else if (accept_vec && !(xif_commit_valid_i && xif_commit_kill_i)) begin
        // Fire-and-forget retirement in CV32E40X WB stage (decoupled 16-entry IQ)
        res_valid_q        <= 1'b1;
        res_id_q           <= xif_issue_id_i;
        res_data_q         <= 32'd0;
        res_rd_q           <= 5'd0;
        res_we_q           <= 1'b0;
      end

      // 16-Entry Decoupled Issue Queue Push/Pop
      if (accept_vec) begin
        iq_q[iq_wptr_q] <= {
          xif_issue_instr_i, xif_issue_rs1_i, xif_issue_rs2_i,
          vl_q, vtype_q, (is_vload || is_vstore), is_lut_cust, xif_issue_instr_i[13:12]
        };
        iq_wptr_q         <= iq_wptr_q + 1'b1;
        perf_xif_issued_o <= perf_xif_issued_o + 32'd1;
      end
      if (iq_pop) begin
        iq_rptr_q <= iq_rptr_q + 1'b1;
      end
      case ({accept_vec, iq_pop})
        2'b10: iq_cnt_q <= iq_cnt_q + 1'b1;
        2'b01: iq_cnt_q <= iq_cnt_q - 1'b1;
        default: ;
      endcase

      // 1-Stage 1 GHz Decoupling Register Slice
      if (ACC_REG_SLICE_EN) begin
        if (iq_pop) begin
          slice_valid_q <= 1'b1;
          slice_ent_q   <= iq_q[iq_rptr_q];
        end else if (slice_valid_q && spatz_req_ready_i) begin
          slice_valid_q <= 1'b0;
        end
      end
    end
  end

endmodule
