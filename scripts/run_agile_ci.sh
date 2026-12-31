#!/usr/bin/env bash
set -euo pipefail
CFG="${1:-arch_spec.yaml}"
echo "=== [AGILE CI v48] Config: $CFG (STRICT Real Spatz VPU) ==="
bash scripts/gate_upstream_sim.sh
python3 scripts/gen_arch_headers.py "$CFG"
python3 scripts/gen_tile_rtl.py "$CFG" rtl/apex_hybrid_tile_top.sv
python3 scripts/gen_lut_tables.py

TILE_RTL=(
  rtl/generated/apex_hybrid_cfg_pkg.sv
  rtl/ctrl/apex_fu_socket_pkg.sv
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
)

verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-UNOPTFLAT -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
  -DUSE_UPSTREAM_SPATZ_VPU -f build/spatz_vpu_rtl.flist \
  --top-module apex_hybrid_tile_top --Mdir obj_dir_tile_v38 \
  "${TILE_RTL[@]}" tb/tb_gemm_decompressor_e2e.cpp

./obj_dir_tile_v38/Vapex_hybrid_tile_top
