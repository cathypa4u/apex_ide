# =============================================================================
# APEX-LLM v48 Unified Build, Simulation, Synthesis & Verification Makefile
#   - Standardized 4-FU Sockets (GEMM DPE, xDMA, VPU SSR+LUT, RVV-CC No-FP64)
#   - Config-Driven Tile RTL Template Generator (`scripts/gen_tile_rtl.py`)
#   - 4-Way Split-Queue OoO APEX-CMD Controller & 2x2 Multi-Tile Mesh
# =============================================================================
CFG ?= arch_spec.yaml

TILE_RTL := \
	rtl/generated/apex_hybrid_cfg_pkg.sv \
	rtl/ctrl/apex_fu_socket_pkg.sv \
	rtl/ctrl/apex_cmd_pkg.sv \
	rtl/gemm/apex_gemm_pkg.sv \
	rtl/decompressor/generated_ip_pkg.sv \
	rtl/apex_tcdm_superbank_xbar.sv \
	rtl/apex_scale_sram.sv \
	rtl/gemm/apex_snax_shadow_csr.sv \
	rtl/gemm/apex_blk_dpe_unit.sv \
	rtl/gemm/apex_gemm_dpe_array.sv \
	rtl/gemm/apex_gemm_dpe_tile_wrapper.sv \
	rtl/common/apex_fifo_rf_1r1w.sv \
	rtl/decompressor/elastic_fifo.sv \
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
	rtl/ctrl/apex_cmd_sequencer.sv \
	rtl/ctrl/apex_cmd_fetcher.sv \
	rtl/ctrl/apex_cmd_to_fu_bridge.sv \
	rtl/ctrl/apex_shared_icache.sv \
	rtl/ctrl/apex_cvxif_spatz_adapter.sv \
	rtl/ctrl/apex_ventaglio_sparse_unit.sv \
	rtl/ctrl/apex_kv_compressor.sv \
	third_party/MAGIA/hw/tile/xbar_periph_bus_if.sv \
	third_party/MAGIA/hw/tile/cluster_event_map.sv \
	rtl/ctrl/apex_event_unit.sv \
	rtl/ctrl/apex_obi_demux.sv \
	rtl/ctrl/apex_rvv_cc_core.sv \
	rtl/apex_hybrid_tile_upstream_top.sv \
	rtl/wrappers/apex_magia_tile_wrapper.sv

.PHONY: all gen-cfg gen-lut gen-tile-rtl gen-floogen gen-system gen-system-all verify-ssot bench-1b2b-onnx compile-onnx apex-cc-demo sim-pod-seq sim-dram-timing ci ci-upstream sw-build sw-full-layer sw-rvv-cc-mixed sw-rvv-cc-e2e sw-ventaglio-bench synth-ventaglio-compare mlir-compile sw-mlir-layer onnx-compress-compile sw-onnx-mlir-e2e ensure-upstream onnx-e2e-verify kv-mixed-eval sim-kv-comp-v43 sw-kv-mixed-e2e synth-kv-comp-compare sim-base-bridge-v47 sim-event-unit-v48 sim-obi-demux-v48 sw-prod-pic-e2e ci-spatz-upstream \
        sim-cmd-v38 sim-rvv-cc-v39 sim-gemm-dpe sim-bypass-packer sim-rvv-cc-adapter sim-xdma-axi4 \
        sim-mesh-4tile-sw profile-full-layer test-mmio-unit test-cmd-gvsoc synth-cmd-v38 synth-rvv-cc-v39 \
        synth-gemm-dpe validate-cfg-all clean clean-preserve-deps \
        setup-env setup-gvsoc setup-all check-env bootstrap apply-patches flist-upstream \
        gvsoc-sim build-gvsoc-apex build-gvsoc-apex-cpp sw-gvsoc sw-gvsoc-cpp sw-gvsoc-full-layer

all: ci-upstream

# 1. SSOT Generation (Headers + Compiler JSON + Tile/Pod/System/NoC RTL + FlooGen + LUTs)
gen-cfg:
	python3 scripts/gen_arch_headers.py $(CFG)

gen-tile-rtl: gen-cfg
	python3 scripts/gen_tile_rtl.py $(CFG) rtl/apex_hybrid_tile_top.sv

gen-lut:
	python3 scripts/gen_lut_tables.py

gen-floogen: gen-cfg
	python3 scripts/gen_floogen_cfg.py $(CFG)

gen-dramsim3:
	python3 scripts/gen_dramsim3_cfg.py $(CFG) $(DRAM_CH)

gen-system: gen-tile-rtl gen-lut gen-floogen gen-dramsim3
	python3 scripts/gen_system_rtl.py $(CFG)

gen-system-all:
	@for c in configs/system_1pod_lp6_256g.yaml configs/system_2pod_hbm_512g.yaml configs/system_4pod_hbm_1024g.yaml; do \
		python3 scripts/gen_arch_headers.py $$c && python3 scripts/gen_floogen_cfg.py $$c && python3 scripts/gen_system_rtl.py $$c; \
	done
	python3 scripts/gen_arch_headers.py $(CFG)
	python3 scripts/gen_floogen_cfg.py $(CFG)
	python3 scripts/gen_system_rtl.py $(CFG)

verify-ssot: validate-cfg-all gen-system-all
	python3 scripts/verify_upstream_bindings.py

bench-1b2b-onnx: gen-cfg
	python3 compiler/bench_1b2b_onnx_bf16_verify.py --model llama_3_2_1b

POLICY ?= balanced
compile-onnx: gen-cfg
	@test -n "$(ONNX)" || (echo "Usage: make compile-onnx ONNX=path/to/model.onnx [POLICY=balanced]"; exit 1)
	./scripts/apex-cc compile "$(ONNX)" --policy "$(POLICY)" --build-fw --sim-rtl

apex-cc-demo: gen-cfg
	./scripts/apex-cc export-sample --kind mlp --out build/samples/custom_mlp_3layer.onnx
	./scripts/apex-cc export-sample --kind transformer --out build/samples/llama_gqa_block.onnx
	./scripts/apex-cc compile build/samples/custom_mlp_3layer.onnx --policy balanced --build-fw --sim-rtl
	./scripts/apex-cc compile build/samples/llama_gqa_block.onnx --policy balanced --build-fw --sim-rtl

sim-pod-seq:
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_system_pod_sequencer --Mdir obj_dir_pod_seq \
		rtl/ctrl/apex_system_pod_sequencer.sv bench/ctrl/tb_system_pod_sequencer.cpp
	./obj_dir_pod_seq/Vapex_system_pod_sequencer

sim-dramsim3:
	@mkdir -p build
	g++ -O2 -std=c++17 -Ithird_party/DRAMsim3/src bench/mesh/tb_dramsim3_eval.cpp \
		-Lthird_party/DRAMsim3 -Wl,-rpath,$(CURDIR)/third_party/DRAMsim3 -ldramsim3 -o build/tb_dramsim3_eval
	./build/tb_dramsim3_eval

sim-dram-timing: sim-dramsim3

validate-cfg-all:
	@for c in arch_spec.yaml configs/tile_16tops_dpe_8x4x32x8.yaml configs/tile_32tops_dpe_16x4x32x8.yaml configs/tile_custom_dpe_4x2x32x4.yaml configs/tile_16tops_dpe_ventaglio.yaml configs/tile_16tops_dpe_kv_tier2.yaml configs/system_1pod_lp6_256g.yaml configs/system_2pod_hbm_512g.yaml configs/system_4pod_hbm_1024g.yaml; do \
		python3 scripts/gen_arch_headers.py $$c && python3 scripts/gen_tile_rtl.py $$c rtl/apex_hybrid_tile_top.sv && python3 scripts/gen_system_rtl.py $$c; \
	done
	python3 scripts/gen_arch_headers.py $(CFG)
	python3 scripts/gen_tile_rtl.py $(CFG) rtl/apex_hybrid_tile_top.sv
	python3 scripts/gen_system_rtl.py $(CFG)

# 2. 1-Tile RTL Co-Simulation (Agile & Upstream Real CV32E40X)
ci:
	bash scripts/run_agile_ci.sh $(CFG)

ci-upstream: ensure-upstream
	bash scripts/run_upstream_ci.sh $(CFG)

# 3. Real CV32E40X Firmware Benchmarks
sw-build: gen-tile-rtl gen-lut
	$(MAKE) -C sw all

sw-full-layer: ensure-upstream gen-tile-rtl gen-lut
	$(MAKE) -C sw full_layer
	bash scripts/run_upstream_ci.sh $(CFG)
	./obj_dir_upstream_v39/Vapex_magia_tile_wrapper --hex build/fw_llm_full_layer.hex

sw-rvv-cc-mixed: ensure-upstream gen-tile-rtl gen-lut
	$(MAKE) -C sw rvv_cc_mixed
	bash scripts/run_upstream_ci.sh $(CFG)
	./obj_dir_upstream_v39/Vapex_magia_tile_wrapper --hex build/fw_rvv_cc_mixed.hex

sw-rvv-cc-e2e: ensure-upstream gen-tile-rtl gen-lut
	$(MAKE) -C sw rvv_cc_e2e
	bash scripts/run_upstream_ci.sh $(CFG)
	./obj_dir_upstream_v39/Vapex_magia_tile_wrapper --hex build/fw_rvv_cc_e2e.hex

sw-ventaglio-bench: ensure-upstream
	python3 scripts/gen_arch_headers.py configs/tile_16tops_dpe_ventaglio.yaml
	python3 scripts/gen_tile_rtl.py configs/tile_16tops_dpe_ventaglio.yaml
	python3 scripts/gen_lut_tables.py
	$(MAKE) -C sw ventaglio_sparse
	bash scripts/run_upstream_ci.sh configs/tile_16tops_dpe_ventaglio.yaml
	./obj_dir_upstream_v39/Vapex_magia_tile_wrapper --hex build/fw_ventaglio_sparse.hex
	python3 scripts/gen_arch_headers.py arch_spec.yaml
	python3 scripts/gen_tile_rtl.py arch_spec.yaml

synth-ventaglio-compare: ensure-upstream
	bash scripts/synth_ventaglio_compare.sh

mlir-compile: gen-cfg
	python3 compiler/apex_mlir_opt.py build/apex_compiler_target.json compiler/ir/llm_full_layer.mlir sw/generated/llm_full_layer_mlir_cmd.h

sw-mlir-layer: ensure-upstream gen-tile-rtl gen-lut mlir-compile
	$(MAKE) -C sw mlir_layer
	bash scripts/run_upstream_ci.sh $(CFG)
	./obj_dir_upstream_v39/Vapex_magia_tile_wrapper --hex build/fw_mlir_llm_layer.hex

onnx-compress-compile: gen-cfg
	python3 compiler/onnx_to_apex_mlir.py
	python3 compiler/apex_weight_compressor.py compiler/models/llama_1layer_weights.npz build/onnx_compression_report.json
	python3 compiler/apex_mlir_opt.py build/apex_compiler_target.json compiler/ir/onnx_llm_full_layer.mlir sw/generated/onnx_llm_layer_mlir_cmd.h

sw-onnx-mlir-e2e: ensure-upstream gen-tile-rtl gen-lut onnx-compress-compile
	$(MAKE) -C sw onnx_mlir_e2e
	bash scripts/run_upstream_ci.sh $(CFG)
	./obj_dir_upstream_v39/Vapex_magia_tile_wrapper --hex build/fw_onnx_mlir_e2e.hex

onnx-e2e-verify: onnx-compress-compile
	python3 compiler/onnx_e2e_accuracy_perf.py compiler/models/llama_1layer_weights.npz build/onnx_e2e_accuracy_perf.json

kv-mixed-eval:
	python3 compiler/apex_kv_compressor_sim.py build/kv_mixed_eval_report.json

sim-kv-comp-v43:
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_kv_compressor --Mdir obj_dir_kv_comp_v43 \
		rtl/ctrl/apex_kv_compressor.sv bench/ctrl/tb_kv_compressor.cpp
	./obj_dir_kv_comp_v43/Vapex_kv_compressor

sw-kv-mixed-e2e: ensure-upstream
	python3 scripts/gen_arch_headers.py configs/tile_16tops_dpe_kv_tier2.yaml
	python3 scripts/gen_tile_rtl.py configs/tile_16tops_dpe_kv_tier2.yaml
	python3 scripts/gen_lut_tables.py
	$(MAKE) -C sw kv_mixed_e2e
	bash scripts/run_upstream_ci.sh configs/tile_16tops_dpe_kv_tier2.yaml
	./obj_dir_upstream_v39/Vapex_magia_tile_wrapper --hex build/fw_kv_mixed_e2e.hex
	python3 scripts/gen_arch_headers.py arch_spec.yaml
	python3 scripts/gen_tile_rtl.py arch_spec.yaml

synth-kv-comp-compare: ensure-upstream
	bash scripts/synth_kv_comp_compare.sh

sim-event-unit-v48:
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_event_unit --Mdir obj_dir_evtu_v48 \
		rtl/ctrl/apex_event_unit.sv bench/ctrl/tb_event_unit.cpp
	./obj_dir_evtu_v48/Vapex_event_unit

sim-obi-demux-v48:
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_obi_demux --Mdir obj_dir_obi_v48 \
		rtl/ctrl/apex_obi_demux.sv bench/ctrl/tb_obi_demux.cpp
	./obj_dir_obi_v48/Vapex_obi_demux

sim-base-bridge-v47:
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_cmd_to_fu_bridge --Mdir obj_dir_base_bridge_v47 \
		rtl/ctrl/apex_cmd_to_fu_bridge.sv bench/ctrl/tb_cmd_base_bridge.cpp
	./obj_dir_base_bridge_v47/Vapex_cmd_to_fu_bridge

sw-prod-pic-e2e: ensure-upstream gen-tile-rtl gen-lut onnx-compress-compile
	$(MAKE) -C sw prod_pic_e2e
	bash scripts/run_upstream_ci.sh $(CFG)
	./obj_dir_upstream_v39/Vapex_magia_tile_wrapper --hex build/fw_v47_prod_pic_e2e.hex

ci-spatz-upstream: ensure-upstream
	ENABLE_SPATZ_RTL=1 bash scripts/run_upstream_ci.sh $(CFG)

# 4. 4-Tile 2x2 Mesh (65.54 TOPS @ 1 GHz) Real CV32E40X + FlooNoC Parallel Co-Sim
sim-floo-bcast: ensure-upstream
	python3 scripts/extract_spatz_flist.py
	verilator --cc --exe --build -j 0 --sv \
		-Wno-IMPLICIT -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-COMBDLY -Wno-UNOPTFLAT \
		-Wno-UNUSED -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY -Wno-BLKSEQ -Wno-LATCH \
		-Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-CMPCONST -Wno-MODDUP -Wno-LITENDIAN \
		-Wno-PINMISSING -Wno-WIDTHCONCAT -Wno-ALWCOMBORDER -Wno-CASEX \
		-f build/spatz_vpu_rtl.flist \
		--top-module apex_floo_noc_2x2_wide --Mdir obj_dir_floo_bcast \
		rtl/common/apex_fifo_rf_1r1w.sv rtl/mesh/apex_floo_noc_2x2_wide.sv bench/mesh/tb_floo_noc_broadcast.cpp
	./obj_dir_floo_bcast/Vapex_floo_noc_2x2_wide

sim-mesh-4tile-sw: ensure-upstream gen-tile-rtl gen-lut
	@if [ ! -f build/cv32e40x_rtl_only.flist ]; then bash scripts/apply_patches.sh; fi
	python3 scripts/extract_spatz_flist.py
	$(MAKE) -C sw mesh_4tile
	DESIGN_RTL_DIR=third_party/cv32e40x/rtl verilator --cc --exe --hierarchical -j 0 --sv \
		-Wno-IMPLICIT -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-COMBDLY -Wno-UNOPTFLAT \
		-Wno-UNUSED -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY -Wno-BLKSEQ -Wno-LATCH \
		-Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-CMPCONST -Wno-MODDUP -Wno-LITENDIAN \
		-Wno-PINMISSING -Wno-WIDTHCONCAT -Wno-ALWCOMBORDER -Wno-CASEX \
		-DUSE_UPSTREAM_CV32E40X -DUSE_UPSTREAM_SPATZ_VPU -DUSE_UPSTREAM_RVV_CC -DUSE_UPSTREAM_MAGIA_TILE \
		-DUSE_UPSTREAM_OBI -DUSE_UPSTREAM_EVENT_UNIT -DUSE_UPSTREAM_FRACTAL_SYNC -DUSE_UPSTREAM_FLOONOC \
		-f build/cv32e40x_rtl_only.flist -f build/spatz_vpu_rtl.flist \
		--top-module apex_multitile_mesh_top --Mdir obj_dir_mesh_2x2 \
		$(TILE_RTL) rtl/mesh/apex_floo_noc_2x2_wide.sv rtl/mesh/apex_fractal_sync_tree.sv rtl/mesh/apex_multitile_mesh_top.sv \
		bench/mesh/tb_multitile_2x2_mesh.cpp
	DESIGN_RTL_DIR=third_party/cv32e40x/rtl $(MAKE) -C obj_dir_mesh_2x2 -f Vapex_multitile_mesh_top_hier.mk hier_build
	./obj_dir_mesh_2x2/Vapex_multitile_mesh_top build/fw_4tile_v38_cmd.hex

# 5. Standalone Unit Verification Benches
sim-cmd-v38:
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_cmd_fetcher --Mdir obj_dir_cmd_v38 \
		rtl/common/apex_fifo_rf_1r1w.sv rtl/ctrl/apex_cmd_pkg.sv rtl/ctrl/apex_cmd_sequencer.sv rtl/ctrl/apex_cmd_fetcher.sv \
		bench/ctrl/tb_cmd_fetcher_sequencer.cpp
	./obj_dir_cmd_v38/Vapex_cmd_fetcher

sim-rvv-cc-v39:
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_rvv_cc_core --Mdir obj_dir_rvv_cc_v39 \
		rtl/generated/apex_hybrid_cfg_pkg.sv rtl/ctrl/apex_cvxif_spatz_adapter.sv rtl/ctrl/apex_ventaglio_sparse_unit.sv rtl/ctrl/apex_rvv_cc_core.sv bench/ctrl/tb_rvv_cc_core.cpp
	./obj_dir_rvv_cc_v39/Vapex_rvv_cc_core

sim-cvxif-v39: gen-cfg
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_cvxif_spatz_adapter --Mdir obj_dir_cvxif_v39 \
		rtl/generated/apex_hybrid_cfg_pkg.sv rtl/ctrl/apex_cvxif_spatz_adapter.sv bench/ctrl/tb_cvxif_spatz_adapter.cpp
	./obj_dir_cvxif_v39/Vapex_cvxif_spatz_adapter

sim-gemm-dpe: gen-cfg
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-LATCH \
		--top-module apex_gemm_dpe_array --Mdir obj_dir_dpe_v38 \
		rtl/generated/apex_hybrid_cfg_pkg.sv rtl/gemm/apex_gemm_pkg.sv rtl/gemm/apex_blk_dpe_unit.sv rtl/gemm/apex_gemm_dpe_array.sv \
		bench/gemm/tb_gemm_dpe_array.cpp
	./obj_dir_dpe_v38/Vapex_gemm_dpe_array

sim-bypass-packer:
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_bypass_c_packer --Mdir obj_dir_byp_packer \
		rtl/apex_bypass_c_packer.sv bench/vpu/tb_bypass_c_packer.cpp
	./obj_dir_byp_packer/Vapex_bypass_c_packer

sim-rvv-cc-adapter:
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		--top-module apex_rvv_cc_hci_wide_adapter --Mdir obj_dir_rvv_adapter \
		rtl/wrappers/apex_rvv_cc_hci_wide_adapter.sv bench/vpu/tb_rvv_cc_wide_adapter.cpp
	./obj_dir_rvv_adapter/Vapex_rvv_cc_hci_wide_adapter

sim-xdma-axi4: gen-cfg
	verilator --cc --exe --build -j 0 --sv -Wno-UNUSED -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-LATCH -Wno-CASEINCOMPLETE -Wno-UNOPTFLAT \
		--top-module apex_xdma_reshuffler_shell --Mdir obj_dir_xdma_axi4 \
		rtl/generated/apex_hybrid_cfg_pkg.sv rtl/decompressor/generated_ip_pkg.sv \
		rtl/common/apex_fifo_rf_1r1w.sv rtl/decompressor/elastic_fifo.sv rtl/apex_mxfp11_decompressor.sv \
		rtl/apex_macro_reshuffler.sv rtl/apex_xdma_axi4_burst_mover.sv rtl/apex_xdma_reshuffler_shell.sv \
		bench/xdma/tb_xdma_axi4_mover.cpp
	./obj_dir_xdma_axi4/Vapex_xdma_reshuffler_shell

# 6. Host / GVSoC Fast Functional Profilers
profile-full-layer: gen-cfg
	@mkdir -p build
	gcc -O2 -DHOST_MMIO_SIM -Isw/hal -c sw/examples/bench_llm_full_layer.c -o build/bench_fl_host.o
	g++ -O2 -std=c++17 -Igvsoc/tests/mock_inc gvsoc/models/apex_mmio_model.cpp gvsoc/tests/test_full_layer_profiler.cpp build/bench_fl_host.o -o build/prof_full_layer
	./build/prof_full_layer

test-mmio-unit:
	@mkdir -p build
	g++ -O2 -std=c++17 -Igvsoc/tests/mock_inc gvsoc/models/apex_mmio_model.cpp gvsoc/tests/test_apex_mmio_unit.cpp -o build/test_mmio_unit
	./build/test_mmio_unit

test-cmd-gvsoc:
	@mkdir -p build
	g++ -O2 -std=c++17 -Igvsoc/tests/mock_inc gvsoc/models/apex_mmio_model.cpp gvsoc/tests/test_v34_cmd_moe_paged.cpp -o build/test_cmd_gvsoc
	./build/test_cmd_gvsoc

# 7. Yosys Gate-Level Synthesis Targets
synth-cmd-v38:
	@mkdir -p syn/work
	yosys -q -p "read_verilog -sv rtl/common/apex_fifo_rf_1r1w.sv rtl/ctrl/apex_cmd_pkg.sv rtl/ctrl/apex_cmd_sequencer.sv rtl/ctrl/apex_cmd_fetcher.sv; hierarchy -check -top apex_cmd_fetcher; proc; opt; tee -o syn/work/stat_cmd_v38.txt stat"
	cat syn/work/stat_cmd_v38.txt

synth-rvv-cc-v39:
	@mkdir -p syn/work
	yosys -q -p "read_verilog -sv rtl/generated/apex_hybrid_cfg_pkg.sv rtl/ctrl/apex_cvxif_spatz_adapter.sv; hierarchy -check -top apex_cvxif_spatz_adapter; proc; opt; tee -o syn/work/stat_cvxif_v39.txt stat"
	cat syn/work/stat_cvxif_v39.txt

synth-gemm-dpe: gen-cfg
	yosys -s syn/synth_yosys_gemm.ys

clean:
	rm -rf obj_dir_* build/fw_* build/prof_* build/test_* build/*.o syn/work
	$(MAKE) -C sw clean

# 8. Initial Environment Setup, Upstream Bootstrap & GVSoC Integration
setup-env:
	bash scripts/setup_dev_env.sh

setup-gvsoc:
	bash scripts/setup_dev_env.sh --with-gvsoc

setup-all:
	bash scripts/setup_dev_env.sh --all

check-env:
	bash scripts/setup_dev_env.sh --check

bootstrap:
	bash scripts/bootstrap_env.sh

check-upstream-gate:
	python3 scripts/verify_upstream_bindings.py

ensure-upstream:
	bash scripts/gate_upstream_sim.sh

apply-patches:
	bash scripts/apply_patches.sh

flist-upstream:
	@mkdir -p build
	bender script flist-plus -t rtl -t verilator -t spatz > build/apex_full_upstream_bender.flist
	python3 scripts/extract_upstream_flist.py

gvsoc-sim:
	python3 gvsoc/run_gvsoc_mh_layer.py $(CFG)

build-gvsoc-apex:
	cp gvsoc/apex_tile.py third_party/gvsoc/install/generators/apex_tile.py
	$(MAKE) -C third_party/gvsoc TARGETS="pulp-open apex_tile" build

build-gvsoc-apex-cpp:
	cp gvsoc/apex_tile.py third_party/gvsoc/install/generators/apex_tile.py
	APEX_ROOT=$(CURDIR) APEX_USE_CPP_MMIO=1 $(MAKE) -C third_party/gvsoc TARGETS="pulp-open apex_tile" build

sw-gvsoc: sw-build
	@if command -v gvsoc >/dev/null 2>&1; then \
		echo "[SW-GVSOC] Running build/fw_mh_bench.elf on native GVSoC (target=apex_tile)..."; \
		APEX_ELF=$(CURDIR)/build/fw_mh_bench.elf gvsoc --target-dir=gvsoc --target=apex_tile run && \
		echo "[SW-GVSOC] Native GVSoC PASS" && \
		python3 gvsoc/run_gvsoc_mh_layer.py $(CFG); \
	else \
		echo "[SW-GVSOC] Native gvsoc not in PATH -> running behavioral timeline model"; \
		python3 gvsoc/run_gvsoc_mh_layer.py $(CFG); \
	fi

sw-gvsoc-cpp: sw-build build-gvsoc-apex-cpp
	APEX_ROOT=$(CURDIR) APEX_USE_CPP_MMIO=1 $(MAKE) sw-gvsoc

sw-gvsoc-full-layer: gen-tile-rtl gen-lut
	$(MAKE) -C sw full_layer
	APEX_ROOT=$(CURDIR) APEX_USE_CPP_MMIO=1 APEX_ELF=$(CURDIR)/build/fw_llm_full_layer.elf \
		gvsoc --target-dir=gvsoc --target=apex_tile run

clean-preserve-deps: clean
	@echo "[CLEAN] Build artifacts cleaned; third_party/ and .bender/ preserved."
