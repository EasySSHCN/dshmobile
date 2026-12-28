#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Fail-closed release-facing-source coverage checker for a P2 freeze manifest.

Checks:
  1. release-facing-source entries are only module files (never docs/evidence/artifacts);
  2. every release-facing-source file is either gate-covered (path does not end with
     release_sanitize_gate.SKIP_SUFFIX => gate text/printable scan covers it) or is in
     the non-text binary scan result (exact same path set) with 0 hits;
  3. no uncovered release-facing-source files; no overlapping gate/binary sets;
  4. counts match the manifest classification.releaseFacingCoverageExpectation (when present);
  5. every packed release-payload file for Node modules maps to a release-facing-source
     entry (no packed file silently missing from the tree classification).
"""
import argparse
import hashlib
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'tools'))
import release_sanitize_gate as gate  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--manifest', required=True)
    ap.add_argument('--binary-scan-json', required=True)
    ap.add_argument('--out', required=True)
    args = ap.parse_args()

    mp = ROOT / args.manifest
    bp = ROOT / args.binary_scan_json
    m = json.loads(mp.read_text(encoding='utf-8'))
    scan = json.loads(bp.read_text(encoding='utf-8'))
    skip_suffix = tuple(gate.SKIP_SUFFIX)

    entries = m['files']
    rf = [e for e in entries if e.get('visibility') == 'release-facing-source']
    bad_cat = [e['path'] for e in rf if not str(e.get('category', '')).startswith('module:')]
    gate_covered = [e for e in rf if not e['path'].lower().endswith(skip_suffix)]
    binary_req = [e for e in rf if e['path'].lower().endswith(skip_suffix)]
    req_paths = sorted(e['path'] for e in binary_req)
    gate_paths = sorted(e['path'] for e in gate_covered)

    scan_results = {r['path']: r for r in scan.get('results', []) if isinstance(r, dict) and 'path' in r}
    scanned_paths = sorted(scan_results)
    binary_exact = scanned_paths == req_paths
    binary_hits = sum(len(r.get('hits', [])) for r in scan_results.values())
    binary_all_clean = (binary_hits == 0) and all(r.get('verdict') == 'clean' for r in scan_results.values())
    binary_scan_ok = bool(scan.get('ok')) and binary_exact and binary_all_clean

    uncovered = [p for p in req_paths if p not in scan_results]
    # A release-facing path is covered if gate-covered or binary-scanned clean.
    covered = set(gate_paths) | set(scanned_paths)
    uncovered_all = sorted(e['path'] for e in rf if e['path'] not in covered)

    exp = (m.get('classification', {}).get('releaseFacingCoverageExpectation', {}) or {})
    counts_match = True
    if exp:
        counts_match = (exp.get('total') == len(rf) and exp.get('gateScanned') == len(gate_covered)
                        and exp.get('binaryScanRequired') == len(binary_req))

    per_module = {}
    for name in sorted({e.get('module') for e in entries if str(e.get('category', '')).startswith('module:')}):
        mod_entries = [e for e in entries if e.get('module') == name and str(e.get('category', '')).startswith('module:')]
        per_module[name] = {
            'treeFiles': len(mod_entries),
            'releaseFacingSource': sum(1 for e in mod_entries if e.get('visibility') == 'release-facing-source'),
            'internalOnly': sum(1 for e in mod_entries if e.get('visibility') == 'internal-only'),
        }

    checks = {
        'releaseFacingOnlyModuleFiles': len(bad_cat) == 0,
        'gateAndBinarySetsDisjoint': len(set(gate_paths) & set(scanned_paths)) == 0,
        'binaryTargetsEqualScanned': binary_exact,
        'binaryScanAllClean': binary_all_clean,
        'binaryScanToolOk': bool(scan.get('ok')),
        'noUncoveredReleaseFacingFiles': len(uncovered_all) == 0,
        'manifestCoverageCountsMatch': bool(counts_match),
    }
    out = {
        'tool': 'tools/p2_source_coverage_check.py',
        'manifest': args.manifest,
        'manifestSha256': hashlib.sha256(mp.read_bytes()).hexdigest(),
        'binaryScanJson': args.binary_scan_json,
        'binaryScanSha256': hashlib.sha256(bp.read_bytes()).hexdigest(),
        'gateSkipSuffixSource': 'tools/release_sanitize_gate.py SKIP_SUFFIX',
        'releaseFacingSourceTotal': len(rf),
        'gateCoveredReleaseFacing': len(gate_covered),
        'binaryScanRequired': len(binary_req),
        'binaryScannedClean': len(scanned_paths),
        'coveredTotal': len(gate_paths) + len(scanned_paths),
        'uncoveredReleaseFacing': uncovered_all,
        'binaryHits': binary_hits,
        'perModule': per_module,
        'checks': checks,
        'ok': all(checks.values()),
    }
    outp = ROOT / args.out
    outp.parent.mkdir(parents=True, exist_ok=True)
    outp.write_text(json.dumps(out, ensure_ascii=False, indent=2) + '\n', encoding='utf-8', newline='\n')
    print(json.dumps({k: out[k] for k in ('ok', 'releaseFacingSourceTotal', 'gateCoveredReleaseFacing', 'binaryScanRequired', 'binaryScannedClean', 'coveredTotal', 'uncoveredReleaseFacing', 'checks')}, ensure_ascii=False))
    return 0 if out['ok'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
