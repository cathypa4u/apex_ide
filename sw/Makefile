# =============================================================================
# APEX-LLM v38 Bare-Metal RISC-V Cross-Compilation Makefile (RV32IMC)
# =============================================================================
RISCV_PREFIX ?= $(shell if command -v riscv32-unknown-elf-gcc >/dev/null 2>&1; then echo riscv32-unknown-elf-; \
                  elif command -v riscv64-unknown-elf-gcc >/dev/null 2>&1; then echo riscv64-unknown-elf-; \
                  elif command -v riscv64-linux-gnu-gcc >/dev/null 2>&1; then echo riscv64-linux-gnu-; \
                  else echo riscv32-unknown-elf-; fi)

CC      := $(RISCV_PREFIX)gcc
OBJCOPY := $(RISCV_PREFIX)objcopy
OBJDUMP := $(RISCV_PREFIX)objdump

BUILD_DIR := ../build
CFLAGS    := -march=rv32imc_zicsr -mabi=ilp32 -O2 -ffreestanding -nostdlib -nostartfiles -Wall -Ihal
LDFLAGS   := -T link.ld -nostdlib -Wl,--gc-sections

HEX_CONV = python3 -c 'import struct,sys; b=open(sys.argv[1],"rb").read(); b+=b"\x00"*((4-len(b)%4)%4); open(sys.argv[2],"w").write("\n".join(f"{w:08x}" for (w,) in struct.iter_unpack("<I",b))+"\n")'

.PHONY: all clean check-gcc full_layer mesh_4tile rvv_cc_mixed rvv_cc_e2e ventaglio_sparse mlir_layer onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e

all: check-gcc $(BUILD_DIR)/fw_mh_bench.hex

check-gcc:
	@if ! command -v $(CC) >/dev/null 2>&1; then echo "[ERROR] RISC-V GCC not found!"; exit 1; fi
	@echo "[SW] Using compiler: $(CC) (RV32IMC bare-metal)"

$(BUILD_DIR)/fw_mh_bench.hex: crt0.S examples/bench_fw_main.c link.ld hal/apex_hybrid_cfg.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_fw_main.c $(LDFLAGS) -o $(BUILD_DIR)/fw_mh_bench.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_mh_bench.elf $(BUILD_DIR)/fw_mh_bench.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_mh_bench.bin $@
	@echo "[SW] Built Bringup HEX : $@"

full_layer: $(BUILD_DIR)/fw_llm_full_layer.hex
$(BUILD_DIR)/fw_llm_full_layer.hex: crt0.S examples/bench_llm_full_layer.c link.ld hal/apex_hybrid_cfg.h hal/apex_gemm_dpe_hal.h hal/apex_cmd_isa.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_llm_full_layer.c $(LDFLAGS) -o $(BUILD_DIR)/fw_llm_full_layer.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_llm_full_layer.elf $(BUILD_DIR)/fw_llm_full_layer.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_llm_full_layer.bin $@
	@echo "[SW] Built v38 Full-Layer Prefill/Decode HEX : $@"

mesh_4tile: $(BUILD_DIR)/fw_4tile_v38_cmd.hex
$(BUILD_DIR)/fw_4tile_v38_cmd.hex: crt0.S examples/bench_4tile_v38_cmd.c link.ld hal/apex_hybrid_cfg.h hal/apex_gemm_dpe_hal.h hal/apex_cmd_isa.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_4tile_v38_cmd.c $(LDFLAGS) -o $(BUILD_DIR)/fw_4tile_v38_cmd.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_4tile_v38_cmd.elf $(BUILD_DIR)/fw_4tile_v38_cmd.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_4tile_v38_cmd.bin $@
	@echo "[SW] Built v38 4-Tile Mesh HEX : $@"

rvv_cc_mixed: $(BUILD_DIR)/fw_rvv_cc_mixed.hex
$(BUILD_DIR)/fw_rvv_cc_mixed.hex: crt0.S examples/bench_rvv_cc_mixed.c link.ld hal/apex_hybrid_cfg.h hal/apex_cmd_isa.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_rvv_cc_mixed.c $(LDFLAGS) -o $(BUILD_DIR)/fw_rvv_cc_mixed.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_rvv_cc_mixed.elf $(BUILD_DIR)/fw_rvv_cc_mixed.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_rvv_cc_mixed.bin $@
	@echo "[SW] Built v38 RVV-CC Mixed HEX : $@"

clean:
	rm -f $(BUILD_DIR)/fw_*.elf $(BUILD_DIR)/fw_*.bin $(BUILD_DIR)/fw_*.hex $(BUILD_DIR)/fw_*.dis

rvv_cc_e2e: $(BUILD_DIR)/fw_rvv_cc_e2e.hex
$(BUILD_DIR)/fw_rvv_cc_e2e.hex: crt0.S examples/bench_rvv_cc_e2e.c link.ld hal/apex_hybrid_cfg.h hal/apex_gemm_dpe_hal.h hal/apex_cmd_isa.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_rvv_cc_e2e.c $(LDFLAGS) -o $(BUILD_DIR)/fw_rvv_cc_e2e.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_rvv_cc_e2e.elf $(BUILD_DIR)/fw_rvv_cc_e2e.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_rvv_cc_e2e.bin $@
	@echo "[SW] Built v40 Real RVV 1.0 Binary E2E HEX : $@"

ventaglio_sparse: $(BUILD_DIR)/fw_ventaglio_sparse.hex
$(BUILD_DIR)/fw_ventaglio_sparse.hex: crt0.S examples/bench_ventaglio_sparse.c link.ld hal/apex_hybrid_cfg.h hal/apex_gemm_dpe_hal.h hal/apex_cmd_isa.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_ventaglio_sparse.c $(LDFLAGS) -o $(BUILD_DIR)/fw_ventaglio_sparse.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_ventaglio_sparse.elf $(BUILD_DIR)/fw_ventaglio_sparse.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_ventaglio_sparse.bin $@
	@echo "[SW] Built v40 Ventaglio Sparse Bench HEX : $@"

mlir_layer onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e: $(BUILD_DIR)/fw_mlir_llm_layer.hex
$(BUILD_DIR)/fw_mlir_llm_layer.hex: crt0.S examples/bench_mlir_llm_layer.c generated/llm_full_layer_mlir_cmd.h link.ld hal/apex_hybrid_cfg.h hal/apex_cmd_isa.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_mlir_llm_layer.c $(LDFLAGS) -o $(BUILD_DIR)/fw_mlir_llm_layer.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_mlir_llm_layer.elf $(BUILD_DIR)/fw_mlir_llm_layer.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_mlir_llm_layer.bin $@
	@echo "[SW] Built v41 MLIR-Compiled LLM Full-Layer HEX : $@"

onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e: $(BUILD_DIR)/fw_onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e.hex
$(BUILD_DIR)/fw_onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e.hex: crt0.S examples/bench_onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e.c generated/onnx_llm_layer_mlir_cmd.h link.ld hal/apex_hybrid_cfg.h hal/apex_cmd_isa.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e.c $(LDFLAGS) -o $(BUILD_DIR)/fw_onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e.elf $(BUILD_DIR)/fw_onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_onnx_mlir_e2e kv_mixed_e2e prod_pic_e2e.bin $@
	@echo "[SW] Built v42 ONNX->MLIR E2E HEX : $@"

kv_mixed_e2e prod_pic_e2e: $(BUILD_DIR)/fw_kv_mixed_e2e prod_pic_e2e.hex
$(BUILD_DIR)/fw_kv_mixed_e2e prod_pic_e2e.hex: crt0.S examples/bench_kv_mixed_e2e prod_pic_e2e.c link.ld hal/apex_hybrid_cfg.h hal/apex_gemm_dpe_hal.h hal/apex_cmd_isa.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_kv_mixed_e2e prod_pic_e2e.c $(LDFLAGS) -o $(BUILD_DIR)/fw_kv_mixed_e2e prod_pic_e2e.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_kv_mixed_e2e prod_pic_e2e.elf $(BUILD_DIR)/fw_kv_mixed_e2e prod_pic_e2e.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_kv_mixed_e2e prod_pic_e2e.bin $@
	@echo "[SW] Built v43 KV Mixed Tier1+2 E2E HEX : $@"

prod_pic_e2e: $(BUILD_DIR)/fw_v47_prod_pic_e2e.hex
$(BUILD_DIR)/fw_v47_prod_pic_e2e.hex: crt0.S examples/bench_v47_prod_pic_e2e.c generated/onnx_llm_layer_mlir_cmd.h link.ld hal/apex_hybrid_cfg.h hal/apex_gemm_dpe_hal.h hal/apex_cmd_isa.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) crt0.S examples/bench_v47_prod_pic_e2e.c $(LDFLAGS) -o $(BUILD_DIR)/fw_v47_prod_pic_e2e.elf
	$(OBJCOPY) -O binary $(BUILD_DIR)/fw_v47_prod_pic_e2e.elf $(BUILD_DIR)/fw_v47_prod_pic_e2e.bin
	$(HEX_CONV) $(BUILD_DIR)/fw_v47_prod_pic_e2e.bin $@
	@echo "[SW] Built v47 Production PIC + WeightSeg + KV PTE HEX : $@"
