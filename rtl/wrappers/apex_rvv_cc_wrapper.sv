// =============================================================================
// APEX-LLM v48: Real Upstream `pulp-platform/spatz_vpu` Wrapper (No FP64)
// -----------------------------------------------------------------------------
// Binds the REAL upstream `spatz` toplevel (`third_party/spatz_vpu/hw/src/spatz.sv`)
// into APEX Tile FU3 (`APEX_RVV_CC`) when `USE_UPSTREAM_SPATZ_VPU` is defined:
//   - Instantiates `spatz` with FP64 disabled in `FPUImplementation` (BF16/FP16/FP32/INT)
//   - Connects `spatz_mem_req_o[UP_PORTS-1:0]` -> `apex_rvv_cc_hci_wide_adapter`
//     (exact `hci_req_i / hci_gnt_o / hci_addr_i / vlsu_req_o` ports) -> 1024b TCDM Port 3
//   - Connects decoded RVV 1.0 issue port (`spatz_issue_*`) from `apex_cvxif_spatz_adapter`
// =============================================================================
`timescale 1ns/1ps

module apex_rvv_cc_wrapper
  import apex_hybrid_cfg_pkg::*;
`ifdef USE_UPSTREAM_SPATZ_VPU
  import spatz_pkg::*;
  import rvv_pkg::*;
  import fpnew_pkg::*;
`endif
#(
  parameter int unsigned DLEN      = APEX_SPATZ_DLEN,
  parameter int unsigned VLEN      = APEX_SPATZ_VLEN,
  parameter int unsigned NUM_LANES = APEX_SPATZ_LANES
)(
  input  logic            clk_i,
  input  logic            rst_ni,
  input  logic [7:0]      tile_id_i,

  // Decoded RVV 1.0 Issue Stream (from Core 1 `apex_cvxif_spatz_adapter`)
  input  logic            spatz_issue_valid_i,
  output logic            spatz_issue_ready_o,
  input  logic [31:0]     spatz_issue_insn_i,
  input  logic [31:0]     spatz_issue_rs1_i,
  input  logic [31:0]     spatz_issue_rs2_i,

  // Mode-A Direct VLSU Interface (1024-bit Wide, active in non-spatz standalone mode)
  input  logic            ext_rvv_req_i,
  output logic            ext_rvv_gnt_o,
  input  logic            ext_rvv_we_i,
  input  logic [31:0]     ext_rvv_addr_i,
  input  logic [DLEN-1:0] ext_rvv_wdata_i,
  output logic [DLEN-1:0] ext_rvv_rdata_o,
  output logic            ext_rvv_rvalid_o,

  // Mode-A LUT-SFU Interface
  input  logic            ext_lut_valid_i,
  output logic            ext_lut_ready_o,
  input  logic [1:0]      ext_lut_op_i,
  input  logic [2:0]      ext_lut_fmt_i,
  input  logic [DLEN-1:0] ext_lut_data_i,
  output logic            ext_lut_rvalid_o,
  output logic            ext_lut_res_o,

  // Bound Outputs -> APEX VPU TCDM Port 3 Arbiter & 4-Bank Resident LUT-SFU
  output logic            vlsu_req_o,
  input  logic            vlsu_gnt_i,
  output logic            vlsu_we_o,
  output logic [31:0]     vlsu_addr_o,
  output logic [DLEN-1:0] vlsu_wdata_o,
  input  logic [DLEN-1:0] vlsu_rdata_i,
  input  logic            vlsu_rvalid_i,

  output logic            lut_valid_o,
  input  logic            lut_ready_i,
  output logic [1:0]      lut_op_o,
  output logic [2:0]      lut_fmt_o,
  output logic [DLEN-1:0] lut_data_o,
  input  logic            lut_rvalid_i,
  input  logic            lut_res_i
);

`ifdef USE_UPSTREAM_SPATZ_VPU
  `include "reqrsp_interface/typedef.svh"
  // ---------------------------------------------------------------------------
  // REAL UPSTREAM `pulp-platform/spatz_vpu` (`hw/src/spatz.sv`) INSTANTIATION
  // ---------------------------------------------------------------------------
  localparam int unsigned UP_PORTS  = spatz_pkg::N_FU;
  localparam int unsigned UP_LANE_W = spatz_pkg::ELEN;
  localparam int unsigned UP_STRB_W = spatz_pkg::ELENB;

  // Parameterized interface structs matching `spatz.sv` / `spatz_vlsu.sv` / `snitch_lsu.sv`
  typedef struct packed {
    logic [31:0]           addr;
    logic                  write;
    reqrsp_pkg::amo_op_e   amo;
    logic [UP_LANE_W-1:0]  data;
    logic [UP_STRB_W-1:0]  strb;
    logic                  user;
  } apex_spatz_mem_req_t;

  typedef struct packed {
    logic [UP_LANE_W-1:0]  data;
    logic                  error;
  } apex_spatz_mem_rsp_t;

  typedef struct packed {
    logic [31:0] data_op;
    logic [31:0] data_arga;
    logic [31:0] data_argb;
    logic [31:0] data_argc;
    logic [5:0]  id;
  } apex_spatz_issue_req_t;

  typedef struct packed {
    logic        accept;
    logic        writeback;
    logic        loadstore;
    logic        isfloat;
    logic        exception;
  } apex_spatz_issue_rsp_t;

  typedef struct packed {
    logic [UP_LANE_W-1:0] data;
    logic [5:0]           id;
    logic                 error;
  } apex_spatz_rsp_t;

  `REQRSP_TYPEDEF_ALL(apex_fp_d, logic [31:0], logic [UP_LANE_W-1:0], logic [UP_STRB_W-1:0])

  apex_spatz_issue_req_t                   sp_issue_req;
  apex_spatz_issue_rsp_t                   sp_issue_rsp;
  logic                                    sp_rsp_valid;
  apex_spatz_rsp_t                         sp_rsp;
  apex_spatz_mem_req_t [UP_PORTS-1:0]      sp_mem_req;
  logic                [UP_PORTS-1:0]      sp_mem_req_valid;
  logic                [UP_PORTS-1:0]      sp_mem_req_ready;
  apex_spatz_mem_rsp_t [UP_PORTS-1:0]      sp_mem_rsp;
  logic                [UP_PORTS-1:0]      sp_mem_rsp_valid;
  logic                [1:0]               sp_mem_fin, sp_mem_str_fin;
  apex_fp_d_req_t                          sp_fp_dreq;
  apex_fp_d_rsp_t                          sp_fp_drsp;
  fpnew_pkg::status_t                      sp_fpu_status;

  assign sp_issue_req = '{
    data_op:   spatz_issue_insn_i,
    data_arga: spatz_issue_rs1_i,
    data_argb: spatz_issue_rs2_i,
    data_argc: 32'd0,
    id:        6'd0
  };
  assign sp_fp_drsp = '0;

  // Instantiate REAL upstream `spatz` VPU
  spatz #(
    .NrMemPorts        ( UP_PORTS               ),
    .RegisterRsp       ( 1'b1                   ),
    .spatz_mem_req_t   ( apex_spatz_mem_req_t   ),
    .spatz_mem_rsp_t   ( apex_spatz_mem_rsp_t   ),
    .dreq_t            ( apex_fp_d_req_t        ),
    .drsp_t            ( apex_fp_d_rsp_t        ),
    .spatz_issue_req_t ( apex_spatz_issue_req_t ),
    .spatz_issue_rsp_t ( apex_spatz_issue_rsp_t ),
    .spatz_rsp_t       ( apex_spatz_rsp_t       ),
    .FPUImplementation ( fpnew_pkg::fpu_implementation_t'(0) )
  ) u_upstream_spatz_vpu (
    .clk_i                    ( clk_i                ),
    .rst_ni                   ( rst_ni               ),
    .testmode_i               ( 1'b0                 ),
    .hart_id_i                ( {24'd0, tile_id_i}   ),
    .issue_valid_i            ( spatz_issue_valid_i  ),
    .issue_ready_o            ( spatz_issue_ready_o  ),
    .issue_req_i              ( sp_issue_req         ),
    .issue_rsp_o              ( sp_issue_rsp         ),
    .rsp_valid_o              ( sp_rsp_valid         ),
    .rsp_ready_i              ( 1'b1                 ),
    .rsp_o                    ( sp_rsp               ),
    .spatz_mem_req_o          ( sp_mem_req           ),
    .spatz_mem_req_valid_o    ( sp_mem_req_valid     ),
    .spatz_mem_req_ready_i    ( sp_mem_req_ready     ),
    .spatz_mem_rsp_i          ( sp_mem_rsp           ),
    .spatz_mem_rsp_valid_i    ( sp_mem_rsp_valid     ),
    .spatz_mem_finished_o     ( sp_mem_fin           ),
    .spatz_mem_str_finished_o ( sp_mem_str_fin       ),
    .fp_lsu_mem_req_o         ( sp_fp_dreq           ),
    .fp_lsu_mem_rsp_i         ( sp_fp_drsp           ),
    .fpu_rnd_mode_i           ( fpnew_pkg::RNE       ),
    .fpu_fmt_mode_i           ( '0                   ),
    .fpu_status_o             ( sp_fpu_status        )
  );

  // Pack Spatz multi-port memory requests -> 1024-bit Wide Adapter (EXACT port match!)
  logic [UP_PORTS-1:0]                hci_we;
  logic [UP_PORTS-1:0][31:0]          hci_addr;
  logic [UP_PORTS-1:0][UP_LANE_W-1:0] hci_wdata, hci_rdata;
  logic [31:0]                        perf_coal_w, perf_split_w;

  always_comb begin
    for (int p = 0; p < UP_PORTS; p++) begin
      hci_we[p]       = sp_mem_req[p].write;
      hci_addr[p]     = sp_mem_req[p].addr;
      hci_wdata[p]    = sp_mem_req[p].data;
      sp_mem_rsp[p]   = '{data: hci_rdata[p], error: 1'b0};
    end
  end

  logic            sp_wide_req, sp_wide_we;
  logic [31:0]     sp_wide_addr;
  logic [DLEN-1:0] sp_wide_wdata;

  apex_rvv_cc_hci_wide_adapter #(
    .NUM_PORTS ( UP_PORTS  ),
    .LANE_W    ( UP_LANE_W ),
    .WIDE_W    ( DLEN      )
  ) u_wide_adapter (
    .clk_i                  ( clk_i            ),
    .rst_ni                 ( rst_ni           ),
    .hci_req_i              ( sp_mem_req_valid ),
    .hci_gnt_o              ( sp_mem_req_ready ),
    .hci_we_i               ( hci_we           ),
    .hci_addr_i             ( hci_addr         ),
    .hci_wdata_i            ( hci_wdata        ),
    .hci_rdata_o            ( hci_rdata        ),
    .hci_rvalid_o           ( sp_mem_rsp_valid ),
    .vlsu_req_o             ( sp_wide_req      ),
    .vlsu_gnt_i             ( vlsu_gnt_i       ),
    .vlsu_we_o              ( sp_wide_we       ),
    .vlsu_addr_o            ( sp_wide_addr     ),
    .vlsu_wdata_o           ( sp_wide_wdata    ),
    .vlsu_rdata_i           ( vlsu_rdata_i     ),
    .vlsu_rvalid_i          ( vlsu_rvalid_i    ),
    .perf_coalesced_beats_o ( perf_coal_w      ),
    .perf_split_beats_o     ( perf_split_w     )
  );

  // 2-way arbiter: real upstream `spatz` has priority; idle cycles serve Mode-A `ext_rvv_*`
  assign vlsu_req_o       = sp_wide_req ? 1'b1          : ext_rvv_req_i;
  assign vlsu_we_o        = sp_wide_req ? sp_wide_we    : ext_rvv_we_i;
  assign vlsu_addr_o      = sp_wide_req ? sp_wide_addr  : ext_rvv_addr_i;
  assign vlsu_wdata_o     = sp_wide_req ? sp_wide_wdata : ext_rvv_wdata_i;
  assign ext_rvv_gnt_o    = (!sp_wide_req) && vlsu_gnt_i;
  assign ext_rvv_rdata_o  = vlsu_rdata_i;
  assign ext_rvv_rvalid_o = vlsu_rvalid_i;
`else
  // HARD-FAIL: Silent passthrough without real upstream `spatz_vpu` is FORBIDDEN!
  // You MUST run `make bootstrap` and compile with `-f build/spatz_vpu_rtl.flist -DUSE_UPSTREAM_SPATZ_VPU`.
  __ERROR_MISSING_UPSTREAM_SPATZ_VPU__ u_err_missing_spatz_vpu();
`endif

  // Resident 4-Bank LUT-SFU Passthrough (0-cycle dynamic arbitration in VPU socket)
  assign lut_valid_o      = ext_lut_valid_i;
  assign ext_lut_ready_o  = lut_ready_i;
  assign lut_op_o         = ext_lut_op_i;
  assign lut_fmt_o        = ext_lut_fmt_i;
  assign lut_data_o       = ext_lut_data_i;
  assign ext_lut_rvalid_o = lut_rvalid_i;
  assign ext_lut_res_o    = lut_res_i;

endmodule
