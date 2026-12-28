/**
 * 鸿蒙端密码原语适配器（CryptoArchitectureKit + HUKS 密钥协商）。
 *
 * 探测结论（SDK API 26.0.1.130，@ohos.security.cryptoFramework.d.ts / @ohos.security.huks.d.ts）：
 *  - CryptoArchitectureKit：KeyAgreement 支持 X25519（createKeyAgreement 文档：除 ECDH 外自 API 11 支持 X25519/DH）；
 *    AsyKeyGenerator('X25519') 可生成/导入 X25519 密钥；Kdf 支持 HKDF-SHA256；Cipher 支持 AES-256-GCM。
 *  - HUKS：HUKS_ALG_X25519 = 101、HUKS_KEY_PURPOSE_AGREE = 256、HUKS_TAG_AGREE_ALG / HUKS_TAG_AGREE_PUBLIC_KEY，
 *    可生成不可导出静态设备私钥并在 HUKS 内做 X25519 协商（本文件 huksX25519）。
 *  - 注意：设备/系统镜像是否真的实现 X25519 需真机验证（本轮未连真机）；运行时失败会显式抛
 *    x25519_unsupported / huks_error，不静默降级到 P-256。
 *
 * 2026-12-19 CH-B P-01 修复（X25519 公钥编码）：
 *  - 线缆上公钥/私钥句柄两端约定均为 raw 32B（见 packages/protocol/README.md）；CryptoArchitectureKit 的
 *    AsyKeyGenerator.convertKey(pubKey, priKey) 与 KeyAgreement.generateSecret 的 PubKey 必须来自 ASN.1 /
 *    X.509 / DER 编码（SDK d.ts: Key.getEncoded 注释；convertKey 文档“公钥应符合 ASN.1 语法、X.509 规范
 *    和 DER 编码格式”）；真机 HCF 报 d2i_PUBKEY fail / asn1 too long 即对 raw 32B 调 convertKey 所致。
 *    因此软路径导入对端公钥前用 x25519RawPubToSpkiDer 包装为 44B SPKI DER，导出公钥时用
 *    x25519RawPubFromEncoded 归一为 raw 32B。
 *  - HUKS：X25519/Ed25519 是例外——exportKeyItem 实际返回 raw 32B 公钥（security_huks
 *    utils/crypto_adapter/hks_client_service_adapter.c Curve25519ToX509PublicKey 直接复制 32B），且
 *    updateSession 的 inData 也必须走 raw 32B（GetHksPubKeyInnerFormat → TranslateToInnerCurve25519Format
 *    要求 key->size == 32，44B SPKI DER 会返回 HKS_ERROR_INVALID_KEY_INFO = -19，CH-B window-02 真机实测）。
 *    SPKI DER 包装只用于 CryptoArchitectureKit 的 convertKey（软路径）。
 *
 * 2026-12-19 CH-B window-02 修复（HUKS X25519 参数集/输入格式）：
 *  - updateSession.inData 改回 raw 32B；init/update 使用官方《Key Agreement (ArkTS)》X25519 样例的完整
 *    properties（ALGORITHM/PURPOSE/KEY_SIZE/DIGEST/PADDING/BLOCK_MODE），DERIVED flag 取
 *    HUKS_STORAGE_KEY_EXPORT_ALLOWED（导出模式）；finish 按官方 DH 导出模式传空 properties/inData，
 *    期望 outData 32B 共享秘密。参数构造与错误码映射抽到纯函数 HuksX25519Params.ets 供 host 测试。
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { huks } from '@kit.UniversalKeystoreKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppError, errorCodeOf } from '../common/Errors';
import {
  CryptoPrimitives,
  X25519KeyMaterial,
  X25519PrivateHandle
} from '../model/Protocol';
import {
  x25519RawPubFromEncoded,
  x25519RawPubToSpkiDer
} from './X25519Codec';
import {
  classifyHuksAgreeError,
  HUKS_X25519_SHARED_SECRET_BYTES,
  huksX25519AgreeProperties,
  huksX25519PeerPublicKeyBytes,
  HuksParamSpec,
  HuksX25519ParamKey
} from './HuksX25519Params';

/** 纯函数参数键 → HUKS 枚举 tag（枚举映射留在 ArkTS 侧，参数值/键序来自可测纯函数）。 */
function huksTagOf(key: HuksX25519ParamKey): huks.HuksTag {
  switch (key) {
    case 'algorithm': return huks.HuksTag.HUKS_TAG_ALGORITHM;
    case 'purpose': return huks.HuksTag.HUKS_TAG_PURPOSE;
    case 'keySize': return huks.HuksTag.HUKS_TAG_KEY_SIZE;
    case 'digest': return huks.HuksTag.HUKS_TAG_DIGEST;
    case 'padding': return huks.HuksTag.HUKS_TAG_PADDING;
    case 'blockMode': return huks.HuksTag.HUKS_TAG_BLOCK_MODE;
    default: return huks.HuksTag.HUKS_TAG_DERIVED_AGREED_KEY_STORAGE_FLAG;
  }
}

function toHuksParams(specs: HuksParamSpec[]): huks.HuksParam[] {
  const out: huks.HuksParam[] = [];
  for (let i: number = 0; i < specs.length; i++) {
    out.push({ tag: huksTagOf(specs[i].key), value: specs[i].value });
  }
  return out;
}

export class SoftPrivateHandle implements X25519PrivateHandle {
  readonly kind: string = 'sw';
  readonly key: cryptoFramework.PriKey;

  constructor(key: cryptoFramework.PriKey) {
    this.key = key;
  }
}

export class HuksPrivateHandle implements X25519PrivateHandle {
  readonly kind: string = 'huks';
  readonly alias: string;

  constructor(alias: string) {
    this.alias = alias;
  }
}

export class HarmonyCrypto implements CryptoPrimitives {
  async generateX25519(): Promise<X25519KeyMaterial> {
    try {
      const gen: cryptoFramework.AsyKeyGenerator = cryptoFramework.createAsyKeyGenerator('X25519');
      const kp: cryptoFramework.KeyPair = await gen.generateKeyPair();
      // SDK getEncoded() 的公钥为 X.509 DER（44B）；兼容直接返回 raw 32B 的实现。
      const pub: Uint8Array = x25519RawPubFromEncoded(kp.pubKey.getEncoded().data);
      return { privateKey: new SoftPrivateHandle(kp.priKey), publicKey: pub };
    } catch (e) {
      if (errorCodeOf(e, '').length > 0) { throw e as Error; }
      throw new AppError('x25519_unsupported', 'generateX25519 failed');
    }
  }

  async x25519(privateKey: X25519PrivateHandle, peerPublicKey: Uint8Array): Promise<Uint8Array> {
    if (privateKey.kind === 'huks') {
      return this.huksX25519((privateKey as HuksPrivateHandle).alias, peerPublicKey);
    }
    const soft: SoftPrivateHandle = privateKey as SoftPrivateHandle;
    try {
      const gen: cryptoFramework.AsyKeyGenerator = cryptoFramework.createAsyKeyGenerator('X25519');
      // 线缆上对端公钥是 raw 32B；convertKey 底层 d2i_PUBKEY 需要 X.509 SPKI DER。
      const peerSpkiDer: Uint8Array = x25519RawPubToSpkiDer(peerPublicKey);
      const peer: cryptoFramework.KeyPair = await gen.convertKey({ data: peerSpkiDer }, null);
      const agree: cryptoFramework.KeyAgreement = cryptoFramework.createKeyAgreement('X25519');
      const secret: cryptoFramework.DataBlob = await agree.generateSecret(soft.key, peer.pubKey);
      if (secret.data.length !== 32) { throw new AppError('key_invalid', 'x25519_length'); }
      return secret.data;
    } catch (e) {
      if (errorCodeOf(e, '').length > 0) { throw e as Error; }
      throw new AppError('key_invalid', 'x25519_dh');
    }
  }

  /**
   * HUKS 内 X25519 协商：私钥 alias 不可导出，peerPublicKey 为线缆上的 raw 32B 公钥。
   *
   * 依据（OpenHarmony 官方《Key Agreement (ArkTS)》X25519/DH 导出样例 + security_huks 源码）：
   *  - initSession(alias, {properties = 完整 X25519 AGREE 属性集, inData = []})；
   *  - updateSession(handle, {properties = 同一完整属性集, inData = 对端公钥 raw 32B})：
   *    update 的 inData 必须 raw 32B——HksCoreAgreeThreeStageUpdate → GetHksPubKeyInnerFormat →
   *    TranslateToInnerCurve25519Format 在 key->size != 32 时返回 HKS_ERROR_INVALID_KEY_INFO(-19)
   *    （window-02 传入 44B SPKI DER 即失败在此）；HUKS 导出 X25519 公钥同样是 raw 32B。
   *  - 属性集：ALGORITHM=X25519、PURPOSE=AGREE、KEY_SIZE=256、DIGEST=NONE、PADDING=NONE、BLOCK_MODE=CBC，
   *    DERIVED_AGREED_KEY_STORAGE_FLAG=KEY_EXPORT_ALLOWED（设备静态密钥生成时未设该 tag，文档表格允许协商时
   *    设为导出模式；不修改已成功的生成参数）。
   *  - finishSession(handle, {properties: [], inData: []})：按官方 DH 导出模式样例，outData 返回 32B 共享秘密。
   * 不再在 update 里传 SPKI DER，也不再在 init 里放 HUKS_TAG_AGREE_PUBLIC_KEY。
   */
  private async huksX25519(alias: string, peerPublicKey: Uint8Array): Promise<Uint8Array> {
    const peerRaw: Uint8Array = huksX25519PeerPublicKeyBytes(peerPublicKey);
    const agreeProps: huks.HuksParam[] = toHuksParams(huksX25519AgreeProperties(true));
    const initOptions: huks.HuksOptions = { properties: agreeProps, inData: new Uint8Array(0) };
    const updateOptions: huks.HuksOptions = { properties: agreeProps, inData: peerRaw };
    const finishOptions: huks.HuksOptions = { properties: [], inData: new Uint8Array(0) };
    try {
      const handle: huks.HuksSessionHandle = await huks.initSession(alias, initOptions);
      await huks.updateSession(handle.handle, updateOptions);
      const res: huks.HuksReturnResult = await huks.finishSession(handle.handle, finishOptions);
      if (res.outData === undefined || res.outData.length !== HUKS_X25519_SHARED_SECRET_BYTES) {
        throw new AppError('key_invalid', 'huks_secret_length');
      }
      return res.outData;
    } catch (e) {
      if (errorCodeOf(e, '').length > 0) { throw e as Error; }
      const be: BusinessError | null = (e !== null && e !== undefined) ? e as BusinessError : null;
      const code: number = (be !== null && typeof be.code === 'number') ? be.code : 0;
      throw new AppError('key_invalid', 'huks_agree_' + classifyHuksAgreeError(code));
    }
  }

  async hkdfSha256(ikm: Uint8Array, salt: Uint8Array, info: Uint8Array, length: number): Promise<Uint8Array> {
    try {
      const kdf: cryptoFramework.Kdf = cryptoFramework.createKdf('HKDF|SHA256');
      const spec: cryptoFramework.HKDFSpec = {
        algName: 'HKDF',
        key: ikm,
        salt: salt,
        info: info,
        keySize: length
      };
      const out: cryptoFramework.DataBlob = await kdf.generateSecret(spec);
      if (out.data.length !== length) { throw new AppError('key_invalid', 'hkdf_length'); }
      return out.data;
    } catch (e) {
      if (errorCodeOf(e, '').length > 0) { throw e as Error; }
      throw new AppError('key_invalid', 'hkdf');
    }
  }

  async hmacSha256(key: Uint8Array, data: Uint8Array): Promise<Uint8Array> {
    try {
      const symGen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('HMAC');
      const symKey: cryptoFramework.SymKey = await symGen.convertKey({ data: key });
      const mac: cryptoFramework.Mac = cryptoFramework.createMac('SHA256');
      await mac.init(symKey);
      await mac.update({ data: data });
      const out: cryptoFramework.DataBlob = await mac.doFinal();
      return out.data;
    } catch (e) {
      throw new AppError('key_invalid', 'hmac_sha256');
    }
  }

  async sha256(data: Uint8Array): Promise<Uint8Array> {
    try {
      const md: cryptoFramework.Md = cryptoFramework.createMd('SHA256');
      await md.update({ data: data });
      const out: cryptoFramework.DataBlob = await md.digest();
      return out.data;
    } catch (e) {
      throw new AppError('key_invalid', 'sha256');
    }
  }

  async aesGcmSeal(key: Uint8Array, nonce: Uint8Array, aad: Uint8Array, plaintext: Uint8Array): Promise<Uint8Array> {
    try {
      const symKey: cryptoFramework.SymKey = await this.aesKey(key);
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
      const params: cryptoFramework.GcmParamsSpec = {
        algName: 'GcmParamsSpec',
        iv: { data: nonce },
        aad: { data: aad },
        authTag: { data: new Uint8Array(0) }
      };
      await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, params);
      const out: cryptoFramework.DataBlob = await cipher.doFinal({ data: plaintext });
      return out.data;
    } catch (e) {
      if (errorCodeOf(e, '').length > 0) { throw e as Error; }
      throw new AppError('key_invalid', 'aes_gcm_seal');
    }
  }

  async aesGcmOpen(key: Uint8Array, nonce: Uint8Array, aad: Uint8Array, ciphertext: Uint8Array): Promise<Uint8Array> {
    if (ciphertext.length < 16) { throw new AppError('aead_auth_failed', 'aead_auth_failed'); }
    try {
      const body: Uint8Array = ciphertext.subarray(0, ciphertext.length - 16);
      const tag: Uint8Array = ciphertext.subarray(ciphertext.length - 16);
      const symKey: cryptoFramework.SymKey = await this.aesKey(key);
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
      const params: cryptoFramework.GcmParamsSpec = {
        algName: 'GcmParamsSpec',
        iv: { data: nonce },
        aad: { data: aad },
        authTag: { data: tag }
      };
      await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, params);
      const out: cryptoFramework.DataBlob = await cipher.doFinal({ data: body });
      return out.data;
    } catch (e) {
      throw new AppError('aead_auth_failed', 'aead_auth_failed');
    }
  }

  private async aesKey(key: Uint8Array): Promise<cryptoFramework.SymKey> {
    if (key.length !== 32) { throw new AppError('key_invalid', 'aes256_length'); }
    const gen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES256');
    return gen.convertKey({ data: key });
  }

  randomBytes(length: number): Uint8Array {
    const rnd: cryptoFramework.Random = cryptoFramework.createRandom();
    return rnd.generateRandomSync(length).data;
  }
}
