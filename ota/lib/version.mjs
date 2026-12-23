// Strict three-part numeric version helpers shared by manifest validation, publisher
// gate, client rules and the protocol gate. Format: MAJOR.MINOR.PATCH, no leading zeros,
// no prerelease/build suffix (keeps cross-language Kotlin/ArkTS comparison deterministic).

const VERSION_RE = /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/;

export function isValidVersion(value) {
  if (typeof value !== 'string' || !VERSION_RE.test(value)) return false;
  const parts = value.split('.').map((part) => Number(part));
  return parts.every((n) => Number.isSafeInteger(n));
}

export function parseVersion(value) {
  if (!isValidVersion(value)) return null;
  const [major, minor, patch] = value.split('.').map((part) => Number(part));
  return { major, minor, patch };
}

export function compareVersions(a, b) {
  const pa = parseVersion(a);
  const pb = parseVersion(b);
  if (pa === null) throw new RangeError(`invalid version: ${String(a)}`);
  if (pb === null) throw new RangeError(`invalid version: ${String(b)}`);
  for (const key of ['major', 'minor', 'patch']) {
    if (pa[key] < pb[key]) return -1;
    if (pa[key] > pb[key]) return 1;
  }
  return 0;
}

export function isValidVersionCode(value) {
  return Number.isSafeInteger(value) && value >= 1 && value <= 2_100_000_000;
}
