/**
 * 协议限额（与 DshMobile/packages/protocol/src/constants.ts 的 LIMITS / CRYPTO / KDF_INFO 对齐）。
 */
export class Limits {
  static readonly PROTOCOL_VERSION: number = 1;
  static readonly ALG_SUITE: string = 'x25519-hkdf-sha256-aes256gcm-v1';
  static readonly MAX_TEXT_BYTES: number = 32 * 1024;
  static readonly MAX_IMAGES: number = 4;
  static readonly MAX_IMAGE_BYTES: number = 4 * 1024 * 1024;
  static readonly MAX_TOTAL_IMAGE_BYTES: number = 8 * 1024 * 1024;
  static readonly MAX_PLAINTEXT_JSON_BYTES: number = 12 * 1024 * 1024;
  static readonly MAX_WSS_FRAME_BYTES: number = 16 * 1024 * 1024;
  static readonly MAX_AUDIO_MS: number = 60000;
  static readonly AUDIO_SAMPLE_RATE: number = 16000;
  static readonly AUDIO_CHANNELS: number = 1;
  static readonly AUDIO_BITS_PER_SAMPLE: number = 16;
  static readonly MAX_AUDIO_DATA_BYTES: number = 60 * 16000 * 2;
  static readonly MAX_CONTENT_ITEMS: number = 16;
  static readonly MAX_PROJECTED_ITEMS: number = 50;
  static readonly MAX_PROJECTED_TEXT_BYTES: number = 16 * 1024;
  static readonly MAX_DEVICE_NAME_BYTES: number = 64;
  static readonly MAX_LIST_ITEMS: number = 100;
  static readonly MAX_TITLE_BYTES: number = 256;
  /** session.list 标题搜索 query 的 UTF-8 字节上限（与 protocol LIMITS.MAX_QUERY_BYTES 对齐）。 */
  static readonly MAX_QUERY_BYTES: number = 128;
  /** 0.2.1 workspace 分组字段上限（与 protocol 校验对齐；p41 最终字段上限不同步时只改这里/协议校验）。 */
  static readonly MAX_WORKSPACE_ID_BYTES: number = 128;
  static readonly MAX_WORKSPACE_TITLE_BYTES: number = 256;
  static readonly MAX_WORKSPACE_PATH_BYTES: number = 1024;
  static readonly MAX_LANGUAGE_BYTES: number = 32;
  static readonly MAX_SESSION_ID_BYTES: number = 128;
  static readonly MAX_CURSOR_BYTES: number = 512;
  static readonly MAX_ATTACHMENT_REF_BYTES: number = 512;
  static readonly MAX_RELAY_URL_BYTES: number = 512;
  static readonly MAX_ERROR_MESSAGE_BYTES: number = 256;
  static readonly MAX_RETRY_AFTER_MS: number = 24 * 60 * 60 * 1000;

  static readonly KEY_BYTES: number = 32;
  static readonly PUBLIC_KEY_BYTES: number = 32;
  static readonly NONCE_BYTES: number = 12;
  static readonly NONCE_PREFIX_BYTES: number = 4;
  static readonly GCM_TAG_BYTES: number = 16;
  static readonly MAX_FRAMES_PER_KEY: number = 2147483648; // 2^31
  static readonly REKEY_MAX_AGE_MS: number = 60 * 60 * 1000;
  static readonly SEQ_START: number = 1;
  static readonly MAX_FRAME_SEQ: number = 9007199254740991; // 2^53 - 1
  static readonly ID_BYTES: number = 16;
  static readonly CONNECTION_NONCE_BYTES: number = 16;
  static readonly FINGERPRINT_BYTES: number = 16;
  static readonly PROOF_BYTES: number = 32;
  static readonly PAIRING_TTL_MS: number = 5 * 60 * 1000;
  static readonly PAIRING_MAX_ATTEMPTS: number = 5;
  static readonly PAIRING_SECRET_BYTES: number = 16;
  /** SPAKE2+ P-256 共享点未压缩编码 / 确认 MAC / MHF 输出。 */
  static readonly PAKE_SHARE_BYTES: number = 65;
  static readonly PAKE_CONFIRM_BYTES: number = 32;
  static readonly PAKE_SALT_BYTES: number = 16;
  /** 与 protocol PAKE.MHF_MAXMEM 一致（64 MiB）。 */
  static readonly PAKE_SCRYPT_MAXMEM: number = 64 * 1024 * 1024;
  static readonly SAS_DIGITS: number = 6;
  static readonly SAS_MODULUS: number = 1000000;
  static readonly RELAY_TOKEN_BYTES: number = 32;

  // 图片上传前压缩参数（方案 §6.5 / §10.1）
  static readonly IMAGE_MAX_EDGE: number = 2048;
  static readonly IMAGE_JPEG_QUALITY: number = 85;

  // 重连/重试（方案 §5.5）
  static readonly RETRY_BASE_MS: number = 1000;
  static readonly RETRY_MAX_ATTEMPTS: number = 5;
  static readonly WS_HEARTBEAT_MS: number = 25000;
  static readonly WS_RECONNECT_MAX_MS: number = 30000;
}

export class KdfInfo {
  static readonly SALT: string = 'dsh-mobile/v1|hkdf-salt';
  static readonly HANDSHAKE_MASTER: string = 'dsh-mobile/v1|e2e|handshake';
  static readonly REQUEST_KEY: string = 'dsh-mobile/v1|e2e|key|request';
  static readonly RESPONSE_KEY: string = 'dsh-mobile/v1|e2e|key|response';
  static readonly KID: string = 'dsh-mobile/v1|e2e|kid';
  static readonly HOST_PROOF_KEY: string = 'dsh-mobile/v1|e2e|auth|host';
  static readonly DEVICE_PROOF_KEY: string = 'dsh-mobile/v1|e2e|auth|device';
  static readonly KID_BYTES: number = 9;
  static readonly PAIRING_SALT: string = 'dsh-mobile/v1|pairing-salt';
  static readonly PAIRING_MASTER: string = 'dsh-mobile/v1|pairing|master';
  static readonly PAIRING_MASTER_KEY: string = 'dsh-mobile/v1|pairing|master-key';
  static readonly PAIRING_PROOF_KEY_HOST: string = 'dsh-mobile/v1|pairing|proof|host';
  static readonly PAIRING_PROOF_KEY_DEVICE: string = 'dsh-mobile/v1|pairing|proof|device';
  static readonly PAIRING_SAS: string = 'dsh-mobile/v1|pairing|sas';
  static readonly PAIRING_REQUEST_KEY: string = 'dsh-mobile/v1|pairing|key|request';
  static readonly PAIRING_RESPONSE_KEY: string = 'dsh-mobile/v1|pairing|key|response';
  static readonly PAIRING_KID: string = 'dsh-mobile/v1|pairing|kid';
  static readonly RELAY_TOKEN_HASH: string = 'dsh-mobile/v1|relay-token|';
  static readonly RECONNECT_TRANSCRIPT: string = 'dsh-mobile/v1|reconnect';
  static readonly PAIRING_TRANSCRIPT: string = 'dsh-mobile/v1|pairing';
  static readonly AAD_PREFIX: string = 'dsh-mobile/v1|e2e';
}
