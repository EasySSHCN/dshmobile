#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Append-only freeze manifest generator for the P2 formal product integration.

- Old prototype freeze manifest (docs/0.4.0-GW-P2-FREEZE-MANIFEST.json) is
  verified read-only as a baseline; this tool never writes or edits it.
- New manifest covers the isolated integration trees (gateway / bridge /
  host-plugin / Android P2 / Harmony P2), sanitized candidate artifacts,
  integration docs and evidence.
- Default mode refuses to run while any required module tree is missing
  (unless --allow-incomplete). --dry-run never writes the official manifest;
  it may write a report to a caller-supplied evidence path.

Usage:
  python tools/p2_integration_freeze_manifest.py --dry-run \
      --out evidence/p2-integration-20261226/assembly-sanitize-20261226/freeze-dry-run.json \
      --md-out evidence/p2-integration-20261226/assembly-sanitize-20261226/freeze-dry-run.md
  python tools/p2_integration_freeze_manifest.py \
      --out docs/0.4.0-GW-P2-INTEGRATION-FREEZE-MANIFEST-20261226-pre-wiring.json \
      --md-out docs/0.4.0-GW-P2-INTEGRATION-FREEZE-MANIFEST-20261226-pre-wiring.md
"""
import argparse
import datetime as _dt
import fnmatch
import hashlib
import json
import pathlib
import sys
import tarfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
OLD_MANIFEST = 'docs/0.4.0-GW-P2-FREEZE-MANIFEST.json'
OLD_MANIFEST_MD = 'docs/0.4.0-GW-P2-FREEZE-MANIFEST.md'
NEW_MANIFEST_DEFAULT = 'docs/0.4.0-GW-P2-INTEGRATION-FREEZE-MANIFEST-20261226-pre-wiring.json'
NEW_MANIFEST_MD_DEFAULT = 'docs/0.4.0-GW-P2-INTEGRATION-FREEZE-MANIFEST-20261226-pre-wiring.md'
CANDIDATE_MANIFEST_DEFAULT = 'docs/0.4.0-GW-P2-INTEGRATION-FREEZE-MANIFEST-20261226-candidate.json'
CANDIDATE_MANIFEST_MD_DEFAULT = 'docs/0.4.0-GW-P2-INTEGRATION-FREEZE-MANIFEST-20261226-candidate.md'
EXPECTED_OLD_ROLLUP = '3d42c1cd0731d48f4d045d00e7e1b4130ae8f67e2ed18e4b32e155610766cfc7'
PRIOR_BACKSLASH_STYLE_OLD_ROLLUP = '416902e4fc870eec613723809cacdc6c408be6ed15753a0d6eb34d925ddeaa95'

MODULE_ROOTS = [
    ('gateway', 'p2-integration-20261226/gateway'),
    ('bridge', 'p2-integration-20261226/bridge'),
    ('host-plugin', 'p2-integration-20261226/host-plugin'),
    ('android', 'apps/android-p2-20261226'),
    ('harmony', 'apps/harmony-p2-20261226'),
]
# Rework 2026-12-26 (lanpin-review candidate review blocked): artifacts are NOT
# hardcoded here. Release payload files are read from tools/p2_release_scope.json
# (releasePayload[].files for npm-tarballs). This prevents the manifest from
# pointing at a superseded artifact directory while scope points elsewhere.
SCOPE_FILE = 'tools/p2_release_scope.json'
DOC_FILES = [
    'docs/0.4.0-正式产品集成计划-20261226.md',
    'docs/0.4.0-正式候选构建计划-20261226.md',
    'docs/0.4.0-脱敏自检报告-预审-20261226.md',
    'docs/0.4.0-产品标识例外待批清单-20261226.md',
    'docs/0.4.0-P2通道类与inner-schema设计-20261226.md',
    'docs/0.4.0-P2-Android客户端接线实现-20261226.md',
    'docs/0.4.0-P2-Harmony客户端接线实现-20261226.md',
    'docs/0.4.0-客户端两树脱敏清理-20261226.md',
    'docs/独立复核-P2通道类与inner-schema设计-20261226.md',
    'docs/0.4.0-P2-Harmony-ArkTS编译错误修复-20261226.md',
    'docs/0.4.0-P2候选包构建FAIL回执-20261226.md',
    'docs/0.4.0-P2-Android测试夹具脱敏清理-20261226.md',
    'docs/0.4.0-P2-裸DshMobile命中修复-20261226.md',
]
EVIDENCE_DIRS = [
    'evidence/p2-integration-20261226/gateway',
    'evidence/p2-integration-20261226/bridge',
    'evidence/p2-integration-20261226/host-plugin',
    'evidence/p2-integration-20261226/clients',
    'evidence/p2-integration-20261226/assembly-sanitize-20261226',
    'evidence/p2-integration-20261226/dshmobile-cleanup-20261226',
    'evidence/p2-integration-20261226/desense-precheck-r2-20261226',
    'evidence/p2-integration-20261226/channel-design',
    'evidence/p2-integration-20261226/desense-precheck-r3-20261226',
    'evidence/p2-integration-20261226/desense-precheck-r4-android-20261226',
    'evidence/p2-integration-20261226/ota-fixture-resign-20261226',
    'evidence/p2-integration-20261226/ota-fixture-resign-android-20261226',
    'evidence/p2-integration-20261226/android-wire-20261226',
    'evidence/p2-integration-20261226/harmony-wire-20261226',
    'evidence/p2-integration-20261226/host-plugin-u2-20261226',
    'evidence/p2-integration-20261226/desense-clean-20261226',
    'evidence/p2-integration-20261226/desense-precheck-20261226',
    'evidence/p2-integration-20261226/desense-precheck-r5-final-20261226',
    'evidence/p2-integration-20261226/p2-arkts-fix-20261226',
    'evidence/p2-integration-20261226/p2-desense-clean-test-tokens-20261226',
    'evidence/p2-integration-20261226/p2-desense-clean-bare-token-20261226',
]
EXCLUDE_DIR_NAMES = {
    'node_modules', 'test-dist', '.git', '.gradle', '.kotlin', '.hvigor', '.idea',
    '.test-cache', 'build', '__pycache__', '.cache',
}
EXCLUDE_DIR_PREFIXES = ('extract-', 'pack-tmp-')
EXCLUDE_DIR_SUFFIXES = ('-extracted', '-tgz-extracted')
EXCLUDE_FILE_NAMES = {'.DS_Store'}
VERSIONS = {
    'gateway': '0.4.0-gw-p2',
    'bridge': '0.2.0-gw-p2',
    'hostPlugin': '0.4.0-gw-p2',
    'android': '0.4.0/vc14',
    'harmony': '0.4.0/vc20',
    'oldPrototypeFreeze': '0.4.0-gw-p2-staging.1 (read-only baseline)',
}


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def excluded_dir(name: str) -> bool:
    if name in EXCLUDE_DIR_NAMES:
        return True
    if name.startswith(EXCLUDE_DIR_PREFIXES):
        return True
    if name.endswith(EXCLUDE_DIR_SUFFIXES):
        return True
    return False


def walk_files(rel_root: str):
    base = ROOT / rel_root
    if base.is_file():
        yield rel_root
        return
    if not base.is_dir():
        return
    for path in sorted(base.rglob('*')):
        if not path.is_file():
            continue
        parts = path.relative_to(base).parts
        if any(excluded_dir(part) for part in parts[:-1]):
            continue
        if path.name in EXCLUDE_FILE_NAMES or path.suffix.lower() == '.pyc':
            continue
        yield path.relative_to(ROOT).as_posix()


def rollup(entries, with_size=False):
    lines = []
    for e in sorted(entries, key=lambda x: x['path']):
        if with_size:
            lines.append(f"{e['path']}\t{e['size']}\t{e['sha256']}\n")
        else:
            lines.append(f"{e['path']}\t{e['sha256']}\n")
    return hashlib.sha256(''.join(lines).encode('utf-8')).hexdigest()


def verify_old_baseline():
    path = ROOT / OLD_MANIFEST
    data = json.loads(path.read_text(encoding='utf-8'))
    rows = []
    mismatches = 0
    for item in data['files']:
        p = ROOT / item['path']
        if not p.is_file():
            rows.append({'path': item['path'], 'exists': False, 'match': False})
            mismatches += 1
            continue
        size = p.stat().st_size
        digest = sha256_file(p)
        match = size == int(item['size']) and digest.lower() == item['sha256'].lower()
        if not match:
            mismatches += 1
        rows.append({'path': item['path'], 'size': size, 'sha256': digest, 'match': match})
    r = rollup([{'path': r['path'], 'sha256': r.get('sha256', '')} for r in rows])
    return {
        'manifest': OLD_MANIFEST,
        'manifestSha256': sha256_file(path),
        'manifestMdSha256': sha256_file(ROOT / OLD_MANIFEST_MD) if (ROOT / OLD_MANIFEST_MD).is_file() else None,
        'files': len(rows),
        'mismatches': mismatches,
        'matched': len(rows) - mismatches,
        'rollupSha256': r,
        'rollupPathStyle': 'posix: sha256 over sorted "path\\tsha256\\n" lines',
        'priorBackslashStyleRollupSha256': PRIOR_BACKSLASH_STYLE_OLD_ROLLUP,
        'expectedRollupSha256': EXPECTED_OLD_ROLLUP,
        'rollupMatchesExpected': r == EXPECTED_OLD_ROLLUP,
        'unchanged': mismatches == 0,
    }


def build_manifest(dry_run: bool, allow_incomplete: bool, stage: str = 'pre-wiring'):
    old = verify_old_baseline()
    entries = []
    missing = []
    groups = {}
    scope_path = ROOT / SCOPE_FILE
    scope = json.loads(scope_path.read_text(encoding='utf-8')) if scope_path.is_file() else None
    # Use the same gate skip-suffix list for release-facing coverage arithmetic.
    sys.path.insert(0, str(ROOT / 'tools'))
    import release_sanitize_gate as _gate
    gate_skip_suffix = tuple(_gate.SKIP_SUFFIX)

    def _tar_members(tarball_rel, prefix=None, exclude_prefixes=()):
        out = set()
        tpath = ROOT / tarball_rel
        if not tpath.is_file():
            raise SystemExit(f'refuse: release payload tarball missing for source classification: {tarball_rel}')
        with tarfile.open(tpath, 'r:gz') as tf:
            for m in tf.getmembers():
                if not m.isfile():
                    continue
                n = m.name
                if n.startswith('package/'):
                    n = n[len('package/'):]
                if any(n.startswith(p) for p in exclude_prefixes):
                    continue
                if prefix is not None:
                    if not n.startswith(prefix):
                        continue
                    n = n[len(prefix):]
                out.add(n)
        return out

    scope_src = {e['module']: e for e in (scope or {}).get('releaseFacingSource', []) or [] if isinstance(e, dict) and e.get('module')}
    client_src = {e['module']: e for e in (scope or {}).get('clientSourceTrees', []) or [] if isinstance(e, dict) and e.get('module')}
    module_packed = {}
    for mod, spec in scope_src.items():
        packed = set()
        for tb in spec.get('artifactTarballs', []) or []:
            packed |= _tar_members(tb, exclude_prefixes=tuple(spec.get('excludePrefixes', []) or []))
        for b in spec.get('bundledFrom', []) or []:
            packed |= _tar_members(b['tarball'], prefix=b.get('prefix', ''))
        module_packed[mod] = packed

    # module trees: visibility comes ONLY from scope rules (Node: exact packed
    # files; client trees: internalOnlyPatterns -> internal-only, else release-facing)
    for name, rel in MODULE_ROOTS:
        if not (ROOT / rel).is_dir():
            missing.append(rel)
            continue
        count = 0
        seen_sub = set()
        for f in walk_files(rel):
            sub = f[len(rel) + 1:] if f.startswith(rel + '/') else f
            seen_sub.add(sub)
            if name in client_src:
                pats = client_src[name].get('internalOnlyPatterns', []) or []
                vis = 'internal-only' if any(fnmatch.fnmatch(sub, pat) for pat in pats) else 'release-facing-source'
            elif name in module_packed:
                vis = 'release-facing-source' if sub in module_packed[name] else 'internal-only'
            else:
                raise SystemExit(f'refuse: module {name} has no release-facing classification rule in {SCOPE_FILE} (fail-closed)')
            p = ROOT / f
            entries.append({'path': f, 'size': p.stat().st_size, 'sha256': sha256_file(p), 'category': f'module:{name}', 'module': name, 'visibility': vis})
            count += 1
        if name in module_packed:
            absent = sorted(module_packed[name] - seen_sub)
            if absent:
                raise SystemExit(f'refuse: packed release payload files missing from module tree {name}: {absent[:10]} (fail-closed)')
        groups[f'module:{name}'] = count
    # artifacts: release payload files come ONLY from the scope config
    payload_files = []
    if scope is not None:
        for block in scope.get('releasePayload', []) or []:
            if not isinstance(block, dict):
                continue
            for f in block.get('files', []) or []:
                if f not in payload_files:
                    payload_files.append(f)
    if not payload_files:
        raise SystemExit('refuse: tools/p2_release_scope.json has no releasePayload files (fail-closed)')
    # fail-closed overlap check: a release payload path must NOT be covered by
    # any internalOnlyExcluded path prefix.
    excluded_prefixes = []
    for item in (scope or {}).get('internalOnlyExcluded', []) or []:
        root = (item or {}).get('root', '') if isinstance(item, dict) else ''
        if isinstance(root, str) and root.startswith(('docs/', 'evidence/', 'p2-integration-20261226/', 'apps/', 'tools/')):
            excluded_prefixes.append(root.split('/**')[0].rstrip('/'))
    for f in payload_files:
        for pref in excluded_prefixes:
            if f == pref or f.startswith(pref + '/'):
                raise SystemExit(f'refuse: release payload overlaps internalOnlyExcluded: {f} vs {pref}')
    for f in payload_files:
        p = ROOT / f
        if not p.is_file():
            missing.append(f)
            continue
        entries.append({'path': f, 'size': p.stat().st_size, 'sha256': sha256_file(p), 'category': 'artifact-sanitized', 'module': 'artifact'})
        groups['artifact-sanitized'] = groups.get('artifact-sanitized', 0) + 1
    # docs
    for rel in DOC_FILES:
        p = ROOT / rel
        if p.is_file():
            entries.append({'path': rel, 'size': p.stat().st_size, 'sha256': sha256_file(p), 'category': 'doc', 'module': 'doc'})
            groups['doc'] = groups.get('doc', 0) + 1
        else:
            missing.append(rel)
    # evidence
    for rel in EVIDENCE_DIRS:
        if not (ROOT / rel).is_dir():
            missing.append(rel)
            continue
        for f in walk_files(rel):
            p = ROOT / f
            entries.append({'path': f, 'size': p.stat().st_size, 'sha256': sha256_file(p), 'category': 'evidence', 'module': 'evidence'})
            groups['evidence'] = groups.get('evidence', 0) + 1
    categories = {}
    for cat in sorted({e['category'] for e in entries}):
        subset = [e for e in entries if e['category'] == cat]
        categories[cat] = {
            'files': len(subset),
            'bytes': sum(e['size'] for e in subset),
            'rollupSha256': rollup(subset, with_size=True),
        }
    complete = len(missing) == 0
    # Self-check (prevent recurrence of r2-hardcoded candidate): the artifact
    # entries in this manifest must be exactly the scope releasePayload files
    # and each must live directly under a scope releasePayload root.
    payload_entry_paths = [e['path'] for e in entries if e['category'] == 'artifact-sanitized']
    if sorted(payload_entry_paths) != sorted(payload_files):
        raise SystemExit(f'refuse: manifest artifact paths != scope releasePayload files: {payload_entry_paths} vs {payload_files}')
    scope_roots = sorted({str(b.get('root', '')).rstrip('/') for b in (scope or {}).get('releasePayload', []) or []
                          if isinstance(b, dict) and b.get('files')})
    for f in payload_entry_paths:
        parent = str(pathlib.PurePosixPath(f).parent)
        if parent not in scope_roots:
            raise SystemExit(f'refuse: artifact {f} is not directly under a scope releasePayload root {scope_roots}')
    # Explicit visibility: release payload (npm tarballs) / release-facing source
    # (only files covered by gate or the non-text scanner) / internal-only (hashed
    # for integrity only; excluded from release findings). Module visibility was
    # already set above from scope rules; do not overwrite it here.
    for e in entries:
        if e['category'] == 'artifact-sanitized':
            e['visibility'] = 'release-payload'
        elif e['category'].startswith('module:'):
            pass
        else:
            e['visibility'] = 'internal-only'
    rf_entries = [e for e in entries if e.get('visibility') == 'release-facing-source']
    gate_covered = [e for e in rf_entries if not e['path'].lower().endswith(gate_skip_suffix)]
    binary_required = [e for e in rf_entries if e['path'].lower().endswith(gate_skip_suffix)]
    rf_counts = {f'module:{n}': sum(1 for e in entries if e['category'] == f'module:{n}' and e.get('visibility') == 'release-facing-source') for n, _ in MODULE_ROOTS}
    io_counts = {f'module:{n}': sum(1 for e in entries if e['category'] == f'module:{n}' and e.get('visibility') == 'internal-only') for n, _ in MODULE_ROOTS}
    self_checks = {
        'artifactPathsEqualToScopePayload': True,
        'scopeReleasePayloadRoots': scope_roots,
        'scopeReleasePayloadFiles': payload_files,
        'internalOnlyOverlap': False,
        'moduleVisibilityFromScopeRules': True,
        'allModuleFilesClassified': all(e.get('visibility') in ('release-facing-source', 'internal-only') for e in entries if e['category'].startswith('module:')),
        'releaseFacingSourceCoverageArithmetic': len(gate_covered) + len(binary_required) == len(rf_entries),
        'scopeHasClientSourceTrees': bool(client_src),
        'scopeHasNodePackedRules': all(n in module_packed for n, _ in MODULE_ROOTS if n not in client_src),
    }
    classification = {
        'policy': 'release desense gate applies only to release-facing surfaces; every release-facing-source file is covered by gate text/printable scan or the non-text scanner; internal-only is hashed for integrity, excluded from release findings and never packed',
        'releasePayload': [e['path'] for e in entries if e['visibility'] == 'release-payload'],
        'releasePayloadDetail': [{'path': e['path'], 'bytes': e['size'], 'sha256': e['sha256']} for e in entries if e['visibility'] == 'release-payload'],
        'releaseFacingSourceRoots': [rel for _name, rel in MODULE_ROOTS],
        'releaseFacingSourceCounts': rf_counts,
        'internalOnlySourceCounts': io_counts,
        'releaseFacingCoverageExpectation': {
            'total': len(rf_entries),
            'gateScanned': len(gate_covered),
            'binaryScanRequired': len(binary_required),
            'binaryScanTargets': [e['path'] for e in binary_required],
            'verifiedBy': 'tools/p2_source_coverage_check.py + tools/p2_nontext_source_scan.py (run after candidate generation; fail-closed)',
            'rule': 'uncovered release-facing file or binary hit => FAIL; timeout/UNVERIFIED never counts as PASS',
        },
        'internalOnlyExcluded': (scope or {}).get('internalOnlyExcluded', []),
        'internalOnlyNote': (scope or {}).get('internalOnlyNote', 'docs/evidence and unpacked/tests/dev files are internal-only'),
        'internalOnlySourceRules': {
            'node': 'files not packed into the corresponding release payload tarball(s)',
            'clientTrees': {m: s.get('internalOnlyPatterns', []) for m, s in client_src.items()},
        },
        'scopeConfig': SCOPE_FILE if scope is not None else None,
        'scopeConfigSha256': sha256_file(scope_path) if scope_path.is_file() else None,
        'scopeDrivenArtifacts': True,
        'visibilityCounts': {v: sum(1 for e in entries if e['visibility'] == v) for v in ('release-payload', 'release-facing-source', 'internal-only')},
    }
    manifest = {
        'manifestVersion': 1,
        'name': ('GW-P2 candidate integration freeze (formal candidate source + artifacts snapshot)' if stage == 'candidate'
                 else 'GW-P2 pre-wiring integration freeze (append-only beyond prototype freeze; supersedable by candidate freeze)'),
        'stage': stage,
        'supersedableBy': ('final release freeze (after candidate build + verification)' if stage == 'candidate'
                           else 'candidate freeze (after client wiring + candidate APK/HAP builds + gates)'),
        'generatedAt': _dt.datetime.now(_dt.timezone.utc).astimezone().isoformat(timespec='seconds'),
        'scopeRoot': 'DshMobile',
        'status': 'DRY_RUN' if dry_run else ('COMPLETE' if complete else 'INCOMPLETE'),
        'dryRun': dry_run,
        'versions': VERSIONS,
        'oldBaseline': old,
        'completeness': {'complete': complete, 'missing': missing},
        'selfChecks': self_checks,
        'classification': classification,
        'exclusions': {
            'dirNames': sorted(EXCLUDE_DIR_NAMES),
            'dirPrefixes': list(EXCLUDE_DIR_PREFIXES),
            'dirSuffixes': list(EXCLUDE_DIR_SUFFIXES),
            'note': 'node_modules/test-dist/build/caches + extracted tarball copies (extract-*, pack-tmp-*, *-extracted) excluded; old prototype freeze manifest not included as content, only as read-only baseline pointer',
        },
        'groups': groups,
        'totals': {'files': len(entries), 'bytes': sum(e['size'] for e in entries), 'rollupSha256': rollup(entries, with_size=True)},
        'categories': categories,
        'files': entries,
    }
    return manifest


def render_md(m):
    lines = []
    title_stage = m.get('stage', 'pre-wiring')
    lines.append(f'# GW-P2 {title_stage} 集成冻结清单（追加式；旧原型 FREEZE 只读基线）')
    lines.append('')
    lines.append(f"- 状态：**{m['status']}**；阶段：**{title_stage}**；可被 `{m.get('supersedableBy', '')}` 取代" + ('（dry-run：未生成正式 manifest）' if m['dryRun'] else ''))
    lines.append(f"- 生成时间：{m['generatedAt']}")
    lines.append(f"- 版本候选：`{json.dumps(m['versions'], ensure_ascii=False)}`")
    old = m['oldBaseline']
    lines.append(f"- 旧原型基线：`{old['manifest']}`（{old['files']} 文件；matched={old['matched']}；mismatches={old['mismatches']}；rollup=`{old['rollupSha256']}`；与预期一致={old['rollupMatchesExpected']}；未改动）")
    comp = m['completeness']
    lines.append(f"- 完整性：complete={comp['complete']}；missing={comp['missing'] if comp['missing'] else '无'}")
    cls = m.get('classification') or {}
    lines.append(f"- 可见性分类（release-payload / release-facing-source / internal-only）：{cls.get('visibilityCounts')}")
    lines.append(f"- release-facing-source 分布：{cls.get('releaseFacingSourceCounts')}；internal-only 源文件：{cls.get('internalOnlySourceCounts')}")
    lines.append(f"- release-facing 覆盖预期（gate + 非文本扫描）：{cls.get('releaseFacingCoverageExpectation')}")
    lines.append(f"- scope 配置：`{cls.get('scopeConfig')}`（sha256=`{cls.get('scopeConfigSha256')}`；release payload 仅由该文件 releasePayload 派生；internal-only 逐项清单见 `internalOnlyExcluded`）")
    lines.append(f"- 合计：{m['totals']['files']} 文件 / {m['totals']['bytes']} 字节 / rollup `{m['totals']['rollupSha256']}`")
    lines.append('')
    lines.append('## release payload（scope 派生）')
    lines.append('')
    lines.append('| 文件 | 字节 | SHA-256 |')
    lines.append('|---|---:|---|')
    for e in (cls.get('releasePayloadDetail') or []):
        lines.append(f"| `{e['path']}` | {e['bytes']} | `{e['sha256']}` |")
    lines.append('')
    lines.append('')
    lines.append('## 分类计数')
    lines.append('')
    lines.append('| category | files | bytes | rollup SHA-256 |')
    lines.append('|---|---:|---:|---|')
    for cat, info in m['categories'].items():
        lines.append(f"| `{cat}` | {info['files']} | {info['bytes']} | `{info['rollupSha256']}` |")
    lines.append('')
    lines.append('## 文件哈希（完整清单以 JSON 为准）')
    lines.append('')
    lines.append('| 文件 | 字节 | SHA-256 |')
    lines.append('|---|---:|---|')
    for e in m['files']:
        lines.append(f"| `{e['path']}` | {e['size']} | `{e['sha256']}` |")
    lines.append('')
    return '\n'.join(lines) + '\n'


def safety_check_out(path: pathlib.Path):
    resolved = path.resolve()
    forbidden = {(ROOT / OLD_MANIFEST).resolve(), (ROOT / OLD_MANIFEST_MD).resolve()}
    if resolved in forbidden:
        raise SystemExit(f'refuse: target is the read-only old prototype freeze manifest: {path}')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default=None)
    ap.add_argument('--md-out', default=None)
    ap.add_argument('--stage', choices=['pre-wiring', 'candidate'], default='pre-wiring')
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--allow-incomplete', action='store_true')
    args = ap.parse_args()

    manifest = build_manifest(args.dry_run, args.allow_incomplete, args.stage)
    if args.dry_run:
        out = pathlib.Path(args.out) if args.out else None
        md_out = pathlib.Path(args.md_out) if args.md_out else None
    else:
        default_json = CANDIDATE_MANIFEST_DEFAULT if args.stage == 'candidate' else NEW_MANIFEST_DEFAULT
        default_md = CANDIDATE_MANIFEST_MD_DEFAULT if args.stage == 'candidate' else NEW_MANIFEST_MD_DEFAULT
        out = pathlib.Path(args.out or (ROOT / default_json))
        md_out = pathlib.Path(args.md_out or (ROOT / default_md))
        if not manifest['completeness']['complete'] and not args.allow_incomplete:
            print(json.dumps({'error': 'incomplete_module_trees', 'missing': manifest['completeness']['missing']}, ensure_ascii=False))
            return 2
    if out is not None:
        safety_check_out(out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + '\n', encoding='utf-8', newline='\n')
    if md_out is not None:
        safety_check_out(md_out)
        md_out.parent.mkdir(parents=True, exist_ok=True)
        md_out.write_text(render_md(manifest), encoding='utf-8', newline='\n')
    summary = {
        'status': manifest['status'],
        'complete': manifest['completeness']['complete'],
        'missing': manifest['completeness']['missing'],
        'oldBaseline': {k: manifest['oldBaseline'][k] for k in ('files', 'matched', 'mismatches', 'rollupSha256', 'rollupMatchesExpected', 'unchanged')},
        'totals': manifest['totals'],
        'categories': manifest['categories'],
        'out': str(out) if out is not None else None,
    }
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


if __name__ == '__main__':
    sys.exit(main())
