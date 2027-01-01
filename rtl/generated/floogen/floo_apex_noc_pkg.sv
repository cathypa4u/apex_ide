// Copyright 2027 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

// AUTOMATICALLY GENERATED! DO NOT EDIT!

`include "axi/typedef.svh"
`include "floo_noc/typedef.svh"

package floo_apex_noc_pkg;

  import floo_pkg::*;

  localparam int unsigned NumNarrowSeqOps = 0;
localparam int unsigned NumWideSeqOps = 0;
localparam int unsigned NumCollectOps = floo_pkg::NumReservedCollectOps + NumNarrowSeqOps + NumWideSeqOps;
typedef logic [$clog2(NumCollectOps)-1:0] collect_op_t;


  /////////////////////////////
  //   Endpoint Dimensions   //
  /////////////////////////////

  localparam int unsigned NumApexTileX = 2;
localparam int unsigned NumApexTileY = 2;
localparam int unsigned NumDramCh = 1;


  /////////////////////
  //   Address Map   //
  /////////////////////

  typedef enum logic[2:0] {
    ApexTileX0Y0 = 0,
    ApexTileX0Y1 = 1,
    ApexTileX1Y0 = 2,
    ApexTileX1Y1 = 3,
    DramCh0 = 4,
    NumEndpoints = 5} ep_id_e;



  typedef enum logic[2:0] {
    ApexTileX0Y0SamIdx = 0,
    ApexTileX0Y1SamIdx = 1,
    ApexTileX1Y0SamIdx = 2,
    ApexTileX1Y1SamIdx = 3,
    DramCh0SamIdx = 4} sam_idx_e;



  typedef logic[0:0] rob_idx_t;
typedef logic[0:0] port_id_t;
typedef logic[1:0] x_bits_t;
typedef logic[0:0] y_bits_t;
typedef struct packed {
    x_bits_t x;
    y_bits_t y;
    port_id_t port_id;
} id_t;

typedef logic route_t;


  typedef struct packed {
    id_t idx;
    id_t start_addr;
    id_t end_addr;
  } route_map_rule_t;

  localparam int unsigned SamNumRules = 5;

typedef struct packed {
    id_t idx;
    logic [47:0] start_addr;
    logic [47:0] end_addr;
} sam_rule_t;

localparam sam_rule_t[SamNumRules-1:0] Sam = '{
'{    idx: '{x: 0, y: 0, port_id: 0},
    start_addr: 48'h000080000000,
    end_addr: 48'h000090000000},// DramCh0
'{    idx: '{x: 2, y: 1, port_id: 0},
    start_addr: 48'h000020300000,
    end_addr: 48'h000020400000},// ApexTileX1Y1
'{    idx: '{x: 2, y: 0, port_id: 0},
    start_addr: 48'h000020200000,
    end_addr: 48'h000020300000},// ApexTileX1Y0
'{    idx: '{x: 1, y: 1, port_id: 0},
    start_addr: 48'h000020100000,
    end_addr: 48'h000020200000},// ApexTileX0Y1
'{    idx: '{x: 1, y: 0, port_id: 0},
    start_addr: 48'h000020000000,
    end_addr: 48'h000020100000} // ApexTileX0Y0

};

    localparam int unsigned CollectiveSamNumRules = 5;

typedef struct packed {
    int unsigned offset;
    int unsigned len;
    int unsigned base_id;
} collective_mask_sel_t;

typedef struct packed {
    id_t id;
    collective_mask_sel_t mask_x;
    collective_mask_sel_t mask_y;
} collective_idx_t;

typedef struct packed {
    collective_idx_t idx;
    logic [47:0] start_addr;
    logic [47:0] end_addr;
} collective_sam_rule_t;

localparam collective_sam_rule_t[CollectiveSamNumRules-1:0] CollectiveSam = '{
'{    idx: '{    id: '{x: 0, y: 0, port_id: 0},
    mask_x: '{    default: '0},
    mask_y: '{    default: '0}},
    start_addr: 48'h000080000000,
    end_addr: 48'h000090000000},// DramCh0
'{    idx: '{    id: '{x: 2, y: 1, port_id: 0},
    mask_x: '{    offset: 21,
    len: 1,
    base_id: 1},
    mask_y: '{    offset: 20,
    len: 1,
    base_id: 0}},
    start_addr: 48'h000020300000,
    end_addr: 48'h000020400000},// ApexTileX1Y1
'{    idx: '{    id: '{x: 2, y: 0, port_id: 0},
    mask_x: '{    offset: 21,
    len: 1,
    base_id: 1},
    mask_y: '{    offset: 20,
    len: 1,
    base_id: 0}},
    start_addr: 48'h000020200000,
    end_addr: 48'h000020300000},// ApexTileX1Y0
'{    idx: '{    id: '{x: 1, y: 1, port_id: 0},
    mask_x: '{    offset: 21,
    len: 1,
    base_id: 1},
    mask_y: '{    offset: 20,
    len: 1,
    base_id: 0}},
    start_addr: 48'h000020100000,
    end_addr: 48'h000020200000},// ApexTileX0Y1
'{    idx: '{    id: '{x: 1, y: 0, port_id: 0},
    mask_x: '{    offset: 21,
    len: 1,
    base_id: 1},
    mask_y: '{    offset: 20,
    len: 1,
    base_id: 0}},
    start_addr: 48'h000020000000,
    end_addr: 48'h000020100000} // ApexTileX0Y0

};



  localparam route_cfg_t RouteCfg = '{    RouteAlgo: XYRouting,
    UseIdTable: 1'b1,
    XYAddrOffsetX: 32,
    XYAddrOffsetY: 34,
    IdAddrOffset: 0,
    NumSamRules: 5,
    NumRoutes: 0,
    CollectiveCfg: '{    OpCfg: '{    EnNarrowMulticast: 1'b0,
    EnWideMulticast: 1'b1,
    EnLsbAnd: 1'b0,
    EnNarrowSeqReduction: 1'b0,
    EnWideSeqReduction: 1'b0},
    NarrRedCfg: RedDefaultCfg,
    WideRedCfg: RedDefaultCfg}};

  

    typedef logic[47:0] collective_axi_narrow_in_addr_t;
typedef logic[63:0] collective_axi_narrow_in_data_t;
typedef logic[7:0] collective_axi_narrow_in_strb_t;
typedef logic[4:0] collective_axi_narrow_in_id_t;
typedef struct packed {
    logic [7:0] collective_mask;
    logic [3:0] collective_op;
    logic [4:0] user;
} collective_axi_narrow_in_user_t;

`AXI_TYPEDEF_ALL_CT(collective_axi_narrow_in,             collective_axi_narrow_in_req_t,             collective_axi_narrow_in_rsp_t,             collective_axi_narrow_in_addr_t,             collective_axi_narrow_in_id_t,             collective_axi_narrow_in_data_t,             collective_axi_narrow_in_strb_t,             collective_axi_narrow_in_user_t)


    typedef logic[47:0] axi_narrow_in_addr_t;
typedef logic[63:0] axi_narrow_in_data_t;
typedef logic[7:0] axi_narrow_in_strb_t;
typedef logic[4:0] axi_narrow_in_id_t;
typedef struct packed {
    logic [4:0] user;
} axi_narrow_in_user_t;

`AXI_TYPEDEF_ALL_CT(axi_narrow_in,             axi_narrow_in_req_t,             axi_narrow_in_rsp_t,             axi_narrow_in_addr_t,             axi_narrow_in_id_t,             axi_narrow_in_data_t,             axi_narrow_in_strb_t,             axi_narrow_in_user_t)


    typedef logic[47:0] collective_axi_narrow_out_addr_t;
typedef logic[63:0] collective_axi_narrow_out_data_t;
typedef logic[7:0] collective_axi_narrow_out_strb_t;
typedef logic[1:0] collective_axi_narrow_out_id_t;
typedef struct packed {
    logic [7:0] collective_mask;
    logic [3:0] collective_op;
    logic [4:0] user;
} collective_axi_narrow_out_user_t;

`AXI_TYPEDEF_ALL_CT(collective_axi_narrow_out,             collective_axi_narrow_out_req_t,             collective_axi_narrow_out_rsp_t,             collective_axi_narrow_out_addr_t,             collective_axi_narrow_out_id_t,             collective_axi_narrow_out_data_t,             collective_axi_narrow_out_strb_t,             collective_axi_narrow_out_user_t)


    typedef logic[47:0] axi_narrow_out_addr_t;
typedef logic[63:0] axi_narrow_out_data_t;
typedef logic[7:0] axi_narrow_out_strb_t;
typedef logic[1:0] axi_narrow_out_id_t;
typedef struct packed {
    logic [4:0] user;
} axi_narrow_out_user_t;

`AXI_TYPEDEF_ALL_CT(axi_narrow_out,             axi_narrow_out_req_t,             axi_narrow_out_rsp_t,             axi_narrow_out_addr_t,             axi_narrow_out_id_t,             axi_narrow_out_data_t,             axi_narrow_out_strb_t,             axi_narrow_out_user_t)


    typedef logic[47:0] collective_axi_wide_in_addr_t;
typedef logic[511:0] collective_axi_wide_in_data_t;
typedef logic[63:0] collective_axi_wide_in_strb_t;
typedef logic[2:0] collective_axi_wide_in_id_t;
typedef struct packed {
    logic [7:0] collective_mask;
    logic [3:0] collective_op;
} collective_axi_wide_in_user_t;

`AXI_TYPEDEF_ALL_CT(collective_axi_wide_in,             collective_axi_wide_in_req_t,             collective_axi_wide_in_rsp_t,             collective_axi_wide_in_addr_t,             collective_axi_wide_in_id_t,             collective_axi_wide_in_data_t,             collective_axi_wide_in_strb_t,             collective_axi_wide_in_user_t)


    typedef logic[47:0] axi_wide_in_addr_t;
typedef logic[511:0] axi_wide_in_data_t;
typedef logic[63:0] axi_wide_in_strb_t;
typedef logic[2:0] axi_wide_in_id_t;
typedef logic[0:0] axi_wide_in_user_t;
`AXI_TYPEDEF_ALL_CT(axi_wide_in,             axi_wide_in_req_t,             axi_wide_in_rsp_t,             axi_wide_in_addr_t,             axi_wide_in_id_t,             axi_wide_in_data_t,             axi_wide_in_strb_t,             axi_wide_in_user_t)


    typedef logic[47:0] collective_axi_wide_out_addr_t;
typedef logic[511:0] collective_axi_wide_out_data_t;
typedef logic[63:0] collective_axi_wide_out_strb_t;
typedef logic[0:0] collective_axi_wide_out_id_t;
typedef struct packed {
    logic [7:0] collective_mask;
    logic [3:0] collective_op;
} collective_axi_wide_out_user_t;

`AXI_TYPEDEF_ALL_CT(collective_axi_wide_out,             collective_axi_wide_out_req_t,             collective_axi_wide_out_rsp_t,             collective_axi_wide_out_addr_t,             collective_axi_wide_out_id_t,             collective_axi_wide_out_data_t,             collective_axi_wide_out_strb_t,             collective_axi_wide_out_user_t)


    typedef logic[47:0] axi_wide_out_addr_t;
typedef logic[511:0] axi_wide_out_data_t;
typedef logic[63:0] axi_wide_out_strb_t;
typedef logic[0:0] axi_wide_out_id_t;
typedef logic[0:0] axi_wide_out_user_t;
`AXI_TYPEDEF_ALL_CT(axi_wide_out,             axi_wide_out_req_t,             axi_wide_out_rsp_t,             axi_wide_out_addr_t,             axi_wide_out_id_t,             axi_wide_out_data_t,             axi_wide_out_strb_t,             axi_wide_out_user_t)



  `FLOO_TYPEDEF_HDR_T(hdr_t, id_t, id_t, nw_ch_e, rob_idx_t, id_t, collect_op_t)
  localparam axi_cfg_t AxiCfgN = '{    AddrWidth: 48,
    DataWidth: 64,
    InIdWidth: 5,
    OutIdWidth: 2,
    UserWidth: 5};
localparam axi_cfg_t AxiCfgW = '{    AddrWidth: 48,
    DataWidth: 512,
    InIdWidth: 3,
    OutIdWidth: 1,
    UserWidth: 1};
`FLOO_TYPEDEF_NW_CHAN_ALL(axi, req, rsp, wide,             axi_narrow_in, axi_wide_in, AxiCfgN, AxiCfgW, hdr_t)

`FLOO_TYPEDEF_NW_LINK_ALL(req, rsp, wide, req, rsp, wide)


endpackage
