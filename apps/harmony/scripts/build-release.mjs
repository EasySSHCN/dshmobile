#!/usr/bin/env node
// DshMobile Harmony release build driver (fail-closed, no secrets printed / committed).
//
// Controlled inputs (environment variables; passwords are read from files and never printed):
//   DSHMOBILE_HARMONY_CERT                  release certificate chain (.cer)
//   DSHMOBILE_HARMONY_PROFILE               release Provision Profile (.p7b, type=release)
//   DSHMOBILE_HARMONY_KEYSTORE              release keystore (.p12, alias below)
//   DSHMOBILE_HARMONY_KEY_ALIAS             key alias (default: dshmobile_release)
//   DSHMOBILE_HARMONY_STORE_PASSWORD_FILE   file containing keystore password
//   DSHMOBILE_HARMONY_KEY_PASSWORD_FILE     file containing key password
// Optional:
//   DSHMOBILE_HARMONY_HVIGORW               hvigorw.bat path (default DevEco Studio install)
//   DSHMOBILE_HARMONY_BUILD_LOG             build log path (default .test-cache/p102-harmony-release-build.log)
//
// Behavior:
//   1) Validate all controlled inputs exist and are non-empty (fail-closed).
//   2) Locally encrypt the store/key passwords for DevEco hvigor's signing config format
//      (temporary material dir next to the keystore; removed after the build), write a temporary
//      `release` signingConfig into the git-ignored .sign/sign-config.json5.
//   3) Run `hvigorw assembleHap --no-daemon -p product=release -p buildMode=release`.
//   4) Restore .sign/sign-config.json5 and delete the temporary material dir in all cases.
//
// Nothing here uploads, publishes, or touches devices.

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const HARMONY_ROOT = path.resolve(SCRIPT_DIR, '..');
const SIGN_DIR = path.join(HARMONY_ROOT, '.sign');
const SIGN_CONFIG_PATH = path.join(SIGN_DIR, 'sign-config.json5');
const DEFAULT_HVIGORW = 'C:\\Program Files\\Huawei\\DevEco Studio\\tools\\hvigor\\bin\\hvigorw.bat';
const DEFAULT_LOG = path.join(HARMONY_ROOT, '.test-cache', 'p102-harmony-release-build.log');

// DevEco hvigor DecipherUtil constants (hvigor-ohos-plugin/src/utils/decipher-util.js).
const DECIPHER_COMPONENT = Buffer.from([49, 243, 9, 115, 214, 175, 91, 184, 211, 190, 177, 88, 101, 131, 192, 119]);

function fail(message) {
  process.stderr.write(`[build-release] FAIL: ${message}\n`);
  process.exit(1);
}

function envRequired(name) {
  const v = process.env[name];
  if (typeof v !== 'string' || v.trim().length === 0) fail(`missing required environment variable ${name}`);
  return v.trim();
}

function readPassFile(name) {
  const p = envRequired(name);
  if (!fs.existsSync(p) || !fs.statSync(p).isFile()) fail(`${name} file not found`);
  const v = fs.readFileSync(p, 'utf8').replace(/\r?\n$/, '').trim();
  if (v.length === 0) fail(`${name} file is empty`);
  return v;
}

// DevEco layout: [4-byte BE (ciphertextLen + tagLen)] [iv (12)] [ciphertext] [tag (16)].
// DecipherUtil.decrypt computes ivLen = blobLen - 4 - headerValue.
function aes128GcmEncrypt(key, plaintext) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-128-gcm', key, iv);
  const ct = Buffer.concat([cipher.update(plaintext), cipher.final()]);
  const tag = cipher.getAuthTag();
  const header = Buffer.alloc(4);
  header.writeUInt32BE(ct.length + tag.length, 0);
  return Buffer.concat([header, iv, ct, tag]);
}

function aes128GcmDecrypt(key, blob) {
  const ivLen = blob.length - 4 - blob.readUInt32BE(0);
  const iv = blob.subarray(4, 4 + ivLen);
  const ct = blob.subarray(4 + ivLen, blob.length - 16);
  const tag = blob.subarray(blob.length - 16);
  const decipher = crypto.createDecipheriv('aes-128-gcm', key, iv);
  decipher.setAuthTag(tag);
  return Buffer.concat([decipher.update(ct), decipher.final()]);
}

function xorBytes(a, b) {
  const out = new Int8Array(a.length);
  for (let i = 0; i < a.length; i += 1) out[i] = a[i] ^ b[i];
  return out;
}

// Reproduces DevEco DecipherUtil material layout next to the keystore:
//   material/fd/<d1|d2|d3>/<file>   three 16-byte components
//   material/ac/<file>              salt bytes
//   material/ce/<file>              AES-128-GCM(rootKey, workKey)
// rootKey = PBKDF2-HMAC-SHA256(Int8Array(fd0 ^ fd1 ^ fd2 ^ component).toString(), salt, 10000, 16)
// password blob = hex( AES-128-GCM(workKey, utf8(password)) ) with 4-byte BE iv length + iv + ct + tag.
function createMaterial(materialDir, storePassword, keyPassword) {
  if (fs.existsSync(materialDir)) fail('temporary signing material directory already exists; refusing to overwrite');
  fs.mkdirSync(path.join(materialDir, 'fd', 'd1'), { recursive: true });
  fs.mkdirSync(path.join(materialDir, 'fd', 'd2'), { recursive: true });
  fs.mkdirSync(path.join(materialDir, 'fd', 'd3'), { recursive: true });
  fs.mkdirSync(path.join(materialDir, 'ac'), { recursive: true });
  fs.mkdirSync(path.join(materialDir, 'ce'), { recursive: true });

  const fds = [crypto.randomBytes(16), crypto.randomBytes(16), crypto.randomBytes(16)];
  const salt = crypto.randomBytes(16);
  const workKey = crypto.randomBytes(16);

  let combined = xorBytes(fds[0], fds[1]);
  combined = xorBytes(combined, fds[2]);
  combined = xorBytes(combined, DECIPHER_COMPONENT);
  // DevEco uses Buffer.from(Int8Array).toString() (UTF-8 decoding of the 16 XOR bytes) as the password.
  const combinedBuf = Buffer.from(combined.buffer, combined.byteOffset, combined.byteLength);
  const rootKey = crypto.pbkdf2Sync(combinedBuf.toString(), salt, 10000, 16, 'sha256');

  const ceBlob = aes128GcmEncrypt(rootKey, workKey);
  fds.forEach((buf, i) => fs.writeFileSync(path.join(materialDir, 'fd', `d${i + 1}`, 'k'), buf));
  fs.writeFileSync(path.join(materialDir, 'ac', 'k'), salt);
  fs.writeFileSync(path.join(materialDir, 'ce', 'k'), ceBlob);

  const storeBlobHex = aes128GcmEncrypt(workKey, Buffer.from(storePassword, 'utf8')).toString('hex');
  const keyBlobHex = aes128GcmEncrypt(workKey, Buffer.from(keyPassword, 'utf8')).toString('hex');

  // Self-check round trip before touching any project file.
  const ceCheck = aes128GcmDecrypt(rootKey, ceBlob);
  if (!ceCheck.equals(workKey)) throw new Error('material round-trip failed (workKey)');
  if (aes128GcmDecrypt(workKey, Buffer.from(storeBlobHex, 'hex')).toString('utf8') !== storePassword) {
    throw new Error('material round-trip failed (store password)');
  }
  if (aes128GcmDecrypt(workKey, Buffer.from(keyBlobHex, 'hex')).toString('utf8') !== keyPassword) {
    throw new Error('material round-trip failed (key password)');
  }
  return { storeBlobHex, keyBlobHex };
}

function main() {
  const certPath = path.resolve(envRequired('DSHMOBILE_HARMONY_CERT'));
  const profilePath = path.resolve(envRequired('DSHMOBILE_HARMONY_PROFILE'));
  const storeFilePath = path.resolve(envRequired('DSHMOBILE_HARMONY_KEYSTORE'));
  const keyAlias = process.env.DSHMOBILE_HARMONY_KEY_ALIAS?.trim() || 'dshmobile_release';
  const storePassword = readPassFile('DSHMOBILE_HARMONY_STORE_PASSWORD_FILE');
  const keyPassword = readPassFile('DSHMOBILE_HARMONY_KEY_PASSWORD_FILE');
  const hvigorw = path.resolve(process.env.DSHMOBILE_HARMONY_HVIGORW?.trim() || DEFAULT_HVIGORW);
  const logPath = path.resolve(process.env.DSHMOBILE_HARMONY_BUILD_LOG?.trim() || DEFAULT_LOG);

  for (const [label, p] of [['cert', certPath], ['profile', profilePath], ['keystore', storeFilePath]]) {
    if (!fs.existsSync(p) || !fs.statSync(p).isFile()) fail(`${label} file not found: ${p}`);
  }
  if (!fs.existsSync(hvigorw)) fail(`hvigorw not found: ${hvigorw}`);
  if (!fs.existsSync(SIGN_CONFIG_PATH)) fail(`.sign/sign-config.json5 not found: ${SIGN_CONFIG_PATH}`);

  const originalSignConfig = fs.readFileSync(SIGN_CONFIG_PATH, 'utf8');
  let signConfig;
  try {
    signConfig = JSON.parse(originalSignConfig);
  } catch {
    fail('.sign/sign-config.json5 is not plain JSON; refusing to rewrite');
  }
  if (!Array.isArray(signConfig.signingConfigs)) fail('.sign/sign-config.json5 has no signingConfigs array');

  const materialDir = path.join(path.dirname(storeFilePath), 'material');
  let materialCreated = false;
  let exitCode = 1;
  try {
    const { storeBlobHex, keyBlobHex } = createMaterial(materialDir, storePassword, keyPassword);
    materialCreated = true;

    const releaseConfig = {
      name: 'release',
      type: 'HarmonyOS',
      material: {
        certpath: certPath,
        keyAlias,
        keyPassword: keyBlobHex,
        profile: profilePath,
        signAlg: 'SHA256withECDSA',
        storeFile: storeFilePath,
        storePassword: storeBlobHex,
      },
    };
    const nextConfigs = signConfig.signingConfigs.filter((c) => c && c.name !== 'release');
    nextConfigs.push(releaseConfig);
    const nextSignConfig = JSON.stringify({ ...signConfig, signingConfigs: nextConfigs }, null, 2) + '\n';
    fs.writeFileSync(SIGN_CONFIG_PATH, nextSignConfig, 'utf8');

    fs.mkdirSync(path.dirname(logPath), { recursive: true });
    const logFd = fs.openSync(logPath, 'w');
    let result;
    try {
      const commandLine = `"${hvigorw}" assembleHap --no-daemon -p product=release -p buildMode=release`;
      result = spawnSync(commandLine, {
        cwd: HARMONY_ROOT,
        stdio: ['ignore', logFd, logFd],
        shell: true,
      });
    } finally {
      fs.closeSync(logFd);
    }
    exitCode = typeof result.status === 'number' ? result.status : 1;
    process.stdout.write(`[build-release] hvigor exit=${exitCode} log=${logPath}\n`);
  } catch (e) {
    process.stderr.write(`[build-release] ERROR: ${e instanceof Error ? e.message : String(e)}\n`);
    exitCode = 1;
  } finally {
    try {
      fs.writeFileSync(SIGN_CONFIG_PATH, originalSignConfig, 'utf8');
    } catch (e) {
      process.stderr.write(`[build-release] WARN: failed to restore .sign/sign-config.json5: ${e.message}\n`);
      exitCode = 1;
    }
    if (materialCreated) {
      try {
        fs.rmSync(materialDir, { recursive: true, force: true });
      } catch (e) {
        process.stderr.write(`[build-release] WARN: failed to remove temporary material dir: ${e.message}\n`);
        exitCode = 1;
      }
    }
  }
  process.exit(exitCode);
}

export { createMaterial, aes128GcmEncrypt, aes128GcmDecrypt };

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main();
}
