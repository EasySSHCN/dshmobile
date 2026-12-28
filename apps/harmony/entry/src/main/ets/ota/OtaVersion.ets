/**
 * OtaVersion：严格三段版本 MAJOR.MINOR.PATCH（无前导零、无 prerelease/build）比较与 versionCode 校验。
 * 纯逻辑，与 DshMobile/ota/lib/version.mjs 行为一致；主机测试读取 vectors/version-compare.json。
 */

const OTA_VERSION_RE: RegExp = /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/;

export interface OtaVersionParts {
  major: number;
  minor: number;
  patch: number;
}

export function isValidOtaVersion(value: string): boolean {
  if (typeof value !== 'string' || !OTA_VERSION_RE.test(value)) { return false; }
  const parts: string[] = value.split('.');
  for (let i: number = 0; i < parts.length; i++) {
    const n: number = Number(parts[i]);
    if (!Number.isSafeInteger(n)) { return false; }
  }
  return true;
}

export function parseOtaVersion(value: string): OtaVersionParts | undefined {
  if (!isValidOtaVersion(value)) { return undefined; }
  const parts: string[] = value.split('.');
  return { major: Number(parts[0]), minor: Number(parts[1]), patch: Number(parts[2]) };
}

/** 返回 -1/0/1；非法版本抛 RangeError（与 p57 compareVersions 一致）。 */
export function compareOtaVersions(a: string, b: string): number {
  const pa: OtaVersionParts | undefined = parseOtaVersion(a);
  const pb: OtaVersionParts | undefined = parseOtaVersion(b);
  if (pa === undefined) { throw new RangeError('invalid version: ' + String(a)); }
  if (pb === undefined) { throw new RangeError('invalid version: ' + String(b)); }
  if (pa.major < pb.major) { return -1; }
  if (pa.major > pb.major) { return 1; }
  if (pa.minor < pb.minor) { return -1; }
  if (pa.minor > pb.minor) { return 1; }
  if (pa.patch < pb.patch) { return -1; }
  if (pa.patch > pb.patch) { return 1; }
  return 0;
}

export function isValidOtaVersionCode(value: number): boolean {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 1 && value <= 2100000000;
}
