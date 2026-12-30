// =============================================================================
// APEX-LLM v38 Standardized FU Socket Wrapper #3: APEX-RVV-CC (CV32 + Spatz-VPU)
//   - Standard RVV 1.0 (FP32 / BF16 / FP16 / FP8 / INT8 / INT16 — NO FP64)
//   - Shared Port-3 VLSU & 4-Bank Resident LUT-SFU datapath
// =============================================================================
`timescale 1ns/1ps

module apex_fu_rvv_cc_socket_wrap
  import apex_hybrid_cfg_pkg::*;
#(
  parameter bit MICRO_RESHUF_EN = APEX_FU3_MICRO_RESHUF_EN,
  parameter bit VENTAGLIO_EN    = APEX_RVV_CC_VENTAGLIO_EN
)(
  input  logic                          clk_i,
  input  logic                          rst_ni,
  input  logic [7:0]                    tile_id_i,

  input  logic                          spatz_issue_valid_i,
  output logic                          spatz_issue_ready_o,
  input  logic [31:0]                   spatz_issue_insn_i,
  input  logic [31:0]                   spatz_issue_rs1_i,
  input  logic [31:0]                   spatz_issue_rs2_i,

  input  logic                          ext_rvv_req_i,
  output logic                          ext_rvv_gnt_o,
  input  logic                          ext_rvv_we_i,
  input  logic [31:0]                   ext_rvv_addr_i,
  input  logic [APEX_SPATZ_DLEN-1:0]    ext_rvv_wdata_i,
  output logic [APEX_SPATZ_DLEN-1:0]    ext_rvv_rdata_o,
  output logic                          ext_rvv_rvalid_o,

  input  logic                          ext_lut_valid_i,
  output logic                          ext_lut_ready_o,
  input  logic [1:0]                    ext_lut_op_i,
  input  logic [2:0]                    ext_lut_fmt_i,
  input  logic [APEX_SPATZ_DLEN-1:0]    ext_lut_data_i,
  output logic                          ext_lut_rvalid_o,
  output logic [APEX_SPATZ_DLEN-1:0]    ext_lut_res_o,

  output logic                          vlsu_req_o,
  input  logic                          vlsu_gnt_i,
  output logic                          vlsu_we_o,
  output logic [31:0]                   vlsu_addr_o,
  output logic [APEX_SPATZ_DLEN-1:0]    vlsu_wdata_o,
  input  logic [APEX_SPATZ_DLEN-1:0]    vlsu_rdata_i,
  input  logic                          vlsu_rvalid_i,

  output logic                          lut_valid_o,
  input  logic                          lut_ready_i,
  output logic [1:0]                    lut_op_o,
  output logic [2:0]                    lut_fmt_o,
  output logic [APEX_SPATZ_DLEN-1:0]    lut_data_o,
  input  logic                          lut_rvalid_i,
  input  logic [APEX_SPATZ_DLEN-1:0]    lut_res_i
);

  logic [APEX_SPATZ_DLEN-1:0] eff_vlsu_rdata;
  generate
    if (MICRO_RESHUF_EN) begin : gen_rvv_micro_reshuf
      apex_micro_reshuffler #(.DATA_W(APEX_SPATZ_DLEN), .SLICE_W(APEX_MICRO_SLICE_BITS)) u_rvv_micro (
        .elem_width_i(2'd2), .mode_i(3'd0), .shift_amt_i(3'd0),
        .data_i(vlsu_rdata_i), .data_o(eff_vlsu_rdata)
      );
    end else begin : gen_rvv_no_micro_reshuf
      assign eff_vlsu_rdata = vlsu_rdata_i;
    end
  endgenerate

  apex_rvv_cc_wrapper #(
    .DLEN      ( APEX_SPATZ_DLEN  ),
    .VLEN      ( APEX_SPATZ_VLEN  ),
    .NUM_LANES ( APEX_SPATZ_LANES )
  ) u_rvv_cc (
    .clk_i            ( clk_i            ),
    .rst_ni           ( rst_ni           ),
    .tile_id_i           ( tile_id_i           ),
    .spatz_issue_valid_i ( spatz_issue_valid_i ),
    .spatz_issue_ready_o ( spatz_issue_ready_o ),
    .spatz_issue_insn_i  ( spatz_issue_insn_i  ),
    .spatz_issue_rs1_i   ( spatz_issue_rs1_i   ),
    .spatz_issue_rs2_i   ( spatz_issue_rs2_i   ),
    .ext_rvv_req_i    ( ext_rvv_req_i    ),
    .ext_rvv_gnt_o    ( ext_rvv_gnt_o    ),
    .ext_rvv_we_i     ( ext_rvv_we_i     ),
    .ext_rvv_addr_i   ( ext_rvv_addr_i   ),
    .ext_rvv_wdata_i  ( ext_rvv_wdata_i  ),
    .ext_rvv_rdata_o  ( ext_rvv_rdata_o  ),
    .ext_rvv_rvalid_o ( ext_rvv_rvalid_o ),
    .ext_lut_valid_i  ( ext_lut_valid_i  ),
    .ext_lut_ready_o  ( ext_lut_ready_o  ),
    .ext_lut_op_i     ( ext_lut_op_i     ),
    .ext_lut_fmt_i    ( ext_lut_fmt_i    ),
    .ext_lut_data_i   ( ext_lut_data_i   ),
    .ext_lut_rvalid_o ( ext_lut_rvalid_o ),
    .ext_lut_res_o    ( ext_lut_res_o    ),
    .vlsu_req_o       ( vlsu_req_o       ),
    .vlsu_gnt_i       ( vlsu_gnt_i       ),
    .vlsu_we_o        ( vlsu_we_o        ),
    .vlsu_addr_o      ( vlsu_addr_o      ),
    .vlsu_wdata_o     ( vlsu_wdata_o     ),
    .vlsu_rdata_i     ( eff_vlsu_rdata   ),
    .vlsu_rvalid_i    ( vlsu_rvalid_i    ),
    .lut_valid_o      ( lut_valid_o      ),
    .lut_ready_i      ( lut_ready_i      ),
    .lut_op_o         ( lut_op_o         ),
    .lut_fmt_o        ( lut_fmt_o        ),
    .lut_data_o       ( lut_data_o       ),
    .lut_rvalid_i     ( lut_rvalid_i     ),
    .lut_res_i        ( lut_res_i        )
  );

endmodule
