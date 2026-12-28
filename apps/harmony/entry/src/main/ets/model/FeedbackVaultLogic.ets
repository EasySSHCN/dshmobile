/**
 * 0.3.1 合规修复④：反馈回执安全存储纯逻辑（不依赖系统 Kit，主机可测）。
 *
 * 设计：
 * - 新键 feedbackRecordsEncryptedV2 存密文信封 `dshfenc:v1:<base64(nonce||ciphertext||tag)>`；
 *   明文字节为整条记录 JSON 数组（含 ticket）；AAD 固定为用途绑定串 FEEDBACK_RECORDS_AAD。
 * - 加解密由注入的 AEAD 实现完成（设备侧为 HUKS 独立 AES-256-GCM 密钥），本模块不持有明文落盘。
 * - 兼容迁移旧明文键（feedbackRecords / feedbackRecordsV1）：读取 -> 加密保存新键 -> 删除旧明文键。
 * - 坏密文/坏信封不崩溃、返回空串（不返回部分数据）。
 */
import { base64Decode, base64Encode, utf8Decode, utf8Encode } from './Protocol';

/** 旧版明文反馈回执键（当前 0.3.0/0.3.1 候选为 feedbackRecords；V1 为历史兼容位）。 */
export const FEEDBACK_RECORDS_LEGACY_KEYS: string[] = ['feedbackRecords', 'feedbackRecordsV1'];
/** 新版密文信封键（不匹配 feedbackRecordsV* 旧明文命名）。 */
export const FEEDBACK_RECORDS_ENC_KEY: string = 'feedbackRecordsEncryptedV2';
/** 密文信封版本前缀。 */
export const FEEDBACK_RECORDS_ENC_PREFIX: string = 'dshfenc:v1:';
/** AAD：绑定用途与记录格式版本，防止密文被移作他用/跨用途替换。 */
export const FEEDBACK_RECORDS_AAD: string = 'dshmobile.feedbackRecords.v1';
export const FEEDBACK_BLOB_NONCE_BYTES: number = 12;
export const FEEDBACK_BLOB_TAG_BYTES: number = 16;

/** AEAD 适配器：seal 返回 nonce||ciphertext||tag；open 接收同一格式。 */
export interface FeedbackAeadCipher {
  seal(plaintext: Uint8Array, aad: Uint8Array): Promise<Uint8Array>;
  open(blob: Uint8Array, aad: Uint8Array): Promise<Uint8Array>;
}

/** Preferences 抽象端口（设备侧由 KeyStore 适配 preferences；主机测试用内存 Map）。 */
export interface FeedbackPrefsPort {
  getString(key: string): string;
  putString(key: string, value: string): void;
  erase(key: string): void;
  flush(): Promise<void>;
}

export function encodeFeedbackVaultEnvelope(blob: Uint8Array): string {
  return FEEDBACK_RECORDS_ENC_PREFIX + base64Encode(blob);
}

/** 严格解析密文信封；格式不符/长度不足时抛错（调用方捕获后按空记录处理）。 */
export function decodeFeedbackVaultEnvelope(raw: string): Uint8Array {
  if (typeof raw !== 'string' || !raw.startsWith(FEEDBACK_RECORDS_ENC_PREFIX)) {
    throw new Error('feedback_vault_envelope_invalid');
  }
  const body: string = raw.substring(FEEDBACK_RECORDS_ENC_PREFIX.length);
  if (body.length === 0) { throw new Error('feedback_vault_envelope_empty'); }
  const blob: Uint8Array = base64Decode(body, false);
  if (blob.length < FEEDBACK_BLOB_NONCE_BYTES + FEEDBACK_BLOB_TAG_BYTES) {
    throw new Error('feedback_vault_blob_too_short');
  }
  return blob;
}

/** 旧明文迁移前的形状校验：必须是 JSON 数组（避免把无关内容当作回执加密）。 */
export function isFeedbackRecordsJson(text: string): boolean {
  if (typeof text !== 'string' || text.length === 0) { return false; }
  try {
    const parsed = JSON.parse(text) as Object;
    return Array.isArray(parsed);
  } catch (e) {
    return false;
  }
}

function eraseLegacyKeys(port: FeedbackPrefsPort): boolean {
  let erased: boolean = false;
  for (let i: number = 0; i < FEEDBACK_RECORDS_LEGACY_KEYS.length; i++) {
    const key: string = FEEDBACK_RECORDS_LEGACY_KEYS[i];
    if (port.getString(key).length > 0) {
      port.erase(key);
      erased = true;
    }
  }
  return erased;
}

function firstLegacyRaw(port: FeedbackPrefsPort): string {
  for (let i: number = 0; i < FEEDBACK_RECORDS_LEGACY_KEYS.length; i++) {
    const raw: string = port.getString(FEEDBACK_RECORDS_LEGACY_KEYS[i]);
    if (raw.length > 0) { return raw; }
  }
  return '';
}

/**
 * 读取反馈回执：
 * 1) 优先解密新键；坏密文 -> ''（不崩溃、不返回部分数据），成功后顺手清掉遗留旧明文键；
 * 2) 无新密文时读旧明文键：有效 JSON 数组 -> 加密写新键、flush 后删旧明文键、返回原明文；
 *    非数组/损坏 -> 删除旧明文键并返回 ''；
 * 3) 全缺 -> ''。
 */
export async function loadFeedbackRecordsSecure(port: FeedbackPrefsPort,
  cipher: FeedbackAeadCipher): Promise<string> {
  const encRaw: string = port.getString(FEEDBACK_RECORDS_ENC_KEY);
  if (encRaw.length > 0) {
    let text: string = '';
    try {
      const blob: Uint8Array = decodeFeedbackVaultEnvelope(encRaw);
      const plain: Uint8Array = await cipher.open(blob, utf8Encode(FEEDBACK_RECORDS_AAD));
      text = utf8Decode(plain);
    } catch (e) {
      return '';
    }
    if (!isFeedbackRecordsJson(text)) { return ''; }
    if (eraseLegacyKeys(port)) {
      try { await port.flush(); } catch (e) { /* 清理旧明文失败不阻塞已解密数据 */ }
    }
    return text;
  }
  const legacy: string = firstLegacyRaw(port);
  if (legacy.length === 0) { return ''; }
  if (!isFeedbackRecordsJson(legacy)) {
    try {
      eraseLegacyKeys(port);
      await port.flush();
    } catch (e) { /* ignore */ }
    return '';
  }
  let packed: string = '';
  try {
    const blob: Uint8Array = await cipher.seal(utf8Encode(legacy), utf8Encode(FEEDBACK_RECORDS_AAD));
    packed = encodeFeedbackVaultEnvelope(blob);
  } catch (e) {
    return '';
  }
  try {
    port.putString(FEEDBACK_RECORDS_ENC_KEY, packed);
    await port.flush();
    eraseLegacyKeys(port);
    await port.flush();
    return legacy;
  } catch (e) {
    return '';
  }
}

/** 加密保存（整条记录 JSON）；先写新密文键，随后删除旧明文键并 flush。失败向上抛错。 */
export async function saveFeedbackRecordsSecure(port: FeedbackPrefsPort, cipher: FeedbackAeadCipher,
  raw: string): Promise<void> {
  const blob: Uint8Array = await cipher.seal(utf8Encode(raw), utf8Encode(FEEDBACK_RECORDS_AAD));
  port.putString(FEEDBACK_RECORDS_ENC_KEY, encodeFeedbackVaultEnvelope(blob));
  eraseLegacyKeys(port);
  await port.flush();
}
