// =============================================================================
// APEX-LLM v54: FlooNoC 0.9.0 Wide Reduction Offload Bank
// -----------------------------------------------------------------------------
// Connects FlooGen-generated `floo_apex_noc.sv` ports:
//   - offload_wide_req_o[N_PORTS-1:0]  (valid, ready, req.{op,operand1,operand2})
//   - offload_wide_rsp_i[N_PORTS-1:0]  (valid, ready, rsp.result)
// directly to N_PORTS instances of the 1 GHz 3-stage `apex_noc_red_offload_alu`.
//
// Zero tie-offs, zero TCDM round-trips, zero VPU/RVV deadlock risk.
// Complex reductions (Residual+RMSNorm, Softmax, Top-K, MoE) stay in VPU/RVV.
// =============================================================================
`timescale 1ns/1ps

module apex_floo_red_offload_bank #(
  parameter int unsigned N_PORTS    = 16,
  parameter int unsigned DATA_W     = 512,
  parameter type         red_req_t  = logic,
  parameter type         red_rsp_t  = logic
)(
  input  logic                  clk_i,
  input  logic                  rst_ni,
  input  red_req_t [N_PORTS-1:0] offload_req_i,
  output red_rsp_t [N_PORTS-1:0] offload_rsp_o
);

  for (genvar p = 0; p < N_PORTS; p++) begin : gen_red_alu
    logic [1:0]        op_sel;
    logic              alu_req_ready;
    logic              alu_rsp_valid;
    logic [DATA_W-1:0] alu_rsp_data;
    logic [0:0]        alu_rsp_id_unused;

    // Map FlooNoC seq reduction op encoding: 0=INT32_ADD, 1=BF16_ADD, 2=FP32_ADD
    assign op_sel = offload_req_i[p].req.op[1:0];

    apex_noc_red_offload_alu #(
      .DATA_W ( DATA_W ),
      .ID_W   ( 1      )
    ) u_red_alu (
      .clk_i       ( clk_i                         ),
      .rst_ni      ( rst_ni                        ),
      .req_valid_i ( offload_req_i[p].valid        ),
      .req_ready_o ( alu_req_ready                 ),
      .req_op_i    ( op_sel                        ),
      .req_id_i    ( 1'b0                          ),
      .req_op_a_i  ( offload_req_i[p].req.operand1 ),
      .req_op_b_i  ( offload_req_i[p].req.operand2 ),
      .rsp_valid_o ( alu_rsp_valid                 ),
      .rsp_ready_i ( offload_req_i[p].ready        ),
      .rsp_id_o    ( alu_rsp_id_unused             ),
      .rsp_data_o  ( alu_rsp_data                  )
    );

    assign offload_rsp_o[p].ready      = alu_req_ready;
    assign offload_rsp_o[p].valid      = alu_rsp_valid;
    assign offload_rsp_o[p].rsp.result = alu_rsp_data;
  end

endmodule
