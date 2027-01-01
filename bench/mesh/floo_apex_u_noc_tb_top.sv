// =============================================================================
// APEX-LLM v59: Real Upstream floo_apex_u_noc + DRAMsim3 Verilator Harness
// -----------------------------------------------------------------------------
// Instantiates the REAL FlooGen 0.9.0 generated `floo_apex_u_noc` (2x2 Pod:
// 4 apex_tile + 1 dram_ch = 5 real `floo_nw_chimney` + 4 real `floo_nw_router`).
// Exposes flat AXI4 Wide AR/R ports for Tile (0,0) and DRAM channel 0 so the
// C++ TB can connect DRAM channel 0 directly to `libdramsim3.so`!
// =============================================================================
`timescale 1ns/1ps

module floo_apex_u_noc_tb_top
  import floo_pkg::*;
  import floo_apex_u_noc_pkg::*;
(
  input  logic         clk_i,
  input  logic         rst_ni,

  // Tile (0,0) Wide AXI4 Read Injection
  input  logic         t0_ar_valid_i,
  output logic         t0_ar_ready_o,
  input  logic [47:0]  t0_ar_addr_i,
  input  logic [2:0]   t0_ar_id_i,
  input  logic [7:0]   t0_ar_len_i,

  output logic         t0_r_valid_o,
  input  logic         t0_r_ready_i,
  output logic [511:0] t0_r_data_o,
  output logic         t0_r_last_o,
  output logic [2:0]   t0_r_id_o,

  // DRAM Channel 0 Wide AXI4 Subordinate (wired to libdramsim3.so in C++)
  output logic         dram_ar_valid_o,
  input  logic         dram_ar_ready_i,
  output logic [47:0]  dram_ar_addr_o,
  output logic [0:0]   dram_ar_id_o,
  output logic [7:0]   dram_ar_len_o,

  input  logic         dram_r_valid_i,
  output logic         dram_r_ready_o,
  input  logic [511:0] dram_r_data_i,
  input  logic         dram_r_last_i,
  input  logic [0:0]   dram_r_id_i
);

  axi_narrow_in_req_t  [1:0][1:0] n_in_req;
  axi_narrow_in_rsp_t  [1:0][1:0] n_in_rsp;
  axi_wide_in_req_t    [1:0][1:0] w_in_req;
  axi_wide_in_rsp_t    [1:0][1:0] w_in_rsp;
  axi_narrow_out_req_t [1:0][1:0] n_out_req;
  axi_narrow_out_rsp_t [1:0][1:0] n_out_rsp;
  axi_wide_out_req_t   [1:0][1:0] w_out_req;
  axi_wide_out_rsp_t   [1:0][1:0] w_out_rsp;
  axi_wide_out_req_t              dram_req;
  axi_wide_out_rsp_t              dram_rsp;

  always_comb begin
    n_in_req  = '0;
    w_in_req  = '0;
    n_out_rsp = '0;
    w_out_rsp = '0;
    dram_rsp  = '0;

    // Drive Tile (0,0) Wide AR/R
    w_in_req[0][0].ar_valid = t0_ar_valid_i;
    w_in_req[0][0].ar.addr  = t0_ar_addr_i;
    w_in_req[0][0].ar.id    = t0_ar_id_i;
    w_in_req[0][0].ar.len   = t0_ar_len_i;
    w_in_req[0][0].ar.size  = 3'd6;   // 64B (512b)
    w_in_req[0][0].ar.burst = 2'b01;  // INCR
    w_in_req[0][0].r_ready  = t0_r_ready_i;

    // Idle other tiles ready
    for (int y = 0; y < 2; y++) begin
      for (int x = 0; x < 2; x++) begin
        w_out_rsp[y][x].ar_ready = 1'b1;
        w_out_rsp[y][x].aw_ready = 1'b1;
        w_out_rsp[y][x].w_ready  = 1'b1;
      end
    end

    // Drive DRAM Channel 0 AXI4 R/AR ready from libdramsim3.so
    dram_rsp.ar_ready = dram_ar_ready_i;
    dram_rsp.r_valid  = dram_r_valid_i;
    dram_rsp.r.data   = dram_r_data_i;
    dram_rsp.r.last   = dram_r_last_i;
    dram_rsp.r.id     = dram_r_id_i;
    dram_rsp.r.resp   = 2'b00;
  end

  assign t0_ar_ready_o   = w_in_rsp[0][0].ar_ready;
  assign t0_r_valid_o    = w_in_rsp[0][0].r_valid;
  assign t0_r_data_o     = w_in_rsp[0][0].r.data;
  assign t0_r_last_o     = w_in_rsp[0][0].r.last;
  assign t0_r_id_o       = w_in_rsp[0][0].r.id;

  assign dram_ar_valid_o = dram_req.ar_valid;
  assign dram_ar_addr_o  = dram_req.ar.addr;
  assign dram_ar_id_o    = dram_req.ar.id;
  assign dram_ar_len_o   = dram_req.ar.len;
  assign dram_r_ready_o  = dram_req.r_ready;

  floo_apex_u_noc u_dut (
    .clk_i                     ( clk_i     ),
    .rst_ni                    ( rst_ni    ),
    .test_enable_i             ( 1'b0      ),
    .apex_tile_narrow_in_req_i ( n_in_req  ),
    .apex_tile_narrow_in_rsp_o ( n_in_rsp  ),
    .apex_tile_wide_in_req_i   ( w_in_req  ),
    .apex_tile_wide_in_rsp_o   ( w_in_rsp  ),
    .apex_tile_narrow_out_req_o( n_out_req ),
    .apex_tile_narrow_out_rsp_i( n_out_rsp ),
    .apex_tile_wide_out_req_o  ( w_out_req ),
    .apex_tile_wide_out_rsp_i  ( w_out_rsp ),
    .dram_ch_wide_out_req_o    ( dram_req  ),
    .dram_ch_wide_out_rsp_i    ( dram_rsp  )
  );

endmodule
