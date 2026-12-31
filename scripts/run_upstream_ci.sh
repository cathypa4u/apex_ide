#!/usr/bin/env bash
set -euo pipefail
CFG="${1:-arch_spec.yaml}"
echo "============================================================================="
echo " APEX-LLM v48 STRICT Upstream CI (Real Dual-CV32E40X + Real Spatz VPU) ($CFG)"
echo "============================================================================="

# STRICT Pre-Compile Gate: auto-fetch & verify ALL required Upstream IPs (blocks compile on failure)
bash scripts/gate_upstream_sim.sh

python3 scripts/gen_arch_headers.py "$CFG"
python3 scripts/gen_tile_rtl.py "$CFG"
python3 scripts/gen_lut_tables.py

APEX_RTL=(
  rtl/generated/apex_hybrid_cfg_pkg.sv
  rtl/ctrl/apex_fu_socket_pkg.sv
  rtl/ctrl/apex_cmd_pkg.sv
  rtl/gemm/apex_gemm_pkg.sv
  rtl/decompressor/generated_ip_pkg.sv
  rtl/apex_tcdm_superbank_xbar.sv
  rtl/apex_scale_sram.sv
  rtl/gemm/apex_snax_shadow_csr.sv
  rtl/gemm/apex_blk_dpe_unit.sv
  rtl/gemm/apex_gemm_dpe_array.sv
  rtl/gemm/apex_gemm_dpe_tile_wrapper.sv
  rtl/common/apex_fifo_rf_1r1w.sv
  rtl/decompressor/elastic_fifo.sv
  rtl/decompressor/blk_meta_delta_dec.sv
  rtl/decompressor/switchable_weight_canon_core.sv
  rtl/decompressor/decoder_cluster_top.sv
  rtl/decompressor/axi_dma_rr_fetcher.sv
  rtl/decompressor/axi_decoder_cluster_top.sv
  rtl/decompressor/scalable_axi_decoder_array_top.sv
  rtl/apex_mxfp11_decompressor.sv
  rtl/apex_macro_reshuffler.sv
  rtl/apex_xdma_axi4_burst_mover.sv
  rtl/apex_xdma_reshuffler_shell.sv
  rtl/apex_micro_reshuffler.sv
  rtl/apex_spatz_vlsu_streamer.sv
  rtl/apex_spatz32_lut_hook.sv
  rtl/apex_bypass_c_packer.sv
  rtl/apex_fused_epilogue_pipe.sv
  rtl/wrappers/apex_rvv_cc_hci_wide_adapter.sv
  rtl/wrappers/apex_rvv_cc_wrapper.sv
  rtl/wrappers/apex_fu_gemm_socket_wrap.sv
  rtl/wrappers/apex_fu_xdma_socket_wrap.sv
  rtl/wrappers/apex_fu_vpu_socket_wrap.sv
  rtl/wrappers/apex_fu_rvv_cc_socket_wrap.sv
  rtl/apex_hybrid_tile_top.sv
  rtl/ctrl/apex_cmd_sequencer.sv
  rtl/ctrl/apex_cmd_fetcher.sv
  rtl/ctrl/apex_cmd_to_fu_bridge.sv
  rtl/ctrl/apex_shared_icache.sv
  rtl/ctrl/apex_cvxif_spatz_adapter.sv
  rtl/ctrl/apex_ventaglio_sparse_unit.sv
  rtl/ctrl/apex_kv_compressor.sv
  third_party/MAGIA/hw/tile/xbar_periph_bus_if.sv
  third_party/MAGIA/hw/tile/cluster_event_map.sv
  rtl/ctrl/apex_event_unit.sv
  rtl/ctrl/apex_obi_demux.sv
  rtl/ctrl/apex_rvv_cc_core.sv
  rtl/apex_hybrid_tile_upstream_top.sv
  rtl/wrappers/apex_magia_tile_wrapper.sv
)

echo "[UPSTREAM 1/2] Verilator Lint (Real Dual-CV32E40X + Real Spatz VPU + OBI + EventUnit + common_cells + fpnew)..."
DESIGN_RTL_DIR=third_party/cv32e40x/rtl verilator --lint-only --sv \
  -Wno-IMPLICIT -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-COMBDLY -Wno-UNOPTFLAT \
  -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY -Wno-BLKSEQ -Wno-LATCH \
  -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-CMPCONST -Wno-MODDUP -Wno-LITENDIAN \
  -Wno-PINMISSING -Wno-WIDTHCONCAT -Wno-ALWCOMBORDER -Wno-CASEX \
  -DUSE_UPSTREAM_CV32E40X -DUSE_UPSTREAM_SPATZ_VPU -DUSE_UPSTREAM_RVV_CC -DUSE_UPSTREAM_MAGIA_TILE \
  -DUSE_UPSTREAM_OBI -DUSE_UPSTREAM_EVENT_UNIT -DUSE_UPSTREAM_FRACTAL_SYNC \
  -f build/cv32e40x_rtl_only.flist \
  -f build/spatz_vpu_rtl.flist \
  --top-module apex_magia_tile_wrapper \
  "${APEX_RTL[@]}"
echo "=== [PASS] Upstream Dual-CV32E40X + Spatz VPU + OBI + EventUnit Tile Lint ==="

echo "[UPSTREAM 2/2] Building & Running Real Dual-CV32E40X + Real Spatz VPU Co-Sim..."
DESIGN_RTL_DIR=third_party/cv32e40x/rtl verilator --cc --exe --build -j 0 --sv \
  -Wno-IMPLICIT -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-COMBDLY -Wno-UNOPTFLAT \
  -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY -Wno-BLKSEQ -Wno-LATCH \
  -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-CMPCONST -Wno-MODDUP -Wno-LITENDIAN \
  -Wno-PINMISSING -Wno-WIDTHCONCAT -Wno-ALWCOMBORDER -Wno-CASEX \
  -DUSE_UPSTREAM_CV32E40X -DUSE_UPSTREAM_SPATZ_VPU -DUSE_UPSTREAM_RVV_CC -DUSE_UPSTREAM_MAGIA_TILE \
  -DUSE_UPSTREAM_OBI -DUSE_UPSTREAM_EVENT_UNIT -DUSE_UPSTREAM_FRACTAL_SYNC \
  -f build/cv32e40x_rtl_only.flist \
  -f build/spatz_vpu_rtl.flist \
  --top-module apex_magia_tile_wrapper --Mdir obj_dir_upstream_v39 \
  "${APEX_RTL[@]}" tb/tb_upstream_cv32_tile.cpp

./obj_dir_upstream_v39/Vapex_magia_tile_wrapper
