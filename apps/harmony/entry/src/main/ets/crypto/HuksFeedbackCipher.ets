/**
 * 0.3.1 合规修复④：HUKS AES-256-GCM 适配器，专用于本机反馈回执加密（独立 alias）。
 *
 * - 密钥在 HUKS 内生成、不可导出：alias = dshmobile.feedback.records.aes256gcm；
 *   与设备静态 X25519 密钥（dshmobile.device.static.x25519）相互独立。
 * - 每次 seal 生成 12B 随机 nonce，输出 blob = nonce(12) || ciphertext || tag(16)
 *   （HUKS GCM 加密 outData 尾部即 16B auth tag；解密按官方样例以 HUKS_TAG_AE_TAG 传入 tag、
 *   inData 只传密文）。AAD 由上层传固定用途串，绑定反馈回执用途。
 * - 不写日志、不缓存明文。
 */
import { huks } from '@kit.UniversalKeystoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { AppError } from '../common/Errors';
import {
  FeedbackAeadCipher,
  FEEDBACK_BLOB_NONCE_BYTES,
  FEEDBACK_BLOB_TAG_BYTES
} from '../model/FeedbackVaultLogic';

export const FEEDBACK_VAULT_KEY_ALIAS: string = 'dshmobile.feedback.records.aes256gcm';

function concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out: Uint8Array = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

export class HuksFeedbackCipher implements FeedbackAeadCipher {
  private readonly alias: string;

  constructor(alias: string = FEEDBACK_VAULT_KEY_ALIAS) {
    this.alias = alias;
  }

  private async ensureKey(): Promise<void> {
    let exists: boolean = false;
    try {
      exists = await huks.isKeyItemExist(this.alias, { properties: [] });
    } catch (e) {
      exists = false;
    }
    if (exists) { return; }
    // 与官方 AES/GCM 样例一致：生成阶段只带算法/长度/用途；NONCE/AAD/AE_TAG 在每次加解密会话传入。
    const props: huks.HuksParam[] = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      {
        tag: huks.HuksTag.HUKS_TAG_PURPOSE,
        value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT
      }
    ];
    try {
      await huks.generateKeyItem(this.alias, { properties: props });
    } catch (e) {
      // 并发/已存在：再确认一次，仍在才报错。
      let now: boolean = false;
      try {
        now = await huks.isKeyItemExist(this.alias, { properties: [] });
      } catch (e2) {
        now = false;
      }
      if (!now) {
        throw new AppError('huks_error', 'generate feedback key failed');
      }
    }
  }

  private gcmProps(purpose: number, nonce: Uint8Array, aad: Uint8Array, tag: Uint8Array | undefined): huks.HuksParam[] {
    const props: huks.HuksParam[] = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: purpose },
      { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
      { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
      { tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce },
      { tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: aad }
    ];
    if (tag !== undefined) {
      props.push({ tag: huks.HuksTag.HUKS_TAG_AE_TAG, value: tag });
    }
    return props;
  }

  async seal(plaintext: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
    await this.ensureKey();
    const nonce: Uint8Array = cryptoFramework.createRandom().generateRandomSync(FEEDBACK_BLOB_NONCE_BYTES).data;
    const options: huks.HuksOptions = {
      properties: this.gcmProps(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT, nonce, aad, undefined),
      inData: plaintext
    };
    try {
      const init: huks.HuksSessionHandle = await huks.initSession(this.alias, options);
      const fin: huks.HuksReturnResult = await huks.finishSession(init.handle, options);
      if (fin.outData === undefined || fin.outData.length < FEEDBACK_BLOB_TAG_BYTES) {
        throw new AppError('huks_error', 'feedback seal empty');
      }
      return concatBytes(nonce, fin.outData);
    } catch (e) {
      throw new AppError('huks_error', 'feedback seal failed');
    }
  }

  async open(blob: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
    if (blob.length < FEEDBACK_BLOB_NONCE_BYTES + FEEDBACK_BLOB_TAG_BYTES) {
      throw new AppError('key_invalid', 'feedback blob too short');
    }
    await this.ensureKey();
    const nonce: Uint8Array = blob.subarray(0, FEEDBACK_BLOB_NONCE_BYTES);
    const cipherWithTag: Uint8Array = blob.subarray(FEEDBACK_BLOB_NONCE_BYTES);
    const bodyLen: number = cipherWithTag.length - FEEDBACK_BLOB_TAG_BYTES;
    const body: Uint8Array = cipherWithTag.subarray(0, bodyLen);
    const tag: Uint8Array = cipherWithTag.subarray(bodyLen);
    const options: huks.HuksOptions = {
      properties: this.gcmProps(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT, nonce, aad, tag),
      inData: body
    };
    try {
      const init: huks.HuksSessionHandle = await huks.initSession(this.alias, options);
      const fin: huks.HuksReturnResult = await huks.finishSession(init.handle, options);
      if (fin.outData === undefined) {
        throw new AppError('huks_error', 'feedback open empty');
      }
      return fin.outData;
    } catch (e) {
      throw new AppError('aead_auth_failed', 'feedback open failed');
    }
  }
}
