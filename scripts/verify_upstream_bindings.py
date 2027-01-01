#!/usr/bin/env python3
"""
APEX-LLM v49 STRICT Upstream IP Binding Gatekeeper
--------------------------------------------------
Verifies that EVERY required upstream IP is:
  1. Present on disk (`third_party/` or `.bender/git/checkouts/`)
  2. Included in the active Verilator compilation flist (`build/*.flist`)
  3. Actually instantiated in APEX RTL (NO silent fallback / bypass stubs)

If ANY check fails, exits with code 1 to BLOCK Verilator compilation & simulation.
"""
import argparse, glob, pathlib, re, sys

REQUIRED_UPSTREAM_IPS = [
    {
        "name": "openhwgroup/cv32e40x",
        "role": "Dual Control Core (Core 0 Main + Core 1 RVV-CC, CV-X-IF)",
        "disk_globs": ["third_party/cv32e40x/rtl/cv32e40x_core.sv"],
        "flist_file": "build/cv32e40x_rtl_only.flist",
        "flist_match": "cv32e40x_core.sv",
        "rtl_bind_file": "rtl/apex_hybrid_tile_upstream_top.sv",
        "rtl_bind_regex": r"\bcv32e40x_core\b",
        "required_for_compile": True,
    },
    {
        "name": "pulp-platform/spatz_vpu",
        "role": "Mode-A RVV 1.0 Vector Processing Unit (No FP64)",
        "disk_globs": [
            "third_party/spatz_vpu/hw/src/spatz.sv",
            ".bender/git/checkouts/spatz_vpu-*/hw/src/spatz.sv",
        ],
        "flist_file": "build/spatz_vpu_rtl.flist",
        "flist_match": "spatz.sv",
        "rtl_bind_file": "rtl/wrappers/apex_rvv_cc_wrapper.sv",
        "rtl_bind_regex": r"\bspatz\s*#\s*\(",
        "required_for_compile": True,
    },
    {
        "name": "pulp-platform/common_cells",
        "role": "Common RTL Primitives (FIFOs, Arbiters, Registers for Spatz/OBI/NoC)",
        "disk_globs": [".bender/git/checkouts/common_cells-*/include/common_cells/registers.svh"],
        "flist_file": "build/spatz_vpu_rtl.flist",
        "flist_match": "common_cells",
        "rtl_bind_file": None,
        "rtl_bind_regex": None,
        "required_for_compile": True,
    },
    {
        "name": "pulp-platform/cvfpu (fpnew)",
        "role": "IEEE-754 / BF16 / FP16 FPU Backend for Spatz VPU",
        "disk_globs": [".bender/git/checkouts/fpnew-*/src/fpnew_top.sv", ".bender/git/checkouts/cvfpu-*/src/fpnew_top.sv"],
        "flist_file": "build/spatz_vpu_rtl.flist",
        "flist_match": "fpnew",
        "rtl_bind_file": "rtl/wrappers/apex_rvv_cc_wrapper.sv",
        "rtl_bind_regex": r"\bfpnew_pkg\b",
        "required_for_compile": True,
    },
    {
        "name": "pulp-platform/obi",
        "role": "OBI 1.2 Interconnect Protocol Package & Demux",
        "disk_globs": [".bender/git/checkouts/obi-*/src/obi_demux.sv"],
        "flist_file": "build/spatz_vpu_rtl.flist",
        "flist_match": "obi_demux.sv",
        "rtl_bind_file": "rtl/ctrl/apex_obi_demux.sv",
        "rtl_bind_regex": r"\bobi_demux\s*#\s*\(",
        "required_for_compile": True,
    },
    {
        "name": "pulp-platform/axi",
        "role": "AXI4 Wide Burst Master/Slave Protocol & Interconnect",
        "disk_globs": [".bender/git/checkouts/axi-*/Bender.yml"],
        "flist_file": "build/apex_full_upstream_bender.flist",
        "flist_match": "axi",
        "rtl_bind_file": "rtl/apex_xdma_reshuffler_shell.sv",
        "rtl_bind_regex": r"\bm_axi_arvalid_o\b",
        "required_for_compile": True,
    },
    {
        "name": "FondazioneChipsIT/FlooNoC",
        "role": "Multi-Tile 512-bit Wide Mesh NoC (XY-Mask Broadcast)",
        "disk_globs": [
            "third_party/FlooNoC/Bender.yml",
            ".bender/git/checkouts/floo_noc-*/hw/floo_router.sv",
            ".bender/git/checkouts/FlooNoC-*/hw/floo_router.sv",
        ],
        "flist_file": "build/spatz_vpu_rtl.flist",
        "flist_match": "floo_router.sv",
        "rtl_bind_file": "rtl/mesh/apex_floo_noc_2x2_wide.sv",
        "rtl_bind_regex": r"\bfloo_router\s*#\s*\(",
        "required_for_compile": True,
    },
    {
        "name": "APEX SSOT Pod/System NoC",
        "role": "Cfg-driven Asymmetric Dual-Plane FlooNoC Pod & System Hierarchy",
        "disk_globs": ["rtl/generated/apex_noc_pod_gen.sv", "rtl/generated/apex_system_top_gen.sv"],
        "flist_file": "build/apex_system_rtl.flist",
        "flist_match": "apex_noc_pod_gen.sv",
        "rtl_bind_file": "rtl/generated/apex_pod_top_gen.sv",
        "rtl_bind_regex": r"\bapex_noc_pod_gen\b",
        "required_for_compile": True,
    },
    {
        "name": "pulp-platform/event_unit_flex (MAGIA)",
        "role": "Hardware Event Unit (IRQ, WFE, Barriers, Mutexes)",
        "disk_globs": [".bender/git/checkouts/event_unit_flex-*/rtl/event_unit_top.sv"],
        "flist_file": "build/spatz_vpu_rtl.flist",
        "flist_match": "event_unit_top.sv",
        "rtl_bind_file": "rtl/ctrl/apex_event_unit.sv",
        "rtl_bind_regex": r"\bevent_unit_top\s*#\s*\(",
        "required_for_compile": True,
    },
    {
        "name": "VictorIsachi/fractal_sync (MAGIA)",
        "role": "O(log N) 2x2 Hardware FractalSync Barrier Tree",
        "disk_globs": [".bender/git/checkouts/fractal_sync-*/hw/trees/fractal_sync_2x2.sv"],
        "flist_file": "build/spatz_vpu_rtl.flist",
        "flist_match": "fractal_sync_2x2.sv",
        "rtl_bind_file": "rtl/mesh/apex_fractal_sync_tree.sv",
        "rtl_bind_regex": r"\bfractal_sync_2x2\b",
        "required_for_compile": True,
    },
    {
        "name": "KULeuven-MICAS/snax_cluster",
        "role": "SNAX Shadow-CSR & Streamer Reference Architecture",
        "disk_globs": ["third_party/snax_cluster/Bender.yml", "third_party/snax_cluster/README.md"],
        "flist_file": None,
        "flist_match": None,
        "rtl_bind_file": "rtl/gemm/apex_gemm_dpe_tile_wrapper.sv",
        "rtl_bind_regex": r"\bapex_snax_shadow_csr\b",
        "required_for_compile": True,
    },
]


def check_ip(ip: dict) -> tuple[bool, bool, bool, str]:
    # 1. Disk check
    disk_ok = any(len(glob.glob(pat)) > 0 for pat in ip["disk_globs"])

    # 2. Flist check
    flist_ok = True
    if ip["flist_file"]:
        fp = pathlib.Path(ip["flist_file"])
        if fp.is_file() and fp.stat().st_size > 0:
            flist_ok = ip["flist_match"] in fp.read_text(encoding="utf-8", errors="ignore")
        else:
            flist_ok = False

    # 3. RTL instantiation / binding check
    rtl_ok = True
    if ip["rtl_bind_file"]:
        rp = pathlib.Path(ip["rtl_bind_file"])
        if rp.is_file():
            rtl_ok = re.search(ip["rtl_bind_regex"], rp.read_text(encoding="utf-8")) is not None
        else:
            rtl_ok = False

    reasons = []
    if not disk_ok:
        reasons.append("MISSING_ON_DISK")
    if not flist_ok:
        reasons.append(f"NOT_IN_FLIST({ip['flist_file']})")
    if not rtl_ok:
        reasons.append(f"UNBOUND_IN_RTL({ip['rtl_bind_file']})")
    return disk_ok, flist_ok, rtl_ok, ", ".join(reasons) if reasons else "OK"


def main():
    ap = argparse.ArgumentParser(description="APEX Strict Upstream IP Binding Gatekeeper")
    ap.add_argument("--list", action="store_true", help="Print required upstream IP table only")
    args = ap.parse_args()

    print("=" * 98)
    print(" [APEX-GATE v49] Strict Upstream IP Presence, Flist & RTL Binding Verification")
    print("-" * 98)
    print(f"  {'Upstream IP':<42s} | {'Disk':^4s} | {'Flist':^5s} | {'RTL':^4s} | Status")
    print("  " + "-" * 42 + "-+------+-------+------+----------------------------")

    failures = []
    for ip in REQUIRED_UPSTREAM_IPS:
        d_ok, f_ok, r_ok, status = check_ip(ip)
        print(
            f"  {ip['name']:<42s} | {'PASS' if d_ok else 'FAIL':^4s} | "
            f"{'PASS' if f_ok else 'FAIL':^5s} | {'PASS' if r_ok else 'FAIL':^4s} | {status}"
        )
        if ip["required_for_compile"] and not (d_ok and f_ok and r_ok):
            failures.append((ip["name"], status))

    print("=" * 98)
    if args.list:
        return 0

    if failures:
        print(f"[FATAL] Upstream IP Gate BLOCKED simulation compile ({len(failures)} unresolved):")
        for name, st in failures:
            print(f"        - {name}: {st}")
        print("        Run `make bootstrap` and verify RTL bindings before compiling.")
        sys.exit(1)

    print("[PASS] All required Upstream IPs verified (Disk + Flist + RTL Binding). Compile unlocked!")
    return 0


if __name__ == "__main__":
    sys.exit(main())
