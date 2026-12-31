# =============================================================================
# GVSoC Virtual Platform Target Configuration for APEX-MAGIA-SNAX 1-Tile (v5)
# Compatible with pulp-platform/magia-sdk GVSoC extension.
# =============================================================================
def get_apex_tile_gvsoc_target(cfg):
    return {
        "target_name": cfg["project"]["name"],
        "clock_mhz": cfg["project"]["target_freq_mhz"],
        "control_core": {
            "type": "cv32e40x",
            "event_unit": True,
            "pulp_cluster": False,
        },
        "l1_tcdm": {
            "size_kb": cfg["tcdm"]["total_kb"],
            "banks": cfg["tcdm"]["num_banks"],
            "bank_width_bytes": cfg["tcdm"]["bank_width_bits"] // 8,
            "superbank_banks": cfg["tcdm"]["superbank_banks"],
            "latency_cycles": cfg["tcdm"]["pipeline_stages"],
            "xor_swizzle": cfg["tcdm"]["xor_swizzle_enable"],
            "mxfp_layout": cfg["tcdm"]["mxfp_blk_layout"],
        },
        "accelerators": {
            "apex_gemm": {
                "mmio_base": hex(cfg["gemm"]["mmio_base"]),
                "mac_per_cycle": (
                    cfg["gemm"]["dpe_blocks"] * cfg["gemm"]["dpe_in_row"] * cfg["gemm"]["dpe_dp_len"] * cfg["gemm"]["dpe_out_col"]
                    if "dpe_blocks" in cfg["gemm"]
                    else cfg["gemm"]["mesh_row"] * cfg["gemm"]["mesh_col"] * cfg["gemm"]["base_k"]
                ),
                "shadow_csr": True,
                "input_bits_per_cycle": cfg["gemm"]["hci_a_bits"] + cfg["gemm"]["hci_b_bits"],
            },
            "spatz32_vpu": {
                "dlen_bits": cfg["spatz_vpu"]["dlen_bits"],
                "lanes": cfg["spatz_vpu"]["num_lanes"],
                "lut_entries": cfg["spatz_vpu"]["lut_entries"],
                "lut_entry_bits": cfg["spatz_vpu"]["lut_entry_bits"],
                "dual_mode_ssr": True,
            },
            "snax_xdma": {
                "mmio_base": hex(cfg["xdma"]["mmio_base"]),
                "ext_bw_bits": cfg["xdma"]["l2_width_bits"],
                "mxfp11_decompressor": True,
                "unified_reshuffler": True,
            },
        },
    }
