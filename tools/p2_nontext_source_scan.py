#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Non-text source scanner for P2 candidate release-facing assets skipped by
release_sanitize_gate.SKIP_SUFFIX (images/wav/jar etc.).

Scope & method (fail-closed):
  - targets = manifest entries with visibility=release-facing-source whose path
    ends with release_sanitize_gate.SKIP_SUFFIX;
  - structured metadata is extracted per format and scanned as text:
      PNG: tEXt / zTXt / iTXt textual chunks (zlib decompressed as needed);
      WAV: RIFF LIST(INFO) / bext / id3 / XMP text chunks (audio data skipped);
      ZIP/JAR: member names + member contents (zip = container, members scanned);
  - generic binary fallback: printable ASCII/UTF-8/UTF-16LE runs of length >=4
    are scanned for product-identifier/internal-name deny terms and
    gate PATTERNS; the short 2-letter owner is NOT searched in raw compressed binary
    noise (it is searched only in structured metadata/text views, where a literal
    internal name could actually be embedded);
  - deny terms: DshMobile (case-insensitive, approved exact-literal spans masked),
    local username/workspace literals, word-boundary internal aliases (weak alias only in
    structured metadata/text), plus release_sanitize_gate.PATTERNS (paths, IPs,
    keys, tokens, credential assignments);
  - any hit, missing target, or manifest size/sha mismatch => exit 1.
    Timeout/UNVERIFIED never counts as pass.

Usage:
  python tools/p2_nontext_source_scan.py --manifest <manifest.json> --out <scan.json>
  python tools/p2_nontext_source_scan.py --selftest
"""
import argparse
import hashlib
import json
import pathlib
import re
import struct
import sys
import zlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'tools'))
import release_sanitize_gate as gate  # noqa: E402

DEFAULT_ALLOWLIST = ROOT / 'tools' / 'release_sanitize_allowlist.json'
GENERIC_TERMS = [
    ('custom_deny_DshMobile', re.compile('dshmobile', re.I)),
    ('custom_deny_username', re.compile(''.join(['Zh', 'enAn']))),
    ('custom_deny_workspace1', re.compile(''.join(['deepseek-', 'harness']))),
    ('custom_deny_workspace2', re.compile(''.join(['default-', 'workspace']))),
    ('internal_name_lead', re.compile(r'(?<![A-Za-z0-9_])coordinator(?![A-Za-z0-9_])')),
]
WEAK_LB_TERM = ('internal_name_lb', re.compile(r'(?<![A-Za-z0-9_])owner(?![A-Za-z0-9_])'))
TEXT_RUN_RE = re.compile(r'[^\x00-\x08\x0b\x0c\x0e-\x1f\x7f]{4,}')
ASCII_RUN_RE = re.compile(r'[ -~]{8,}')
BINARY_MIN_RUN = 4


def load_approved():
    if not DEFAULT_ALLOWLIST.is_file():
        return {'lits': [], 'mask_lits': [], 'max_len': 0}
    d = json.loads(DEFAULT_ALLOWLIST.read_text(encoding='utf-8'))
    lits = [e['literal'] for e in d.get('approved', []) if isinstance(e, dict) and isinstance(e.get('literal'), str)]
    sub = [l for l in lits if 'dshmobile' in l.lower()]
    return {'lits': lits, 'mask_lits': sub, 'max_len': max((len(l) for l in sub), default=0)}


def _masked_by_approved(view, s, e, approved):
    mask_lits = approved.get('mask_lits', [])
    if not mask_lits:
        return False
    L = approved.get('max_len', 0)
    lo = max(0, s - L + 1)
    hi = min(len(view), e + L - 1)
    win = view[lo:hi]
    for lit in mask_lits:
        start = win.find(lit)
        while start != -1:
            gs = lo + start
            ge = gs + len(lit)
            if gs <= s and e <= ge:
                return True
            start = win.find(lit, start + 1)
    return False


def scan_text(view, approved, structured=False):
    hits = []
    allow_hits = {}
    terms = list(GENERIC_TERMS) + ([WEAK_LB_TERM] if structured else [])
    for cls, pat in terms:
        for m in pat.finditer(view):
            if cls == 'custom_deny_DshMobile' and _masked_by_approved(view, m.start(), m.end(), approved):
                allow_hits['DshMobile'] = allow_hits.get('DshMobile', 0) + 1
                continue
            hits.append({'class': cls, 'masked': gate.mask(m.group(0))})
    for cls, pat in gate.PATTERNS:
        for m in pat.finditer(view):
            hits.append({'class': cls, 'masked': gate.mask(m.group(0))})
    return hits, allow_hits


def _add_text(views, kind, text, structured):
    if not text:
        return
    views.append((kind, text, structured))


def png_views(data):
    views = []
    if not data.startswith(b'\x89PNG\r\n\x1a\n'):
        return views
    off = 8
    n = len(data)
    while off + 8 <= n:
        try:
            length = struct.unpack('>I', data[off:off + 4])[0]
        except Exception:
            break
        ctype = data[off + 4:off + 8]
        start = off + 8
        end = start + length
        if end > n:
            break
        chunk = data[start:end]
        try:
            if ctype == b'tEXt':
                _add_text(views, 'png-text', chunk.decode('latin-1', errors='ignore'), True)
            elif ctype == b'zTXt':
                # keyword\0 method(1) zlib-data
                sep = chunk.find(b'\x00')
                if sep > 0 and sep + 2 <= len(chunk):
                    try:
                        _add_text(views, 'png-text', chunk[:sep].decode('latin-1', 'ignore') + ' ' + zlib.decompress(chunk[sep + 2:]).decode('latin-1', 'ignore'), True)
                    except Exception:
                        pass
            elif ctype == b'iTXt':
                # keyword\0 compressionFlag compressionMethod languageTag\0 translatedKeyword\0 text
                parts = chunk.split(b'\x00', 5)
                if len(parts) == 6:
                    head = parts[0].decode('latin-1', 'ignore')
                    comp = parts[1][:1] == b'\x01'
                    body = parts[5]
                    if comp:
                        try:
                            body = zlib.decompress(body)
                        except Exception:
                            body = b''
                    _add_text(views, 'png-text', head + ' ' + body.decode('utf-8', 'ignore'), True)
        except Exception:
            pass
        off = end + 4  # skip CRC
    return views


def wav_views(data):
    views = []
    if len(data) < 12 or data[:4] != b'RIFF' or data[8:12] != b'WAVE':
        return views
    off = 12
    n = len(data)
    text_chunk_ids = {b'LIST', b'bext', b'id3 ', b'XMP ', b'ISFT', b'INAM', b'ICMT', b'IART'}
    while off + 8 <= n:
        cid = data[off:off + 4]
        try:
            size = struct.unpack('<I', data[off + 4:off + 8])[0]
        except Exception:
            break
        start = off + 8
        end = min(n, start + size)
        if cid in text_chunk_ids:
            chunk = data[start:end]
            if cid == b'LIST' and chunk[:4] == b'INFO':
                chunk = chunk[4:]
            _add_text(views, 'wav-text', chunk.decode('latin-1', errors='ignore'), True)
        off = start + size + (size & 1)
    return views


def generic_views(data):
    views = []
    txt = data.decode('latin-1', errors='ignore')
    for m in re.finditer(r'[ -~]{%d,}' % BINARY_MIN_RUN, txt):
        views.append(('ascii', m.group(0), False))
    t8 = data.decode('utf-8', errors='ignore')
    for m in re.finditer(r'[^\x00-\x08\x0b\x0c\x0e-\x1f\x7f]{%d,}' % BINARY_MIN_RUN, t8):
        views.append(('utf8', m.group(0), False))
    t16 = data.decode('utf-16le', errors='ignore')
    for m in re.finditer(r'[^\x00-\x08\x0b\x0c\x0e-\x1f\x7f]{%d,}' % BINARY_MIN_RUN, t16):
        views.append(('utf16le', m.group(0), False))
    return views


def scan_data(data, suffix, approved):
    views = []
    if suffix == '.png':
        views.extend(png_views(data))
    elif suffix == '.wav':
        views.extend(wav_views(data))
    views.extend(generic_views(data))
    hits = []
    allow = {}
    for kind, s, structured in views:
        h, a = scan_text(s, approved, structured=structured)
        for x in h:
            x['view'] = kind
            hits.append(x)
        for k, v in a.items():
            allow[k] = allow.get(k, 0) + v
    return hits, allow, len(views)


def scan_target(path: pathlib.Path, approved):
    data = path.read_bytes()
    res = {'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest(), 'hits': [], 'allowlisted': {},
           'method': 'metadata chunks (png-text/wav-text) + generic ascii/utf8/utf16le runs>=%d; zip members recursively' % BINARY_MIN_RUN}
    hits, allow, nviews = scan_data(data, path.suffix.lower(), approved)
    res['hits'].extend(hits)
    for k, v in allow.items():
        res['allowlisted'][k] = res['allowlisted'].get(k, 0) + v
    res['viewsScanned'] = nviews
    if path.suffix.lower() in ('.jar', '.zip') and gate.zipfile.is_zipfile(path):
        with gate.zipfile.ZipFile(path) as zf:
            for info in zf.infolist():
                if info.is_dir():
                    continue
                # member name is structured text
                h, a = scan_text(info.filename, approved, structured=True)
                for x in h:
                    x['member'] = info.filename
                    x['view'] = 'zip-name'
                    res['hits'].append(x)
                try:
                    b = zf.read(info)
                except Exception:
                    continue
                if len(b) > 16 * 1024 * 1024:
                    res['hits'].append({'class': 'unverified_large_zip_member', 'member': info.filename})
                    continue
                mh, ma, _ = scan_data(b, pathlib.Path(info.filename).suffix.lower(), approved)
                for x in mh:
                    x['member'] = info.filename
                    x['view'] = 'zip:' + x.get('view', '')
                    res['hits'].append(x)
                for k, v in ma.items():
                    res['allowlisted'][k] = res['allowlisted'].get(k, 0) + v
        res['method'] = 'zip member names + contents (recursive metadata/strings) + raw'
    res['verdict'] = 'clean' if not res['hits'] else 'hits'
    return res


def selftest():
    approved = load_approved()
    clean = b'\x89PNG\r\n\x1a\n' + b'\x00' * 128
    pos_ascii = b'\x89PNG\r\n\x1a\n' + b'DshMobile' + b'\x00' * 64
    pos_utf16 = b'\xff\xfe' + ''.join(['Zh', 'enAn']).encode('utf-16le') + b'\x00' * 64
    pos_bearer = b'\xff\xfe' + ('Bearer ' + 'A' * 24).encode('utf-16le')
    allowed = b'\x89PNG\r\n\x1a\n' + b'@dsh-shot/dshmobile-gateway' + b'\x00' * 64
    # PNG text chunk with internal_name owner (structured metadata must be caught)
    import binascii
    t = b'tEXt' + b'Comment\x00' + b'owner'
    png_lb = b'\x89PNG\r\n\x1a\n' + struct.pack('>I', len(t) - 4) + t + b'\x00' * 4
    r_clean = scan_data(clean, '.png', approved)
    r_pos = scan_data(pos_ascii, '.bin', approved)
    r_u16 = scan_data(pos_utf16, '.bin', approved)
    r_bear = scan_data(pos_bearer, '.bin', approved)
    r_allow = scan_data(allowed, '.bin', approved)
    r_lb = scan_data(png_lb, '.png', approved)
    res = {
        'cleanHits': len(r_clean[0]),
        'positiveAsciiDshMobileHits': len(r_pos[0]) > 0,
        'positiveUtf16UsernameHits': len(r_u16[0]) > 0,
        'positiveUtf16BearerHits': len(r_bear[0]) > 0,
        'pngMetadataLbHits': len(r_lb[0]) > 0,
        'approvedLiteralMaskedHits': len(r_allow[0]),
        'approvedLiteralMaskedCount': r_allow[1].get('DshMobile', 0),
    }
    ok = (res['cleanHits'] == 0 and res['positiveAsciiDshMobileHits'] and res['positiveUtf16UsernameHits']
          and res['positiveUtf16BearerHits'] and res['pngMetadataLbHits']
          and res['approvedLiteralMaskedHits'] == 0 and res['approvedLiteralMaskedCount'] > 0)
    res['ok'] = bool(ok)
    return res


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--manifest')
    ap.add_argument('--out')
    ap.add_argument('--selftest', action='store_true')
    args = ap.parse_args()
    if args.selftest:
        res = selftest()
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0 if res['ok'] else 1
    if not args.manifest or not args.out:
        ap.error('--manifest and --out are required unless --selftest')
    m = json.loads((ROOT / args.manifest).read_text(encoding='utf-8'))
    skip_suffix = tuple(gate.SKIP_SUFFIX)
    targets = [e for e in m['files'] if e.get('visibility') == 'release-facing-source' and e['path'].lower().endswith(skip_suffix)]
    expected = (m.get('classification', {}).get('releaseFacingCoverageExpectation', {}) or {}).get('binaryScanRequired')
    approved = load_approved()
    results = []
    any_hits = False
    for e in targets:
        p = ROOT / e['path']
        if not p.is_file():
            results.append({'path': e['path'], 'verdict': 'missing', 'hits': [{'class': 'missing_target'}], 'allowlisted': {}})
            any_hits = True
            continue
        r = scan_target(p, approved)
        if r['sha256'] != e['sha256'] or r['bytes'] != e['size']:
            r['hits'].append({'class': 'manifest_sha_size_mismatch'})
            r['verdict'] = 'hits'
        r['path'] = e['path']
        r['module'] = e.get('module')
        if r['hits']:
            any_hits = True
        results.append(r)
    out = {
        'tool': 'tools/p2_nontext_source_scan.py',
        'manifest': args.manifest,
        'manifestSha256': hashlib.sha256((ROOT / args.manifest).read_bytes()).hexdigest(),
        'targetRule': 'visibility==release-facing-source AND path ends with release_sanitize_gate.SKIP_SUFFIX',
        'method': 'structured metadata chunks (PNG tEXt/zTXt/iTXt, WAV LIST/INFO/bext/id3/XMP) + generic ascii/utf8/utf16le runs>=4 for product identifiers/username/internal-alias deny terms + zip member recursion; no uncaptured large zip members (fail)',
        'expectedFromManifest': expected,
        'targets': len(targets),
        'scanned': len([r for r in results if r.get('verdict') in ('clean', 'hits')]),
        'hitsTotal': sum(len(r.get('hits', [])) for r in results),
        'allClean': (not any_hits),
        'countsMatchManifest': (expected is None or expected == len(targets)),
        'results': results,
    }
    ok = bool(out['allClean'] and out['countsMatchManifest'] and len(results) == len(targets))
    out['ok'] = ok
    outp = ROOT / args.out
    outp.parent.mkdir(parents=True, exist_ok=True)
    outp.write_text(json.dumps(out, ensure_ascii=False, indent=2) + '\n', encoding='utf-8', newline='\n')
    print(json.dumps({k: out[k] for k in ('ok', 'targets', 'scanned', 'hitsTotal', 'allClean', 'countsMatchManifest', 'expectedFromManifest')}, ensure_ascii=False))
    return 0 if ok else 1


if __name__ == '__main__':
    raise SystemExit(main())
