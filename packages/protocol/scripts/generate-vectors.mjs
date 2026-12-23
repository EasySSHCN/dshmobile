// 生成 DshMobile 协议 v1 固定测试向量（跨 Node / ArkTS 可复算）。
// 运行：先构建 dist，再 `node scripts/generate-vectors.mjs`。
import { writeFileSync } from "node:fs";
import {
  ALG_SUITE,
  CRYPTO,
  DeviceRegistry,
  NonceSequence,
  PairingDevice,
  PairingHost,
  ReconnectDevice,
  ReconnectHost,
  b64urlEncode,
  buildAadBytes,
  buildAadString,
  deriveConnectionKeys,
  deviceIdentityFromKeyPair,
  hkdfSha256,
  hostIdentityFromKeyPair,
  hostFingerprintFromPublicKey,
  seal,
  serializeEnvelope,
  serializeInnerMessage,
  x25519PublicFromPrivate,
  x25519SharedSecret,
} from "../dist/index.js";

const hex = (buffer) => Buffer.from(buffer).toString("hex");
const keyPair = (privateHex) => {
  const privateKey = Buffer.from(privateHex, "hex");
  return { privateKey, publicKey: x25519PublicFromPrivate(privateKey) };
};
const repeat = (byte, length) => Buffer.alloc(length, byte);
const clone = (value) => JSON.parse(JSON.stringify(value));

// ---- 固定密钥 ----
const hostStatic = keyPair("11".repeat(32));
const hostEphemeral = keyPair("12".repeat(32));
const deviceStatic = keyPair("21".repeat(32));
const deviceEphemeral = keyPair("22".repeat(32));
const hostEphemeral2 = keyPair("13".repeat(32));
const deviceEphemeral2 = keyPair("23".repeat(32));

// ---- 1. X25519 ----
const shared = x25519SharedSecret(hostStatic.privateKey, deviceStatic.publicKey);
const x25519 = {
  privateKeyHex: hex(hostStatic.privateKey),
  publicKeyHex: hex(hostStatic.publicKey),
  peerPrivateKeyHex: hex(deviceStatic.privateKey),
  peerPublicKeyHex: hex(deviceStatic.publicKey),
  sharedSecretHex: hex(shared),
};

// ---- 2. HKDF ----
const hkdf = {
  ikmHex: hex(Buffer.from(Array.from({ length: 64 }, (_, i) => i))),
  saltUtf8: "dsh-mobile/v1|hkdf-salt",
  info: "dsh-mobile/v1|test|hkdf",
  length: 32,
  okmHex: hex(hkdfSha256(
    Buffer.from(Array.from({ length: 64 }, (_, i) => i)),
    Buffer.from("dsh-mobile/v1|hkdf-salt", "utf8"),
    "dsh-mobile/v1|test|hkdf",
    32,
  )),
};

// ---- 3. 连接密钥派生（双向一致）----
const hostMaterial = deriveConnectionKeys({
  role: "host",
  staticPrivateKey: hostStatic.privateKey,
  ephemeralPrivateKey: hostEphemeral.privateKey,
  peerStaticPublicKey: deviceStatic.publicKey,
  peerEphemeralPublicKey: deviceEphemeral.publicKey,
});
const deviceMaterial = deriveConnectionKeys({
  role: "device",
  staticPrivateKey: deviceStatic.privateKey,
  ephemeralPrivateKey: deviceEphemeral.privateKey,
  peerStaticPublicKey: hostStatic.publicKey,
  peerEphemeralPublicKey: hostEphemeral.publicKey,
});
if (!hostMaterial.mix.equals(deviceMaterial.mix) || hostMaterial.kid !== deviceMaterial.kid) {
  throw new Error("host/device key derivation mismatch");
}
const ee = x25519SharedSecret(hostEphemeral.privateKey, deviceEphemeral.publicKey);
const se = x25519SharedSecret(hostStatic.privateKey, deviceEphemeral.publicKey);
const es = x25519SharedSecret(hostEphemeral.privateKey, deviceStatic.publicKey);
const sessionKeys = {
  suite: ALG_SUITE,
  hostStaticPrivateHex: hex(hostStatic.privateKey),
  hostStaticPublicHex: hex(hostStatic.publicKey),
  hostEphemeralPrivateHex: hex(hostEphemeral.privateKey),
  hostEphemeralPublicHex: hex(hostEphemeral.publicKey),
  deviceStaticPrivateHex: hex(deviceStatic.privateKey),
  deviceStaticPublicHex: hex(deviceStatic.publicKey),
  deviceEphemeralPrivateHex: hex(deviceEphemeral.privateKey),
  deviceEphemeralPublicHex: hex(deviceEphemeral.publicKey),
  eeHex: hex(ee),
  seHex: hex(se),
  esHex: hex(es),
  mixHex: hex(hostMaterial.mix),
  masterHex: hex(hostMaterial.master),
  requestKeyHex: hex(hostMaterial.requestKey),
  responseKeyHex: hex(hostMaterial.responseKey),
  hostProofKeyHex: hex(hostMaterial.hostProofKey),
  deviceProofKeyHex: hex(hostMaterial.deviceProofKey),
  kid: hostMaterial.kid,
  hostFingerprint: hostFingerprintFromPublicKey(hostStatic.publicKey),
};

// ---- 4. AES-256-GCM ----
const aeadKey = Buffer.from(Array.from({ length: 32 }, (_, i) => i));
const aeadNonce = Buffer.from(Array.from({ length: 12 }, (_, i) => i));
const aeadAad = "dsh-mobile/v1|e2e|d:AAAAAAAAAAAAAAAAAAAAAA|17|k_AAAAAAAAAAAA|AAECAwQFBgcICQoL";
const aeadPlaintext = "{\"hello\":\"world\"}";
const aeadCt = seal(Buffer.from(aeadPlaintext, "utf8"), {
  key: aeadKey,
  nonce: aeadNonce,
  aad: Buffer.from(aeadAad, "utf8"),
});
const tamperedCt = Buffer.from(aeadCt);
tamperedCt[tamperedCt.length - 1] ^= 0x01;
const aead = {
  keyHex: hex(aeadKey),
  nonceHex: hex(aeadNonce),
  aadUtf8: aeadAad,
  plaintextUtf8: aeadPlaintext,
  plaintextHex: hex(Buffer.from(aeadPlaintext, "utf8")),
  ciphertextHex: hex(aeadCt),
  tamperedCiphertextHex: hex(tamperedCt),
  wrongAadUtf8: aeadAad.replace("|17|", "|18|"),
  wrongNonceHex: hex(Buffer.from([...aeadNonce.subarray(0, 11), 0xff])),
  wrongKeyHex: hex(Buffer.from(Array.from({ length: 32 }, (_, i) => 0xff - i))),
  authFailureCode: "aead_auth_failed",
};

// ---- 5. 信封 / AAD ----
const envelopeTo = `d:${b64urlEncode(repeat(0x44, 16))}`;
const envelopeKid = hostMaterial.kid;
const envelopeSeq = 17;
const envelopeNonce = Buffer.from("000102030405060708090a0b", "hex");
const envelopeKey = Buffer.from("1f1e1d1c1b1a191817161514131211100f0e0d0c0b0a09080706050403020100", "hex");
const inner = {
  v: 1,
  id: b64urlEncode(repeat(0x55, 16)),
  kind: "req",
  method: "session.prompt",
  params: {
    sessionId: "session-demo-0001",
    requestId: b64urlEncode(repeat(0x66, 16)),
    mode: "queue",
    content: [{ type: "text", text: "hello" }],
  },
  ts: 1766000000000,
};
const innerSerialized = serializeInnerMessage(inner);
const envelopeN = b64urlEncode(envelopeNonce);
const envelopeAad = buildAadString({
  to: envelopeTo,
  seq: envelopeSeq,
  kid: envelopeKid,
  n: envelopeN,
});
const envelopeCt = seal(innerSerialized.bytes, {
  key: envelopeKey,
  nonce: envelopeNonce,
  aad: buildAadBytes({ to: envelopeTo, seq: envelopeSeq, kid: envelopeKid, n: envelopeN }),
});
const envelope = {
  v: 1,
  t: "e2e",
  to: envelopeTo,
  seq: envelopeSeq,
  kid: envelopeKid,
  n: envelopeN,
  ct: b64urlEncode(envelopeCt),
};
const envelopeWire = serializeEnvelope(envelope);
const envelopeVector = {
  keyHex: hex(envelopeKey),
  nonceHex: hex(envelopeNonce),
  nB64url: envelopeN,
  to: envelopeTo,
  seq: envelopeSeq,
  kid: envelopeKid,
  inner,
  innerJsonUtf8: innerSerialized.json,
  innerJsonHex: hex(innerSerialized.bytes),
  aadUtf8: envelopeAad,
  aadHex: hex(Buffer.from(envelopeAad, "utf8")),
  ciphertextHex: hex(envelopeCt),
  envelope,
  serializedUtf8: envelopeWire,
  serializedHex: hex(Buffer.from(envelopeWire, "utf8")),
};

// ---- 6. Nonce 计数器 ----
const noncePrefix = Buffer.from("a1b2c3d4", "hex");
const nonceSeq = new NonceSequence({ prefix: noncePrefix });
const nonces = [0, 1, 2, 3].map(() => {
  const nonce = nonceSeq.next();
  return { hex: hex(nonce), b64url: b64urlEncode(nonce) };
});
const nonce = {
  prefixHex: hex(noncePrefix),
  nonces,
  nextCounterAfter4: nonceSeq.nextCounter.toString(),
  maxFramesPerKey: CRYPTO.MAX_FRAMES_PER_KEY,
  overflowError: "rekey_required",
};

// ---- 7. 配对（二维码路径）----
const nowMs = 1766000000000;
const registry = new DeviceRegistry();
const hostIdentity = hostIdentityFromKeyPair(hostStatic);
const host = new PairingHost(hostIdentity, registry, {
  now: () => nowMs,
  hostEphemeralKeyPairFactory: () => hostEphemeral,
  serverNonceFactory: () => repeat(0x71, 16),
  pairingIdFactory: () => b64urlEncode(repeat(0x81, 16)),
  offerSecretFactory: () => repeat(0x82, 16),
  deviceIdFactory: () => b64urlEncode(repeat(0x83, 16)),
  relayTokenFactory: () => Buffer.from(Array.from({ length: 32 }, (_, i) => 0xa0 + i)),
  innerIdFactory: () => b64urlEncode(repeat(0x84, 16)),
  pairingChannelNoncePrefix: Buffer.from("b1b2b3b4", "hex"),
  pairingChannelCreatedAt: nowMs,
});
const offer = host.createQrOffer({ relay: "wss://relay.example.test/v1/ws/pair" });
const deviceIdentity = deviceIdentityFromKeyPair("Harmony Phone", deviceStatic);
const pairDevice = new PairingDevice(offer.qr, deviceIdentity, {
  now: () => nowMs,
  ephemeralKeyPair: deviceEphemeral,
  clientNonce: repeat(0x72, 16),
  pairingChannelNoncePrefix: Buffer.from("c1c2c3c4", "hex"),
  pairingChannelCreatedAt: nowMs,
});
const deviceHello = pairDevice.buildDeviceHello();
const hostHello = host.handleDeviceHello(clone(deviceHello)).message;
const deviceSas = pairDevice.receiveHostHello(clone(hostHello)).sas;
const deviceConfirm = pairDevice.confirmSas();
const hostSas = host.handleDeviceConfirm(clone(deviceConfirm)).sas;
if (deviceSas !== hostSas) throw new Error("SAS mismatch");
host.confirmSas(offer.qr.pid);
const finish = host.finish(offer.qr.pid);
const deviceFinish = pairDevice.receiveFinish(finish.wire);
const hostRecord = registry.get(finish.deviceId);
if (hostRecord === undefined) throw new Error("record missing");
const pairing = {
  nowMs,
  relay: offer.qr.relay,
  qr: offer.qr,
  qrText: offer.qrText,
  hostIdentity: {
    staticPrivateHex: hex(hostIdentity.keyPair.privateKey),
    staticPublicHex: hex(hostIdentity.keyPair.publicKey),
    staticPublicKeyHex: hex(hostIdentity.keyPair.publicKey),
    hostFingerprint: hostIdentity.hostFingerprint,
  },
  deviceIdentity: {
    name: deviceIdentity.name,
    staticPrivateHex: hex(deviceIdentity.keyPair.privateKey),
    staticPublicHex: hex(deviceIdentity.keyPair.publicKey),
    staticPublicKeyHex: hex(deviceIdentity.keyPair.publicKey),
  },
  ephemerals: {
    hostPrivateHex: hex(hostEphemeral.privateKey),
    hostPublicHex: hex(hostEphemeral.publicKey),
    devicePrivateHex: hex(deviceEphemeral.privateKey),
    devicePublicHex: hex(deviceEphemeral.publicKey),
  },
  deviceHello,
  hostHello,
  deviceConfirm,
  sas: hostSas,
  pairingChannelNoncePrefixHex: "b1b2b3b4",
  deviceChannelNoncePrefixHex: "c1c2c3c4",
  finish: {
    envelope: finish.envelope,
    wire: finish.wire,
    deviceId: finish.deviceId,
    deviceName: finish.deviceName,
    innerId: b64urlEncode(repeat(0x84, 16)),
    innerTs: nowMs,
  },
  deviceRecord: deviceFinish.record,
  pairingMasterKeyHex: hex(deviceFinish.pairingMasterKey),
  hostRecord: {
    deviceId: hostRecord.deviceId,
    deviceStaticPub: hostRecord.deviceStaticPub,
    deviceName: hostRecord.deviceName,
    relayTokenHash: hostRecord.relayTokenHash,
    pairedAt: hostRecord.pairedAt,
    status: hostRecord.status,
  },
  innerPayload: deviceFinish.payload,
};

// ---- 8. 重连握手 + 第一条消息 ----
const reconnectHost = new ReconnectHost(hostIdentity, registry, {
  now: () => nowMs,
  ephemeralKeyPairFactory: () => hostEphemeral2,
  connIdFactory: () => b64urlEncode(repeat(0x85, 16)),
  sendNoncePrefix: Buffer.from("d1d2d3d4", "hex"),
  createdAt: nowMs,
});
const reconnectDevice = new ReconnectDevice(deviceIdentity, deviceFinish.record, {
  now: () => nowMs,
  ephemeralKeyPair: deviceEphemeral2,
  sendNoncePrefix: Buffer.from("e1e2e3e4", "hex"),
  createdAt: nowMs,
});
const hsHostHello = reconnectHost.start();
const hsDeviceHello = reconnectDevice.onHostHello(clone(hsHostHello));
const hostHello2 = reconnectHost.onDeviceHello(clone(hsDeviceHello));
const hostFinish = reconnectDevice.onHostFinish(clone(hostHello2.message));
const deviceId = deviceFinish.payload.deviceId;
const deviceTo = `d:${deviceId}`;
const reqInner = {
  v: 1,
  id: b64urlEncode(repeat(0x91, 16)),
  kind: "req",
  method: "session.list",
  params: {},
  ts: nowMs,
};
const deviceFrame = hostFinish.channel.encryptInner(reqInner, deviceTo);
const hostDecrypted = hostHello2.channel.decryptEnvelope(deviceFrame.envelope, { expectedTo: deviceTo });
const resInner = {
  v: 1,
  id: reqInner.id,
  kind: "res",
  ok: true,
  result: { items: [], nextCursor: null },
  ts: nowMs,
};
const hostFrame = hostHello2.channel.encryptInner(resInner, deviceTo);
const deviceDecrypted = hostFinish.channel.decryptEnvelope(hostFrame.envelope, { expectedTo: deviceTo });
const reconnect = {
  hostStaticPrivateHex: hex(hostIdentity.keyPair.privateKey),
  hostStaticPublicHex: hex(hostIdentity.keyPair.publicKey),
  hostFingerprint: hostIdentity.hostFingerprint,
  deviceStaticPrivateHex: hex(deviceIdentity.keyPair.privateKey),
  deviceStaticPublicHex: hex(deviceIdentity.keyPair.publicKey),
  deviceId,
  deviceName: deviceIdentity.name,
  hostEphemeralPrivateHex: hex(hostEphemeral2.privateKey),
  hostEphemeralPublicHex: hex(hostEphemeral2.publicKey),
  deviceEphemeralPrivateHex: hex(deviceEphemeral2.privateKey),
  deviceEphemeralPublicHex: hex(deviceEphemeral2.publicKey),
  connId: hsHostHello.connId,
  createdAt: nowMs,
  hostSendNoncePrefixHex: "d1d2d3d4",
  deviceSendNoncePrefixHex: "e1e2e3e4",
  hostHello: hsHostHello,
  deviceHello: hsDeviceHello,
  hostFinish: hostHello2.message,
  kid: hostHello2.material.kid,
  requestKeyHex: hex(hostHello2.material.requestKey),
  responseKeyHex: hex(hostHello2.material.responseKey),
  hostProofKeyHex: hex(hostHello2.material.hostProofKey),
  deviceProofKeyHex: hex(hostHello2.material.deviceProofKey),
  deviceRequestFrame: {
    envelope: deviceFrame.envelope,
    wire: deviceFrame.wire,
    inner: reqInner,
  },
  hostResponseFrame: {
    envelope: hostFrame.envelope,
    wire: hostFrame.wire,
    inner: resInner,
  },
  decryptedOnHost: hostDecrypted,
  decryptedOnDevice: deviceDecrypted,
};

const vectors = {
  spec: "dsh-mobile-protocol-v1",
  generatedBy: "DshMobile/packages/protocol/scripts/generate-vectors.mjs",
  suite: ALG_SUITE,
  x25519,
  hkdf,
  sessionKeys,
  aead,
  envelope: envelopeVector,
  nonce,
  pairing,
  reconnect,
};

const out = new URL("../vectors/v1.json", import.meta.url);
writeFileSync(out, `${JSON.stringify(vectors, null, 2)}\n`, "utf8");
console.log(`wrote ${out.pathname}`);
