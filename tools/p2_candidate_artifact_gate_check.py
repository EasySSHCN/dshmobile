#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Verify that the candidate freeze manifest references the same release payload
that was actually extracted and gate-scanned, and that the rejected old core
package name is absent.

Checks (fail-closed, exit 0 only when everything passes):
  1. candidate classification.releasePayload == artifact-sanitized entries ==
     scope releasePayload files (no r2 hardcode / no overlap with internal-only);
  2. each referenced tarball exists with matching bytes/sha256;
  3. extract each tarball, run release_sanitize_gate.py on the extracted package
     (and on a bundled @dsh-shot/gw-p2-core when present); all exits must be 0;
  4. the set of tarballs actually gate-scanned == candidate referenced set;
  5. literal '@dsh-shot/dshmobile-gateway-core' occurrences == 0 in extracted
     payload files and in the candidate manifest text.
"""
import argparse
import hashlib
import json
import pathlib
import subprocess
import sys
import tarfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
OLD_CORE = '@dsh-shot/dshmobile-gateway-core'
OLD_CORE_CORE = '@dsh-shot/gw-p2-core'
TEXT_SUFFIXES = {'.md', '.json', '.js', '.mjs', '.cjs', '.ts', '.txt', '.yml', '.yaml', '.ps1', '.d.ts'}


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def load_json(path: pathlib.Path):
    return json.loads(path.read_text(encoding='utf-8'))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--manifest', required=True)
    ap.add_argument('--scope', default='tools/p2_release_scope.json')
    ap.add_argument('--gate', default='tools/release_sanitize_gate.py')
    ap.add_argument('--work-dir', required=True)
    ap.add_argument('--out', required=True)
    args = ap.parse_args()

    manifest_path = (ROOT / args.manifest).resolve()
    scope_path = (ROOT / args.scope).resolve()
    gate_path = (ROOT / args.gate).resolve()
    work_dir = (ROOT / args.work_dir).resolve()
    out_path = (ROOT / args.out).resolve()

    m = load_json(manifest_path)
    scope = load_json(scope_path)
    scope_files = []
    for block in scope.get('releasePayload', []) or []:
        for f in (block or {}).get('files', []) or []:
            if f not in scope_files:
                scope_files.append(f)
    artifact_entries = [e for e in m['files'] if e.get('category') == 'artifact-sanitized']
    payload_artifact_paths = sorted(e['path'] for e in artifact_entries)
    classification_payload = sorted(m.get('classification', {}).get('releasePayload', []))
    release_entries = sorted(e['path'] for e in m['files'] if e.get('visibility') == 'release-payload')
    checks = {
        'candidateRefsEqualArtifactEntries': payload_artifact_paths == sorted(e['path'] for e in artifact_entries),
        'candidateRefsEqualScopePayload': sorted(scope_files) == payload_artifact_paths,
        'classificationReleasePayloadEqualEntries': classification_payload == payload_artifact_paths,
        'visibilityReleasePayloadEqualEntries': release_entries == payload_artifact_paths,
        'noArtifactVisibilityNonPayload': all(e.get('visibility') != 'release-payload' or e.get('category') == 'artifact-sanitized' for e in m['files']),
    }
    errors = [k for k, v in checks.items() if not v]
    if errors:
        out = {'ok': False, 'checks': checks, 'errors': errors}
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(out, ensure_ascii=False, indent=2) + '\n', encoding='utf-8', newline='\n')
        print(json.dumps(out, ensure_ascii=False))
        return 1

    work_dir.mkdir(parents=True, exist_ok=True)
    scanned = []
    all_exit_zero = True
    old_core_hits = []
    for entry in artifact_entries:
        rel = entry['path']
        p = (ROOT / rel).resolve()
        if not p.is_file():
            raise SystemExit(f'missing candidate artifact: {rel}')
        size_ok = p.stat().st_size == entry['size']
        sha_ok = sha256_file(p) == entry['sha256']
        if not (size_ok and sha_ok):
            raise SystemExit(f'candidate artifact bytes/sha mismatch: {rel}')
        ex = work_dir / (p.name + '-extracted')
        if ex.exists():
            for child in sorted(ex.rglob('*'), reverse=True):
                if child.is_file() or child.is_symlink():
                    child.unlink()
                elif child.is_dir():
                    child.rmdir()
        ex.mkdir(parents=True, exist_ok=True)
        with tarfile.open(p, 'r:gz') as tf:
            tf.extractall(ex, filter='data')
        pkg = ex / 'package'
        targets = [('package', pkg)]
        bundled = pkg / 'node_modules' / '@dsh-shot' / 'gw-p2-core'
        if bundled.is_dir():
            targets.append(('bundled:@dsh-shot/gw-p2-core', bundled))
        for label, target in targets:
            if not target.is_dir():
                raise SystemExit(f'extracted target missing: {target}')
            gj = work_dir / (p.name + '--' + label.replace(':', '_').replace('/', '_') + '.gate.json')
            cmd = [sys.executable, str(gate_path), str(target), '--forbid-sourcemaps', '--scope-config', str(scope_path), '--json-out', str(gj)]
            proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True)
            if not gj.is_file():
                raise SystemExit(f'gate json missing for {rel}/{label}: rc={proc.returncode} {proc.stderr[:300]}')
            g = load_json(gj)
            ok = proc.returncode == 0 and g.get('total_hits', 1) == 0
            all_exit_zero = all_exit_zero and ok
            scanned.append({
                'sourceTarball': rel,
                'target': label,
                'extractedPath': str(target.relative_to(ROOT)).replace('\\', '/'),
                'gateExit': proc.returncode,
                'gateHits': g.get('total_hits'),
                'allowlistedDenyMatches': g.get('allowlisted_deny_matches', {}),
                'classHits': g.get('class_hits', {}),
                'ok': ok,
            })
            # old rejected core package name scan over text files
            for fp in sorted(target.rglob('*')):
                if not fp.is_file():
                    continue
                if fp.suffix.lower() not in TEXT_SUFFIXES and fp.name not in ('package.json', 'LICENSE'):
                    continue
                try:
                    t = fp.read_text(encoding='utf-8-sig', errors='ignore')
                except Exception:
                    continue
                n = t.count(OLD_CORE)
                if n:
                    old_core_hits.append({'file': str(fp.relative_to(ROOT)).replace('\\', '/'), 'count': n})

    scanned_sources = sorted({s['sourceTarball'] for s in scanned})
    manifest_text = manifest_path.read_text(encoding='utf-8')
    old_core_in_manifest = manifest_text.count(OLD_CORE)
    checks['scannedSourcesEqualCandidateRefs'] = scanned_sources == payload_artifact_paths
    checks['allGateExitZero'] = bool(all_exit_zero)
    checks['oldCoreNameOccurrencesZero'] = (len(old_core_hits) == 0 and old_core_in_manifest == 0)
    out = {
        'ok': all(checks.values()),
        'generatedAt': __import__('datetime').datetime.now().astimezone().isoformat(timespec='seconds'),
        'candidateManifest': str(manifest_path.relative_to(ROOT)).replace('\\', '/'),
        'candidateManifestSha256': sha256_file(manifest_path),
        'scopeConfig': str(scope_path.relative_to(ROOT)).replace('\\', '/'),
        'scopeConfigSha256': sha256_file(scope_path),
        'releasePayload': [{'path': e['path'], 'bytes': e['size'], 'sha256': e['sha256']} for e in artifact_entries],
        'scannedObjects': scanned,
        'checks': checks,
        'oldCoreName': OLD_CORE,
        'oldCoreNameHitsInExtractedPayload': old_core_hits,
        'oldCoreNameHitsInCandidateManifest': old_core_in_manifest,
        'newCoreName': OLD_CORE_CORE,
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(out, ensure_ascii=False, indent=2) + '\n', encoding='utf-8', newline='\n')
    print(json.dumps({'ok': out['ok'], 'checks': checks, 'scanned': len(scanned), 'oldCoreHits': len(old_core_hits)}, ensure_ascii=False))
    return 0 if out['ok'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
