#!/usr/bin/env python3
"""
APEX-LLM v51 Config-Driven SSOT System / Pod / NoC Generator
------------------------------------------------------------
Reads arch_spec.yaml (or configs/*.yaml) and generates the FULL hierarchy
with REAL upstream IP bindings:
  1. rtl/generated/apex_noc_pod_gen.sv     (Asymmetric Dual-Plane / Single-Plane FlooNoC)
  2. rtl/generated/apex_pod_top_gen.sv     (Pod: POD_ROWS x POD_COLS Tiles + NoC + FractalSync)
  3. rtl/generated/apex_system_top_gen.sv  (System: SYS_POD_ROWS x SYS_POD_COLS Pods + Hier Fabric)
  4. build/apex_upstream_manifest.json     (Verified upstream IP inventory & bindings)
  5. build/apex_system_summary.json        (Computed TOPS, L1, BW, NoC plane summary)
  6. build/apex_system_rtl.flist           (Unified Verilator filelist for full system)

Usage:
  python3 scripts/gen_system_rtl.py [arch_spec.yaml]
"""
import glob
import json
import os
import pathlib
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_arch_headers import parse_simple_yaml, resolve_dpe_and_ports


UPSTREAM_IP_CATALOG = [
    ("cv32e40x",        "openhwgroup/cv32e40x",             "Dual Control Core (Main + RVV-CC, CV-X-IF)",       ["third_party/cv32e40x/rtl/cv32e40x_core.sv"],                                       "rtl/apex_hybrid_tile_upstream_top.sv"),
    ("spatz_vpu",       "pulp-platform/spatz_vpu",          "Mode-A RVV 1.0 VPU (No FP64)",                       ["third_party/spatz_vpu/hw/src/spatz.sv", ".bender/git/checkouts/spatz_vpu-*/hw/src/spatz.sv"], "rtl/wrappers/apex_rvv_cc_wrapper.sv"),
    ("cvfpu",           "pulp-platform/cvfpu (fpnew)",      "IEEE-754 / BF16 / FP16 FPU Backend for Spatz",       [".bender/git/checkouts/fpnew-*/src/fpnew_top.sv", ".bender/git/checkouts/cvfpu-*/src/fpnew_top.sv"], "rtl/wrappers/apex_rvv_cc_wrapper.sv"),
    ("common_cells",    "pulp-platform/common_cells",       "RTL Primitives (FIFOs, Arbiters, Regs)",             [".bender/git/checkouts/common_cells-*/include/common_cells/registers.svh"],        "build/spatz_vpu_rtl.flist"),
    ("obi",             "pulp-platform/obi",                "OBI 1.2 Interconnect & Demux",                       [".bender/git/checkouts/obi-*/src/obi_demux.sv"],                                    "rtl/ctrl/apex_obi_demux.sv"),
    ("axi",             "pulp-platform/axi",                "AXI4 Wide Burst Master/Slave Protocol",              [".bender/git/checkouts/axi-*/Bender.yml"],                                          "rtl/apex_xdma_reshuffler_shell.sv"),
    ("floo_noc",        "FondazioneChipsIT/FlooNoC",        "Asymmetric Multi-Plane Wide Mesh NoC (floo_router)", [".bender/git/checkouts/floo_noc-*/hw/floo_router.sv", "third_party/FlooNoC/Bender.yml"], "rtl/generated/apex_noc_pod_gen.sv"),
    ("event_unit_flex", "pulp-platform/event_unit_flex",    "Hardware Event Unit (IRQ, WFE, Barriers)",           [".bender/git/checkouts/event_unit_flex-*/rtl/event_unit_top.sv"],                  "rtl/ctrl/apex_event_unit.sv"),
    ("fractal_sync",    "VictorIsachi/fractal_sync",        "O(log N) Hardware FractalSync Barrier Tree",         [".bender/git/checkouts/fractal_sync-*/hw/trees/fractal_sync_2x2.sv"],              "rtl/mesh/apex_fractal_sync_tree.sv"),
    ("snax_cluster",    "KULeuven-MICAS/snax_cluster",      "SNAX Shadow-CSR & Streamer Reference Architecture",  ["third_party/snax_cluster/Bender.yml", "third_party/snax_cluster/README.md"],       "rtl/gemm/apex_gemm_dpe_tile_wrapper.sv"),
]


def emit_noc_pod_sv(cfg_path: str, proj: dict, pod_rows: int, pod_cols: int, noc: dict) -> str:
    n_tiles = pod_rows * pod_cols
    data_w = noc["wide_bits"]
    dual_plane = noc["arch"] == "ASYMMETRIC_DUAL_PLANE"
    wgt_mc = 1 if noc["wgt_plane_multicast"] else 0
    act_mc = 1 if noc["act_plane_multicast"] else 0

    lines = [
        f"// =============================================================================",
        f"// AUTO-GENERATED from {cfg_path} ({proj['name']} v{proj['version']}) — DO NOT EDIT",
        f"// APEX-LLM v51 Cfg-Driven Pod NoC ({pod_rows}x{pod_cols} = {n_tiles} Tiles)",
        f"//   Topology       : {noc['topology']}",
        f"//   Architecture   : {noc['arch']} (DATA_W={data_w}b, Narrow={noc['narrow_bits']}b, VCs={noc['virtual_channels']})",
        f"//   Weight Plane   : EnMulticast={wgt_mc} ({'MULTICAST' if wgt_mc else 'UNICAST-ONLY — area/power optimal'})",
    ]
    if dual_plane:
        lines.append(f"//   Act/Coll Plane : EnMulticast={act_mc} ({'XY-MASK MULTICAST' if act_mc else 'UNICAST-ONLY'})")
    lines += [
        f"//   Upstream IP    : FondazioneChipsIT/FlooNoC (floo_router)",
        f"// =============================================================================",
        f'`include "floo_noc/typedef.svh"',
        f"",
        f"module apex_noc_pod_gen",
        f"  import floo_pkg::*;",
        f"#(",
        f"  parameter int unsigned DATA_W   = {data_w},",
        f"  parameter int unsigned MESH_X   = {pod_cols},",
        f"  parameter int unsigned MESH_Y   = {pod_rows},",
        f"  parameter int unsigned N_TILES  = MESH_X * MESH_Y",
        f")(",
        f"  input  logic                            clk_i,",
        f"  input  logic                            rst_ni,",
        f"",
        f"  // Weight Plane Injection Port (Unicast-optimized, EnMulticast={wgt_mc})",
        f"  input  logic                            wgt_inj_valid_i,",
        f"  output logic                            wgt_inj_ready_o,",
        f"  input  logic [DATA_W-1:0]               wgt_inj_data_i,",
        f"  input  logic                            wgt_inj_bcast_i,",
        f"  input  logic [1:0]                      wgt_inj_dst_x_i,",
        f"  input  logic [1:0]                      wgt_inj_dst_y_i,",
        f"  input  logic [1:0]                      wgt_inj_mask_x_i,",
        f"  input  logic [1:0]                      wgt_inj_mask_y_i,",
        f"  output logic [N_TILES-1:0]              wgt_tile_rx_valid_o,",
        f"  input  logic [N_TILES-1:0]              wgt_tile_rx_ready_i,",
        f"  output logic [N_TILES-1:0][DATA_W-1:0]  wgt_tile_rx_data_o,",
        f"",
        f"  // Activation / Collective Plane Injection Port (EnMulticast={act_mc})",
        f"  input  logic                            act_inj_valid_i,",
        f"  output logic                            act_inj_ready_o,",
        f"  input  logic [DATA_W-1:0]               act_inj_data_i,",
        f"  input  logic                            act_inj_bcast_i,",
        f"  input  logic [1:0]                      act_inj_dst_x_i,",
        f"  input  logic [1:0]                      act_inj_dst_y_i,",
        f"  input  logic [1:0]                      act_inj_mask_x_i,",
        f"  input  logic [1:0]                      act_inj_mask_y_i,",
        f"  output logic [N_TILES-1:0]              act_tile_rx_valid_o,",
        f"  input  logic [N_TILES-1:0]              act_tile_rx_ready_i,",
        f"  output logic [N_TILES-1:0][DATA_W-1:0]  act_tile_rx_data_o,",
        f"",
        f"  // Hardware Telemetry",
        f"  output logic [31:0]                     perf_wgt_inj_beats_o,",
        f"  output logic [31:0]                     perf_act_bcast_flits_o,",
        f"  output logic [31:0]                     perf_wgt_ucast_flits_o,",
        f"  output logic [N_TILES-1:0][31:0]        perf_tile_rx_beats_o",
        f");",
        f"",
    ]
    use_xbar = (noc.get("pod_intra_arch", "SYNC_XBAR").upper() == "SYNC_XBAR")
    pod_mod = "apex_pod_sync_xbar" if use_xbar else "apex_floo_noc_2x2_wide"
    wgt_extra_param = f",\n    .EN_MULTICAST ( 1'b{wgt_mc} )" if use_xbar else ""
    act_extra_param = f",\n    .EN_MULTICAST ( 1'b{act_mc} )" if use_xbar else ""
    pod_desc = "TeraNoC-style 1-cyc Sync Xbar" if use_xbar else "Upstream FlooNoC 2D Mesh"

    lines += [
        f"  // Weight Plane — {pod_desc} (EnMulticast={wgt_mc})",
        f"  {pod_mod} #(",
        f"    .DATA_W ( DATA_W ),",
        f"    .MESH_X ( MESH_X ),",
        f"    .MESH_Y ( MESH_Y ){wgt_extra_param}",
        f"  ) u_plane_weight (",
        f"    .clk_i                ( clk_i                 ),",
        f"    .rst_ni               ( rst_ni                ),",
        f"    .l2_inj_valid_i       ( wgt_inj_valid_i       ),",
        f"    .l2_inj_ready_o       ( wgt_inj_ready_o       ),",
        f"    .l2_inj_data_i        ( wgt_inj_data_i        ),",
        f"    .l2_inj_bcast_i       ( 1'b{wgt_mc} & wgt_inj_bcast_i ),",
        f"    .l2_inj_dst_x_i       ( wgt_inj_dst_x_i       ),",
        f"    .l2_inj_dst_y_i       ( wgt_inj_dst_y_i       ),",
        f"    .l2_inj_mask_x_i      ( wgt_inj_mask_x_i      ),",
        f"    .l2_inj_mask_y_i      ( wgt_inj_mask_y_i      ),",
        f"    .tile_wide_rx_valid_o ( wgt_tile_rx_valid_o   ),",
        f"    .tile_wide_rx_ready_i ( wgt_tile_rx_ready_i   ),",
        f"    .tile_wide_rx_data_o  ( wgt_tile_rx_data_o    ),",
        f"    .perf_l2_inj_beats_o  ( perf_wgt_inj_beats_o  ),",
        f"    .perf_bcast_flits_o   (                       ),",
        f"    .perf_ucast_flits_o   ( perf_wgt_ucast_flits_o),",
        f"    .perf_tile_rx_beats_o ( perf_tile_rx_beats_o  )",
        f"  );",
        f"",
    ]

    if dual_plane:
        lines += [
            f"  // Activation / Collective Plane — {pod_desc} (EnMulticast={act_mc})",
            f"  {pod_mod} #(",
            f"    .DATA_W ( DATA_W ),",
            f"    .MESH_X ( MESH_X ),",
            f"    .MESH_Y ( MESH_Y ){act_extra_param}",
            f"  ) u_plane_act_collective (",
            f"    .clk_i                ( clk_i                 ),",
            f"    .rst_ni               ( rst_ni                ),",
            f"    .l2_inj_valid_i       ( act_inj_valid_i       ),",
            f"    .l2_inj_ready_o       ( act_inj_ready_o       ),",
            f"    .l2_inj_data_i        ( act_inj_data_i        ),",
            f"    .l2_inj_bcast_i       ( 1'b{act_mc} & act_inj_bcast_i ),",
            f"    .l2_inj_dst_x_i       ( act_inj_dst_x_i       ),",
            f"    .l2_inj_dst_y_i       ( act_inj_dst_y_i       ),",
            f"    .l2_inj_mask_x_i      ( act_inj_mask_x_i      ),",
            f"    .l2_inj_mask_y_i      ( act_inj_mask_y_i      ),",
            f"    .tile_wide_rx_valid_o ( act_tile_rx_valid_o   ),",
            f"    .tile_wide_rx_ready_i ( act_tile_rx_ready_i   ),",
            f"    .tile_wide_rx_data_o  ( act_tile_rx_data_o    ),",
            f"    .perf_l2_inj_beats_o  (                       ),",
            f"    .perf_bcast_flits_o   ( perf_act_bcast_flits_o),",
            f"    .perf_ucast_flits_o   (                       ),",
            f"    .perf_tile_rx_beats_o (                       )",
            f"  );",
        ]
    else:
        lines += [
            f"  // Single-Plane Mode: Act/Collective shares Weight Plane",
            f"  assign act_inj_ready_o        = 1'b0;",
            f"  assign act_tile_rx_valid_o    = '0;",
            f"  assign act_tile_rx_data_o     = '0;",
            f"  assign perf_act_bcast_flits_o = 32'd0;",
        ]

    lines += ["", "endmodule", ""]
    return "\n".join(lines)


def emit_pod_top_sv(cfg_path: str, proj: dict, pod_rows: int, pod_cols: int, noc: dict) -> str:
    n_tiles = pod_rows * pod_cols
    ai = noc.get("auto_interleave", {})
    cdc_en = 1 if noc.get("interpod_cdc_en", True) else 0
    remap_mode_id = int(ai.get("dram_addr_remap_mode_id", 3))
    dram_ch = max(1, int(ai.get("dram_channels", 4)))
    pod_arch = str(noc.get("pod_intra_arch", "SYNC_XBAR")).upper()
    ext_u = max(1, int(noc.get("ext_u_planes", 2)))
    int_u = max(1, int(noc.get("int_u_planes", ext_u)))
    unified_rob_en = 1 if noc.get("xdma_unified_rob_en", True) else 0
    ni_rrob_en = 1 if noc.get("xdma_ni_rrob_en", False) else 0
    rob_slots = max(2, int(noc.get("xdma_rob_slots", 16)))
    deskew_mode_id = int(noc.get("xdma_deskew_mode_id", 2))
    return f"""// =============================================================================
// AUTO-GENERATED from {cfg_path} ({proj['name']} v{proj['version']}) — DO NOT EDIT
// APEX-LLM v66 Pod Top: {pod_rows}x{pod_cols} = {n_tiles} Tiles
//   Intra-Pod NoC  : {pod_arch} (DATA_W={noc['wide_bits']}b, Narrow={noc['narrow_bits']}b)
//   Ext-NoC Bridge : TeraNoC Boundary (CDC={cdc_en}, DRAM_Remap={remap_mode_id}, CH={dram_ch}) + N-to-M ({ext_u}<->{int_u})
//   xDMA Ingress   : UnifiedRoB={unified_rob_en} (slots={rob_slots}, mode={deskew_mode_id}, NI_RRoB={ni_rrob_en})
//   (Identical external NoC contract for both SYNC_XBAR and FLOONOC_MESH!)
// =============================================================================
module apex_pod_top_gen
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned POD_ID          = 0,
  parameter int unsigned POD_ROWS        = {pod_rows},
  parameter int unsigned POD_COLS        = {pod_cols},
  parameter int unsigned N_TILES         = POD_ROWS * POD_COLS,
  parameter int unsigned DATA_W          = {noc['wide_bits']},
  parameter bit          INTERPOD_CDC_EN = 1'b{cdc_en},
  parameter int unsigned DRAM_REMAP_MODE = {remap_mode_id},
  parameter int unsigned DRAM_NUM_CH     = {dram_ch},
  parameter int unsigned N_EXT_U_PLANES  = {ext_u},
  parameter int unsigned M_INT_U_PLANES  = {int_u},
  parameter bit          UNIFIED_ROB_EN  = 1'b{unified_rob_en},
  parameter int unsigned ROB_SLOTS       = {rob_slots}
)(
  input  logic                                    clk_i,
  input  logic                                    rst_ni,
  input  logic [31:0]                             boot_addr_i,

  // Narrow Instruction / ROData Fabric Ports (per tile)
  output logic [N_TILES-1:0]                      tile_instr_req_o,
  input  logic [N_TILES-1:0]                      tile_instr_gnt_i,
  input  logic [N_TILES-1:0]                      tile_instr_rvalid_i,
  output logic [N_TILES-1:0][31:0]                tile_instr_addr_o,
  input  logic [N_TILES-1:0][31:0]                tile_instr_rdata_i,
  output logic [N_TILES-1:0][31:0]                tile_rodata_addr_o,
  input  logic [N_TILES-1:0][31:0]                tile_rodata_rdata_i,

  // Pod Asymmetric Dual-Plane NoC Injection Ports (from external System NoC)
  input  logic                                    wgt_inj_valid_i,
  output logic                                    wgt_inj_ready_o,
  input  logic [DATA_W-1:0]                       wgt_inj_data_i,
  input  logic                                    wgt_inj_bcast_i,
  input  logic [1:0]                              wgt_inj_dst_x_i,
  input  logic [1:0]                              wgt_inj_dst_y_i,

  input  logic                                    act_inj_valid_i,
  output logic                                    act_inj_ready_o,
  input  logic [DATA_W-1:0]                       act_inj_data_i,
  input  logic                                    act_inj_bcast_i,
  input  logic [1:0]                              act_inj_dst_x_i,
  input  logic [1:0]                              act_inj_dst_y_i,

  // Pod Status, FractalSync & Telemetry
  output logic [N_TILES-1:0]                      tile_fw_done_o,
  output logic                                    pod_all_done_o,
  output logic                                    pod_fsync_pulse_o,
  output logic [31:0]                             pod_fsync_count_o,
  output logic [31:0]                             perf_wgt_inj_beats_o,
  output logic [31:0]                             perf_act_bcast_flits_o,
  output logic [31:0]                             perf_wgt_ucast_flits_o,
  output logic [31:0]                             pod_total_tcdm_conflicts_o
);

  logic [N_TILES-1:0]                 wgt_rx_valid, wgt_rx_ready;
  logic [N_TILES-1:0][DATA_W-1:0]     wgt_rx_data;
  logic [N_TILES-1:0]                 act_rx_valid, act_rx_ready;
  logic [N_TILES-1:0][DATA_W-1:0]     act_rx_data;
  logic [N_TILES-1:0]                 tile_rx_valid, tile_rx_ready;
  logic [N_TILES-1:0][DATA_W-1:0]     tile_rx_data;
  logic [N_TILES-1:0]                 fsync_req_vec, fsync_ack_vec;
  logic [N_TILES-1:0][31:0]           tile_tcdm_conflicts;
  logic [N_TILES-1:0][31:0]           perf_tile_rx_beats;

  // ---------------------------------------------------------------------------
  // Unified TeraNoC External Boundary (common to BOTH SYNC_XBAR & FLOONOC_MESH)
  //   1) Sync-Async GALS CDC links (`common_cells` `cdc_fifo_gray`)
  //   2) TeraNoC-style DRAM Channel Address Remapper (`apex_dram_addr_remapper`)
  //   3) Scalable N-to-M Burst-Safe Plane Bridge (`apex_noc_n_to_m_bridge`)
  //   4) Unified xDMA RoB+Deskew (`apex_xdma_unified_rob_deskew`, NI RRoB=NoRoB)
  // ---------------------------------------------------------------------------
  logic              wgt_cdc_valid, wgt_cdc_ready;
  logic [DATA_W-1:0] wgt_cdc_data;
  logic              act_cdc_valid, act_cdc_ready;
  logic [DATA_W-1:0] act_cdc_data;

  apex_pod_cdc_link #(
    .DATA_W      ( DATA_W           ),
    .LOG_DEPTH   ( 3                ),
    .BYPASS_SYNC ( ~INTERPOD_CDC_EN )
  ) u_ext_wgt_cdc (
    .src_clk_i   ( clk_i           ),
    .src_rst_ni  ( rst_ni          ),
    .src_data_i  ( wgt_inj_data_i  ),
    .src_valid_i ( wgt_inj_valid_i ),
    .src_ready_o ( wgt_inj_ready_o ),
    .dst_clk_i   ( clk_i           ),
    .dst_rst_ni  ( rst_ni          ),
    .dst_data_o  ( wgt_cdc_data    ),
    .dst_valid_o ( wgt_cdc_valid   ),
    .dst_ready_i ( wgt_cdc_ready   )
  );

  apex_pod_cdc_link #(
    .DATA_W      ( DATA_W           ),
    .LOG_DEPTH   ( 3                ),
    .BYPASS_SYNC ( ~INTERPOD_CDC_EN )
  ) u_ext_act_cdc (
    .src_clk_i   ( clk_i           ),
    .src_rst_ni  ( rst_ni          ),
    .src_data_i  ( act_inj_data_i  ),
    .src_valid_i ( act_inj_valid_i ),
    .src_ready_o ( act_inj_ready_o ),
    .dst_clk_i   ( clk_i           ),
    .dst_rst_ni  ( rst_ni          ),
    .dst_data_o  ( act_cdc_data    ),
    .dst_valid_o ( act_cdc_valid   ),
    .dst_ready_i ( act_cdc_ready   )
  );

  logic [47:0] pod_ext_dram_addr_remapped;
  logic [$clog2(DRAM_NUM_CH > 1 ? DRAM_NUM_CH : 2)-1:0] pod_ext_dram_ch_sel;
  apex_dram_addr_remapper #(
    .ADDR_W     ( 48               ),
    .NUM_CH     ( DRAM_NUM_CH      ),
    .CH_MSB_OFF ( 28               ),
    .DRAM_BASE  ( 48'h0000_8000_0000 )
  ) u_ext_dram_remap (
    .cfg_mode_i ( DRAM_REMAP_MODE[2:0]       ),
    .addr_i     ( 48'h0000_8000_0000 | {{16'd0, tile_instr_addr_o[0]}} ),
    .addr_o     ( pod_ext_dram_addr_remapped ),
    .ch_sel_o   ( pod_ext_dram_ch_sel        )
  );

  // Scalable N-to-M Burst-Safe Plane Bridge (Ext U={ext_u} <-> Int U={int_u})
  logic [N_EXT_U_PLANES-1:0]             n2m_ing_ext_vld, n2m_ing_ext_rdy;
  logic [N_EXT_U_PLANES-1:0][DATA_W-1:0] n2m_ing_ext_data;
  logic [M_INT_U_PLANES-1:0]             n2m_ing_int_vld, n2m_ing_int_rdy;
  logic [M_INT_U_PLANES-1:0][DATA_W-1:0] n2m_ing_int_data;
  logic [31:0]                           n2m_perf_ing, n2m_perf_egr, n2m_perf_rot, n2m_perf_conf;

  always_comb begin
    n2m_ing_ext_vld     = '0;
    n2m_ing_ext_data    = '0;
    n2m_ing_ext_vld[0]  = wgt_cdc_valid;
    n2m_ing_ext_data[0] = wgt_cdc_data;
  end
  assign wgt_cdc_ready = n2m_ing_ext_rdy[0];

  apex_noc_n_to_m_bridge #(
    .N_EXT     ( N_EXT_U_PLANES ),
    .M_INT     ( M_INT_U_PLANES ),
    .DATA_W    ( DATA_W         ),
    .META_W    ( 16             ),
    .EN_ROTATE ( 1'b1           )
  ) u_ext_n2m_bridge (
    .clk_i               ( clk_i                                  ),
    .rst_ni              ( rst_ni                                 ),
    .ing_ext_valid_i     ( n2m_ing_ext_vld                        ),
    .ing_ext_ready_o     ( n2m_ing_ext_rdy                        ),
    .ing_ext_data_i      ( n2m_ing_ext_data                       ),
    .ing_ext_meta_i      ( '0                                     ),
    .ing_ext_last_i      ( {{N_EXT_U_PLANES{{1'b1}}}}             ),
    .ing_int_valid_o     ( n2m_ing_int_vld                        ),
    .ing_int_ready_i     ( n2m_ing_int_rdy                        ),
    .ing_int_data_o      ( n2m_ing_int_data                       ),
    .ing_int_meta_o      (                                        ),
    .ing_int_last_o      (                                        ),
    .egr_int_valid_i     ( '0                                     ),
    .egr_int_ready_o     (                                        ),
    .egr_int_data_i      ( '0                                     ),
    .egr_int_meta_i      ( '0                                     ),
    .egr_int_last_i      ( {{M_INT_U_PLANES{{1'b1}}}}             ),
    .egr_ext_valid_o     (                                        ),
    .egr_ext_ready_i     ( {{N_EXT_U_PLANES{{1'b1}}}}             ),
    .egr_ext_data_o      (                                        ),
    .egr_ext_meta_o      (                                        ),
    .egr_ext_last_o      (                                        ),
    .perf_ing_beats_o    ( n2m_perf_ing                           ),
    .perf_egr_beats_o    ( n2m_perf_egr                           ),
    .perf_rot_cnt_o      ( n2m_perf_rot                           ),
    .perf_conflict_cnt_o ( n2m_perf_conf                          )
  );

  // Unified xDMA Ingress RoB + Multi-Plane Deskew (Method A: BYPASS_1024B / Method B: TCDM_WR_THROUGH)
  logic                          xdma_rob_byp_vld, xdma_rob_desc_done;
  logic [2*DATA_W-1:0]           xdma_rob_byp_data;
  logic [M_INT_U_PLANES-1:0]     xdma_rob_wt_vld;
  logic [M_INT_U_PLANES-1:0][31:0] xdma_rob_wt_addr;
  logic [M_INT_U_PLANES-1:0][DATA_W-1:0] xdma_rob_wt_data;

  apex_xdma_unified_rob_deskew #(
    .N_PLANES   ( M_INT_U_PLANES ),
    .DATA_W     ( DATA_W         ),
    .ADDR_W     ( 32             ),
    .ROB_SLOTS  ( ROB_SLOTS      ),
    .OUT_CHUNKS ( 2              )
  ) u_ext_xdma_rob_deskew (
    .clk_i               ( clk_i                        ),
    .rst_ni              ( rst_ni                       ),
    .cfg_tcdm_wt_i       ( 1'b1                         ), // Default Method B: 0B TCDM Write-Through
    .desc_start_i        ( 1'b0                         ),
    .cfg_desc_beats_i    ( 32'd0                        ),
    .desc_done_o         ( xdma_rob_desc_done           ),
    .in_valid_i          ( n2m_ing_int_vld              ),
    .in_ready_o          ( n2m_ing_int_rdy              ),
    .in_slot_i           ( '0                           ),
    .in_chunk_i          ( '0                           ),
    .in_addr_i           ( '0                           ),
    .in_data_i           ( n2m_ing_int_data             ),
    .in_last_i           ( {{M_INT_U_PLANES{{1'b1}}}}   ),
    .byp_valid_o         ( xdma_rob_byp_vld             ),
    .byp_ready_i         ( 1'b1                         ),
    .byp_data_o          ( xdma_rob_byp_data            ),
    .byp_slot_o          (                              ),
    .tcdm_wr_valid_o     ( xdma_rob_wt_vld              ),
    .tcdm_wr_ready_i     ( {{M_INT_U_PLANES{{1'b1}}}}   ),
    .tcdm_wr_addr_o      ( xdma_rob_wt_addr             ),
    .tcdm_wr_data_o      ( xdma_rob_wt_data             ),
    .perf_byp_beats_o    (                              ),
    .perf_tcdm_wt_beats_o(                              ),
    .perf_rob_ooo_hits_o (                              ),
    .perf_desc_done_cnt_o(                              )
  );

  // Cfg-Driven Intra-Pod Interconnect ({pod_arch})
  apex_noc_pod_gen #(
    .DATA_W ( DATA_W   ),
    .MESH_X ( POD_COLS ),
    .MESH_Y ( POD_ROWS )
  ) u_pod_noc (
    .clk_i                  ( clk_i                  ),
    .rst_ni                 ( rst_ni                 ),
    .wgt_inj_valid_i        ( |xdma_rob_wt_vld       ),
    .wgt_inj_ready_o        (                        ),
    .wgt_inj_data_i         ( xdma_rob_wt_data[0]    ),
    .wgt_inj_bcast_i        ( wgt_inj_bcast_i        ),
    .wgt_inj_dst_x_i        ( wgt_inj_dst_x_i        ),
    .wgt_inj_dst_y_i        ( wgt_inj_dst_y_i        ),
    .wgt_inj_mask_x_i       ( 2'b01                  ),
    .wgt_inj_mask_y_i       ( 2'b01                  ),
    .wgt_tile_rx_valid_o    ( wgt_rx_valid           ),
    .wgt_tile_rx_ready_i    ( wgt_rx_ready           ),
    .wgt_tile_rx_data_o     ( wgt_rx_data            ),
    .act_inj_valid_i        ( act_cdc_valid          ),
    .act_inj_ready_o        ( act_cdc_ready          ),
    .act_inj_data_i         ( act_cdc_data           ),
    .act_inj_bcast_i        ( act_inj_bcast_i        ),
    .act_inj_dst_x_i        ( act_inj_dst_x_i        ),
    .act_inj_dst_y_i        ( act_inj_dst_y_i        ),
    .act_inj_mask_x_i       ( 2'b01                  ),
    .act_inj_mask_y_i       ( 2'b01                  ),
    .act_tile_rx_valid_o    ( act_rx_valid           ),
    .act_tile_rx_ready_i    ( act_rx_ready           ),
    .act_tile_rx_data_o     ( act_rx_data            ),
    .perf_wgt_inj_beats_o   ( perf_wgt_inj_beats_o   ),
    .perf_act_bcast_flits_o ( perf_act_bcast_flits_o ),
    .perf_wgt_ucast_flits_o ( perf_wgt_ucast_flits_o ),
    .perf_tile_rx_beats_o   ( perf_tile_rx_beats     )
  );

  // Merge Weight / Act planes per tile (priority: Act/Collective multicast plane)
  for (genvar t = 0; t < N_TILES; t++) begin : gen_plane_arb
    assign tile_rx_valid[t] = act_rx_valid[t] ? 1'b1 : wgt_rx_valid[t];
    assign tile_rx_data[t]  = act_rx_valid[t] ? act_rx_data[t] : wgt_rx_data[t];
    assign act_rx_ready[t]  = act_rx_valid[t] ? tile_rx_ready[t] : 1'b0;
    assign wgt_rx_ready[t]  = act_rx_valid[t] ? 1'b0 : tile_rx_ready[t];
  end

  // Real Upstream FractalSync 2x2 Hardware Barrier Tree
  apex_fractal_sync_tree #(
    .N_TILES ( N_TILES )
  ) u_pod_fsync (
    .clk_i              ( clk_i             ),
    .rst_ni             ( rst_ni            ),
    .tile_mask_i        ( {{N_TILES{{1'b1}}}} ),
    .fsync_req_i        ( fsync_req_vec     ),
    .fsync_ack_o        ( fsync_ack_vec     ),
    .all_arrived_o      ( pod_fsync_pulse_o ),
    .perf_barrier_cnt_o ( pod_fsync_count_o )
  );

  // Instantiate POD_ROWS x POD_COLS Real APEX Tiles
  for (genvar r = 0; r < POD_ROWS; r++) begin : gen_row
    for (genvar c = 0; c < POD_COLS; c++) begin : gen_col
      localparam int unsigned TID   = r * POD_COLS + c;
      localparam int unsigned GTID  = POD_ID * N_TILES + TID;
      localparam logic [7:0]  TID_8 = GTID[7:0];

      apex_magia_tile_wrapper u_apex_tile (
        .clk_i                      ( clk_i                    ),
        .rst_ni                     ( rst_ni                   ),
        .boot_addr_i                ( boot_addr_i              ),
        .tile_id_i                  ( TID_8                    ),
        .floo_narrow_instr_req_o    ( tile_instr_req_o[TID]    ),
        .floo_narrow_instr_gnt_i    ( tile_instr_gnt_i[TID]    ),
        .floo_narrow_instr_rvalid_i ( tile_instr_rvalid_i[TID] ),
        .floo_narrow_instr_addr_o   ( tile_instr_addr_o[TID]   ),
        .floo_narrow_instr_rdata_i  ( tile_instr_rdata_i[TID]  ),
        .l2_rodata_addr_o           ( tile_rodata_addr_o[TID]  ),
        .l2_rodata_rdata_i          ( tile_rodata_rdata_i[TID] ),
        .floo_wide_rx_valid_i       ( tile_rx_valid[TID]       ),
        .floo_wide_rx_ready_o       ( tile_rx_ready[TID]       ),
        .floo_wide_rx_data_i        ( tile_rx_data[TID]        ),
        .fsync_req_o                ( fsync_req_vec[TID]       ),
        .fsync_ack_i                ( fsync_ack_vec[TID]       ),
        .fw_done_o                  ( tile_fw_done_o[TID]      ),
        .fw_status_o                (                          ),
        .evt_irq_o                  (                          ),
        .tile_busy_o                (                          ),
        .perf_tcdm_conflicts_o      ( tile_tcdm_conflicts[TID] ),
        .prof_phase_o               (                          ),
        .mmio_wr_pulse_o            (                          ),
        .bench_res0_o               (                          ),
        .bench_res1_o               (                          ),
        .bench_res2_o               (                          ),
        .bench_res3_o               (                          ),
        .fu_busy_o                  (                          )
      );
    end
  end

  assign pod_all_done_o = &tile_fw_done_o;

  always_comb begin
    pod_total_tcdm_conflicts_o = 32'd0;
    for (int i = 0; i < N_TILES; i++) begin
      pod_total_tcdm_conflicts_o += tile_tcdm_conflicts[i];
    end
  end

endmodule
"""


def emit_system_top_sv(cfg_path: str, proj: dict, pod_rows: int, pod_cols: int,
                       sys_pod_rows: int, sys_pod_cols: int, sys_dram_typ: str,
                       sys_dram_bw: int, noc: dict) -> str:
    n_pods = sys_pod_rows * sys_pod_cols
    tiles_per_pod = pod_rows * pod_cols
    total_tiles = n_pods * tiles_per_pod
    return f"""// =============================================================================
// AUTO-GENERATED from {cfg_path} ({proj['name']} v{proj['version']}) — DO NOT EDIT
// APEX-LLM v51 Full System Top:
//   Pods        : {sys_pod_rows}x{sys_pod_cols} = {n_pods} Pods ({total_tiles} Total Tiles)
//   DRAM Target : {sys_dram_typ} @ {sys_dram_bw} GB/s
//   NoC         : {noc['topology']} / {noc['arch']} (Pod-Link {noc['pod_link_bits']}b x {noc['planes_per_pod_edge']} planes)
// =============================================================================
module apex_system_top_gen
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned SYS_POD_ROWS  = {sys_pod_rows},
  parameter int unsigned SYS_POD_COLS  = {sys_pod_cols},
  parameter int unsigned N_PODS        = SYS_POD_ROWS * SYS_POD_COLS,
  parameter int unsigned POD_ROWS      = {pod_rows},
  parameter int unsigned POD_COLS      = {pod_cols},
  parameter int unsigned TILES_PER_POD = POD_ROWS * POD_COLS,
  parameter int unsigned DATA_W        = {noc['wide_bits']}
)(
  input  logic                                clk_i,
  input  logic                                rst_ni,
  input  logic [31:0]                         boot_addr_i,

  // Per-Pod External DRAM / HBM Injection Ports (Weight Plane + Act/Collective Plane)
  input  logic [N_PODS-1:0]                   pod_wgt_inj_valid_i,
  output logic [N_PODS-1:0]                   pod_wgt_inj_ready_o,
  input  logic [N_PODS-1:0][DATA_W-1:0]       pod_wgt_inj_data_i,
  input  logic [N_PODS-1:0]                   pod_wgt_inj_bcast_i,
  input  logic [N_PODS-1:0][1:0]              pod_wgt_inj_dst_x_i,
  input  logic [N_PODS-1:0][1:0]              pod_wgt_inj_dst_y_i,

  input  logic [N_PODS-1:0]                   pod_act_inj_valid_i,
  output logic [N_PODS-1:0]                   pod_act_inj_ready_o,
  input  logic [N_PODS-1:0][DATA_W-1:0]       pod_act_inj_data_i,
  input  logic [N_PODS-1:0]                   pod_act_inj_bcast_i,
  input  logic [N_PODS-1:0][1:0]              pod_act_inj_dst_x_i,
  input  logic [N_PODS-1:0][1:0]              pod_act_inj_dst_y_i,

  // System Narrow Instruction / ROData (per Pod x Tile)
  output logic [N_PODS-1:0][TILES_PER_POD-1:0]        sys_instr_req_o,
  input  logic [N_PODS-1:0][TILES_PER_POD-1:0]        sys_instr_gnt_i,
  input  logic [N_PODS-1:0][TILES_PER_POD-1:0]        sys_instr_rvalid_i,
  output logic [N_PODS-1:0][TILES_PER_POD-1:0][31:0]  sys_instr_addr_o,
  input  logic [N_PODS-1:0][TILES_PER_POD-1:0][31:0]  sys_instr_rdata_i,
  output logic [N_PODS-1:0][TILES_PER_POD-1:0][31:0]  sys_rodata_addr_o,
  input  logic [N_PODS-1:0][TILES_PER_POD-1:0][31:0]  sys_rodata_rdata_i,

  // Host Control CPU (CVA6 / CV32E40X) Pod Sequencer & Collective Interface
  input  logic                                host_cmd_valid_i,
  output logic                                host_cmd_ready_o,
  input  logic [N_PODS-1:0]                   host_cmd_pod_mask_i,
  input  logic [15:0]                         host_cmd_layer_cnt_i,
  input  logic                                host_cmd_coll_en_i,
  input  logic                                host_coll_mode_allreduce_i,
  output logic [N_PODS-1:0]                   host_pod_start_o,
  output logic [N_PODS-1:0][DATA_W-1:0]       host_coll_out_data_o,
  output logic [31:0]                         host_coll_ops_o,
  output logic                                host_irq_done_o,
  output logic                                host_seq_busy_o,
  output logic [15:0]                         host_perf_layers_done_o,
  output logic [31:0]                         host_perf_total_cyc_o,
  output logic [15:0]                         host_perf_coll_sync_cnt_o,

  // Global System Status & Aggregated Telemetry
  output logic [N_PODS-1:0]                   pod_all_done_o,
  output logic                                sys_all_done_o,
  output logic                                sys_fsync_all_o,
  output logic [31:0]                         sys_total_tcdm_conflicts_o,
  output logic [31:0]                         sys_total_wgt_beats_o,
  output logic [31:0]                         sys_total_act_bcast_o
);

  logic [N_PODS-1:0]        pod_fsync_pulse;
  logic [N_PODS-1:0][31:0]  pod_conflicts;
  logic [N_PODS-1:0][31:0]  pod_wgt_beats;
  logic [N_PODS-1:0][31:0]  pod_act_bcast;

  for (genvar p = 0; p < N_PODS; p++) begin : gen_pod
    apex_pod_top_gen #(
      .POD_ID   ( p        ),
      .POD_ROWS ( POD_ROWS ),
      .POD_COLS ( POD_COLS ),
      .DATA_W   ( DATA_W   )
    ) u_pod (
      .clk_i                      ( clk_i                   ),
      .rst_ni                     ( rst_ni                  ),
      .boot_addr_i                ( boot_addr_i             ),
      .tile_instr_req_o           ( sys_instr_req_o[p]      ),
      .tile_instr_gnt_i           ( sys_instr_gnt_i[p]      ),
      .tile_instr_rvalid_i        ( sys_instr_rvalid_i[p]   ),
      .tile_instr_addr_o          ( sys_instr_addr_o[p]     ),
      .tile_instr_rdata_i         ( sys_instr_rdata_i[p]    ),
      .tile_rodata_addr_o         ( sys_rodata_addr_o[p]    ),
      .tile_rodata_rdata_i        ( sys_rodata_rdata_i[p]   ),
      .wgt_inj_valid_i            ( pod_wgt_inj_valid_i[p]  ),
      .wgt_inj_ready_o            ( pod_wgt_inj_ready_o[p]  ),
      .wgt_inj_data_i             ( pod_wgt_inj_data_i[p]   ),
      .wgt_inj_bcast_i            ( pod_wgt_inj_bcast_i[p]  ),
      .wgt_inj_dst_x_i            ( pod_wgt_inj_dst_x_i[p]  ),
      .wgt_inj_dst_y_i            ( pod_wgt_inj_dst_y_i[p]  ),
      .act_inj_valid_i            ( pod_act_inj_valid_i[p]  ),
      .act_inj_ready_o            ( pod_act_inj_ready_o[p]  ),
      .act_inj_data_i             ( pod_act_inj_data_i[p]   ),
      .act_inj_bcast_i            ( pod_act_inj_bcast_i[p]  ),
      .act_inj_dst_x_i            ( pod_act_inj_dst_x_i[p]  ),
      .act_inj_dst_y_i            ( pod_act_inj_dst_y_i[p]  ),
      .tile_fw_done_o             (                         ),
      .pod_all_done_o             ( pod_all_done_o[p]       ),
      .pod_fsync_pulse_o          ( pod_fsync_pulse[p]      ),
      .pod_fsync_count_o          (                         ),
      .perf_wgt_inj_beats_o       ( pod_wgt_beats[p]        ),
      .perf_act_bcast_flits_o     ( pod_act_bcast[p]        ),
      .perf_wgt_ucast_flits_o     (                         ),
      .pod_total_tcdm_conflicts_o ( pod_conflicts[p]        )
    );
  end

  // System Top Hardware Pod Sequencer (directly driven by Host Control CPU — NO tie-offs)
  logic seq_coll_start, seq_coll_done;

  apex_system_pod_sequencer #(
    .N_PODS      ( N_PODS               ),
    .D2D_UCIE_EN ( APEX_SYS_D2D_UCIE_EN ),
    .D2D_LAT_CYC ( APEX_SYS_D2D_LAT_CYC )
  ) u_sys_pod_seq (
    .clk_i               ( clk_i                     ),
    .rst_ni              ( rst_ni                    ),
    .cmd_valid_i         ( host_cmd_valid_i          ),
    .cmd_ready_o         ( host_cmd_ready_o          ),
    .cmd_pod_mask_i      ( host_cmd_pod_mask_i       ),
    .cmd_layer_cnt_i     ( host_cmd_layer_cnt_i      ),
    .cmd_coll_en_i       ( host_cmd_coll_en_i        ),
    .pod_start_o         ( host_pod_start_o          ),
    .pod_done_i          ( pod_all_done_o            ),
    .coll_start_o        ( seq_coll_start            ),
    .coll_done_i         ( seq_coll_done             ),
    .irq_done_o          ( host_irq_done_o           ),
    .busy_o              ( host_seq_busy_o           ),
    .perf_layers_done_o  ( host_perf_layers_done_o   ),
    .perf_total_cyc_o    ( host_perf_total_cyc_o     ),
    .perf_coll_sync_cnt_o( host_perf_coll_sync_cnt_o ),
    .dbg_state_o         (                           )
  );

  // HeMAiA-style xDMA Inline Multicast / AllReduce Collective Offload Unit (NO unused output)
  apex_xdma_collective_unit #(
    .N_PODS ( N_PODS ),
    .DATA_W ( DATA_W )
  ) u_sys_xdma_coll (
    .clk_i            ( clk_i                      ),
    .rst_ni           ( rst_ni                     ),
    .start_i          ( seq_coll_start             ),
    .mode_allreduce_i ( host_coll_mode_allreduce_i ),
    .pod_in_data_i    ( pod_act_inj_data_i         ),
    .pod_out_data_o   ( host_coll_out_data_o       ),
    .done_o           ( seq_coll_done              ),
    .perf_coll_ops_o  ( host_coll_ops_o            )
  );

  assign sys_all_done_o  = &pod_all_done_o;
  assign sys_fsync_all_o = &pod_fsync_pulse;

  always_comb begin
    sys_total_tcdm_conflicts_o = 32'd0;
    sys_total_wgt_beats_o      = 32'd0;
    sys_total_act_bcast_o      = 32'd0;
    for (int p = 0; p < N_PODS; p++) begin
      sys_total_tcdm_conflicts_o += pod_conflicts[p];
      sys_total_wgt_beats_o      += pod_wgt_beats[p];
      sys_total_act_bcast_o      += pod_act_bcast[p];
    end
  end

endmodule
"""


def main():
    cfg_path = sys.argv[1] if len(sys.argv) > 1 else "arch_spec.yaml"
    cfg = parse_simple_yaml(cfg_path)
    proj = cfg["project"]
    mesh = cfg["mesh"]
    tcdm = cfg["tcdm"]
    gemm = cfg["gemm"]
    spatz = cfg["spatz_vpu"]
    xdma = cfg["xdma"]
    tile = cfg["tile"]
    resolve_dpe_and_ports(tcdm, gemm, spatz, xdma, tile)

    pod_cfg = cfg.get("pod", {})
    sys_cfg = cfg.get("system", {})
    noc_cfg = cfg.get("noc", {})
    up_cfg = cfg.get("upstream_ips", {})

    pod_rows = int(pod_cfg.get("rows", mesh.get("rows", 2)))
    pod_cols = int(pod_cfg.get("cols", mesh.get("cols", 2)))
    sys_pod_rows = int(sys_cfg.get("pod_rows", 1))
    sys_pod_cols = int(sys_cfg.get("pod_cols", 1))
    sys_dram_typ = str(sys_cfg.get("dram_type", "LPDDR5X_LP6"))
    sys_dram_bw = int(sys_cfg.get("dram_bw_gbs", int(pod_cfg.get("pod_bw_gbs", 256)) * sys_pod_rows * sys_pod_cols))

    pod_noc_cfg = noc_cfg.get("pod_noc", {}) if isinstance(noc_cfg.get("pod_noc", {}), dict) else {}
    sys_noc_cfg = noc_cfg.get("system_noc", {}) if isinstance(noc_cfg.get("system_noc", {}), dict) else {}
    xdma_cfg = cfg.get("xdma", {}) if isinstance(cfg.get("xdma", {}), dict) else {}
    ext_u_planes = max(1, int(sys_noc_cfg.get("u_planes", noc_cfg.get("ext_u_planes", 2))))
    int_u_planes = max(1, int(pod_noc_cfg.get("u_planes", noc_cfg.get("int_u_planes", ext_u_planes))))
    deskew_mode_str = str(xdma_cfg.get("deskew_mode", "AUTO")).upper()
    deskew_mode_map = {"BYPASS_1024B": 0, "TCDM_WR_THROUGH": 1, "AUTO": 2}
    deskew_mode_id = deskew_mode_map.get(deskew_mode_str, 2)
    unified_rob_en = bool(xdma_cfg.get("unified_rob_enable", True))
    ni_rrob_en = bool(xdma_cfg.get("ni_rrob_enable", False))
    rob_slots = max(2, int(xdma_cfg.get("rob_slots", 16)))

    use_axi_xbar = bool(pod_noc_cfg.get("use_upstream_axi_xbar", True))
    sparse_mode_str = str(pod_noc_cfg.get("xbar_sparse_mode", "NO_EXT_LOOPBACK")).upper()
    sparse_mode_map = {"FULL": 0, "NO_EXT_LOOPBACK": 1, "SPARSE_PAIRED": 2, "CUSTOM": 3}
    sparse_mode_id = sparse_mode_map.get(sparse_mode_str, 1)

    noc = {
        "topology": str(noc_cfg.get("topology", "2D_MESH_HIER")).upper(),
        "arch": str(noc_cfg.get("arch", "ASYMMETRIC_DUAL_PLANE")).upper(),
        "wide_bits": int(noc_cfg.get("wide_bits", mesh.get("floonoc_wide_bits", 512))),
        "narrow_bits": int(noc_cfg.get("narrow_bits", mesh.get("floonoc_narrow_bits", 32))),
        "wgt_plane_multicast": bool(noc_cfg.get("wgt_plane_multicast", False)),
        "act_plane_multicast": bool(noc_cfg.get("act_plane_multicast", True)),
        "pod_link_bits": int(noc_cfg.get("pod_link_bits", noc_cfg.get("wide_bits", 512))),
        "planes_per_pod_edge": int(noc_cfg.get("planes_per_pod_edge", 2)),
        "virtual_channels": int(noc_cfg.get("virtual_channels", 2)),
        # Scalable N (external) -> M (internal) Unicast plane counts
        "ext_u_planes": ext_u_planes,
        "int_u_planes": int_u_planes,
        # Upstream pulp-platform/axi axi_xbar + Sparse Connectivity
        "use_upstream_axi_xbar": use_axi_xbar,
        "xbar_sparse_mode": sparse_mode_str,
        "xbar_sparse_mode_id": sparse_mode_id,
        # Unified xDMA RoB/Deskew (Method A: BYPASS_1024B, Method B: TCDM_WR_THROUGH)
        "xdma_unified_rob_en": unified_rob_en,
        "xdma_ni_rrob_en": ni_rrob_en,
        "xdma_rob_slots": rob_slots,
        "xdma_deskew_mode": deskew_mode_str,
        "xdma_deskew_mode_id": deskew_mode_id,
        # TeraNoC-inherited config freedom
        "pod_intra_arch": str(noc_cfg.get("pod_intra_arch", "SYNC_XBAR")).upper(),
        "interpod_cdc_en": bool(noc_cfg.get("interpod_cdc_en", True)),
        "remapper_en": bool(noc_cfg.get("remapper_en", True)),
        "remapper_group_size": int(noc_cfg.get("remapper_group_size", pod_rows * pod_cols)),
        "dram_addr_remap_mode": str(noc_cfg.get("dram_addr_remap_mode", "STRIPE_1KB")).upper(),
    }

    # Auto-derive scrambling & interleaving parameters from NoC geometry (group size, num groups, wb/nb, dram_ch)
    import math
    n_pods = sys_pod_rows * sys_pod_cols
    tiles_per_pod = pod_rows * pod_cols
    dram_ch = max(1, int(sys_cfg.get("dram_channels", int(pod_cfg.get("dram_channels", 1)) * n_pods)))
    beat_bytes = max(4, noc["wide_bits"] // 8)
    ilv_bit = int(math.log2(beat_bytes)) if (beat_bytes & (beat_bytes - 1)) == 0 else int(math.ceil(math.log2(beat_bytes)))
    ch_bits = max(1, int(math.ceil(math.log2(max(2, dram_ch))))) if dram_ch > 1 else 0
    raw_grp = max(1, min(noc["remapper_group_size"], n_pods * tiles_per_pod))
    eff_grp = 1 << (raw_grp.bit_length() - 1)  # Largest power-of-2 <= raw_grp (required by TeraNoC floo_remapper)
    remap_mode_map = {"BYPASS": 0, "STRIPE_64B": 1, "STRIPE_256B": 2, "STRIPE_1KB": 3, "XOR_HASH": 4}
    remap_mode_id = remap_mode_map.get(noc["dram_addr_remap_mode"], 3)
    # Auto-enable interleaved TeraNoC remapping when multiple groups share wide links
    remapper_interleaved = (n_pods > 1) and (eff_grp >= 2)
    # Narrow/wide bank-offset scrambling derived from narrow_bits (control/scalar granularity)
    narrow_byte_off = max(2, int(math.ceil(math.log2(max(4, noc["narrow_bits"] // 8)))))
    auto_interleave = {
        "group_size": tiles_per_pod,
        "num_groups": n_pods,
        "wide_bits": noc["wide_bits"],
        "narrow_bits": noc["narrow_bits"],
        "beat_bytes": beat_bytes,
        "ilv_bit": ilv_bit,
        "narrow_byte_off": narrow_byte_off,
        "dram_channels": dram_ch,
        "ch_bits": ch_bits,
        "remapper_group_size_eff": eff_grp,
        "remapper_interleaved": remapper_interleaved,
        "dram_addr_remap_mode": noc["dram_addr_remap_mode"],
        "dram_addr_remap_mode_id": remap_mode_id,
    }
    noc["auto_interleave"] = auto_interleave

    assert pod_rows >= 1 and pod_cols >= 1, "Invalid pod dimensions"
    assert sys_pod_rows >= 1 and sys_pod_cols >= 1, "Invalid system pod dimensions"
    assert noc["topology"] in ("2D_MESH_FLAT", "2D_MESH_HIER"), f"Unsupported noc.topology: {noc['topology']}"
    assert noc["arch"] in ("SINGLE_PLANE", "ASYMMETRIC_DUAL_PLANE"), f"Unsupported noc.arch: {noc['arch']}"

    os.makedirs("rtl/generated", exist_ok=True)
    os.makedirs("build", exist_ok=True)

    pathlib.Path("rtl/generated/apex_noc_pod_gen.sv").write_text(
        emit_noc_pod_sv(cfg_path, proj, pod_rows, pod_cols, noc), encoding="utf-8"
    )
    pathlib.Path("rtl/generated/apex_pod_top_gen.sv").write_text(
        emit_pod_top_sv(cfg_path, proj, pod_rows, pod_cols, noc), encoding="utf-8"
    )
    sys_sv = emit_system_top_sv(cfg_path, proj, pod_rows, pod_cols, sys_pod_rows, sys_pod_cols, sys_dram_typ, sys_dram_bw, noc)
    teranoc_hdr = (
        f"// TeraNoC Config Freedom, N-to-M Planes & Unified xDMA RoB/Deskew (Method A/B):\n"
        f"//   pod_intra_arch={noc['pod_intra_arch']} | interpod_cdc_en={int(noc['interpod_cdc_en'])} | "
        f"remapper_en={int(noc['remapper_en'])} (GroupSize={eff_grp}, Interleaved={int(remapper_interleaved)})\n"
        f"//   dram_remap={noc['dram_addr_remap_mode']} (mode={remap_mode_id}) | "
        f"ILV_BIT={ilv_bit} ({beat_bytes}B) | NarrowOff={narrow_byte_off} | DRAM_CH={dram_ch} (CH_BITS={ch_bits})\n"
        f"//   N-to-M Planes : Ext U={ext_u_planes} <-> Int U={int_u_planes} | "
        f"xDMA UnifiedRoB={int(unified_rob_en)}(slots={rob_slots}, mode={deskew_mode_str}, NI_RRoB={int(ni_rrob_en)})\n"
        f"  parameter int unsigned APEX_POD_INTRA_SYNC_XBAR = {1 if noc['pod_intra_arch'] == 'SYNC_XBAR' else 0},\n"
        f"  parameter int unsigned APEX_INTERPOD_CDC_EN     = {1 if noc['interpod_cdc_en'] else 0},\n"
        f"  parameter int unsigned APEX_REMAPPER_EN         = {1 if noc['remapper_en'] else 0},\n"
        f"  parameter int unsigned APEX_REMAPPER_GROUP_SIZE = {eff_grp},\n"
        f"  parameter int unsigned APEX_REMAPPER_INTLV      = {1 if remapper_interleaved else 0},\n"
        f"  parameter int unsigned APEX_DRAM_REMAP_MODE     = {remap_mode_id},\n"
        f"  parameter int unsigned APEX_ILV_BIT             = {ilv_bit},\n"
        f"  parameter int unsigned APEX_NARROW_BYTE_OFF     = {narrow_byte_off},\n"
        f"  parameter int unsigned APEX_DRAM_CH_BITS        = {ch_bits},\n"
        f"  parameter int unsigned APEX_NOC_EXT_U_PLANES    = {ext_u_planes},\n"
        f"  parameter int unsigned APEX_NOC_INT_U_PLANES    = {int_u_planes},\n"
        f"  parameter int unsigned APEX_XDMA_UNIFIED_ROB_EN = {1 if unified_rob_en else 0},\n"
        f"  parameter int unsigned APEX_XDMA_NI_RROB_EN     = {1 if ni_rrob_en else 0},\n"
        f"  parameter int unsigned APEX_XDMA_ROB_SLOTS      = {rob_slots},\n"
        f"  parameter int unsigned APEX_XDMA_DESKEW_MODE    = {deskew_mode_id},\n"
        f"  parameter int unsigned APEX_USE_UPSTREAM_AXI_XBAR = {1 if use_axi_xbar else 0},\n"
        f"  parameter int unsigned APEX_XBAR_SPARSE_MODE    = {sparse_mode_id},\n"
    )
    sys_sv = sys_sv.replace(
        f"  parameter int unsigned DATA_W        = {noc['wide_bits']}\n",
        teranoc_hdr + f"  parameter int unsigned DATA_W        = {noc['wide_bits']}\n",
        1,
    )
    pathlib.Path("rtl/generated/apex_system_top_gen.sv").write_text(sys_sv, encoding="utf-8")

    # Build Upstream IP Manifest
    manifest = []
    for key, repo, role, patterns, bind_file in UPSTREAM_IP_CATALOG:
        enabled = bool(up_cfg.get(key, True))
        found = []
        for pat in patterns:
            found.extend(sorted(glob.glob(pat)))
        manifest.append({
            "key": key,
            "repo": repo,
            "role": role,
            "enabled": enabled,
            "present_on_disk": len(found) > 0,
            "resolved_path": found[0] if found else None,
            "rtl_binding": bind_file,
        })
    pathlib.Path("build/apex_upstream_manifest.json").write_text(
        json.dumps({"cfg": cfg_path, "project": proj["name"], "upstream_ips": manifest}, indent=2),
        encoding="utf-8",
    )

    # Compute System Summary
    dpe_macs = int(gemm.get("dpe_blocks", 16)) * int(gemm.get("dpe_in_row", 4)) * int(gemm.get("dpe_dp_len", 32)) * int(gemm.get("dpe_out_col", 8))
    tile_tops = (dpe_macs * 2 * int(proj["target_freq_mhz"])) / 1e6
    total_tiles = n_pods * tiles_per_pod
    total_tops = tile_tops * total_tiles
    total_l1_mb = (total_tiles * int(tcdm["total_kb"])) / 1024.0
    summary = {
        "cfg": cfg_path,
        "project": proj["name"],
        "version": proj["version"],
        "freq_mhz": int(proj["target_freq_mhz"]),
        "tile_tops": round(tile_tops, 2),
        "pod_dims": f"{pod_rows}x{pod_cols}",
        "pod_tops": round(tile_tops * tiles_per_pod, 2),
        "system_pod_dims": f"{sys_pod_rows}x{sys_pod_cols}",
        "total_pods": n_pods,
        "total_tiles": total_tiles,
        "total_tops": round(total_tops, 2),
        "total_l1_mb": round(total_l1_mb, 2),
        "dram_type": sys_dram_typ,
        "dram_bw_gbs": sys_dram_bw,
        "noc": noc,
        "generated_rtl": [
            "rtl/generated/apex_hybrid_cfg_pkg.sv",
            "rtl/generated/apex_noc_pod_gen.sv",
            "rtl/generated/apex_pod_top_gen.sv",
            "rtl/generated/apex_system_top_gen.sv",
        ],
    }
    pathlib.Path("build/apex_system_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")

    # Emit unified system flist (including TeraNoC remapper & CDC links when enabled)
    sys_flist = [
        "// AUTO-GENERATED SSOT System RTL Filelist",
        "rtl/generated/apex_hybrid_cfg_pkg.sv",
        "rtl/mesh/apex_floo_noc_2x2_wide.sv",
        "rtl/mesh/apex_fractal_sync_tree.sv",
        "rtl/mesh/apex_dram_addr_remapper.sv",
    ]
    if noc["pod_intra_arch"] == "SYNC_XBAR":
        sys_flist.append("rtl/mesh/apex_pod_sync_xbar.sv")
        sys_flist.append("rtl/mesh/apex_pod_sync_xbar_6x6.sv")
        if noc["use_upstream_axi_xbar"]:
            sys_flist.append("rtl/mesh/apex_pod_axi_xbar.sv")
    if noc["interpod_cdc_en"]:
        sys_flist.append("rtl/mesh/apex_pod_cdc_link.sv")
    if noc["remapper_en"]:
        sys_flist.append("third_party/TeraNoC/hardware/src/floo_remapper.sv")
        sys_flist.append("rtl/mesh/apex_teranoc_floo_remapper_axi.sv")
    sys_flist.append("rtl/mesh/apex_noc_n_to_m_bridge.sv")
    if noc["xdma_unified_rob_en"]:
        sys_flist.append("rtl/mesh/apex_xdma_unified_rob_deskew.sv")
    sys_flist += [
        "rtl/generated/apex_noc_pod_gen.sv",
        "rtl/generated/apex_pod_top_gen.sv",
        "rtl/generated/apex_system_top_gen.sv",
    ]
    pathlib.Path("build/apex_system_rtl.flist").write_text("\n".join(sys_flist) + "\n", encoding="utf-8")

    present_cnt = sum(1 for m in manifest if m["present_on_disk"])
    print(f"[SSOT-SYS] {cfg_path} -> {sys_pod_rows}x{sys_pod_cols} Pods ({total_tiles} Tiles, {total_tops:.2f} TOPS, {total_l1_mb:.1f} MB L1, {sys_dram_typ} {sys_dram_bw} GB/s)")
    print(f"           NoC      : {noc['topology']} / {noc['arch']} (W={noc['wide_bits']}b, WgtMC={int(noc['wgt_plane_multicast'])}, ActMC={int(noc['act_plane_multicast'])}, ExtU={ext_u_planes}<->IntU={int_u_planes})")
    print(f"           TeraNoC  : Pod={noc['pod_intra_arch']} (axi_xbar={int(use_axi_xbar)}, sparse={sparse_mode_str}) | CDC={int(noc['interpod_cdc_en'])} | Remap={int(noc['remapper_en'])}(grp={eff_grp},intlv={int(remapper_interleaved)}) | DRAM={noc['dram_addr_remap_mode']}(ILV_BIT={ilv_bit},CH_BITS={ch_bits})")
    print(f"           xDMA-RoB : UnifiedRoB={int(unified_rob_en)}(slots={rob_slots}, mode={deskew_mode_str}) | NI_RRoB={int(ni_rrob_en)}")
    print(f"           Upstream : {present_cnt}/{len(manifest)} IPs verified on disk -> build/apex_upstream_manifest.json")
    print(f"           RTL Gen  : apex_noc_pod_gen.sv, apex_pod_top_gen.sv, apex_system_top_gen.sv")


if __name__ == "__main__":
    main()
