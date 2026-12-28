# tools/ — release sanitization gate

## release_sanitize_gate.py

Offline, dependency-free (Python 3 stdlib) byte scanner used as the fail-closed
release gate for DshMobile packages and source exports. It scans ZIP-based
packages (HAP/APK) entry by entry (plus whole-file printable strings) and/or a
directory tree for:

- Windows drive paths and user-home directory fragments (Windows profile paths,
  POSIX home directories)
- private IPv4 literals (10/8, 172.16/12, 192.168/16)
- private-key headers, bearer/JWT/GitHub/AWS/Slack-style keys, token/password assignments
- forbidden package entries (`secrets/`, `<certs-dir>/`, `<workspace-sessions-dir>/`, `probe/`,
  `<internal-pool-dir>/`, `.sign/`, `*.key`, `*.p12`, `*.jks`, `*.keystore`, `*.pfx` 及证书扩展名通配)
- source-map entries when `--forbid-sourcemaps` is passed (release builds only)

Extra literal deny terms (for example a local user name) can be supplied at run
time with `--deny-term` and are not stored in the repository.

### Why a post-build byte scan is the remap-path equivalent control

- Harmony release HAP: ArkTS build, `buildMode=release`, `debug=false`, no
  `sourceMaps.map`, no native `.so`; no local Rust/C/C++ compilation unit.
- Android release APK: no NDK/native project compilation; only upstream prebuilt
  `.so` libraries; no source maps.
- Therefore there is no local compiler input for `--remap-path-prefix` /
  `-ffile-prefix-map` to rewrite today. The enforced equivalent is: release
  build settings (no debug/source maps) + this fail-closed scan on every
  candidate package. If a locally compiled native module is added later, add the
  corresponding prefix-map flags (`--remap-path-prefix`, `-ffile-prefix-map`)
  to that module's build configuration in addition to this gate.

### Examples

```bash
# release packages (must exit 0)
python tools/release_sanitize_gate.py \
  apps/harmony/releases/dshmobile-0.3.0-release-7BD56470.hap \
  apps/android/releases/dshmobile-0.2.2-release-ABAA7D14.apk \
  --forbid-sourcemaps --deny-term <local-user-name>

# source export / directory tree
python tools/release_sanitize_gate.py <dir> --deny-term <local-user-name>
```

Exit codes: `0` clean, `1` hits found, `2` usage/IO error.

## release_app_nested_gate.py（`.app` 递归门禁包装器）

Harmony `.app` 是 ZIP，顶层通常只有 3 个条目（`pac.json`、`pack.info`、
`entry-default.hap`）。`release_sanitize_gate.py` 对 `.app` 只扫顶层 3 项，不能
证明内层 HAP 已扫。`release_app_nested_gate.py` 是只读包装器（不改旧 gate、不改
产物/源码），依次：

1. 对 `.app` 顶层运行旧 gate（`--forbid-sourcemaps`）；
2. 读取 `.app` 内**每个 `*.hap` 条目**（`.app` 只读；嵌套字节写入私有临时目录），
   对其分别运行旧 gate；
3. 对可选 `--release-hap` 独立 release HAP 逐个运行旧 gate；
4. 运行**合成嵌套阳性对照**：临时 `.app`→内层 HAP 含唯一合成 marker（非真实数据），
   内层扫描必须命中 `>0`（exit 1）才通过；临时 fixture 事后删除、日志/JSON 仅保留
   掩码细节；对照失败即整体 exit 1（防假绿）。

逐件保留 gate JSON 与 entries 计数；聚合 JSON 记录每个目标 hash/大小/exit/
total_hits/entries_scanned 与阳性对照结果。

**Hardened v3（2026-12-25 20:3x；G-1 已闭环 + Minor3 收尾）**：
- `gate_clean` 要求 **`entries_scanned > 0`**、gate exit0、`total_hits=0`、JSON 已解析且无 `json_error`；空/0 条目/损坏 HAP 不能判 clean。
- 内层每个 `*.hap` 必须结构有效（可读 ZIP、entries>0、存在且可解析的非空 `module.json`）；缺 `.hap`、空 HAP、损坏 HAP、缺/坏 module.json 均使聚合 FAIL（exit 1）；独立 `--release-hap` 同样要求结构有效+entries>0。
- **内置默认 deny 词**：`DSH Mobile`、`DeepSeek Harness`、`<workspace-name-1>`、`<workspace-name-2>` + 运行时本机用户名（长度≥4，环境/Home 推导）始终生效；`--deny-term` 追加。聚合记录 `deny_terms_effective`/`deny_terms_default`，本机用户名以 `<local-user:sha256:xxxxxxxx>` 掩码记录，不打印原值；`local_user_terms_applied_count` 记录数量（不含合成对照 marker）。
- 聚合、逐件 gate JSON 及 `details[].where` 中的路径全部脱敏为项目相对路径或 `<external>/<basename>`，不保留本机/临时绝对路径（覆盖 whole-file 命中证据）。
- `fixture_cleaned` 在 `rmtree` 后实际检查临时目录不存在再记录；清理失败使整体失败。
- 阳性对照内层 HAP 现含 `module.json`；内层必须命中>0且 exit1。
- 新增回归/负例自测：`python tools/release_app_nested_gate_selftest.py --app <old_app> --out-dir <evidence>`；覆盖正常合成、空 HAP、损坏 HAP、缺 module.json、**无任何 `.hap` 条目**、含绝对 `details.where` 的命中失败；旧 `.app` 仅只读回归、不是新交付物。
- 退出码：`0` = 全部 clean + 阳性对照命中 + 清理验证成功；`1` = 命中/空或无效 HAP/缺 .hap/门失败/对照或清理失败；`2` = 用法/意外 IO。

```bash
python tools/release_app_nested_gate.py <APP> \
  [--release-hap <HAP> ...] --json-out <nested-gate.json> [--deny-term <extra> ...]
# 默认 deny 词已内置，可额外追加用户名/工作区词；不要用 2 字母 决策人（二进制随机误报）。
```

**v3 自测证据**：`evidence/release-app-nested-gate-selftest-20261225-v3/`（旧 v2 保存历史；v1 已清理）：旧 `.app 202ae0db` 只读回归 exit0（top 0/3、inner 0/14、positive inner_hits=2/entries=2/PASS）；正常合成 exit0；空 HAP / 损坏 HAP / 缺 module.json / 无 `.hap` 条目 / `hit-with-absolute-where` 全部 exit1；`selftest-summary.json` `all_pass=true`、`temp_fixture_dir_cleaned=true`、各例 `path_redaction_pass=true`；v3 全 JSON 无绝对路径、无原始用户名、无完整 marker。
