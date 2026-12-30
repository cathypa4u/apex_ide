#!/usr/bin/env python3
"""
Deterministic Verilator 5.020 compatibility patch for `VictorIsachi/fractal_sync`.
Renames parameter/localparam `EN_REMOTE_RF` -> `EN_REMOTE_RF_CFG` in
`fractal_sync_cc.sv` and `fractal_sync_rf.sv` so it does not collide with
the enum item `fractal_sync_pkg::EN_REMOTE_RF` in Verilator C++ codegen.
Idempotent: safe to run repeatedly.
"""
import glob
import pathlib
import sys


def patch_file(path: pathlib.Path, replacements: list[tuple[str, str]]) -> bool:
    txt = path.read_text(encoding="utf-8")
    orig = txt
    for old, new in replacements:
        txt = txt.replace(old, new)
    if txt != orig:
        path.write_text(txt, encoding="utf-8")
        return True
    return False


def main() -> int:
    roots = sorted(glob.glob(".bender/git/checkouts/fractal_sync-*"))
    if not roots:
        print("[PATCH][fractal_sync] No checkout under .bender/git/checkouts/fractal_sync-* (skipping).")
        return 0

    changed = 0
    for root in roots:
        rf = pathlib.Path(root) / "hw" / "fractal_sync_rf.sv"
        cc = pathlib.Path(root) / "hw" / "fractal_sync_cc.sv"
        if rf.is_file():
            changed += int(patch_file(rf, [
                ("en_remote_rf_e EN_REMOTE_RF   =", "en_remote_rf_e EN_REMOTE_RF_CFG ="),
                ("en_remote_rf_e EN_REMOTE_RF     =", "en_remote_rf_e EN_REMOTE_RF_CFG   ="),
                ("if (EN_REMOTE_RF == fractal_sync_pkg::EN_REMOTE_RF)", "if (EN_REMOTE_RF_CFG == fractal_sync_pkg::EN_REMOTE_RF)"),
            ]))
        if cc.is_file():
            changed += int(patch_file(cc, [
                ("en_remote_rf_e EN_REMOTE_RF  =", "en_remote_rf_e EN_REMOTE_RF_CFG ="),
                (".EN_REMOTE_RF   ( EN_REMOTE_RF   ),", ".EN_REMOTE_RF_CFG ( EN_REMOTE_RF_CFG ),"),
                (".EN_REMOTE_RF     ( EN_REMOTE_RF   ),", ".EN_REMOTE_RF_CFG   ( EN_REMOTE_RF_CFG ),"),
            ]))
    print(f"[PATCH][fractal_sync] Verilator compatibility patch complete (updated {changed} file(s)).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
