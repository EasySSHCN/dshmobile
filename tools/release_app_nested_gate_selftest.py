#!/usr/bin/env python3
"""Regression/negative self-test for release_app_nested_gate.py.

Covers:
  * old .app 202ae0db read-only: must exit 0 (self-test only; NOT a new deliverable);
  * valid synthetic nested .app: exit 0;
  * empty 0-entry inner HAP: exit 1;
  * corrupt inner HAP: exit 1;
  * HAP missing module.json: exit 1;
  * every case must keep positive-control PASS and verify fixture_cleaned;
  * aggregate/individual gate JSON must contain no absolute local/temp paths.

Fixtures are temporary and removed; only JSON evidence remains.
"""
from __future__ import annotations

import argparse
import io
import json
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

WRAPPER = Path(__file__).resolve().parent / "release_app_nested_gate.py"
PROJECT_ROOT = Path(__file__).resolve().parent.parent
ABS_PATH_RE = re.compile(r"[A-Za-z]:[\\/]|\\\\[A-Za-z]|/tmp/|/var/folders/|AppData[\\/]", re.IGNORECASE)


def zip_bytes(entries: dict[str, bytes], compression: int = zipfile.ZIP_DEFLATED) -> bytes:
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", compression=compression) as zf:
        for name, data in entries.items():
            zf.writestr(name, data)
    return bio.getvalue()


def make_app(path: Path, inner_hap: bytes | None, compression: int = zipfile.ZIP_DEFLATED) -> None:
    with zipfile.ZipFile(path, "w", compression=compression) as zf:
        zf.writestr("pac.json", b'{"synthetic": true}')
        zf.writestr("pack.info", b'{"synthetic": true}')
        if inner_hap is not None:
            zf.writestr("entry-default.hap", inner_hap)


def run_case(name: str, app: Path, out_dir: Path, expected_exit: int) -> dict:
    out_json = out_dir / f"{name}.json"
    proc = subprocess.run(
        [sys.executable, str(WRAPPER), str(app), "--json-out", str(out_json)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    raw = out_json.read_text(encoding="utf-8") if out_json.exists() else ""
    related_jsons = sorted(out_dir.glob(f"{name}*.json"))
    path_safe = bool(raw) and bool(related_jsons) and all(
        not ABS_PATH_RE.search(f.read_text(encoding="utf-8", errors="ignore")) for f in related_jsons
    )
    try:
        data = json.loads(raw) if raw else {}
    except Exception:
        data = {}
    rec = {
        "case": name,
        "expected_exit": expected_exit,
        "actual_exit": proc.returncode,
        "pass": proc.returncode == expected_exit,
        "positive_control_status": data.get("positive_control", {}).get("status"),
        "positive_inner_hits": data.get("positive_control", {}).get("inner_total_hits"),
        "fixture_cleaned": data.get("positive_control", {}).get("fixture_cleaned"),
        "all_clean": data.get("all_clean"),
        "inner_structure_valid": [x.get("structure_valid") for x in data.get("inner_haps", [])],
        "inner_entries": [x.get("gate", {}).get("entries_scanned") for x in data.get("inner_haps", [])],
        "deny_terms_effective_count": len(data.get("deny_terms_effective", []) or []),
        "path_redaction_pass": path_safe,
    }
    # all cases must have a passing positive control and verified cleanup; only path-safe evidence accepted
    rec["pass"] = bool(rec["pass"] and rec["positive_control_status"] == "PASS" and rec["fixture_cleaned"] is True and path_safe)
    return rec


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, help="old .app path for read-only regression (e.g. 202ae0db)")
    parser.add_argument("--out-dir", default=str(PROJECT_ROOT / "evidence" / "release-app-nested-gate-selftest-20261225-v2"))
    args = parser.parse_args()
    old_app = Path(args.app).resolve()
    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    cases: list[dict] = []

    # regression on old .app (read-only self-test, not new delivery)
    cases.append(run_case("old-202ae0db-readonly", old_app, out_dir, 0))

    temp_clean = False
    with tempfile.TemporaryDirectory(prefix="dshmobile-nested-gate-selftest-") as td:
        temp = Path(td)
        # valid synthetic nested app
        valid_hap = zip_bytes({
            "module.json": b'{"bundleName":"com.dshmobile.app","versionName":"0.0.0","versionCode":1}',
            "safe.txt": b"safe synthetic payload\n",
        })
        valid_app = temp / "valid.app"; make_app(valid_app, valid_hap)
        cases.append(run_case("valid-synthetic-nested", valid_app, out_dir, 0))

        # empty 0-entry inner HAP
        empty_hap = zip_bytes({})
        empty_app = temp / "empty.app"; make_app(empty_app, empty_hap)
        cases.append(run_case("empty-inner-hap", empty_app, out_dir, 1))

        # corrupt inner HAP bytes
        corrupt_app = temp / "corrupt.app"; make_app(corrupt_app, b"not-a-zip")
        cases.append(run_case("corrupt-inner-hap", corrupt_app, out_dir, 1))

        # valid zip HAP but missing module.json
        no_module_hap = zip_bytes({"safe.txt": b"safe payload without module.json\n"})
        no_module_app = temp / "no-module.app"; make_app(no_module_app, no_module_hap)
        cases.append(run_case("missing-module-json", no_module_app, out_dir, 1))

        # outer .app with NO .hap entry at all
        no_hap_app = temp / "no-hap.app"; make_app(no_hap_app, None)
        cases.append(run_case("no-hap-entry", no_hap_app, out_dir, 1))

        # hit with an absolute temp path in whole-file scan details[].where:
        # stored ZIP so the raw bytes contain the default deny term 'DSH Mobile'.
        hit_hap = zip_bytes({
            "module.json": b'{"bundleName":"com.dshmobile.app","versionName":"0.0.0","versionCode":1}',
            "note.txt": b"synthetic hit marker: DSH Mobile\n",
        }, compression=zipfile.ZIP_STORED)
        hit_app = temp / "hit.app"; make_app(hit_app, hit_hap, compression=zipfile.ZIP_STORED)
        cases.append(run_case("hit-with-absolute-where", hit_app, out_dir, 1))

        temp_clean = False
    # verify AFTER TemporaryDirectory cleanup
    temp_clean = not temp.exists()
    summary = {
        "tool": "tools/release_app_nested_gate_selftest.py",
        "wrapper": "tools/release_app_nested_gate.py",
        "cases": cases,
        "all_pass": all(c["pass"] for c in cases),
        "temp_fixture_dir_cleaned": temp_clean,
        "note": "old .app 202ae0db is read-only regression only; not a new delivery artifact",
    }
    summary_path = out_dir / "selftest-summary.json"
    summary_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    for c in cases:
        print(f"[selftest] {c['case']}: exit={c['actual_exit']} expected={c['expected_exit']} pass={c['pass']} pos={c['positive_control_status']} fixture_cleaned={c['fixture_cleaned']} path_safe={c['path_redaction_pass']}")
    print(f"[selftest] all_pass={summary['all_pass']} temp_fixture_dir_cleaned={temp_clean} summary={summary_path.name}")
    return 0 if summary["all_pass"] and temp_clean else 1


if __name__ == "__main__":
    sys.exit(main())
