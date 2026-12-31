# APEX-LLM v38 Design Compiler Synthesis Script (1 GHz Target)
set search_path [concat . ./rtl ./rtl/generated ./rtl/ctrl ./rtl/gemm ./rtl/decompressor ./rtl/wrappers]
set rtl_files [list \
  rtl/generated/apex_hybrid_cfg_pkg.sv \
  rtl/ctrl/apex_fu_socket_pkg.sv \
  rtl/ctrl/apex_cmd_pkg.sv \
  rtl/gemm/apex_gemm_pkg.sv \
  rtl/decompressor/generated_ip_pkg.sv \
  rtl/common/apex_fifo_rf_1r1w.sv \
  rtl/apex_tcdm_superbank_xbar.sv \
  rtl/apex_scale_sram.sv \
  rtl/gemm/apex_snax_shadow_csr.sv \
  rtl/gemm/apex_blk_dpe_unit.sv \
  rtl/gemm/apex_gemm_dpe_array.sv \
  rtl/gemm/apex_gemm_dpe_tile_wrapper.sv \
  rtl/apex_mxfp11_decompressor.sv \
  rtl/apex_macro_reshuffler.sv \
  rtl/apex_xdma_axi4_burst_mover.sv \
  rtl/apex_xdma_reshuffler_shell.sv \
  rtl/apex_micro_reshuffler.sv \
  rtl/apex_spatz_vlsu_streamer.sv \
  rtl/apex_spatz32_lut_hook.sv \
  rtl/apex_bypass_c_packer.sv \
  rtl/apex_fused_epilogue_pipe.sv \
  rtl/wrappers/apex_rvv_cc_hci_wide_adapter.sv \
  rtl/wrappers/apex_rvv_cc_wrapper.sv \
  rtl/wrappers/apex_fu_gemm_socket_wrap.sv \
  rtl/wrappers/apex_fu_xdma_socket_wrap.sv \
  rtl/wrappers/apex_fu_vpu_socket_wrap.sv \
  rtl/wrappers/apex_fu_rvv_cc_socket_wrap.sv \
  rtl/apex_hybrid_tile_top.sv \
]
analyze -format sverilog $rtl_files
elaborate apex_hybrid_tile_top
source syn/constraints.sdc
compile_ultra -gate_clock
report_timing -max_paths 10
report_area -hierarchy
