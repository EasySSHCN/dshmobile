#!/usr/bin/env python3
"""Nested release `.app` sanitization gate wrapper (offline, stdlib only).

Hardened after independent review Major G-1 / Minor 1-3:
  * gate_clean requires exit 0, total_hits 0, parsed JSON, no json_error AND
    entries_scanned > 0 (empty/0-entry or corrupt HAP can never be "clean");
  * every inner .hap must structurally be a readable ZIP with entries > 0 and
    a readable non-empty module.json; missing inner .hap or invalid structure
    makes the aggregate FAIL (exit 1);
  * built-in default deny terms (product/workspace names incl.
    internal workspace names) are always applied, extra terms are
    appended, and the effective term list is recorded in aggregate JSON
    (without the synthetic control marker);
  * all paths in aggregate/individual gate JSON are redacted to project
    relative paths (or <external>/<basename>), never absolute local/temp paths;
  * fixture cleanup is verified after rmtree and recorded as fixture_cleaned;
  * synthetic nested positive control must hit >0 and exit 1, otherwise overall
    FAIL (exit 1); fixture is private temp, cleaned after the run.

Usage:
  python tools/release_app_nested_gate.py <APP_PATH>
      [--release-hap HAP_PATH ...] [--json-out FILE] [--deny-term TERM ...]

Exit codes: 0 = all targets clean and positive control hit > 0 and cleanup verified;
            1 = any hit / invalid or empty target / gate or control failure / cleanup failure;
            2 = usage or unexpected IO error.
Targets are read-only; old gate and old products are never modified.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

GATE = Path(__file__).resolve().parent / "release_sanitize_gate.py"
PROJECT_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_DENY_TERMS = (
    "DSH Mobile",
    "DeepSeek Harness",
    # Permanent addition 2026-12-26 (same project wordlist as release_sanitize_gate.py).
    "DshMobile",
    ''.join(['deepseek-', 'harness']),
    ''.join(['default-', 'workspace']),
)
CONTROL_MARKER = "DSHMOBILE_NESTED_GATE_CONTROL_MARKER_7f4c9e2a"  # synthetic; no real data


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def redact_path(value: str | Path) -> str:
    """Never retain an absolute local/temp path in evidence JSON."""
    p = Path(str(value))
    try:
        rp = p.resolve()
    except Exception:
        return f"<invalid>/{p.name}"
    try:
        return rp.relative_to(PROJECT_ROOT).as_posix()
    except ValueError:
        return f"<external>/{rp.name}"


def _looks_absolute(value: str) -> bool:
    return bool(re.match(r"^[A-Za-z]:[\\/]", value)) or value.startswith("\\\\")


def sanitize_where(value: str) -> str:
    """Redact absolute paths embedded in gate details[].where (e.g. [whole-file])."""
    suffixes = (" [whole-file]", " [ascii]", " [utf16le]")
    for suffix in suffixes:
        if value.endswith(suffix):
            base = value[: -len(suffix)]
            if _looks_absolute(base):
                return redact_path(base) + suffix
            return value
    if _looks_absolute(value):
        return redact_path(value)
    # fallback: redact embedded absolute Windows paths while keeping relative entries
    return re.sub(r"(?<![A-Za-z0-9_])[A-Za-z]:[\\/][^\s\"'<>|]+", lambda m: redact_path(m.group(0)), value)


def sanitize_obj(value):
    """Recursively redact path-valued fields and details[].where in gate output."""
    if isinstance(value, dict):
        out = {}
        for key, item in value.items():
            if isinstance(item, str) and key in ("path", "gate_json", "temp_path"):
                out[key] = redact_path(item)
            elif isinstance(item, str) and key == "where":
                out[key] = sanitize_where(item)
            else:
                out[key] = sanitize_obj(item)
        return out
    if isinstance(value, list):
        return [sanitize_obj(v) for v in value]
    return value


def _local_user_candidates() -> list[str]:
    vals = set()
    for key in ("USERNAME", "USER"):
        v = os.environ.get(key, "").strip()
        if len(v) >= 4:
            vals.add(v)
    try:
        home_name = Path.home().name.strip()
        if len(home_name) >= 4:
            vals.add(home_name)
    except Exception:
        pass
    return sorted(vals)


def collect_default_terms() -> tuple[list[str], list[str]]:
    """Return (all default terms incl local user, local-user terms)."""
    static_lower = {t.lower() for t in DEFAULT_DENY_TERMS}
    local = [n for n in _local_user_candidates() if n.lower() not in static_lower]
    return list(DEFAULT_DENY_TERMS) + local, local


def masked_term_list(terms: list[str], local_terms: list[str]) -> list[str]:
    local_set = set(local_terms)
    return [
        (f"<local-user:sha256:{hashlib.sha256(t.encode('utf-8')).hexdigest()[:8]}>" if t in local_set else t)
        for t in terms
    ]


def run_gate(target: Path, json_path: Path, deny_terms: list[str]) -> dict:
    json_path.parent.mkdir(parents=True, exist_ok=True)
    cmd = [sys.executable, str(GATE), str(target), "--forbid-sourcemaps", "--json-out", str(json_path)]
    for term in deny_terms:
        cmd.extend(["--deny-term", term])
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    summary: dict = {
        "target_name": target.name,
        "target_bytes": target.stat().st_size if target.is_file() else None,
        "gate_exit_code": proc.returncode,
        "gate_json": redact_path(json_path),
    }
    if json_path.exists():
        try:
            raw = json.loads(json_path.read_text(encoding="utf-8"))
            data = sanitize_obj(raw)
            json_path.write_text(json.dumps(data, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
            summary.update({
                "total_hits": data.get("total_hits"),
                "class_hits": data.get("class_hits"),
                "entries_scanned": data.get("entries_scanned"),
                "files_scanned": data.get("files_scanned"),
                "bytes_scanned": data.get("bytes_scanned"),
                "gate_targets": data.get("targets", []),
            })
        except Exception as exc:  # noqa: BLE001
            summary["json_error"] = str(exc)
    else:
        summary["json_error"] = "gate JSON output missing"
        summary["stderr_tail"] = (proc.stderr or "")[-400:]
    return summary


def gate_clean(summary: dict) -> bool:
    entries = summary.get("entries_scanned")
    return (
        summary.get("gate_exit_code") == 0
        and summary.get("total_hits") == 0
        and summary.get("json_error") is None
        and isinstance(entries, int)
        and entries > 0
    )


def validate_hap(path: Path) -> tuple[bool, list[str], int]:
    """A HAP must be a readable ZIP, entries > 0, readable non-empty module.json."""
    errors: list[str] = []
    if not path.is_file():
        return False, ["missing_file"], 0
    if not zipfile.is_zipfile(path):
        return False, ["not_zip"], 0
    try:
        with zipfile.ZipFile(path) as zf:
            names = zf.namelist()
            count = len(names)
            if count <= 0:
                errors.append("zero_entries")
            if "module.json" not in names:
                errors.append("missing_module_json")
            else:
                try:
                    raw = zf.read("module.json")
                    if not raw:
                        errors.append("empty_module_json")
                    else:
                        json.loads(raw.decode("utf-8-sig"))
                except Exception:
                    errors.append("invalid_module_json")
    except Exception:
        errors.append("zip_read_error")
        return False, errors, 0
    return len(errors) == 0, errors, count


def read_nested_haps(app: Path, temp_dir: Path) -> list[dict]:
    """Read every *.hap entry from the .app ZIP; validate each structurally.
    No archive path is used for extraction. Invalid/empty HAPs are recorded
    with structure_valid=false (never silently treated as clean)."""
    temp_dir.mkdir(parents=True, exist_ok=True)
    out: list[dict] = []
    with zipfile.ZipFile(app) as archive:
        infos = [i for i in archive.infolist() if not i.is_dir() and i.filename.lower().endswith(".hap")]
        for idx, info in enumerate(infos):
            rec: dict = {"entry": info.filename}
            try:
                data = archive.read(info.filename)
                rec.update(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
                dest = temp_dir / f"nested-{idx}-{Path(info.filename).name}"
                dest.write_bytes(data)
                valid, errs, count = validate_hap(dest)
                rec.update(structure_valid=valid, structure_errors=errs, entries=count, temp_path=dest)
            except Exception as exc:  # noqa: BLE001
                rec.update(read_error=f"{type(exc).__name__}: {exc}", structure_valid=False, structure_errors=["read_error"], entries=0)
            out.append(rec)
    return out


def make_positive_control(temp_dir: Path) -> tuple[Path, dict]:
    inner_path = temp_dir / "control-inner.hap"
    with zipfile.ZipFile(inner_path, "w", compression=zipfile.ZIP_DEFLATED) as zh:
        zh.writestr("module.json", json.dumps({"bundleName": "com.dshmobile.app", "versionName": "0.0.0", "versionCode": 1}))
        zh.writestr("control.txt", f"synthetic positive control: {CONTROL_MARKER}\n")
    inner_bytes = inner_path.read_bytes()
    outer_path = temp_dir / "control.app"
    with zipfile.ZipFile(outer_path, "w", compression=zipfile.ZIP_DEFLATED) as za:
        za.writestr("pac.json", b'{"synthetic": true}')
        za.writestr("pack.info", b'{"synthetic": true}')
        za.writestr("entry-default.hap", inner_bytes)
    return outer_path, {
        "inner_sha256": hashlib.sha256(inner_bytes).hexdigest(),
        "outer_sha256": sha256_file(outer_path),
        "marker_in_temp_only": True,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="DshMobile nested .app sanitization gate wrapper (offline)")
    parser.add_argument("app", help="Harmony .app ZIP")
    parser.add_argument("--release-hap", action="append", default=[], help="optional independent release HAP (repeatable)")
    parser.add_argument("--json-out", default="release_app_nested_gate.json", help="aggregate JSON output path")
    parser.add_argument("--deny-term", action="append", default=[], help="extra literal deny term (repeatable)")
    args = parser.parse_args()

    app = Path(args.app).resolve()
    out_path = Path(args.json_out).resolve()
    release_haps = [Path(p).resolve() for p in args.release_hap]
    if not GATE.is_file():
        print(f"[nested-gate] ERROR: existing gate not found", file=sys.stderr)
        return 2
    if not app.is_file() or not zipfile.is_zipfile(app):
        print(f"[nested-gate] ERROR: app is not a readable ZIP", file=sys.stderr)
        return 2
    for hp in release_haps:
        if not hp.is_file() or not zipfile.is_zipfile(hp):
            print(f"[nested-gate] ERROR: release HAP is not a readable ZIP", file=sys.stderr)
            return 2
    out_path.parent.mkdir(parents=True, exist_ok=True)
    stem = out_path.with_suffix("")
    default_terms, local_terms = collect_default_terms()
    deny_terms = sorted(set(default_terms) | set(args.deny_term))
    # Record effective deny terms but mask actual local username values (internal tool hygiene).
    shown_terms = masked_term_list(deny_terms, local_terms)

    aggregate: dict = {
        "tool": "tools/release_app_nested_gate.py",
        "forbid_sourcemaps": True,
        "deny_terms_effective": shown_terms,
        "deny_terms_default": masked_term_list(default_terms, local_terms),
        "local_user_terms_applied_count": len(local_terms),
        "app": {"path": redact_path(app), "bytes": app.stat().st_size, "sha256": sha256_file(app)},
        "inner_haps": [],
        "release_haps": [],
        "positive_control": {},
        "all_clean": False,
        "exit_code": 1,
    }

    work = Path(tempfile.mkdtemp(prefix="dshmobile-nested-gate-"))
    cleanup_ok = False
    ctrl_ok = False
    try:
        aggregate["app"]["top"] = run_gate(app, stem.with_name(stem.name + "-app-top.json"), deny_terms)
        aggregate["app"]["top_structure_valid"] = gate_clean(aggregate["app"]["top"])
        nested = read_nested_haps(app, work)
        if not nested:
            aggregate["inner_hap_error"] = "no .hap entry found in .app"
        for idx, item in enumerate(nested):
            label = Path(item["entry"]).name.replace("/", "_")
            gate_json = stem.with_name(f"{stem.name}-inner-{idx}-{label}.json")
            rec = {k: v for k, v in item.items() if k not in ("temp_path",)}
            if item.get("temp_path") and Path(item["temp_path"]).is_file():
                rec["gate"] = run_gate(item["temp_path"], gate_json, deny_terms)
            else:
                rec["gate"] = {"gate_exit_code": None, "total_hits": None, "entries_scanned": 0, "json_error": "no_structured_hap"}
            aggregate["inner_haps"].append(rec)
        for idx, hp in enumerate(release_haps):
            gate_json = stem.with_name(f"{stem.name}-release-{idx}-{hp.name}.json")
            valid, errs, count = validate_hap(hp)
            aggregate["release_haps"].append({
                "path": redact_path(hp),
                "bytes": hp.stat().st_size,
                "sha256": sha256_file(hp),
                "structure_valid": valid,
                "structure_errors": errs,
                "entries": count,
                "gate": run_gate(hp, gate_json, deny_terms),
            })

        # Positive control: synthetic nested HAP must be structurally valid and hit >0 (exit 1).
        ctrl_app, ctrl_meta = make_positive_control(work)
        ctrl_top = run_gate(ctrl_app, stem.with_name(stem.name + "-control-app-top.json"), deny_terms + [CONTROL_MARKER])
        ctrl_nested = read_nested_haps(ctrl_app, work / "control-extract")
        if ctrl_nested and ctrl_nested[0].get("temp_path") and Path(ctrl_nested[0]["temp_path"]).is_file():
            ctrl_inner_summary = run_gate(ctrl_nested[0]["temp_path"], stem.with_name(stem.name + "-control-inner.json"), deny_terms + [CONTROL_MARKER])
        else:
            ctrl_inner_summary = {"gate_exit_code": None, "total_hits": 0, "entries_scanned": 0, "json_error": "control_no_structured_hap"}
        ctrl_valid = bool(ctrl_nested and ctrl_nested[0].get("structure_valid"))
        ctrl_ok = ctrl_valid and (ctrl_inner_summary.get("total_hits", 0) or 0) > 0 and ctrl_inner_summary.get("gate_exit_code") == 1
        aggregate["positive_control"] = {
            "status": "PASS" if ctrl_ok else "FAIL",
            "app_top_total_hits": ctrl_top.get("total_hits"),
            "inner_total_hits": ctrl_inner_summary.get("total_hits"),
            "inner_entries_scanned": ctrl_inner_summary.get("entries_scanned"),
            "inner_gate_exit_code": ctrl_inner_summary.get("gate_exit_code"),
            "inner_structure_valid": ctrl_valid,
            "fixture": ctrl_meta,
            "note": "synthetic marker accepted only by inner gate; marker/fixture never in release tree",
        }

        all_clean = (
            gate_clean(aggregate["app"]["top"])
            and bool(aggregate["inner_haps"])
            and all(
                rec.get("structure_valid") is True and gate_clean(rec.get("gate", {}))
                for rec in aggregate["inner_haps"]
            )
            and all(
                rec.get("structure_valid") is True and gate_clean(rec.get("gate", {}))
                for rec in aggregate["release_haps"]
            )
        )
        aggregate["all_clean"] = all_clean
    except Exception as exc:  # noqa: BLE001
        aggregate["error"] = f"{type(exc).__name__}: {exc}"
        aggregate["exit_code"] = 2
        print(f"[nested-gate] ERROR: {aggregate['error']}", file=sys.stderr)
    finally:
        shutil.rmtree(work, ignore_errors=True)
        cleanup_ok = not work.exists()

    # Verify cleanup AFTER rmtree and record the observed result.
    aggregate["positive_control"]["fixture_cleaned"] = cleanup_ok
    if aggregate.get("exit_code") != 2:
        all_ok = aggregate.get("all_clean") is True and ctrl_ok and cleanup_ok
        aggregate["exit_code"] = 0 if all_ok else 1
    out_path.write_text(json.dumps(aggregate, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    top = aggregate.get("app", {}).get("top", {})
    print(f"[nested-gate] app top: hits={top.get('total_hits')} entries={top.get('entries_scanned')} exit={top.get('gate_exit_code')}")
    for item in aggregate.get("inner_haps", []):
        g = item.get("gate", {})
        print(f"[nested-gate] inner {item.get('entry')}: valid={item.get('structure_valid')} entries={g.get('entries_scanned')} hits={g.get('total_hits')} exit={g.get('gate_exit_code')} sha={str(item.get('sha256'))[:8]}")
    for item in aggregate.get("release_haps", []):
        g = item.get("gate", {})
        print(f"[nested-gate] release {Path(item['path']).name}: valid={item.get('structure_valid')} entries={g.get('entries_scanned')} hits={g.get('total_hits')} exit={g.get('gate_exit_code')}")
    pc = aggregate.get("positive_control", {})
    print(f"[nested-gate] positive-control: {pc.get('status')} inner_hits={pc.get('inner_total_hits')} inner_entries={pc.get('inner_entries_scanned')} fixture_cleaned={pc.get('fixture_cleaned')}")
    print(f"[nested-gate] all_clean={aggregate.get('all_clean')} result={'PASS' if aggregate.get('exit_code') == 0 else 'FAIL'} json={redact_path(out_path)}")
    if aggregate.get("exit_code") == 0:
        return 0
    print("[nested-gate] FAIL: see aggregate/individual gate JSON for masked details", file=sys.stderr)
    return int(aggregate.get("exit_code", 1))


if __name__ == "__main__":
    sys.exit(main())
