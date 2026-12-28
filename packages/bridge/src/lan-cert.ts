/**
 * lan-cert.ts：bridge LAN 直连监听的自签证书材料（前期裁定 口径）。
 *
 * - 纯 Node crypto 生成 ECDSA P-256 自签 X.509 证书（零外部依赖，纯离线）；
 * - 证书指纹（leaf 证书 DER 的 SHA-256 hex 64 位）通过 `lan_offer.lanCertFp` 下发给手机，
 *   作为 Harmony/Android LAN 直连 TLS pin 的信任锚（不是配对记录里的 hostFp；hostFp 是 hostPub 指纹）；
 * - 证书落盘持久化（重启指纹不变，pin 不失效）；目录仅限本机数据目录。
 */
import { createHash, generateKeyPairSync, sign, X509Certificate, type KeyObject } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';

export interface LanCertMaterial {
  readonly keyPem: string;
  readonly certPem: string;
  /** SHA-256 of the certificate DER, lowercase hex, 64 chars（hostFp 规范形）。 */
  readonly fingerprintHex: string;
}

// -- Minimal DER encoding (certificates only; no external ASN.1 dependency) --

function derLength(len: number): Buffer {
  if (len < 0x80) return Buffer.from([len]);
  const bytes: number[] = [];
  let value = len;
  while (value > 0) {
    bytes.unshift(value & 0xff);
    value >>= 8;
  }
  return Buffer.from([0x80 | bytes.length, ...bytes]);
}

function tlv(tag: number, content: Buffer): Buffer {
  return Buffer.concat([Buffer.from([tag]), derLength(content.length), content]);
}

function derSequence(...items: readonly Buffer[]): Buffer {
  return tlv(0x30, Buffer.concat(items));
}

function derSet(...items: readonly Buffer[]): Buffer {
  return tlv(0x31, Buffer.concat(items));
}

function derPositiveInteger(raw: Buffer): Buffer {
  let start = 0;
  while (start < raw.length - 1 && raw[start] === 0) start += 1;
  const value = raw.subarray(start);
  const needsPad = value.length === 0 || (value[0]! & 0x80) !== 0;
  return tlv(0x02, needsPad ? Buffer.concat([Buffer.from([0x00]), value]) : value);
}

function derOid(dotted: string): Buffer {
  const parts = dotted.split('.').map((part) => Number.parseInt(part, 10));
  if (parts.length < 2 || parts.some((part) => !Number.isFinite(part) || part < 0)) {
    throw new Error('lan-cert: invalid OID');
  }
  const out: number[] = [parts[0]! * 40 + parts[1]!];
  for (let i = 2; i < parts.length; i += 1) {
    let value = parts[i]!;
    const stack: number[] = [value & 0x7f];
    value >>= 7;
    while (value > 0) {
      stack.unshift((value & 0x7f) | 0x80);
      value >>= 7;
    }
    out.push(...stack);
  }
  return tlv(0x06, Buffer.from(out));
}

function derUtf8String(value: string): Buffer {
  return tlv(0x0c, Buffer.from(value, 'utf8'));
}

function derUtcTime(value: string): Buffer {
  return tlv(0x17, Buffer.from(value, 'ascii'));
}

function derBitString(octets: Buffer): Buffer {
  return tlv(0x03, Buffer.concat([Buffer.from([0x00]), octets]));
}

function derContextExplicit(index: number, content: Buffer): Buffer {
  return tlv(0xa0 | index, content);
}

const OID_CN = '2.5.4.3';
const OID_ECDSA_WITH_SHA256 = '1.2.840.10045.4.3.2';
const LAN_CERT_COMMON_NAME = 'dsh-mobile-bridge-lan';

function derName(commonName: string): Buffer {
  // Name ::= SEQUENCE OF RelativeDistinguishedName; RDN ::= SET OF AttributeTypeAndValue
  const rdn = derSet(derSequence(derOid(OID_CN), derUtf8String(commonName)));
  return derSequence(rdn);
}

function utcTimeStamp(date: Date): string {
  const pad = (value: number): string => String(value).padStart(2, '0');
  return `${String(date.getUTCFullYear() % 100).padStart(2, '0')}${pad(date.getUTCMonth() + 1)}${pad(date.getUTCDate())}${pad(date.getUTCHours())}${pad(date.getUTCMinutes())}${pad(date.getUTCSeconds())}Z`;
}

function buildSelfSignedCertificate(privateKey: KeyObject, spkiDer: Buffer, now: Date): { readonly certDer: Buffer; readonly tbs: Buffer } {
  const serialRaw = Buffer.from([(now.getTime() >> 24) & 0x7f, (now.getTime() >> 16) & 0xff, (now.getTime() >> 8) & 0xff, now.getTime() & 0xff]);
  const serial = derPositiveInteger(serialRaw);
  const signatureAlgorithm = derSequence(derOid(OID_ECDSA_WITH_SHA256));
  const issuer = derName(LAN_CERT_COMMON_NAME);
  const subject = derName(LAN_CERT_COMMON_NAME);
  const validity = derSequence(
    derUtcTime(utcTimeStamp(new Date(now.getTime() - 24 * 60 * 60 * 1000))),
    derUtcTime(utcTimeStamp(new Date(now.getTime() + 10 * 365 * 24 * 60 * 60 * 1000))),
  );
  const version = derContextExplicit(0, derPositiveInteger(Buffer.from([0x02])));
  const tbs = derSequence(version, serial, signatureAlgorithm, issuer, validity, subject, spkiDer);
  const signature = sign('sha256', tbs, privateKey);
  const certificate = derSequence(tbs, signatureAlgorithm, derBitString(signature));
  return { certDer: certificate, tbs };
}

function pemWrap(label: string, der: Buffer): string {
  const base64 = der.toString('base64');
  const lines = base64.match(/.{1,64}/g) ?? [];
  return `-----BEGIN ${label}-----\n${lines.join('\n')}\n-----END ${label}-----\n`;
}

function fingerprintFromCertPem(certPem: string): string {
  const der = new X509Certificate(certPem).raw;
  return createHash('sha256').update(der).digest('hex');
}

/** Generate a fresh self-signed ECDSA P-256 certificate (in memory). */
export function generateLanCertificate(now: Date = new Date()): LanCertMaterial {
  const { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const spkiDer = publicKey.export({ type: 'spki', format: 'der' }) as Buffer;
  const { certDer } = buildSelfSignedCertificate(privateKey, spkiDer, now);
  const certPem = pemWrap('CERTIFICATE', certDer);
  const keyPem = privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
  return { keyPem, certPem, fingerprintHex: fingerprintFromCertPem(certPem) };
}

/**
 * Load persisted cert material from `dir` (cert.pem + key.pem); generate and
 * persist when missing. Fingerprint is stable across bridge restarts so the
 * phone-side hostFp pin does not break.
 */
export function loadOrGenerateLanCertificate(dir: string, now: Date = new Date()): LanCertMaterial {
  const certPath = path.join(dir, 'cert.pem');
  const keyPath = path.join(dir, 'key.pem');
  if (existsSync(certPath) && existsSync(keyPath)) {
    const certPem = readFileSync(certPath, 'utf8');
    const keyPem = readFileSync(keyPath, 'utf8');
    try {
      const fingerprintHex = fingerprintFromCertPem(certPem);
      return { keyPem, certPem, fingerprintHex };
    } catch {
      // Corrupt cert on disk: regenerate below.
    }
  }
  const material = generateLanCertificate(now);
  mkdirSync(dir, { recursive: true });
  writeFileSync(certPath, material.certPem, { encoding: 'utf8', mode: 0o600 });
  writeFileSync(keyPath, material.keyPem, { encoding: 'utf8', mode: 0o600 });
  return material;
}
