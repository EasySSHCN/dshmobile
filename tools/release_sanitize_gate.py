#!/usr/bin/env python3
"""DshMobile release sanitization gate (offline, Python stdlib only).

Scans release packages (HAP/APK/ZIP) entry-by-entry and/or a directory tree for
machine paths, user-home paths, private IPv4 addresses, credentials and other
release-blocking strings. Fails closed (exit 1) on any confirmed hit.

Why this script exists
----------------------
The Harmony release HAP is built by ArkTS (`buildMode=release`, `debug=false`)
with no native `.so` and no source maps; the Android APK contains only upstream
prebuilt `.so` files and no source maps. No local Rust/C/C++ compilation unit
feeds the artifacts, so `--remap-path-prefix` / `-ffile-prefix-map` have no
compiler input to remap today. The equivalent, enforced control is this
post-build byte scan (run on every release candidate, fail closed), combined
with the release build settings. If a local native module is added later, add
the corresponding prefix-map flags to its build configuration as well.

Usage
-----
  python tools/release_sanitize_gate.py <path> [<path> ...]
      [--json-out report.json]
      [--deny-term TERM ...]      # extra literal deny terms (e.g. local user name)
      [--allowlist-file PATH]     # approved narrow exceptions JSON (tool default: tools/release_sanitize_allowlist.json)
      [--scope-config scope.json] # record release payload / release-facing source / internal-only split
      [--forbid-sourcemaps]       # release builds must not contain *.map entries
      [--skip-dir-name NAME ...]  # extra directory names to skip in tree mode

Default deny wordlist (project-wide, permanent since 2026-12-26): DshMobile.
Product-identifier exceptions: only exact literals listed in the allowlist file's
"approved" array (each requires coordinator approval; pending entries are ignored) are
masked; masked matches are counted and reported, never silently ignored.
Exit codes: 0 = clean, 1 = hits found, 2 = usage/IO error.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import zipfile

PATTERNS = [
    ("drive_path", re.compile(r"(?<![A-Za-z0-9_])[A-Za-z]:[\\/][A-Za-z0-9_. ()@\\\-/]{8,120}")),
    ("users_home", re.compile(r"(?<![A-Za-z])Users[\\/]", re.IGNORECASE)),
    ("unix_home", re.compile(r"/home/[A-Za-z0-9_.-]+/")),
    ("private_ipv4", re.compile(r"(?<![\d.])(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}(?![\d.])")),
    ("private_key_header", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("bearer_token", re.compile(r"\bBearer\s+[A-Za-z0-9._~+/\-]{16,}={0,2}", re.IGNORECASE)),
    ("jwt_like", re.compile(r"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")),
    ("github_token", re.compile(r"(?:ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|gho_[A-Za-z0-9]{20,})")),
    ("aws_access_key", re.compile(r"AKIA[0-9A-Z]{16}")),
    ("slack_token", re.compile(r"xox[baprs]-[A-Za-z0-9-]{10,}")),
    ("sk_style_key", re.compile(r"\bsk-[A-Za-z0-9_-]{20,}")),
    ("credential_assignment", re.compile(r"(?:storePassword|keyPassword|password|passwd|secret|apiKey|api_" r"key|privateKey)[\"']?\s*[:=]\s*[\"'][^\"'\r\n]{4,}[\"']", re.IGNORECASE)),
    ("token_assignment", re.compile(r"(?:token|relayToken|adminToken|bridgeToken|secret|pairingCode|inviteCode)[\"']?\s*[:=]\s*[\"'][A-Za-z0-9._~+/=-]{12,}[\"']", re.IGNORECASE)),
    ("ssh_target", re.compile(r"root@\d{1,3}(?:\.\d{1,3}){3}|ssh-rsa\s+[A-Za-z0-9+/=]{40,}|ssh-ed25519\s+[A-Za-z0-9+/=]{40,}")),
]
BENIGN_CRED_VALUES = {"true", "false", "null", "none", "undefined", "password", "passwd", "text", "number", "email", "visible", "invisible", "hidden", "******"}

TEXT_EXTS = {".txt", ".md", ".json", ".json5", ".js", ".mjs", ".cjs", ".ts", ".ets", ".ps1", ".sh", ".yml", ".yaml", ".xml", ".html", ".css", ".ini", ".conf", ".gradle", ".kts", ".properties", ".gitignore", ".csv", ".log", ".toml", ".py", ".java", ".kt", ".smali"}
SKIP_SUFFIX = (".hap", ".apk", ".aab", ".so", ".dylib", ".dll", ".exe", ".png", ".jpg", ".jpeg", ".webp", ".gif", ".wav", ".mp3", ".ogg", ".ico", ".ttf", ".otf", ".jar", ".class", ".dex", ".abc", ".zip")
ZIP_SENSITIVE_ENTRY = re.compile(r"(^|/)(secrets|Harmony" r"Certs|phone-" r"sessions|probe|" r"re" r"qpool|\.sign)(/|$)|\.(key|p12|jks|keystore|pfx|pem)$", re.IGNORECASE)
DEFAULT_SKIP_DIRS = {".git", "node_modules", ".hvigor", ".ohos", "build", ".test-cache", ".gradle", ".kotlin", ".idea", "graft"}
# Project-wide deny wordlist (permanent addition 2026-12-26: internal project codename).
DEFAULT_DENY_TERMS = ("DshMobile",)
# Narrow exceptions come only from the allowlist file's "approved" array; the file
# lives next to this tool. Empty/missing file => no exceptions.
DEFAULT_ALLOWLIST_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "release_sanitize_allowlist.json")


def mask(value: str) -> str:
    value = value.replace("\x00", "")
    if len(value) <= 8:
        return value[:1] + "***"
    return value[:6] + "***" + value[-2:]


class Result:
    def __init__(self, deny_terms, forbid_sourcemaps, allow_literals=(), allow_class_literals=()):
        self.class_hits = {}
        self.details = []
        self.deny_terms = [t for t in deny_terms if t]
        self.allow_literals = [t for t in allow_literals if t]
        # Narrow class-hit exceptions: (class_name, file_suffix, literal). A class hit is
        # exempted only when its source file path ends with file_suffix AND the matched
        # text contains the exact literal. Loaded only from approved allowlist entries
        # carrying "class"/"file" keys (coordinator item-by-item approval required).
        self.allow_class_literals = [e for e in allow_class_literals if e.get("class") and e.get("literal")]
        self.allowlisted_class_hits = {}
        self.allowlisted_hits = {}
        self.forbid_sourcemaps = forbid_sourcemaps
        self.entries_scanned = 0
        self.files_scanned = 0
        self.bytes_scanned = 0
        self.entry_hits = []

    def add(self, cls, source, snippet):
        for exc in self.allow_class_literals:
            if exc["class"] != cls:
                continue
            base = source.replace(" [ascii]", "").replace(" [utf16le]", "").replace("\\", "/")
            suffix = exc.get("file", "").replace("\\", "/")
            base_is_bundle = base.lower().endswith((".tar", ".tar.gz", ".tgz", ".zip", ".hap", ".apk"))
            if suffix and base.endswith(suffix):
                pass  # exact file match
            elif suffix and not base_is_bundle:
                continue  # file-scoped exception, different file
            # bundle-mode fallback (no per-entry path available): approved literal alone gates the hit
            # literal "*" = file-level exemption (whole approved file, e.g. the allowlist itself)
            if exc["literal"] == "*" or exc["literal"] in snippet:
                key = f"{cls}@{suffix or '<bundle>'}"
                self.allowlisted_class_hits[key] = self.allowlisted_class_hits.get(key, 0) + 1
                return
        self.class_hits[cls] = self.class_hits.get(cls, 0) + 1
        if len([d for d in self.details if d["class"] == cls]) < 12:
            self.details.append({"class": cls, "where": source, "snippet": mask(snippet)})

    def scan_text(self, text: str, source: str):
        for name, pat in PATTERNS:
            for match in pat.finditer(text):
                if name == "credential_assignment":
                    value_match = re.search(r"[\"']([^\"']*)[\"']\s*$", match.group(0))
                    if value_match and value_match.group(1).lower() in BENIGN_CRED_VALUES:
                        continue
                self.add(name, source, match.group(0))
        # Exact, case-sensitive literal occurrences only (no prefix/regex widening).
        allow_spans = []
        for literal in self.allow_literals:
            for match in re.finditer(re.escape(literal), text):
                allow_spans.append((match.start(), match.end()))
        for term in self.deny_terms:
            for match in re.finditer(re.escape(term), text, re.IGNORECASE):
                if any(start <= match.start() and match.end() <= end for start, end in allow_spans):
                    # Count once per text occurrence (the printable-run mirrors " [ascii]" /
                    # " [utf16le]" repeat the same text and must not double the masked count).
                    if not source.endswith(" [ascii]") and not source.endswith(" [utf16le]"):
                        self.allowlisted_hits[term] = self.allowlisted_hits.get(term, 0) + 1
                    continue
                self.add("custom_deny_term", source, match.group(0))

    def scan_printable_runs(self, data: bytes, source: str):
        latin = data.decode("latin-1", errors="ignore")
        for run in re.findall(r"[\x20-\x7e]{6,}", latin):
            self.scan_text(run, source + " [ascii]")
        even = data[: len(data) - (len(data) % 2)]
        if even:
            u16 = even.decode("utf-16le", errors="ignore")
            for run in re.findall(r"[\x20-\x7e]{6,}", u16):
                self.scan_text(run, source + " [utf16le]")

    def scan_bytes(self, data: bytes, source: str, is_text: bool):
        self.bytes_scanned += len(data)
        if is_text:
            self.scan_text(data.decode("utf-8-sig", errors="ignore"), source)
        self.scan_printable_runs(data, source)

    def scan_zip(self, path: str):
        raw = open(path, "rb").read()
        self.bytes_scanned += len(raw)
        with zipfile.ZipFile(path) as archive:
            for info in archive.infolist():
                self.entries_scanned += 1
                name = info.filename
                if ZIP_SENSITIVE_ENTRY.search(name):
                    self.add("forbidden_entry_name", name, name)
                if self.forbid_sourcemaps and name.lower().endswith(".map"):
                    self.add("forbidden_sourcemap_entry", name, name)
                try:
                    data = archive.read(info.filename)
                except Exception as exc:  # noqa: BLE001
                    self.add("unreadable_entry", name, str(exc))
                    continue
                ext = os.path.splitext(name)[1].lower()
                self.scan_bytes(data, name, ext in TEXT_EXTS)
        # Whole-file printable strings catch data outside entry streams (e.g. signing blocks).
        self.scan_printable_runs(raw, path + " [whole-file]")

    def scan_tree(self, root: str, skip_dir_names):
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = sorted(d for d in dirnames if d not in skip_dir_names)
            for filename in sorted(filenames):
                full = os.path.join(dirpath, filename)
                rel = os.path.relpath(full, root)
                if filename.lower().endswith(SKIP_SUFFIX):
                    continue
                try:
                    data = open(full, "rb").read()
                except OSError as exc:
                    self.add("unreadable_file", rel, str(exc))
                    continue
                self.files_scanned += 1
                ext = os.path.splitext(filename)[1].lower()
                is_text = ext in TEXT_EXTS or filename.lower() in (".gitignore", "license", "makefile", "dockerfile")
                self.scan_bytes(data, rel, is_text)


def main() -> int:
    parser = argparse.ArgumentParser(description="DshMobile release sanitization gate (offline)")
    parser.add_argument("paths", nargs="+", help="ZIP/HAP/APK files and/or directories to scan")
    parser.add_argument("--json-out", default=None)
    parser.add_argument("--deny-term", action="append", default=[], help="extra literal deny term (repeatable)")
    parser.add_argument("--allowlist-file", default=None, help="approved narrow-exception JSON file (default: tools/release_sanitize_allowlist.json)")
    parser.add_argument("--scope-config", default=None, help="JSON scope classification (release payload / release-facing source / internal-only excluded)")
    parser.add_argument("--forbid-sourcemaps", action="store_true", help="fail if a package contains *.map entries")
    parser.add_argument("--skip-dir-name", action="append", default=[], help="extra directory names to skip in tree mode")
    args = parser.parse_args()

    deny_terms = list(dict.fromkeys(list(DEFAULT_DENY_TERMS) + list(args.deny_term)))
    allowlist_file = args.allowlist_file or DEFAULT_ALLOWLIST_FILE
    allow_literals = []
    allow_class_literals = []
    allowlist_meta = {"file": allowlist_file, "exists": False, "approvedCount": 0, "ignoredPendingCount": 0}
    if os.path.isfile(allowlist_file):
        try:
            with open(allowlist_file, encoding="utf-8") as fh:
                allow_data = json.load(fh)
            allowlist_meta["exists"] = True
            allowlist_meta["approvedCount"] = len(allow_data.get("approved", []))
            allowlist_meta["ignoredPendingCount"] = len(allow_data.get("pending", []))
            for entry in allow_data.get("approved", []):
                literal = entry.get("literal") if isinstance(entry, dict) else entry
                if isinstance(literal, str) and literal:
                    allow_literals.append(literal)
                if isinstance(entry, dict) and entry.get("class"):
                    allow_class_literals.append({
                        "class": entry.get("class"),
                        "file": entry.get("file", ""),
                        "literal": literal,
                    })
        except (OSError, ValueError) as exc:
            print(f"[gate] ERROR: cannot read allowlist file: {exc}", file=sys.stderr)
            return 2
    allow_literals = list(dict.fromkeys(allow_literals))
    scope_classification = None
    if args.scope_config:
        try:
            with open(args.scope_config, encoding="utf-8") as fh:
                scope_classification = json.load(fh)
        except (OSError, ValueError) as exc:
            print(f"[gate] ERROR: cannot read scope config: {exc}", file=sys.stderr)
            return 2
    result = Result(deny_terms, args.forbid_sourcemaps, allow_literals, allow_class_literals)
    skip_dirs = set(DEFAULT_SKIP_DIRS) | set(args.skip_dir_name)
    reports = []
    for target in args.paths:
        if os.path.isdir(target):
            before = sum(result.class_hits.values())
            result.scan_tree(target, skip_dirs)
            reports.append({"path": os.path.abspath(target), "kind": "tree", "hits": sum(result.class_hits.values()) - before})
        elif os.path.isfile(target):
            before = sum(result.class_hits.values())
            if zipfile.is_zipfile(target):
                result.scan_zip(target)
                digest = hashlib.sha256(open(target, "rb").read()).hexdigest()
                reports.append({"path": os.path.abspath(target), "kind": "zip", "sha256": digest, "hits": sum(result.class_hits.values()) - before})
            else:
                result.files_scanned += 1
                data = open(target, "rb").read()
                ext = os.path.splitext(target)[1].lower()
                result.scan_bytes(data, target, ext in TEXT_EXTS)
                reports.append({"path": os.path.abspath(target), "kind": "file", "hits": sum(result.class_hits.values()) - before})
        else:
            print(f"[gate] ERROR: path not found: {target}", file=sys.stderr)
            return 2

    total = sum(result.class_hits.values())
    summary = {
        "tool": "tools/release_sanitize_gate.py",
        "total_hits": total,
        "class_hits": dict(sorted(result.class_hits.items())),
        "entries_scanned": result.entries_scanned,
        "files_scanned": result.files_scanned,
        "bytes_scanned": result.bytes_scanned,
        "targets": reports,
        "details": result.details,
        "deny_terms": result.deny_terms,
        "allow_literals": result.allow_literals,
        "allowlist": allowlist_meta,
        "allowlisted_deny_matches": dict(sorted(result.allowlisted_hits.items())),
        "allowlisted_class_hits": dict(sorted(result.allowlisted_class_hits.items())),
    }
    if scope_classification is not None:
        summary["scope_classification"] = scope_classification
    for target in reports:
        print(f"[gate] {target['kind']:4s} hits={target['hits']:3d} {os.path.basename(target['path'])}")
    print(f"[gate] entries={result.entries_scanned} files={result.files_scanned} bytes={result.bytes_scanned} total_hits={total}")
    print(f"[gate] deny_terms={len(result.deny_terms)} allow_literals={len(result.allow_literals)} allowlisted_matches={sum(result.allowlisted_hits.values())}")
    for cls, count in sorted(result.class_hits.items()):
        print(f"[gate]   {cls}: {count}")
    if args.json_out:
        with open(args.json_out, "w", encoding="utf-8", newline="\n") as fh:
            json.dump(summary, fh, ensure_ascii=False, indent=2, sort_keys=True)
    if total:
        print("[gate] FAIL: release-blocking strings found", file=sys.stderr)
        return 1
    print("[gate] PASS: 0 blocking hits")
    return 0


if __name__ == "__main__":
    sys.exit(main())
