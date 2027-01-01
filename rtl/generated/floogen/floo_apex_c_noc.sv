// Copyright 2027 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

// AUTOMATICALLY GENERATED! DO NOT EDIT!

module floo_apex_c_noc
  import floo_pkg::*;
  import floo_apex_c_noc_pkg::*;
(
  input logic clk_i,
  input logic rst_ni,
  input logic test_enable_i,
  input collective_axi_narrow_in_req_t             [3:0][3:0] apex_tile_narrow_in_req_i,
  output collective_axi_narrow_in_rsp_t             [3:0][3:0] apex_tile_narrow_in_rsp_o,
  input collective_axi_wide_in_req_t             [3:0][3:0] apex_tile_wide_in_req_i,
  output collective_axi_wide_in_rsp_t             [3:0][3:0] apex_tile_wide_in_rsp_o,
  output collective_axi_narrow_out_req_t             [3:0][3:0] apex_tile_narrow_out_req_o,
  input collective_axi_narrow_out_rsp_t             [3:0][3:0] apex_tile_narrow_out_rsp_i,
  output collective_axi_wide_out_req_t             [3:0][3:0] apex_tile_wide_out_req_o,
  input collective_axi_wide_out_rsp_t             [3:0][3:0] apex_tile_wide_out_rsp_i,
  output axi_wide_out_req_t             [3:0] dram_ch_wide_out_req_o,
  input axi_wide_out_rsp_t             [3:0] dram_ch_wide_out_rsp_i,
  output red_wide_req_t [15:0] offload_wide_req_o,
  input  red_wide_rsp_t [15:0] offload_wide_rsp_i

);

floo_req_t router_0_0_to_router_0_1_req;
floo_rsp_t router_0_1_to_router_0_0_rsp;
floo_wide_t router_0_0_to_router_0_1_wide;

floo_req_t router_0_0_to_router_1_0_req;
floo_rsp_t router_1_0_to_router_0_0_rsp;
floo_wide_t router_0_0_to_router_1_0_wide;

floo_req_t router_0_0_to_apex_tile_ni_0_0_req;
floo_rsp_t apex_tile_ni_0_0_to_router_0_0_rsp;
floo_wide_t router_0_0_to_apex_tile_ni_0_0_wide;

floo_req_t router_0_0_to_dram_ch_ni_0_req;
floo_rsp_t dram_ch_ni_0_to_router_0_0_rsp;
floo_wide_t router_0_0_to_dram_ch_ni_0_wide;

floo_req_t router_0_1_to_router_0_0_req;
floo_rsp_t router_0_0_to_router_0_1_rsp;
floo_wide_t router_0_1_to_router_0_0_wide;

floo_req_t router_0_1_to_router_0_2_req;
floo_rsp_t router_0_2_to_router_0_1_rsp;
floo_wide_t router_0_1_to_router_0_2_wide;

floo_req_t router_0_1_to_router_1_1_req;
floo_rsp_t router_1_1_to_router_0_1_rsp;
floo_wide_t router_0_1_to_router_1_1_wide;

floo_req_t router_0_1_to_apex_tile_ni_0_1_req;
floo_rsp_t apex_tile_ni_0_1_to_router_0_1_rsp;
floo_wide_t router_0_1_to_apex_tile_ni_0_1_wide;

floo_req_t router_0_1_to_dram_ch_ni_1_req;
floo_rsp_t dram_ch_ni_1_to_router_0_1_rsp;
floo_wide_t router_0_1_to_dram_ch_ni_1_wide;

floo_req_t router_0_2_to_router_0_1_req;
floo_rsp_t router_0_1_to_router_0_2_rsp;
floo_wide_t router_0_2_to_router_0_1_wide;

floo_req_t router_0_2_to_router_0_3_req;
floo_rsp_t router_0_3_to_router_0_2_rsp;
floo_wide_t router_0_2_to_router_0_3_wide;

floo_req_t router_0_2_to_router_1_2_req;
floo_rsp_t router_1_2_to_router_0_2_rsp;
floo_wide_t router_0_2_to_router_1_2_wide;

floo_req_t router_0_2_to_apex_tile_ni_0_2_req;
floo_rsp_t apex_tile_ni_0_2_to_router_0_2_rsp;
floo_wide_t router_0_2_to_apex_tile_ni_0_2_wide;

floo_req_t router_0_2_to_dram_ch_ni_2_req;
floo_rsp_t dram_ch_ni_2_to_router_0_2_rsp;
floo_wide_t router_0_2_to_dram_ch_ni_2_wide;

floo_req_t router_0_3_to_router_0_2_req;
floo_rsp_t router_0_2_to_router_0_3_rsp;
floo_wide_t router_0_3_to_router_0_2_wide;

floo_req_t router_0_3_to_router_1_3_req;
floo_rsp_t router_1_3_to_router_0_3_rsp;
floo_wide_t router_0_3_to_router_1_3_wide;

floo_req_t router_0_3_to_apex_tile_ni_0_3_req;
floo_rsp_t apex_tile_ni_0_3_to_router_0_3_rsp;
floo_wide_t router_0_3_to_apex_tile_ni_0_3_wide;

floo_req_t router_0_3_to_dram_ch_ni_3_req;
floo_rsp_t dram_ch_ni_3_to_router_0_3_rsp;
floo_wide_t router_0_3_to_dram_ch_ni_3_wide;

floo_req_t router_1_0_to_router_0_0_req;
floo_rsp_t router_0_0_to_router_1_0_rsp;
floo_wide_t router_1_0_to_router_0_0_wide;

floo_req_t router_1_0_to_router_1_1_req;
floo_rsp_t router_1_1_to_router_1_0_rsp;
floo_wide_t router_1_0_to_router_1_1_wide;

floo_req_t router_1_0_to_router_2_0_req;
floo_rsp_t router_2_0_to_router_1_0_rsp;
floo_wide_t router_1_0_to_router_2_0_wide;

floo_req_t router_1_0_to_apex_tile_ni_1_0_req;
floo_rsp_t apex_tile_ni_1_0_to_router_1_0_rsp;
floo_wide_t router_1_0_to_apex_tile_ni_1_0_wide;

floo_req_t router_1_1_to_router_0_1_req;
floo_rsp_t router_0_1_to_router_1_1_rsp;
floo_wide_t router_1_1_to_router_0_1_wide;

floo_req_t router_1_1_to_router_1_0_req;
floo_rsp_t router_1_0_to_router_1_1_rsp;
floo_wide_t router_1_1_to_router_1_0_wide;

floo_req_t router_1_1_to_router_1_2_req;
floo_rsp_t router_1_2_to_router_1_1_rsp;
floo_wide_t router_1_1_to_router_1_2_wide;

floo_req_t router_1_1_to_router_2_1_req;
floo_rsp_t router_2_1_to_router_1_1_rsp;
floo_wide_t router_1_1_to_router_2_1_wide;

floo_req_t router_1_1_to_apex_tile_ni_1_1_req;
floo_rsp_t apex_tile_ni_1_1_to_router_1_1_rsp;
floo_wide_t router_1_1_to_apex_tile_ni_1_1_wide;

floo_req_t router_1_2_to_router_0_2_req;
floo_rsp_t router_0_2_to_router_1_2_rsp;
floo_wide_t router_1_2_to_router_0_2_wide;

floo_req_t router_1_2_to_router_1_1_req;
floo_rsp_t router_1_1_to_router_1_2_rsp;
floo_wide_t router_1_2_to_router_1_1_wide;

floo_req_t router_1_2_to_router_1_3_req;
floo_rsp_t router_1_3_to_router_1_2_rsp;
floo_wide_t router_1_2_to_router_1_3_wide;

floo_req_t router_1_2_to_router_2_2_req;
floo_rsp_t router_2_2_to_router_1_2_rsp;
floo_wide_t router_1_2_to_router_2_2_wide;

floo_req_t router_1_2_to_apex_tile_ni_1_2_req;
floo_rsp_t apex_tile_ni_1_2_to_router_1_2_rsp;
floo_wide_t router_1_2_to_apex_tile_ni_1_2_wide;

floo_req_t router_1_3_to_router_0_3_req;
floo_rsp_t router_0_3_to_router_1_3_rsp;
floo_wide_t router_1_3_to_router_0_3_wide;

floo_req_t router_1_3_to_router_1_2_req;
floo_rsp_t router_1_2_to_router_1_3_rsp;
floo_wide_t router_1_3_to_router_1_2_wide;

floo_req_t router_1_3_to_router_2_3_req;
floo_rsp_t router_2_3_to_router_1_3_rsp;
floo_wide_t router_1_3_to_router_2_3_wide;

floo_req_t router_1_3_to_apex_tile_ni_1_3_req;
floo_rsp_t apex_tile_ni_1_3_to_router_1_3_rsp;
floo_wide_t router_1_3_to_apex_tile_ni_1_3_wide;

floo_req_t router_2_0_to_router_1_0_req;
floo_rsp_t router_1_0_to_router_2_0_rsp;
floo_wide_t router_2_0_to_router_1_0_wide;

floo_req_t router_2_0_to_router_2_1_req;
floo_rsp_t router_2_1_to_router_2_0_rsp;
floo_wide_t router_2_0_to_router_2_1_wide;

floo_req_t router_2_0_to_router_3_0_req;
floo_rsp_t router_3_0_to_router_2_0_rsp;
floo_wide_t router_2_0_to_router_3_0_wide;

floo_req_t router_2_0_to_apex_tile_ni_2_0_req;
floo_rsp_t apex_tile_ni_2_0_to_router_2_0_rsp;
floo_wide_t router_2_0_to_apex_tile_ni_2_0_wide;

floo_req_t router_2_1_to_router_1_1_req;
floo_rsp_t router_1_1_to_router_2_1_rsp;
floo_wide_t router_2_1_to_router_1_1_wide;

floo_req_t router_2_1_to_router_2_0_req;
floo_rsp_t router_2_0_to_router_2_1_rsp;
floo_wide_t router_2_1_to_router_2_0_wide;

floo_req_t router_2_1_to_router_2_2_req;
floo_rsp_t router_2_2_to_router_2_1_rsp;
floo_wide_t router_2_1_to_router_2_2_wide;

floo_req_t router_2_1_to_router_3_1_req;
floo_rsp_t router_3_1_to_router_2_1_rsp;
floo_wide_t router_2_1_to_router_3_1_wide;

floo_req_t router_2_1_to_apex_tile_ni_2_1_req;
floo_rsp_t apex_tile_ni_2_1_to_router_2_1_rsp;
floo_wide_t router_2_1_to_apex_tile_ni_2_1_wide;

floo_req_t router_2_2_to_router_1_2_req;
floo_rsp_t router_1_2_to_router_2_2_rsp;
floo_wide_t router_2_2_to_router_1_2_wide;

floo_req_t router_2_2_to_router_2_1_req;
floo_rsp_t router_2_1_to_router_2_2_rsp;
floo_wide_t router_2_2_to_router_2_1_wide;

floo_req_t router_2_2_to_router_2_3_req;
floo_rsp_t router_2_3_to_router_2_2_rsp;
floo_wide_t router_2_2_to_router_2_3_wide;

floo_req_t router_2_2_to_router_3_2_req;
floo_rsp_t router_3_2_to_router_2_2_rsp;
floo_wide_t router_2_2_to_router_3_2_wide;

floo_req_t router_2_2_to_apex_tile_ni_2_2_req;
floo_rsp_t apex_tile_ni_2_2_to_router_2_2_rsp;
floo_wide_t router_2_2_to_apex_tile_ni_2_2_wide;

floo_req_t router_2_3_to_router_1_3_req;
floo_rsp_t router_1_3_to_router_2_3_rsp;
floo_wide_t router_2_3_to_router_1_3_wide;

floo_req_t router_2_3_to_router_2_2_req;
floo_rsp_t router_2_2_to_router_2_3_rsp;
floo_wide_t router_2_3_to_router_2_2_wide;

floo_req_t router_2_3_to_router_3_3_req;
floo_rsp_t router_3_3_to_router_2_3_rsp;
floo_wide_t router_2_3_to_router_3_3_wide;

floo_req_t router_2_3_to_apex_tile_ni_2_3_req;
floo_rsp_t apex_tile_ni_2_3_to_router_2_3_rsp;
floo_wide_t router_2_3_to_apex_tile_ni_2_3_wide;

floo_req_t router_3_0_to_router_2_0_req;
floo_rsp_t router_2_0_to_router_3_0_rsp;
floo_wide_t router_3_0_to_router_2_0_wide;

floo_req_t router_3_0_to_router_3_1_req;
floo_rsp_t router_3_1_to_router_3_0_rsp;
floo_wide_t router_3_0_to_router_3_1_wide;

floo_req_t router_3_0_to_apex_tile_ni_3_0_req;
floo_rsp_t apex_tile_ni_3_0_to_router_3_0_rsp;
floo_wide_t router_3_0_to_apex_tile_ni_3_0_wide;

floo_req_t router_3_1_to_router_2_1_req;
floo_rsp_t router_2_1_to_router_3_1_rsp;
floo_wide_t router_3_1_to_router_2_1_wide;

floo_req_t router_3_1_to_router_3_0_req;
floo_rsp_t router_3_0_to_router_3_1_rsp;
floo_wide_t router_3_1_to_router_3_0_wide;

floo_req_t router_3_1_to_router_3_2_req;
floo_rsp_t router_3_2_to_router_3_1_rsp;
floo_wide_t router_3_1_to_router_3_2_wide;

floo_req_t router_3_1_to_apex_tile_ni_3_1_req;
floo_rsp_t apex_tile_ni_3_1_to_router_3_1_rsp;
floo_wide_t router_3_1_to_apex_tile_ni_3_1_wide;

floo_req_t router_3_2_to_router_2_2_req;
floo_rsp_t router_2_2_to_router_3_2_rsp;
floo_wide_t router_3_2_to_router_2_2_wide;

floo_req_t router_3_2_to_router_3_1_req;
floo_rsp_t router_3_1_to_router_3_2_rsp;
floo_wide_t router_3_2_to_router_3_1_wide;

floo_req_t router_3_2_to_router_3_3_req;
floo_rsp_t router_3_3_to_router_3_2_rsp;
floo_wide_t router_3_2_to_router_3_3_wide;

floo_req_t router_3_2_to_apex_tile_ni_3_2_req;
floo_rsp_t apex_tile_ni_3_2_to_router_3_2_rsp;
floo_wide_t router_3_2_to_apex_tile_ni_3_2_wide;

floo_req_t router_3_3_to_router_2_3_req;
floo_rsp_t router_2_3_to_router_3_3_rsp;
floo_wide_t router_3_3_to_router_2_3_wide;

floo_req_t router_3_3_to_router_3_2_req;
floo_rsp_t router_3_2_to_router_3_3_rsp;
floo_wide_t router_3_3_to_router_3_2_wide;

floo_req_t router_3_3_to_apex_tile_ni_3_3_req;
floo_rsp_t apex_tile_ni_3_3_to_router_3_3_rsp;
floo_wide_t router_3_3_to_apex_tile_ni_3_3_wide;

floo_req_t apex_tile_ni_0_0_to_router_0_0_req;
floo_rsp_t router_0_0_to_apex_tile_ni_0_0_rsp;
floo_wide_t apex_tile_ni_0_0_to_router_0_0_wide;

floo_req_t apex_tile_ni_0_1_to_router_0_1_req;
floo_rsp_t router_0_1_to_apex_tile_ni_0_1_rsp;
floo_wide_t apex_tile_ni_0_1_to_router_0_1_wide;

floo_req_t apex_tile_ni_0_2_to_router_0_2_req;
floo_rsp_t router_0_2_to_apex_tile_ni_0_2_rsp;
floo_wide_t apex_tile_ni_0_2_to_router_0_2_wide;

floo_req_t apex_tile_ni_0_3_to_router_0_3_req;
floo_rsp_t router_0_3_to_apex_tile_ni_0_3_rsp;
floo_wide_t apex_tile_ni_0_3_to_router_0_3_wide;

floo_req_t apex_tile_ni_1_0_to_router_1_0_req;
floo_rsp_t router_1_0_to_apex_tile_ni_1_0_rsp;
floo_wide_t apex_tile_ni_1_0_to_router_1_0_wide;

floo_req_t apex_tile_ni_1_1_to_router_1_1_req;
floo_rsp_t router_1_1_to_apex_tile_ni_1_1_rsp;
floo_wide_t apex_tile_ni_1_1_to_router_1_1_wide;

floo_req_t apex_tile_ni_1_2_to_router_1_2_req;
floo_rsp_t router_1_2_to_apex_tile_ni_1_2_rsp;
floo_wide_t apex_tile_ni_1_2_to_router_1_2_wide;

floo_req_t apex_tile_ni_1_3_to_router_1_3_req;
floo_rsp_t router_1_3_to_apex_tile_ni_1_3_rsp;
floo_wide_t apex_tile_ni_1_3_to_router_1_3_wide;

floo_req_t apex_tile_ni_2_0_to_router_2_0_req;
floo_rsp_t router_2_0_to_apex_tile_ni_2_0_rsp;
floo_wide_t apex_tile_ni_2_0_to_router_2_0_wide;

floo_req_t apex_tile_ni_2_1_to_router_2_1_req;
floo_rsp_t router_2_1_to_apex_tile_ni_2_1_rsp;
floo_wide_t apex_tile_ni_2_1_to_router_2_1_wide;

floo_req_t apex_tile_ni_2_2_to_router_2_2_req;
floo_rsp_t router_2_2_to_apex_tile_ni_2_2_rsp;
floo_wide_t apex_tile_ni_2_2_to_router_2_2_wide;

floo_req_t apex_tile_ni_2_3_to_router_2_3_req;
floo_rsp_t router_2_3_to_apex_tile_ni_2_3_rsp;
floo_wide_t apex_tile_ni_2_3_to_router_2_3_wide;

floo_req_t apex_tile_ni_3_0_to_router_3_0_req;
floo_rsp_t router_3_0_to_apex_tile_ni_3_0_rsp;
floo_wide_t apex_tile_ni_3_0_to_router_3_0_wide;

floo_req_t apex_tile_ni_3_1_to_router_3_1_req;
floo_rsp_t router_3_1_to_apex_tile_ni_3_1_rsp;
floo_wide_t apex_tile_ni_3_1_to_router_3_1_wide;

floo_req_t apex_tile_ni_3_2_to_router_3_2_req;
floo_rsp_t router_3_2_to_apex_tile_ni_3_2_rsp;
floo_wide_t apex_tile_ni_3_2_to_router_3_2_wide;

floo_req_t apex_tile_ni_3_3_to_router_3_3_req;
floo_rsp_t router_3_3_to_apex_tile_ni_3_3_rsp;
floo_wide_t apex_tile_ni_3_3_to_router_3_3_wide;

floo_req_t dram_ch_ni_0_to_router_0_0_req;
floo_rsp_t router_0_0_to_dram_ch_ni_0_rsp;
floo_wide_t dram_ch_ni_0_to_router_0_0_wide;

floo_req_t dram_ch_ni_1_to_router_0_1_req;
floo_rsp_t router_0_1_to_dram_ch_ni_1_rsp;
floo_wide_t dram_ch_ni_1_to_router_0_1_wide;

floo_req_t dram_ch_ni_2_to_router_0_2_req;
floo_rsp_t router_0_2_to_dram_ch_ni_2_rsp;
floo_wide_t dram_ch_ni_2_to_router_0_2_wide;

floo_req_t dram_ch_ni_3_to_router_0_3_req;
floo_rsp_t router_0_3_to_dram_ch_ni_3_rsp;
floo_wide_t dram_ch_ni_3_to_router_0_3_wide;



  localparam id_t APEX_TILE_NI_0_0_ID = '{x: 1, y: 0, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_0_0 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[0][0] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[0][0] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[0][0] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[0][0] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[0][0] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[0][0] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[0][0] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[0][0] ),
  .id_i             ( APEX_TILE_NI_0_0_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_0_0_to_router_0_0_req   ),
  .floo_rsp_i       ( router_0_0_to_apex_tile_ni_0_0_rsp   ),
  .floo_wide_o      ( apex_tile_ni_0_0_to_router_0_0_wide  ),
  .floo_req_i       ( router_0_0_to_apex_tile_ni_0_0_req   ),
  .floo_rsp_o       ( apex_tile_ni_0_0_to_router_0_0_rsp   ),
  .floo_wide_i      ( router_0_0_to_apex_tile_ni_0_0_wide  )
);

  localparam id_t APEX_TILE_NI_0_1_ID = '{x: 1, y: 1, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_0_1 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[0][1] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[0][1] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[0][1] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[0][1] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[0][1] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[0][1] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[0][1] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[0][1] ),
  .id_i             ( APEX_TILE_NI_0_1_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_0_1_to_router_0_1_req   ),
  .floo_rsp_i       ( router_0_1_to_apex_tile_ni_0_1_rsp   ),
  .floo_wide_o      ( apex_tile_ni_0_1_to_router_0_1_wide  ),
  .floo_req_i       ( router_0_1_to_apex_tile_ni_0_1_req   ),
  .floo_rsp_o       ( apex_tile_ni_0_1_to_router_0_1_rsp   ),
  .floo_wide_i      ( router_0_1_to_apex_tile_ni_0_1_wide  )
);

  localparam id_t APEX_TILE_NI_0_2_ID = '{x: 1, y: 2, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_0_2 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[0][2] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[0][2] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[0][2] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[0][2] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[0][2] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[0][2] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[0][2] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[0][2] ),
  .id_i             ( APEX_TILE_NI_0_2_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_0_2_to_router_0_2_req   ),
  .floo_rsp_i       ( router_0_2_to_apex_tile_ni_0_2_rsp   ),
  .floo_wide_o      ( apex_tile_ni_0_2_to_router_0_2_wide  ),
  .floo_req_i       ( router_0_2_to_apex_tile_ni_0_2_req   ),
  .floo_rsp_o       ( apex_tile_ni_0_2_to_router_0_2_rsp   ),
  .floo_wide_i      ( router_0_2_to_apex_tile_ni_0_2_wide  )
);

  localparam id_t APEX_TILE_NI_0_3_ID = '{x: 1, y: 3, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_0_3 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[0][3] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[0][3] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[0][3] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[0][3] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[0][3] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[0][3] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[0][3] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[0][3] ),
  .id_i             ( APEX_TILE_NI_0_3_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_0_3_to_router_0_3_req   ),
  .floo_rsp_i       ( router_0_3_to_apex_tile_ni_0_3_rsp   ),
  .floo_wide_o      ( apex_tile_ni_0_3_to_router_0_3_wide  ),
  .floo_req_i       ( router_0_3_to_apex_tile_ni_0_3_req   ),
  .floo_rsp_o       ( apex_tile_ni_0_3_to_router_0_3_rsp   ),
  .floo_wide_i      ( router_0_3_to_apex_tile_ni_0_3_wide  )
);

  localparam id_t APEX_TILE_NI_1_0_ID = '{x: 2, y: 0, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_1_0 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[1][0] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[1][0] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[1][0] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[1][0] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[1][0] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[1][0] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[1][0] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[1][0] ),
  .id_i             ( APEX_TILE_NI_1_0_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_1_0_to_router_1_0_req   ),
  .floo_rsp_i       ( router_1_0_to_apex_tile_ni_1_0_rsp   ),
  .floo_wide_o      ( apex_tile_ni_1_0_to_router_1_0_wide  ),
  .floo_req_i       ( router_1_0_to_apex_tile_ni_1_0_req   ),
  .floo_rsp_o       ( apex_tile_ni_1_0_to_router_1_0_rsp   ),
  .floo_wide_i      ( router_1_0_to_apex_tile_ni_1_0_wide  )
);

  localparam id_t APEX_TILE_NI_1_1_ID = '{x: 2, y: 1, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_1_1 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[1][1] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[1][1] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[1][1] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[1][1] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[1][1] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[1][1] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[1][1] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[1][1] ),
  .id_i             ( APEX_TILE_NI_1_1_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_1_1_to_router_1_1_req   ),
  .floo_rsp_i       ( router_1_1_to_apex_tile_ni_1_1_rsp   ),
  .floo_wide_o      ( apex_tile_ni_1_1_to_router_1_1_wide  ),
  .floo_req_i       ( router_1_1_to_apex_tile_ni_1_1_req   ),
  .floo_rsp_o       ( apex_tile_ni_1_1_to_router_1_1_rsp   ),
  .floo_wide_i      ( router_1_1_to_apex_tile_ni_1_1_wide  )
);

  localparam id_t APEX_TILE_NI_1_2_ID = '{x: 2, y: 2, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_1_2 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[1][2] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[1][2] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[1][2] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[1][2] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[1][2] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[1][2] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[1][2] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[1][2] ),
  .id_i             ( APEX_TILE_NI_1_2_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_1_2_to_router_1_2_req   ),
  .floo_rsp_i       ( router_1_2_to_apex_tile_ni_1_2_rsp   ),
  .floo_wide_o      ( apex_tile_ni_1_2_to_router_1_2_wide  ),
  .floo_req_i       ( router_1_2_to_apex_tile_ni_1_2_req   ),
  .floo_rsp_o       ( apex_tile_ni_1_2_to_router_1_2_rsp   ),
  .floo_wide_i      ( router_1_2_to_apex_tile_ni_1_2_wide  )
);

  localparam id_t APEX_TILE_NI_1_3_ID = '{x: 2, y: 3, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_1_3 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[1][3] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[1][3] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[1][3] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[1][3] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[1][3] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[1][3] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[1][3] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[1][3] ),
  .id_i             ( APEX_TILE_NI_1_3_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_1_3_to_router_1_3_req   ),
  .floo_rsp_i       ( router_1_3_to_apex_tile_ni_1_3_rsp   ),
  .floo_wide_o      ( apex_tile_ni_1_3_to_router_1_3_wide  ),
  .floo_req_i       ( router_1_3_to_apex_tile_ni_1_3_req   ),
  .floo_rsp_o       ( apex_tile_ni_1_3_to_router_1_3_rsp   ),
  .floo_wide_i      ( router_1_3_to_apex_tile_ni_1_3_wide  )
);

  localparam id_t APEX_TILE_NI_2_0_ID = '{x: 3, y: 0, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_2_0 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[2][0] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[2][0] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[2][0] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[2][0] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[2][0] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[2][0] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[2][0] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[2][0] ),
  .id_i             ( APEX_TILE_NI_2_0_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_2_0_to_router_2_0_req   ),
  .floo_rsp_i       ( router_2_0_to_apex_tile_ni_2_0_rsp   ),
  .floo_wide_o      ( apex_tile_ni_2_0_to_router_2_0_wide  ),
  .floo_req_i       ( router_2_0_to_apex_tile_ni_2_0_req   ),
  .floo_rsp_o       ( apex_tile_ni_2_0_to_router_2_0_rsp   ),
  .floo_wide_i      ( router_2_0_to_apex_tile_ni_2_0_wide  )
);

  localparam id_t APEX_TILE_NI_2_1_ID = '{x: 3, y: 1, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_2_1 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[2][1] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[2][1] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[2][1] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[2][1] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[2][1] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[2][1] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[2][1] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[2][1] ),
  .id_i             ( APEX_TILE_NI_2_1_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_2_1_to_router_2_1_req   ),
  .floo_rsp_i       ( router_2_1_to_apex_tile_ni_2_1_rsp   ),
  .floo_wide_o      ( apex_tile_ni_2_1_to_router_2_1_wide  ),
  .floo_req_i       ( router_2_1_to_apex_tile_ni_2_1_req   ),
  .floo_rsp_o       ( apex_tile_ni_2_1_to_router_2_1_rsp   ),
  .floo_wide_i      ( router_2_1_to_apex_tile_ni_2_1_wide  )
);

  localparam id_t APEX_TILE_NI_2_2_ID = '{x: 3, y: 2, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_2_2 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[2][2] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[2][2] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[2][2] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[2][2] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[2][2] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[2][2] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[2][2] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[2][2] ),
  .id_i             ( APEX_TILE_NI_2_2_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_2_2_to_router_2_2_req   ),
  .floo_rsp_i       ( router_2_2_to_apex_tile_ni_2_2_rsp   ),
  .floo_wide_o      ( apex_tile_ni_2_2_to_router_2_2_wide  ),
  .floo_req_i       ( router_2_2_to_apex_tile_ni_2_2_req   ),
  .floo_rsp_o       ( apex_tile_ni_2_2_to_router_2_2_rsp   ),
  .floo_wide_i      ( router_2_2_to_apex_tile_ni_2_2_wide  )
);

  localparam id_t APEX_TILE_NI_2_3_ID = '{x: 3, y: 3, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_2_3 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[2][3] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[2][3] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[2][3] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[2][3] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[2][3] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[2][3] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[2][3] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[2][3] ),
  .id_i             ( APEX_TILE_NI_2_3_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_2_3_to_router_2_3_req   ),
  .floo_rsp_i       ( router_2_3_to_apex_tile_ni_2_3_rsp   ),
  .floo_wide_o      ( apex_tile_ni_2_3_to_router_2_3_wide  ),
  .floo_req_i       ( router_2_3_to_apex_tile_ni_2_3_req   ),
  .floo_rsp_o       ( apex_tile_ni_2_3_to_router_2_3_rsp   ),
  .floo_wide_i      ( router_2_3_to_apex_tile_ni_2_3_wide  )
);

  localparam id_t APEX_TILE_NI_3_0_ID = '{x: 4, y: 0, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_3_0 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[3][0] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[3][0] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[3][0] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[3][0] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[3][0] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[3][0] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[3][0] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[3][0] ),
  .id_i             ( APEX_TILE_NI_3_0_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_3_0_to_router_3_0_req   ),
  .floo_rsp_i       ( router_3_0_to_apex_tile_ni_3_0_rsp   ),
  .floo_wide_o      ( apex_tile_ni_3_0_to_router_3_0_wide  ),
  .floo_req_i       ( router_3_0_to_apex_tile_ni_3_0_req   ),
  .floo_rsp_o       ( apex_tile_ni_3_0_to_router_3_0_rsp   ),
  .floo_wide_i      ( router_3_0_to_apex_tile_ni_3_0_wide  )
);

  localparam id_t APEX_TILE_NI_3_1_ID = '{x: 4, y: 1, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_3_1 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[3][1] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[3][1] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[3][1] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[3][1] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[3][1] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[3][1] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[3][1] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[3][1] ),
  .id_i             ( APEX_TILE_NI_3_1_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_3_1_to_router_3_1_req   ),
  .floo_rsp_i       ( router_3_1_to_apex_tile_ni_3_1_rsp   ),
  .floo_wide_o      ( apex_tile_ni_3_1_to_router_3_1_wide  ),
  .floo_req_i       ( router_3_1_to_apex_tile_ni_3_1_req   ),
  .floo_rsp_o       ( apex_tile_ni_3_1_to_router_3_1_rsp   ),
  .floo_wide_i      ( router_3_1_to_apex_tile_ni_3_1_wide  )
);

  localparam id_t APEX_TILE_NI_3_2_ID = '{x: 4, y: 2, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_3_2 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[3][2] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[3][2] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[3][2] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[3][2] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[3][2] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[3][2] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[3][2] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[3][2] ),
  .id_i             ( APEX_TILE_NI_3_2_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_3_2_to_router_3_2_req   ),
  .floo_rsp_i       ( router_3_2_to_apex_tile_ni_3_2_rsp   ),
  .floo_wide_o      ( apex_tile_ni_3_2_to_router_3_2_wide  ),
  .floo_req_i       ( router_3_2_to_apex_tile_ni_3_2_req   ),
  .floo_rsp_o       ( apex_tile_ni_3_2_to_router_3_2_rsp   ),
  .floo_wide_i      ( router_3_2_to_apex_tile_ni_3_2_wide  )
);

  localparam id_t APEX_TILE_NI_3_3_ID = '{x: 4, y: 3, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b1)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(collective_sam_rule_t),
  .sam_idx_t(collective_idx_t),
  .mask_sel_t(collective_mask_sel_t),
  .Sam(CollectiveSam),
  .user_narrow_struct_t(collective_axi_narrow_in_user_t),
  .user_wide_struct_t(collective_axi_wide_in_user_t),
  .axi_narrow_in_req_t(collective_axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(collective_axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(collective_axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(collective_axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(collective_axi_wide_in_req_t),
  .axi_wide_in_rsp_t(collective_axi_wide_in_rsp_t),
  .axi_wide_out_req_t(collective_axi_wide_out_req_t),
  .axi_wide_out_rsp_t(collective_axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) apex_tile_ni_3_3 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( apex_tile_narrow_in_req_i[3][3] ),
  .axi_narrow_in_rsp_o  ( apex_tile_narrow_in_rsp_o[3][3] ),
  .axi_narrow_out_req_o ( apex_tile_narrow_out_req_o[3][3] ),
  .axi_narrow_out_rsp_i ( apex_tile_narrow_out_rsp_i[3][3] ),
  .axi_wide_in_req_i  ( apex_tile_wide_in_req_i[3][3] ),
  .axi_wide_in_rsp_o  ( apex_tile_wide_in_rsp_o[3][3] ),
  .axi_wide_out_req_o ( apex_tile_wide_out_req_o[3][3] ),
  .axi_wide_out_rsp_i ( apex_tile_wide_out_rsp_i[3][3] ),
  .id_i             ( APEX_TILE_NI_3_3_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( apex_tile_ni_3_3_to_router_3_3_req   ),
  .floo_rsp_i       ( router_3_3_to_apex_tile_ni_3_3_rsp   ),
  .floo_wide_o      ( apex_tile_ni_3_3_to_router_3_3_wide  ),
  .floo_req_i       ( router_3_3_to_apex_tile_ni_3_3_req   ),
  .floo_rsp_o       ( apex_tile_ni_3_3_to_router_3_3_rsp   ),
  .floo_wide_i      ( router_3_3_to_apex_tile_ni_3_3_wide  )
);

  localparam id_t DRAM_CH_NI_0_ID = '{x: 0, y: 0, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b0, 1'b0)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b0)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(sam_rule_t),
  .Sam(Sam),
  .axi_narrow_in_req_t(axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(axi_wide_in_req_t),
  .axi_wide_in_rsp_t(axi_wide_in_rsp_t),
  .axi_wide_out_req_t(axi_wide_out_req_t),
  .axi_wide_out_rsp_t(axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) dram_ch_ni_0 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( '0 ),
  .axi_narrow_in_rsp_o  (    ),
  .axi_narrow_out_req_o (    ),
  .axi_narrow_out_rsp_i ( '0 ),
  .axi_wide_in_req_i  ( '0 ),
  .axi_wide_in_rsp_o  (    ),
  .axi_wide_out_req_o ( dram_ch_wide_out_req_o[0] ),
  .axi_wide_out_rsp_i ( dram_ch_wide_out_rsp_i[0] ),
  .id_i             ( DRAM_CH_NI_0_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( dram_ch_ni_0_to_router_0_0_req   ),
  .floo_rsp_i       ( router_0_0_to_dram_ch_ni_0_rsp   ),
  .floo_wide_o      ( dram_ch_ni_0_to_router_0_0_wide  ),
  .floo_req_i       ( router_0_0_to_dram_ch_ni_0_req   ),
  .floo_rsp_o       ( dram_ch_ni_0_to_router_0_0_rsp   ),
  .floo_wide_i      ( router_0_0_to_dram_ch_ni_0_wide  )
);

  localparam id_t DRAM_CH_NI_1_ID = '{x: 0, y: 1, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b0, 1'b0)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b0)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(sam_rule_t),
  .Sam(Sam),
  .axi_narrow_in_req_t(axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(axi_wide_in_req_t),
  .axi_wide_in_rsp_t(axi_wide_in_rsp_t),
  .axi_wide_out_req_t(axi_wide_out_req_t),
  .axi_wide_out_rsp_t(axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) dram_ch_ni_1 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( '0 ),
  .axi_narrow_in_rsp_o  (    ),
  .axi_narrow_out_req_o (    ),
  .axi_narrow_out_rsp_i ( '0 ),
  .axi_wide_in_req_i  ( '0 ),
  .axi_wide_in_rsp_o  (    ),
  .axi_wide_out_req_o ( dram_ch_wide_out_req_o[1] ),
  .axi_wide_out_rsp_i ( dram_ch_wide_out_rsp_i[1] ),
  .id_i             ( DRAM_CH_NI_1_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( dram_ch_ni_1_to_router_0_1_req   ),
  .floo_rsp_i       ( router_0_1_to_dram_ch_ni_1_rsp   ),
  .floo_wide_o      ( dram_ch_ni_1_to_router_0_1_wide  ),
  .floo_req_i       ( router_0_1_to_dram_ch_ni_1_req   ),
  .floo_rsp_o       ( dram_ch_ni_1_to_router_0_1_rsp   ),
  .floo_wide_i      ( router_0_1_to_dram_ch_ni_1_wide  )
);

  localparam id_t DRAM_CH_NI_2_ID = '{x: 0, y: 2, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b0, 1'b0)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b0)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(sam_rule_t),
  .Sam(Sam),
  .axi_narrow_in_req_t(axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(axi_wide_in_req_t),
  .axi_wide_in_rsp_t(axi_wide_in_rsp_t),
  .axi_wide_out_req_t(axi_wide_out_req_t),
  .axi_wide_out_rsp_t(axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) dram_ch_ni_2 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( '0 ),
  .axi_narrow_in_rsp_o  (    ),
  .axi_narrow_out_req_o (    ),
  .axi_narrow_out_rsp_i ( '0 ),
  .axi_wide_in_req_i  ( '0 ),
  .axi_wide_in_rsp_o  (    ),
  .axi_wide_out_req_o ( dram_ch_wide_out_req_o[2] ),
  .axi_wide_out_rsp_i ( dram_ch_wide_out_rsp_i[2] ),
  .id_i             ( DRAM_CH_NI_2_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( dram_ch_ni_2_to_router_0_2_req   ),
  .floo_rsp_i       ( router_0_2_to_dram_ch_ni_2_rsp   ),
  .floo_wide_o      ( dram_ch_ni_2_to_router_0_2_wide  ),
  .floo_req_i       ( router_0_2_to_dram_ch_ni_2_req   ),
  .floo_rsp_o       ( dram_ch_ni_2_to_router_0_2_rsp   ),
  .floo_wide_i      ( router_0_2_to_dram_ch_ni_2_wide  )
);

  localparam id_t DRAM_CH_NI_3_ID = '{x: 0, y: 3, port_id: 0};

floo_nw_chimney  #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .ChimneyCfgN(set_ports(ChimneyDefaultCfg, 1'b0, 1'b0)),
  .ChimneyCfgW(set_ports(ChimneyDefaultCfg, 1'b1, 1'b0)),
  .RouteCfg(RouteCfg),
  .collect_op_t(collect_op_t),
  .id_t(id_t),
  .rob_idx_t(rob_idx_t),
  .hdr_t  (hdr_t),
  .sam_rule_t(sam_rule_t),
  .Sam(Sam),
  .axi_narrow_in_req_t(axi_narrow_in_req_t),
  .axi_narrow_in_rsp_t(axi_narrow_in_rsp_t),
  .axi_narrow_out_req_t(axi_narrow_out_req_t),
  .axi_narrow_out_rsp_t(axi_narrow_out_rsp_t),
  .axi_wide_in_req_t(axi_wide_in_req_t),
  .axi_wide_in_rsp_t(axi_wide_in_rsp_t),
  .axi_wide_out_req_t(axi_wide_out_req_t),
  .axi_wide_out_rsp_t(axi_wide_out_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) dram_ch_ni_3 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .sram_cfg_i ( '0 ),
  .axi_narrow_in_req_i  ( '0 ),
  .axi_narrow_in_rsp_o  (    ),
  .axi_narrow_out_req_o (    ),
  .axi_narrow_out_rsp_i ( '0 ),
  .axi_wide_in_req_i  ( '0 ),
  .axi_wide_in_rsp_o  (    ),
  .axi_wide_out_req_o ( dram_ch_wide_out_req_o[3] ),
  .axi_wide_out_rsp_i ( dram_ch_wide_out_rsp_i[3] ),
  .id_i             ( DRAM_CH_NI_3_ID       ),
  .route_table_i    ( '0                          ),
  .floo_req_o       ( dram_ch_ni_3_to_router_0_3_req   ),
  .floo_rsp_i       ( router_0_3_to_dram_ch_ni_3_rsp   ),
  .floo_wide_o      ( dram_ch_ni_3_to_router_0_3_wide  ),
  .floo_req_i       ( router_0_3_to_dram_ch_ni_3_req   ),
  .floo_rsp_o       ( dram_ch_ni_3_to_router_0_3_rsp   ),
  .floo_wide_i      ( router_0_3_to_dram_ch_ni_3_wide  )
);


floo_req_t [4:0] router_0_0_req_in;
floo_rsp_t [4:0] router_0_0_rsp_out;
floo_req_t [4:0] router_0_0_req_out;
floo_rsp_t [4:0] router_0_0_rsp_in;
floo_wide_t [4:0] router_0_0_wide_in;
floo_wide_t [4:0] router_0_0_wide_out;

    assign router_0_0_req_in[0] = router_0_1_to_router_0_0_req;
    assign router_0_0_req_in[1] = router_1_0_to_router_0_0_req;
    assign router_0_0_req_in[2] = '0;
    assign router_0_0_req_in[3] = dram_ch_ni_0_to_router_0_0_req;
    assign router_0_0_req_in[4] = apex_tile_ni_0_0_to_router_0_0_req;

    assign router_0_0_to_router_0_1_rsp = router_0_0_rsp_out[0];
    assign router_0_0_to_router_1_0_rsp = router_0_0_rsp_out[1];
    assign router_0_0_to_dram_ch_ni_0_rsp = router_0_0_rsp_out[3];
    assign router_0_0_to_apex_tile_ni_0_0_rsp = router_0_0_rsp_out[4];

    assign router_0_0_to_router_0_1_req = router_0_0_req_out[0];
    assign router_0_0_to_router_1_0_req = router_0_0_req_out[1];
    assign router_0_0_to_dram_ch_ni_0_req = router_0_0_req_out[3];
    assign router_0_0_to_apex_tile_ni_0_0_req = router_0_0_req_out[4];

    assign router_0_0_rsp_in[0] = router_0_1_to_router_0_0_rsp;
    assign router_0_0_rsp_in[1] = router_1_0_to_router_0_0_rsp;
    assign router_0_0_rsp_in[2] = '0;
    assign router_0_0_rsp_in[3] = dram_ch_ni_0_to_router_0_0_rsp;
    assign router_0_0_rsp_in[4] = apex_tile_ni_0_0_to_router_0_0_rsp;

    assign router_0_0_wide_in[0] = router_0_1_to_router_0_0_wide;
    assign router_0_0_wide_in[1] = router_1_0_to_router_0_0_wide;
    assign router_0_0_wide_in[2] = '0;
    assign router_0_0_wide_in[3] = dram_ch_ni_0_to_router_0_0_wide;
    assign router_0_0_wide_in[4] = apex_tile_ni_0_0_to_router_0_0_wide;

    assign router_0_0_to_router_0_1_wide = router_0_0_wide_out[0];
    assign router_0_0_to_router_1_0_wide = router_0_0_wide_out[1];
    assign router_0_0_to_dram_ch_ni_0_wide = router_0_0_wide_out[3];
    assign router_0_0_to_apex_tile_ni_0_0_wide = router_0_0_wide_out[4];

  localparam id_t ROUTER_0_0_ID = '{x: 1, y: 0, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_0_0 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_0_0_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_0_0_req_in),
  .floo_rsp_o (router_0_0_rsp_out),
  .floo_req_o (router_0_0_req_out),
  .floo_rsp_i (router_0_0_rsp_in),
  .floo_wide_i (router_0_0_wide_in),
  .floo_wide_o (router_0_0_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[0]),
  .offload_wide_rsp_i (offload_wide_rsp_i[0])
);


floo_req_t [4:0] router_0_1_req_in;
floo_rsp_t [4:0] router_0_1_rsp_out;
floo_req_t [4:0] router_0_1_req_out;
floo_rsp_t [4:0] router_0_1_rsp_in;
floo_wide_t [4:0] router_0_1_wide_in;
floo_wide_t [4:0] router_0_1_wide_out;

    assign router_0_1_req_in[0] = router_0_2_to_router_0_1_req;
    assign router_0_1_req_in[1] = router_1_1_to_router_0_1_req;
    assign router_0_1_req_in[2] = router_0_0_to_router_0_1_req;
    assign router_0_1_req_in[3] = dram_ch_ni_1_to_router_0_1_req;
    assign router_0_1_req_in[4] = apex_tile_ni_0_1_to_router_0_1_req;

    assign router_0_1_to_router_0_2_rsp = router_0_1_rsp_out[0];
    assign router_0_1_to_router_1_1_rsp = router_0_1_rsp_out[1];
    assign router_0_1_to_router_0_0_rsp = router_0_1_rsp_out[2];
    assign router_0_1_to_dram_ch_ni_1_rsp = router_0_1_rsp_out[3];
    assign router_0_1_to_apex_tile_ni_0_1_rsp = router_0_1_rsp_out[4];

    assign router_0_1_to_router_0_2_req = router_0_1_req_out[0];
    assign router_0_1_to_router_1_1_req = router_0_1_req_out[1];
    assign router_0_1_to_router_0_0_req = router_0_1_req_out[2];
    assign router_0_1_to_dram_ch_ni_1_req = router_0_1_req_out[3];
    assign router_0_1_to_apex_tile_ni_0_1_req = router_0_1_req_out[4];

    assign router_0_1_rsp_in[0] = router_0_2_to_router_0_1_rsp;
    assign router_0_1_rsp_in[1] = router_1_1_to_router_0_1_rsp;
    assign router_0_1_rsp_in[2] = router_0_0_to_router_0_1_rsp;
    assign router_0_1_rsp_in[3] = dram_ch_ni_1_to_router_0_1_rsp;
    assign router_0_1_rsp_in[4] = apex_tile_ni_0_1_to_router_0_1_rsp;

    assign router_0_1_wide_in[0] = router_0_2_to_router_0_1_wide;
    assign router_0_1_wide_in[1] = router_1_1_to_router_0_1_wide;
    assign router_0_1_wide_in[2] = router_0_0_to_router_0_1_wide;
    assign router_0_1_wide_in[3] = dram_ch_ni_1_to_router_0_1_wide;
    assign router_0_1_wide_in[4] = apex_tile_ni_0_1_to_router_0_1_wide;

    assign router_0_1_to_router_0_2_wide = router_0_1_wide_out[0];
    assign router_0_1_to_router_1_1_wide = router_0_1_wide_out[1];
    assign router_0_1_to_router_0_0_wide = router_0_1_wide_out[2];
    assign router_0_1_to_dram_ch_ni_1_wide = router_0_1_wide_out[3];
    assign router_0_1_to_apex_tile_ni_0_1_wide = router_0_1_wide_out[4];

  localparam id_t ROUTER_0_1_ID = '{x: 1, y: 1, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_0_1 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_0_1_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_0_1_req_in),
  .floo_rsp_o (router_0_1_rsp_out),
  .floo_req_o (router_0_1_req_out),
  .floo_rsp_i (router_0_1_rsp_in),
  .floo_wide_i (router_0_1_wide_in),
  .floo_wide_o (router_0_1_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[1]),
  .offload_wide_rsp_i (offload_wide_rsp_i[1])
);


floo_req_t [4:0] router_0_2_req_in;
floo_rsp_t [4:0] router_0_2_rsp_out;
floo_req_t [4:0] router_0_2_req_out;
floo_rsp_t [4:0] router_0_2_rsp_in;
floo_wide_t [4:0] router_0_2_wide_in;
floo_wide_t [4:0] router_0_2_wide_out;

    assign router_0_2_req_in[0] = router_0_3_to_router_0_2_req;
    assign router_0_2_req_in[1] = router_1_2_to_router_0_2_req;
    assign router_0_2_req_in[2] = router_0_1_to_router_0_2_req;
    assign router_0_2_req_in[3] = dram_ch_ni_2_to_router_0_2_req;
    assign router_0_2_req_in[4] = apex_tile_ni_0_2_to_router_0_2_req;

    assign router_0_2_to_router_0_3_rsp = router_0_2_rsp_out[0];
    assign router_0_2_to_router_1_2_rsp = router_0_2_rsp_out[1];
    assign router_0_2_to_router_0_1_rsp = router_0_2_rsp_out[2];
    assign router_0_2_to_dram_ch_ni_2_rsp = router_0_2_rsp_out[3];
    assign router_0_2_to_apex_tile_ni_0_2_rsp = router_0_2_rsp_out[4];

    assign router_0_2_to_router_0_3_req = router_0_2_req_out[0];
    assign router_0_2_to_router_1_2_req = router_0_2_req_out[1];
    assign router_0_2_to_router_0_1_req = router_0_2_req_out[2];
    assign router_0_2_to_dram_ch_ni_2_req = router_0_2_req_out[3];
    assign router_0_2_to_apex_tile_ni_0_2_req = router_0_2_req_out[4];

    assign router_0_2_rsp_in[0] = router_0_3_to_router_0_2_rsp;
    assign router_0_2_rsp_in[1] = router_1_2_to_router_0_2_rsp;
    assign router_0_2_rsp_in[2] = router_0_1_to_router_0_2_rsp;
    assign router_0_2_rsp_in[3] = dram_ch_ni_2_to_router_0_2_rsp;
    assign router_0_2_rsp_in[4] = apex_tile_ni_0_2_to_router_0_2_rsp;

    assign router_0_2_wide_in[0] = router_0_3_to_router_0_2_wide;
    assign router_0_2_wide_in[1] = router_1_2_to_router_0_2_wide;
    assign router_0_2_wide_in[2] = router_0_1_to_router_0_2_wide;
    assign router_0_2_wide_in[3] = dram_ch_ni_2_to_router_0_2_wide;
    assign router_0_2_wide_in[4] = apex_tile_ni_0_2_to_router_0_2_wide;

    assign router_0_2_to_router_0_3_wide = router_0_2_wide_out[0];
    assign router_0_2_to_router_1_2_wide = router_0_2_wide_out[1];
    assign router_0_2_to_router_0_1_wide = router_0_2_wide_out[2];
    assign router_0_2_to_dram_ch_ni_2_wide = router_0_2_wide_out[3];
    assign router_0_2_to_apex_tile_ni_0_2_wide = router_0_2_wide_out[4];

  localparam id_t ROUTER_0_2_ID = '{x: 1, y: 2, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_0_2 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_0_2_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_0_2_req_in),
  .floo_rsp_o (router_0_2_rsp_out),
  .floo_req_o (router_0_2_req_out),
  .floo_rsp_i (router_0_2_rsp_in),
  .floo_wide_i (router_0_2_wide_in),
  .floo_wide_o (router_0_2_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[2]),
  .offload_wide_rsp_i (offload_wide_rsp_i[2])
);


floo_req_t [4:0] router_0_3_req_in;
floo_rsp_t [4:0] router_0_3_rsp_out;
floo_req_t [4:0] router_0_3_req_out;
floo_rsp_t [4:0] router_0_3_rsp_in;
floo_wide_t [4:0] router_0_3_wide_in;
floo_wide_t [4:0] router_0_3_wide_out;

    assign router_0_3_req_in[0] = '0;
    assign router_0_3_req_in[1] = router_1_3_to_router_0_3_req;
    assign router_0_3_req_in[2] = router_0_2_to_router_0_3_req;
    assign router_0_3_req_in[3] = dram_ch_ni_3_to_router_0_3_req;
    assign router_0_3_req_in[4] = apex_tile_ni_0_3_to_router_0_3_req;

    assign router_0_3_to_router_1_3_rsp = router_0_3_rsp_out[1];
    assign router_0_3_to_router_0_2_rsp = router_0_3_rsp_out[2];
    assign router_0_3_to_dram_ch_ni_3_rsp = router_0_3_rsp_out[3];
    assign router_0_3_to_apex_tile_ni_0_3_rsp = router_0_3_rsp_out[4];

    assign router_0_3_to_router_1_3_req = router_0_3_req_out[1];
    assign router_0_3_to_router_0_2_req = router_0_3_req_out[2];
    assign router_0_3_to_dram_ch_ni_3_req = router_0_3_req_out[3];
    assign router_0_3_to_apex_tile_ni_0_3_req = router_0_3_req_out[4];

    assign router_0_3_rsp_in[0] = '0;
    assign router_0_3_rsp_in[1] = router_1_3_to_router_0_3_rsp;
    assign router_0_3_rsp_in[2] = router_0_2_to_router_0_3_rsp;
    assign router_0_3_rsp_in[3] = dram_ch_ni_3_to_router_0_3_rsp;
    assign router_0_3_rsp_in[4] = apex_tile_ni_0_3_to_router_0_3_rsp;

    assign router_0_3_wide_in[0] = '0;
    assign router_0_3_wide_in[1] = router_1_3_to_router_0_3_wide;
    assign router_0_3_wide_in[2] = router_0_2_to_router_0_3_wide;
    assign router_0_3_wide_in[3] = dram_ch_ni_3_to_router_0_3_wide;
    assign router_0_3_wide_in[4] = apex_tile_ni_0_3_to_router_0_3_wide;

    assign router_0_3_to_router_1_3_wide = router_0_3_wide_out[1];
    assign router_0_3_to_router_0_2_wide = router_0_3_wide_out[2];
    assign router_0_3_to_dram_ch_ni_3_wide = router_0_3_wide_out[3];
    assign router_0_3_to_apex_tile_ni_0_3_wide = router_0_3_wide_out[4];

  localparam id_t ROUTER_0_3_ID = '{x: 1, y: 3, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_0_3 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_0_3_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_0_3_req_in),
  .floo_rsp_o (router_0_3_rsp_out),
  .floo_req_o (router_0_3_req_out),
  .floo_rsp_i (router_0_3_rsp_in),
  .floo_wide_i (router_0_3_wide_in),
  .floo_wide_o (router_0_3_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[3]),
  .offload_wide_rsp_i (offload_wide_rsp_i[3])
);


floo_req_t [4:0] router_1_0_req_in;
floo_rsp_t [4:0] router_1_0_rsp_out;
floo_req_t [4:0] router_1_0_req_out;
floo_rsp_t [4:0] router_1_0_rsp_in;
floo_wide_t [4:0] router_1_0_wide_in;
floo_wide_t [4:0] router_1_0_wide_out;

    assign router_1_0_req_in[0] = router_1_1_to_router_1_0_req;
    assign router_1_0_req_in[1] = router_2_0_to_router_1_0_req;
    assign router_1_0_req_in[2] = '0;
    assign router_1_0_req_in[3] = router_0_0_to_router_1_0_req;
    assign router_1_0_req_in[4] = apex_tile_ni_1_0_to_router_1_0_req;

    assign router_1_0_to_router_1_1_rsp = router_1_0_rsp_out[0];
    assign router_1_0_to_router_2_0_rsp = router_1_0_rsp_out[1];
    assign router_1_0_to_router_0_0_rsp = router_1_0_rsp_out[3];
    assign router_1_0_to_apex_tile_ni_1_0_rsp = router_1_0_rsp_out[4];

    assign router_1_0_to_router_1_1_req = router_1_0_req_out[0];
    assign router_1_0_to_router_2_0_req = router_1_0_req_out[1];
    assign router_1_0_to_router_0_0_req = router_1_0_req_out[3];
    assign router_1_0_to_apex_tile_ni_1_0_req = router_1_0_req_out[4];

    assign router_1_0_rsp_in[0] = router_1_1_to_router_1_0_rsp;
    assign router_1_0_rsp_in[1] = router_2_0_to_router_1_0_rsp;
    assign router_1_0_rsp_in[2] = '0;
    assign router_1_0_rsp_in[3] = router_0_0_to_router_1_0_rsp;
    assign router_1_0_rsp_in[4] = apex_tile_ni_1_0_to_router_1_0_rsp;

    assign router_1_0_wide_in[0] = router_1_1_to_router_1_0_wide;
    assign router_1_0_wide_in[1] = router_2_0_to_router_1_0_wide;
    assign router_1_0_wide_in[2] = '0;
    assign router_1_0_wide_in[3] = router_0_0_to_router_1_0_wide;
    assign router_1_0_wide_in[4] = apex_tile_ni_1_0_to_router_1_0_wide;

    assign router_1_0_to_router_1_1_wide = router_1_0_wide_out[0];
    assign router_1_0_to_router_2_0_wide = router_1_0_wide_out[1];
    assign router_1_0_to_router_0_0_wide = router_1_0_wide_out[3];
    assign router_1_0_to_apex_tile_ni_1_0_wide = router_1_0_wide_out[4];

  localparam id_t ROUTER_1_0_ID = '{x: 2, y: 0, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_1_0 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_1_0_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_1_0_req_in),
  .floo_rsp_o (router_1_0_rsp_out),
  .floo_req_o (router_1_0_req_out),
  .floo_rsp_i (router_1_0_rsp_in),
  .floo_wide_i (router_1_0_wide_in),
  .floo_wide_o (router_1_0_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[4]),
  .offload_wide_rsp_i (offload_wide_rsp_i[4])
);


floo_req_t [4:0] router_1_1_req_in;
floo_rsp_t [4:0] router_1_1_rsp_out;
floo_req_t [4:0] router_1_1_req_out;
floo_rsp_t [4:0] router_1_1_rsp_in;
floo_wide_t [4:0] router_1_1_wide_in;
floo_wide_t [4:0] router_1_1_wide_out;

    assign router_1_1_req_in[0] = router_1_2_to_router_1_1_req;
    assign router_1_1_req_in[1] = router_2_1_to_router_1_1_req;
    assign router_1_1_req_in[2] = router_1_0_to_router_1_1_req;
    assign router_1_1_req_in[3] = router_0_1_to_router_1_1_req;
    assign router_1_1_req_in[4] = apex_tile_ni_1_1_to_router_1_1_req;

    assign router_1_1_to_router_1_2_rsp = router_1_1_rsp_out[0];
    assign router_1_1_to_router_2_1_rsp = router_1_1_rsp_out[1];
    assign router_1_1_to_router_1_0_rsp = router_1_1_rsp_out[2];
    assign router_1_1_to_router_0_1_rsp = router_1_1_rsp_out[3];
    assign router_1_1_to_apex_tile_ni_1_1_rsp = router_1_1_rsp_out[4];

    assign router_1_1_to_router_1_2_req = router_1_1_req_out[0];
    assign router_1_1_to_router_2_1_req = router_1_1_req_out[1];
    assign router_1_1_to_router_1_0_req = router_1_1_req_out[2];
    assign router_1_1_to_router_0_1_req = router_1_1_req_out[3];
    assign router_1_1_to_apex_tile_ni_1_1_req = router_1_1_req_out[4];

    assign router_1_1_rsp_in[0] = router_1_2_to_router_1_1_rsp;
    assign router_1_1_rsp_in[1] = router_2_1_to_router_1_1_rsp;
    assign router_1_1_rsp_in[2] = router_1_0_to_router_1_1_rsp;
    assign router_1_1_rsp_in[3] = router_0_1_to_router_1_1_rsp;
    assign router_1_1_rsp_in[4] = apex_tile_ni_1_1_to_router_1_1_rsp;

    assign router_1_1_wide_in[0] = router_1_2_to_router_1_1_wide;
    assign router_1_1_wide_in[1] = router_2_1_to_router_1_1_wide;
    assign router_1_1_wide_in[2] = router_1_0_to_router_1_1_wide;
    assign router_1_1_wide_in[3] = router_0_1_to_router_1_1_wide;
    assign router_1_1_wide_in[4] = apex_tile_ni_1_1_to_router_1_1_wide;

    assign router_1_1_to_router_1_2_wide = router_1_1_wide_out[0];
    assign router_1_1_to_router_2_1_wide = router_1_1_wide_out[1];
    assign router_1_1_to_router_1_0_wide = router_1_1_wide_out[2];
    assign router_1_1_to_router_0_1_wide = router_1_1_wide_out[3];
    assign router_1_1_to_apex_tile_ni_1_1_wide = router_1_1_wide_out[4];

  localparam id_t ROUTER_1_1_ID = '{x: 2, y: 1, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_1_1 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_1_1_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_1_1_req_in),
  .floo_rsp_o (router_1_1_rsp_out),
  .floo_req_o (router_1_1_req_out),
  .floo_rsp_i (router_1_1_rsp_in),
  .floo_wide_i (router_1_1_wide_in),
  .floo_wide_o (router_1_1_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[5]),
  .offload_wide_rsp_i (offload_wide_rsp_i[5])
);


floo_req_t [4:0] router_1_2_req_in;
floo_rsp_t [4:0] router_1_2_rsp_out;
floo_req_t [4:0] router_1_2_req_out;
floo_rsp_t [4:0] router_1_2_rsp_in;
floo_wide_t [4:0] router_1_2_wide_in;
floo_wide_t [4:0] router_1_2_wide_out;

    assign router_1_2_req_in[0] = router_1_3_to_router_1_2_req;
    assign router_1_2_req_in[1] = router_2_2_to_router_1_2_req;
    assign router_1_2_req_in[2] = router_1_1_to_router_1_2_req;
    assign router_1_2_req_in[3] = router_0_2_to_router_1_2_req;
    assign router_1_2_req_in[4] = apex_tile_ni_1_2_to_router_1_2_req;

    assign router_1_2_to_router_1_3_rsp = router_1_2_rsp_out[0];
    assign router_1_2_to_router_2_2_rsp = router_1_2_rsp_out[1];
    assign router_1_2_to_router_1_1_rsp = router_1_2_rsp_out[2];
    assign router_1_2_to_router_0_2_rsp = router_1_2_rsp_out[3];
    assign router_1_2_to_apex_tile_ni_1_2_rsp = router_1_2_rsp_out[4];

    assign router_1_2_to_router_1_3_req = router_1_2_req_out[0];
    assign router_1_2_to_router_2_2_req = router_1_2_req_out[1];
    assign router_1_2_to_router_1_1_req = router_1_2_req_out[2];
    assign router_1_2_to_router_0_2_req = router_1_2_req_out[3];
    assign router_1_2_to_apex_tile_ni_1_2_req = router_1_2_req_out[4];

    assign router_1_2_rsp_in[0] = router_1_3_to_router_1_2_rsp;
    assign router_1_2_rsp_in[1] = router_2_2_to_router_1_2_rsp;
    assign router_1_2_rsp_in[2] = router_1_1_to_router_1_2_rsp;
    assign router_1_2_rsp_in[3] = router_0_2_to_router_1_2_rsp;
    assign router_1_2_rsp_in[4] = apex_tile_ni_1_2_to_router_1_2_rsp;

    assign router_1_2_wide_in[0] = router_1_3_to_router_1_2_wide;
    assign router_1_2_wide_in[1] = router_2_2_to_router_1_2_wide;
    assign router_1_2_wide_in[2] = router_1_1_to_router_1_2_wide;
    assign router_1_2_wide_in[3] = router_0_2_to_router_1_2_wide;
    assign router_1_2_wide_in[4] = apex_tile_ni_1_2_to_router_1_2_wide;

    assign router_1_2_to_router_1_3_wide = router_1_2_wide_out[0];
    assign router_1_2_to_router_2_2_wide = router_1_2_wide_out[1];
    assign router_1_2_to_router_1_1_wide = router_1_2_wide_out[2];
    assign router_1_2_to_router_0_2_wide = router_1_2_wide_out[3];
    assign router_1_2_to_apex_tile_ni_1_2_wide = router_1_2_wide_out[4];

  localparam id_t ROUTER_1_2_ID = '{x: 2, y: 2, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_1_2 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_1_2_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_1_2_req_in),
  .floo_rsp_o (router_1_2_rsp_out),
  .floo_req_o (router_1_2_req_out),
  .floo_rsp_i (router_1_2_rsp_in),
  .floo_wide_i (router_1_2_wide_in),
  .floo_wide_o (router_1_2_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[6]),
  .offload_wide_rsp_i (offload_wide_rsp_i[6])
);


floo_req_t [4:0] router_1_3_req_in;
floo_rsp_t [4:0] router_1_3_rsp_out;
floo_req_t [4:0] router_1_3_req_out;
floo_rsp_t [4:0] router_1_3_rsp_in;
floo_wide_t [4:0] router_1_3_wide_in;
floo_wide_t [4:0] router_1_3_wide_out;

    assign router_1_3_req_in[0] = '0;
    assign router_1_3_req_in[1] = router_2_3_to_router_1_3_req;
    assign router_1_3_req_in[2] = router_1_2_to_router_1_3_req;
    assign router_1_3_req_in[3] = router_0_3_to_router_1_3_req;
    assign router_1_3_req_in[4] = apex_tile_ni_1_3_to_router_1_3_req;

    assign router_1_3_to_router_2_3_rsp = router_1_3_rsp_out[1];
    assign router_1_3_to_router_1_2_rsp = router_1_3_rsp_out[2];
    assign router_1_3_to_router_0_3_rsp = router_1_3_rsp_out[3];
    assign router_1_3_to_apex_tile_ni_1_3_rsp = router_1_3_rsp_out[4];

    assign router_1_3_to_router_2_3_req = router_1_3_req_out[1];
    assign router_1_3_to_router_1_2_req = router_1_3_req_out[2];
    assign router_1_3_to_router_0_3_req = router_1_3_req_out[3];
    assign router_1_3_to_apex_tile_ni_1_3_req = router_1_3_req_out[4];

    assign router_1_3_rsp_in[0] = '0;
    assign router_1_3_rsp_in[1] = router_2_3_to_router_1_3_rsp;
    assign router_1_3_rsp_in[2] = router_1_2_to_router_1_3_rsp;
    assign router_1_3_rsp_in[3] = router_0_3_to_router_1_3_rsp;
    assign router_1_3_rsp_in[4] = apex_tile_ni_1_3_to_router_1_3_rsp;

    assign router_1_3_wide_in[0] = '0;
    assign router_1_3_wide_in[1] = router_2_3_to_router_1_3_wide;
    assign router_1_3_wide_in[2] = router_1_2_to_router_1_3_wide;
    assign router_1_3_wide_in[3] = router_0_3_to_router_1_3_wide;
    assign router_1_3_wide_in[4] = apex_tile_ni_1_3_to_router_1_3_wide;

    assign router_1_3_to_router_2_3_wide = router_1_3_wide_out[1];
    assign router_1_3_to_router_1_2_wide = router_1_3_wide_out[2];
    assign router_1_3_to_router_0_3_wide = router_1_3_wide_out[3];
    assign router_1_3_to_apex_tile_ni_1_3_wide = router_1_3_wide_out[4];

  localparam id_t ROUTER_1_3_ID = '{x: 2, y: 3, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_1_3 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_1_3_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_1_3_req_in),
  .floo_rsp_o (router_1_3_rsp_out),
  .floo_req_o (router_1_3_req_out),
  .floo_rsp_i (router_1_3_rsp_in),
  .floo_wide_i (router_1_3_wide_in),
  .floo_wide_o (router_1_3_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[7]),
  .offload_wide_rsp_i (offload_wide_rsp_i[7])
);


floo_req_t [4:0] router_2_0_req_in;
floo_rsp_t [4:0] router_2_0_rsp_out;
floo_req_t [4:0] router_2_0_req_out;
floo_rsp_t [4:0] router_2_0_rsp_in;
floo_wide_t [4:0] router_2_0_wide_in;
floo_wide_t [4:0] router_2_0_wide_out;

    assign router_2_0_req_in[0] = router_2_1_to_router_2_0_req;
    assign router_2_0_req_in[1] = router_3_0_to_router_2_0_req;
    assign router_2_0_req_in[2] = '0;
    assign router_2_0_req_in[3] = router_1_0_to_router_2_0_req;
    assign router_2_0_req_in[4] = apex_tile_ni_2_0_to_router_2_0_req;

    assign router_2_0_to_router_2_1_rsp = router_2_0_rsp_out[0];
    assign router_2_0_to_router_3_0_rsp = router_2_0_rsp_out[1];
    assign router_2_0_to_router_1_0_rsp = router_2_0_rsp_out[3];
    assign router_2_0_to_apex_tile_ni_2_0_rsp = router_2_0_rsp_out[4];

    assign router_2_0_to_router_2_1_req = router_2_0_req_out[0];
    assign router_2_0_to_router_3_0_req = router_2_0_req_out[1];
    assign router_2_0_to_router_1_0_req = router_2_0_req_out[3];
    assign router_2_0_to_apex_tile_ni_2_0_req = router_2_0_req_out[4];

    assign router_2_0_rsp_in[0] = router_2_1_to_router_2_0_rsp;
    assign router_2_0_rsp_in[1] = router_3_0_to_router_2_0_rsp;
    assign router_2_0_rsp_in[2] = '0;
    assign router_2_0_rsp_in[3] = router_1_0_to_router_2_0_rsp;
    assign router_2_0_rsp_in[4] = apex_tile_ni_2_0_to_router_2_0_rsp;

    assign router_2_0_wide_in[0] = router_2_1_to_router_2_0_wide;
    assign router_2_0_wide_in[1] = router_3_0_to_router_2_0_wide;
    assign router_2_0_wide_in[2] = '0;
    assign router_2_0_wide_in[3] = router_1_0_to_router_2_0_wide;
    assign router_2_0_wide_in[4] = apex_tile_ni_2_0_to_router_2_0_wide;

    assign router_2_0_to_router_2_1_wide = router_2_0_wide_out[0];
    assign router_2_0_to_router_3_0_wide = router_2_0_wide_out[1];
    assign router_2_0_to_router_1_0_wide = router_2_0_wide_out[3];
    assign router_2_0_to_apex_tile_ni_2_0_wide = router_2_0_wide_out[4];

  localparam id_t ROUTER_2_0_ID = '{x: 3, y: 0, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_2_0 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_2_0_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_2_0_req_in),
  .floo_rsp_o (router_2_0_rsp_out),
  .floo_req_o (router_2_0_req_out),
  .floo_rsp_i (router_2_0_rsp_in),
  .floo_wide_i (router_2_0_wide_in),
  .floo_wide_o (router_2_0_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[8]),
  .offload_wide_rsp_i (offload_wide_rsp_i[8])
);


floo_req_t [4:0] router_2_1_req_in;
floo_rsp_t [4:0] router_2_1_rsp_out;
floo_req_t [4:0] router_2_1_req_out;
floo_rsp_t [4:0] router_2_1_rsp_in;
floo_wide_t [4:0] router_2_1_wide_in;
floo_wide_t [4:0] router_2_1_wide_out;

    assign router_2_1_req_in[0] = router_2_2_to_router_2_1_req;
    assign router_2_1_req_in[1] = router_3_1_to_router_2_1_req;
    assign router_2_1_req_in[2] = router_2_0_to_router_2_1_req;
    assign router_2_1_req_in[3] = router_1_1_to_router_2_1_req;
    assign router_2_1_req_in[4] = apex_tile_ni_2_1_to_router_2_1_req;

    assign router_2_1_to_router_2_2_rsp = router_2_1_rsp_out[0];
    assign router_2_1_to_router_3_1_rsp = router_2_1_rsp_out[1];
    assign router_2_1_to_router_2_0_rsp = router_2_1_rsp_out[2];
    assign router_2_1_to_router_1_1_rsp = router_2_1_rsp_out[3];
    assign router_2_1_to_apex_tile_ni_2_1_rsp = router_2_1_rsp_out[4];

    assign router_2_1_to_router_2_2_req = router_2_1_req_out[0];
    assign router_2_1_to_router_3_1_req = router_2_1_req_out[1];
    assign router_2_1_to_router_2_0_req = router_2_1_req_out[2];
    assign router_2_1_to_router_1_1_req = router_2_1_req_out[3];
    assign router_2_1_to_apex_tile_ni_2_1_req = router_2_1_req_out[4];

    assign router_2_1_rsp_in[0] = router_2_2_to_router_2_1_rsp;
    assign router_2_1_rsp_in[1] = router_3_1_to_router_2_1_rsp;
    assign router_2_1_rsp_in[2] = router_2_0_to_router_2_1_rsp;
    assign router_2_1_rsp_in[3] = router_1_1_to_router_2_1_rsp;
    assign router_2_1_rsp_in[4] = apex_tile_ni_2_1_to_router_2_1_rsp;

    assign router_2_1_wide_in[0] = router_2_2_to_router_2_1_wide;
    assign router_2_1_wide_in[1] = router_3_1_to_router_2_1_wide;
    assign router_2_1_wide_in[2] = router_2_0_to_router_2_1_wide;
    assign router_2_1_wide_in[3] = router_1_1_to_router_2_1_wide;
    assign router_2_1_wide_in[4] = apex_tile_ni_2_1_to_router_2_1_wide;

    assign router_2_1_to_router_2_2_wide = router_2_1_wide_out[0];
    assign router_2_1_to_router_3_1_wide = router_2_1_wide_out[1];
    assign router_2_1_to_router_2_0_wide = router_2_1_wide_out[2];
    assign router_2_1_to_router_1_1_wide = router_2_1_wide_out[3];
    assign router_2_1_to_apex_tile_ni_2_1_wide = router_2_1_wide_out[4];

  localparam id_t ROUTER_2_1_ID = '{x: 3, y: 1, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_2_1 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_2_1_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_2_1_req_in),
  .floo_rsp_o (router_2_1_rsp_out),
  .floo_req_o (router_2_1_req_out),
  .floo_rsp_i (router_2_1_rsp_in),
  .floo_wide_i (router_2_1_wide_in),
  .floo_wide_o (router_2_1_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[9]),
  .offload_wide_rsp_i (offload_wide_rsp_i[9])
);


floo_req_t [4:0] router_2_2_req_in;
floo_rsp_t [4:0] router_2_2_rsp_out;
floo_req_t [4:0] router_2_2_req_out;
floo_rsp_t [4:0] router_2_2_rsp_in;
floo_wide_t [4:0] router_2_2_wide_in;
floo_wide_t [4:0] router_2_2_wide_out;

    assign router_2_2_req_in[0] = router_2_3_to_router_2_2_req;
    assign router_2_2_req_in[1] = router_3_2_to_router_2_2_req;
    assign router_2_2_req_in[2] = router_2_1_to_router_2_2_req;
    assign router_2_2_req_in[3] = router_1_2_to_router_2_2_req;
    assign router_2_2_req_in[4] = apex_tile_ni_2_2_to_router_2_2_req;

    assign router_2_2_to_router_2_3_rsp = router_2_2_rsp_out[0];
    assign router_2_2_to_router_3_2_rsp = router_2_2_rsp_out[1];
    assign router_2_2_to_router_2_1_rsp = router_2_2_rsp_out[2];
    assign router_2_2_to_router_1_2_rsp = router_2_2_rsp_out[3];
    assign router_2_2_to_apex_tile_ni_2_2_rsp = router_2_2_rsp_out[4];

    assign router_2_2_to_router_2_3_req = router_2_2_req_out[0];
    assign router_2_2_to_router_3_2_req = router_2_2_req_out[1];
    assign router_2_2_to_router_2_1_req = router_2_2_req_out[2];
    assign router_2_2_to_router_1_2_req = router_2_2_req_out[3];
    assign router_2_2_to_apex_tile_ni_2_2_req = router_2_2_req_out[4];

    assign router_2_2_rsp_in[0] = router_2_3_to_router_2_2_rsp;
    assign router_2_2_rsp_in[1] = router_3_2_to_router_2_2_rsp;
    assign router_2_2_rsp_in[2] = router_2_1_to_router_2_2_rsp;
    assign router_2_2_rsp_in[3] = router_1_2_to_router_2_2_rsp;
    assign router_2_2_rsp_in[4] = apex_tile_ni_2_2_to_router_2_2_rsp;

    assign router_2_2_wide_in[0] = router_2_3_to_router_2_2_wide;
    assign router_2_2_wide_in[1] = router_3_2_to_router_2_2_wide;
    assign router_2_2_wide_in[2] = router_2_1_to_router_2_2_wide;
    assign router_2_2_wide_in[3] = router_1_2_to_router_2_2_wide;
    assign router_2_2_wide_in[4] = apex_tile_ni_2_2_to_router_2_2_wide;

    assign router_2_2_to_router_2_3_wide = router_2_2_wide_out[0];
    assign router_2_2_to_router_3_2_wide = router_2_2_wide_out[1];
    assign router_2_2_to_router_2_1_wide = router_2_2_wide_out[2];
    assign router_2_2_to_router_1_2_wide = router_2_2_wide_out[3];
    assign router_2_2_to_apex_tile_ni_2_2_wide = router_2_2_wide_out[4];

  localparam id_t ROUTER_2_2_ID = '{x: 3, y: 2, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_2_2 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_2_2_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_2_2_req_in),
  .floo_rsp_o (router_2_2_rsp_out),
  .floo_req_o (router_2_2_req_out),
  .floo_rsp_i (router_2_2_rsp_in),
  .floo_wide_i (router_2_2_wide_in),
  .floo_wide_o (router_2_2_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[10]),
  .offload_wide_rsp_i (offload_wide_rsp_i[10])
);


floo_req_t [4:0] router_2_3_req_in;
floo_rsp_t [4:0] router_2_3_rsp_out;
floo_req_t [4:0] router_2_3_req_out;
floo_rsp_t [4:0] router_2_3_rsp_in;
floo_wide_t [4:0] router_2_3_wide_in;
floo_wide_t [4:0] router_2_3_wide_out;

    assign router_2_3_req_in[0] = '0;
    assign router_2_3_req_in[1] = router_3_3_to_router_2_3_req;
    assign router_2_3_req_in[2] = router_2_2_to_router_2_3_req;
    assign router_2_3_req_in[3] = router_1_3_to_router_2_3_req;
    assign router_2_3_req_in[4] = apex_tile_ni_2_3_to_router_2_3_req;

    assign router_2_3_to_router_3_3_rsp = router_2_3_rsp_out[1];
    assign router_2_3_to_router_2_2_rsp = router_2_3_rsp_out[2];
    assign router_2_3_to_router_1_3_rsp = router_2_3_rsp_out[3];
    assign router_2_3_to_apex_tile_ni_2_3_rsp = router_2_3_rsp_out[4];

    assign router_2_3_to_router_3_3_req = router_2_3_req_out[1];
    assign router_2_3_to_router_2_2_req = router_2_3_req_out[2];
    assign router_2_3_to_router_1_3_req = router_2_3_req_out[3];
    assign router_2_3_to_apex_tile_ni_2_3_req = router_2_3_req_out[4];

    assign router_2_3_rsp_in[0] = '0;
    assign router_2_3_rsp_in[1] = router_3_3_to_router_2_3_rsp;
    assign router_2_3_rsp_in[2] = router_2_2_to_router_2_3_rsp;
    assign router_2_3_rsp_in[3] = router_1_3_to_router_2_3_rsp;
    assign router_2_3_rsp_in[4] = apex_tile_ni_2_3_to_router_2_3_rsp;

    assign router_2_3_wide_in[0] = '0;
    assign router_2_3_wide_in[1] = router_3_3_to_router_2_3_wide;
    assign router_2_3_wide_in[2] = router_2_2_to_router_2_3_wide;
    assign router_2_3_wide_in[3] = router_1_3_to_router_2_3_wide;
    assign router_2_3_wide_in[4] = apex_tile_ni_2_3_to_router_2_3_wide;

    assign router_2_3_to_router_3_3_wide = router_2_3_wide_out[1];
    assign router_2_3_to_router_2_2_wide = router_2_3_wide_out[2];
    assign router_2_3_to_router_1_3_wide = router_2_3_wide_out[3];
    assign router_2_3_to_apex_tile_ni_2_3_wide = router_2_3_wide_out[4];

  localparam id_t ROUTER_2_3_ID = '{x: 3, y: 3, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_2_3 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_2_3_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_2_3_req_in),
  .floo_rsp_o (router_2_3_rsp_out),
  .floo_req_o (router_2_3_req_out),
  .floo_rsp_i (router_2_3_rsp_in),
  .floo_wide_i (router_2_3_wide_in),
  .floo_wide_o (router_2_3_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[11]),
  .offload_wide_rsp_i (offload_wide_rsp_i[11])
);


floo_req_t [4:0] router_3_0_req_in;
floo_rsp_t [4:0] router_3_0_rsp_out;
floo_req_t [4:0] router_3_0_req_out;
floo_rsp_t [4:0] router_3_0_rsp_in;
floo_wide_t [4:0] router_3_0_wide_in;
floo_wide_t [4:0] router_3_0_wide_out;

    assign router_3_0_req_in[0] = router_3_1_to_router_3_0_req;
    assign router_3_0_req_in[1] = '0;
    assign router_3_0_req_in[2] = '0;
    assign router_3_0_req_in[3] = router_2_0_to_router_3_0_req;
    assign router_3_0_req_in[4] = apex_tile_ni_3_0_to_router_3_0_req;

    assign router_3_0_to_router_3_1_rsp = router_3_0_rsp_out[0];
    assign router_3_0_to_router_2_0_rsp = router_3_0_rsp_out[3];
    assign router_3_0_to_apex_tile_ni_3_0_rsp = router_3_0_rsp_out[4];

    assign router_3_0_to_router_3_1_req = router_3_0_req_out[0];
    assign router_3_0_to_router_2_0_req = router_3_0_req_out[3];
    assign router_3_0_to_apex_tile_ni_3_0_req = router_3_0_req_out[4];

    assign router_3_0_rsp_in[0] = router_3_1_to_router_3_0_rsp;
    assign router_3_0_rsp_in[1] = '0;
    assign router_3_0_rsp_in[2] = '0;
    assign router_3_0_rsp_in[3] = router_2_0_to_router_3_0_rsp;
    assign router_3_0_rsp_in[4] = apex_tile_ni_3_0_to_router_3_0_rsp;

    assign router_3_0_wide_in[0] = router_3_1_to_router_3_0_wide;
    assign router_3_0_wide_in[1] = '0;
    assign router_3_0_wide_in[2] = '0;
    assign router_3_0_wide_in[3] = router_2_0_to_router_3_0_wide;
    assign router_3_0_wide_in[4] = apex_tile_ni_3_0_to_router_3_0_wide;

    assign router_3_0_to_router_3_1_wide = router_3_0_wide_out[0];
    assign router_3_0_to_router_2_0_wide = router_3_0_wide_out[3];
    assign router_3_0_to_apex_tile_ni_3_0_wide = router_3_0_wide_out[4];

  localparam id_t ROUTER_3_0_ID = '{x: 4, y: 0, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_3_0 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_3_0_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_3_0_req_in),
  .floo_rsp_o (router_3_0_rsp_out),
  .floo_req_o (router_3_0_req_out),
  .floo_rsp_i (router_3_0_rsp_in),
  .floo_wide_i (router_3_0_wide_in),
  .floo_wide_o (router_3_0_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[12]),
  .offload_wide_rsp_i (offload_wide_rsp_i[12])
);


floo_req_t [4:0] router_3_1_req_in;
floo_rsp_t [4:0] router_3_1_rsp_out;
floo_req_t [4:0] router_3_1_req_out;
floo_rsp_t [4:0] router_3_1_rsp_in;
floo_wide_t [4:0] router_3_1_wide_in;
floo_wide_t [4:0] router_3_1_wide_out;

    assign router_3_1_req_in[0] = router_3_2_to_router_3_1_req;
    assign router_3_1_req_in[1] = '0;
    assign router_3_1_req_in[2] = router_3_0_to_router_3_1_req;
    assign router_3_1_req_in[3] = router_2_1_to_router_3_1_req;
    assign router_3_1_req_in[4] = apex_tile_ni_3_1_to_router_3_1_req;

    assign router_3_1_to_router_3_2_rsp = router_3_1_rsp_out[0];
    assign router_3_1_to_router_3_0_rsp = router_3_1_rsp_out[2];
    assign router_3_1_to_router_2_1_rsp = router_3_1_rsp_out[3];
    assign router_3_1_to_apex_tile_ni_3_1_rsp = router_3_1_rsp_out[4];

    assign router_3_1_to_router_3_2_req = router_3_1_req_out[0];
    assign router_3_1_to_router_3_0_req = router_3_1_req_out[2];
    assign router_3_1_to_router_2_1_req = router_3_1_req_out[3];
    assign router_3_1_to_apex_tile_ni_3_1_req = router_3_1_req_out[4];

    assign router_3_1_rsp_in[0] = router_3_2_to_router_3_1_rsp;
    assign router_3_1_rsp_in[1] = '0;
    assign router_3_1_rsp_in[2] = router_3_0_to_router_3_1_rsp;
    assign router_3_1_rsp_in[3] = router_2_1_to_router_3_1_rsp;
    assign router_3_1_rsp_in[4] = apex_tile_ni_3_1_to_router_3_1_rsp;

    assign router_3_1_wide_in[0] = router_3_2_to_router_3_1_wide;
    assign router_3_1_wide_in[1] = '0;
    assign router_3_1_wide_in[2] = router_3_0_to_router_3_1_wide;
    assign router_3_1_wide_in[3] = router_2_1_to_router_3_1_wide;
    assign router_3_1_wide_in[4] = apex_tile_ni_3_1_to_router_3_1_wide;

    assign router_3_1_to_router_3_2_wide = router_3_1_wide_out[0];
    assign router_3_1_to_router_3_0_wide = router_3_1_wide_out[2];
    assign router_3_1_to_router_2_1_wide = router_3_1_wide_out[3];
    assign router_3_1_to_apex_tile_ni_3_1_wide = router_3_1_wide_out[4];

  localparam id_t ROUTER_3_1_ID = '{x: 4, y: 1, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_3_1 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_3_1_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_3_1_req_in),
  .floo_rsp_o (router_3_1_rsp_out),
  .floo_req_o (router_3_1_req_out),
  .floo_rsp_i (router_3_1_rsp_in),
  .floo_wide_i (router_3_1_wide_in),
  .floo_wide_o (router_3_1_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[13]),
  .offload_wide_rsp_i (offload_wide_rsp_i[13])
);


floo_req_t [4:0] router_3_2_req_in;
floo_rsp_t [4:0] router_3_2_rsp_out;
floo_req_t [4:0] router_3_2_req_out;
floo_rsp_t [4:0] router_3_2_rsp_in;
floo_wide_t [4:0] router_3_2_wide_in;
floo_wide_t [4:0] router_3_2_wide_out;

    assign router_3_2_req_in[0] = router_3_3_to_router_3_2_req;
    assign router_3_2_req_in[1] = '0;
    assign router_3_2_req_in[2] = router_3_1_to_router_3_2_req;
    assign router_3_2_req_in[3] = router_2_2_to_router_3_2_req;
    assign router_3_2_req_in[4] = apex_tile_ni_3_2_to_router_3_2_req;

    assign router_3_2_to_router_3_3_rsp = router_3_2_rsp_out[0];
    assign router_3_2_to_router_3_1_rsp = router_3_2_rsp_out[2];
    assign router_3_2_to_router_2_2_rsp = router_3_2_rsp_out[3];
    assign router_3_2_to_apex_tile_ni_3_2_rsp = router_3_2_rsp_out[4];

    assign router_3_2_to_router_3_3_req = router_3_2_req_out[0];
    assign router_3_2_to_router_3_1_req = router_3_2_req_out[2];
    assign router_3_2_to_router_2_2_req = router_3_2_req_out[3];
    assign router_3_2_to_apex_tile_ni_3_2_req = router_3_2_req_out[4];

    assign router_3_2_rsp_in[0] = router_3_3_to_router_3_2_rsp;
    assign router_3_2_rsp_in[1] = '0;
    assign router_3_2_rsp_in[2] = router_3_1_to_router_3_2_rsp;
    assign router_3_2_rsp_in[3] = router_2_2_to_router_3_2_rsp;
    assign router_3_2_rsp_in[4] = apex_tile_ni_3_2_to_router_3_2_rsp;

    assign router_3_2_wide_in[0] = router_3_3_to_router_3_2_wide;
    assign router_3_2_wide_in[1] = '0;
    assign router_3_2_wide_in[2] = router_3_1_to_router_3_2_wide;
    assign router_3_2_wide_in[3] = router_2_2_to_router_3_2_wide;
    assign router_3_2_wide_in[4] = apex_tile_ni_3_2_to_router_3_2_wide;

    assign router_3_2_to_router_3_3_wide = router_3_2_wide_out[0];
    assign router_3_2_to_router_3_1_wide = router_3_2_wide_out[2];
    assign router_3_2_to_router_2_2_wide = router_3_2_wide_out[3];
    assign router_3_2_to_apex_tile_ni_3_2_wide = router_3_2_wide_out[4];

  localparam id_t ROUTER_3_2_ID = '{x: 4, y: 2, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_3_2 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_3_2_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_3_2_req_in),
  .floo_rsp_o (router_3_2_rsp_out),
  .floo_req_o (router_3_2_req_out),
  .floo_rsp_i (router_3_2_rsp_in),
  .floo_wide_i (router_3_2_wide_in),
  .floo_wide_o (router_3_2_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[14]),
  .offload_wide_rsp_i (offload_wide_rsp_i[14])
);


floo_req_t [4:0] router_3_3_req_in;
floo_rsp_t [4:0] router_3_3_rsp_out;
floo_req_t [4:0] router_3_3_req_out;
floo_rsp_t [4:0] router_3_3_rsp_in;
floo_wide_t [4:0] router_3_3_wide_in;
floo_wide_t [4:0] router_3_3_wide_out;

    assign router_3_3_req_in[0] = '0;
    assign router_3_3_req_in[1] = '0;
    assign router_3_3_req_in[2] = router_3_2_to_router_3_3_req;
    assign router_3_3_req_in[3] = router_2_3_to_router_3_3_req;
    assign router_3_3_req_in[4] = apex_tile_ni_3_3_to_router_3_3_req;

    assign router_3_3_to_router_3_2_rsp = router_3_3_rsp_out[2];
    assign router_3_3_to_router_2_3_rsp = router_3_3_rsp_out[3];
    assign router_3_3_to_apex_tile_ni_3_3_rsp = router_3_3_rsp_out[4];

    assign router_3_3_to_router_3_2_req = router_3_3_req_out[2];
    assign router_3_3_to_router_2_3_req = router_3_3_req_out[3];
    assign router_3_3_to_apex_tile_ni_3_3_req = router_3_3_req_out[4];

    assign router_3_3_rsp_in[0] = '0;
    assign router_3_3_rsp_in[1] = '0;
    assign router_3_3_rsp_in[2] = router_3_2_to_router_3_3_rsp;
    assign router_3_3_rsp_in[3] = router_2_3_to_router_3_3_rsp;
    assign router_3_3_rsp_in[4] = apex_tile_ni_3_3_to_router_3_3_rsp;

    assign router_3_3_wide_in[0] = '0;
    assign router_3_3_wide_in[1] = '0;
    assign router_3_3_wide_in[2] = router_3_2_to_router_3_3_wide;
    assign router_3_3_wide_in[3] = router_2_3_to_router_3_3_wide;
    assign router_3_3_wide_in[4] = apex_tile_ni_3_3_to_router_3_3_wide;

    assign router_3_3_to_router_3_2_wide = router_3_3_wide_out[2];
    assign router_3_3_to_router_2_3_wide = router_3_3_wide_out[3];
    assign router_3_3_to_apex_tile_ni_3_3_wide = router_3_3_wide_out[4];

  localparam id_t ROUTER_3_3_ID = '{x: 4, y: 3, port_id: 0};

floo_nw_router #(
  .AxiCfgN(AxiCfgN),
  .AxiCfgW(AxiCfgW),
  .RouteAlgo (XYRouting),
  .NumRoutes (5),
  .NumInputs (5),
  .NumOutputs (5),
  .InFifoDepth (2),
  .OutFifoDepth (2),
  .id_t(id_t),
  .hdr_t(hdr_t),
  .CollectiveCfg(RouteCfg.CollectiveCfg),
  .collect_op_t(collect_op_t),
  .red_wide_req_t(red_wide_req_t),
  .red_wide_rsp_t(red_wide_rsp_t),
  .floo_req_t(floo_req_t),
  .floo_rsp_t(floo_rsp_t),
  .floo_wide_t(floo_wide_t)
) router_3_3 (
  .clk_i,
  .rst_ni,
  .test_enable_i,
  .id_i (ROUTER_3_3_ID),
  .id_route_map_i ('0),
  .floo_req_i (router_3_3_req_in),
  .floo_rsp_o (router_3_3_rsp_out),
  .floo_req_o (router_3_3_req_out),
  .floo_rsp_i (router_3_3_rsp_in),
  .floo_wide_i (router_3_3_wide_in),
  .floo_wide_o (router_3_3_wide_out),
  .offload_narrow_req_o (),
  .offload_narrow_rsp_i ('0),
  .offload_wide_req_o (offload_wide_req_o[15]),
  .offload_wide_rsp_i (offload_wide_rsp_i[15])
);



endmodule
