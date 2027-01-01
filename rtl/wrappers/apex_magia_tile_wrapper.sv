// =============================================================================
// Non-Invasive Full-Tile Mesh Wrapper: MAGIA Tile + APEX-SNAX Overlay (v11-v8)
// -----------------------------------------------------------------------------
// Wrapper-First Policy:
//   - Wraps apex_hybrid_tile_upstream_top (CV32E40X + GEMM + Spatz-32 + xDMA + TCDM)
//     and exposes standard MAGIA Mesh / FlooNoC / FractalSync / Event-Unit ports.
//   - Eliminates invasive patching of third_party/MAGIA RTL.
//   - Connects GEMM/Spatz/xDMA Event IRQs directly to CV32E40X / Event Unit WFE.
// =============================================================================
module apex_magia_tile_wrapper
  import apex_hybrid_cfg_pkg::*;
(
  input  logic                          clk_i,
  input  logic                          rst_ni,
  input  logic [31:0]                   boot_addr_i,
  input  logic [7:0]                    tile_id_i,

  // FlooNoC Narrow Instruction OBI Port
  output logic                          floo_narrow_instr_req_o,
  input  logic                          floo_narrow_instr_gnt_i,
  input  logic                          floo_narrow_instr_rvalid_i,
  output logic [31:0]                   floo_narrow_instr_addr_o,
  input  logic [31:0]                   floo_narrow_instr_rdata_i,
  output logic [31:0]                   l2_rodata_addr_o,
  input  logic [31:0]                   l2_rodata_rdata_i,

  // FlooNoC Wide L2 -> xDMA Stream Port (256b / 512b / 1024b)
  input  logic                          floo_wide_rx_valid_i,
  output logic                          floo_wide_rx_ready_o,
  input  logic [APEX_XDMA_L2_BITS-1:0]  floo_wide_rx_data_i,

  // FractalSync Hardware Barrier Port (for Multi-Tile Mesh Integration)
  output logic                          fsync_req_o,
  input  logic                          fsync_ack_i,

  // Event Unit / Telemetry Outputs
  output logic                          fw_done_o,
  output logic [31:0]                   fw_status_o,
  output logic [3:0]                    evt_irq_vec_o,
  output logic                          tile_busy_o,
  output logic [31:0]                   perf_tcdm_conflicts_o,
  output logic [31:0]                   bench_res0_o,
  output logic [31:0]                   bench_res1_o,
  output logic [31:0]                   bench_res2_o,
  output logic [31:0]                   bench_res3_o,
  output logic [3:0]                    fu_busy_vec_o,
  output logic [3:0]                    prof_phase_o,
  output logic                          cv32_mmio_wr_pulse_o
);

  /* verilator no_inline_module */

  // Tie FractalSync request to firmware completion barrier pulse
  assign fsync_req_o = fw_done_o;

  apex_hybrid_tile_upstream_top u_apex_tile_core (
    .clk_i                 ( clk_i                      ),
    .rst_ni                ( rst_ni                     ),
    .boot_addr_i           ( boot_addr_i                ),
    .tile_id_i             ( tile_id_i                  ),
    .l2_instr_req_o        ( floo_narrow_instr_req_o    ),
    .l2_instr_gnt_i        ( floo_narrow_instr_gnt_i    ),
    .l2_instr_rvalid_i     ( floo_narrow_instr_rvalid_i ),
    .l2_instr_addr_o       ( floo_narrow_instr_addr_o   ),
    .l2_instr_rdata_i      ( floo_narrow_instr_rdata_i  ),
    .l2_rodata_addr_o      ( l2_rodata_addr_o           ),
    .l2_rodata_rdata_i     ( l2_rodata_rdata_i          ),
    .floo_l2_rx_valid_i    ( floo_wide_rx_valid_i       ),
    .floo_l2_rx_ready_o    ( floo_wide_rx_ready_o       ),
    .floo_l2_rx_data_i     ( floo_wide_rx_data_i        ),
    .fsync_ack_i           ( fsync_ack_i                ),
    .fw_done_o             ( fw_done_o                  ),
    .fw_status_o           ( fw_status_o                ),
    .evt_irq_vec_o         ( evt_irq_vec_o              ),
    .tile_busy_o           ( tile_busy_o                ),
    .perf_tcdm_conflicts_o ( perf_tcdm_conflicts_o      ),
    .bench_res0_o          ( bench_res0_o               ),
    .bench_res1_o          ( bench_res1_o               ),
    .bench_res2_o          ( bench_res2_o               ),
    .bench_res3_o          ( bench_res3_o               ),
    .fu_busy_vec_o         ( fu_busy_vec_o              ),
    .prof_phase_o          ( prof_phase_o               ),
    .cv32_mmio_wr_pulse_o  ( cv32_mmio_wr_pulse_o       )
  );

endmodule
