/**
 * KeyStore：HUKS 不可导出设备静态私钥 + Asset Store Kit 保存 relay token + Preferences 只存非敏感设置。
 * 依据方案 §4.2 / §6.4：Preferences 不存 token、正文、音频；HUKS 私钥不可导出。
 */
import { huks } from '@kit.UniversalKeystoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { asset } from '@kit.AssetStoreKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { AnonPrefsPort, applyAnonIdReset } from '../model/AnonResetLogic';
import {
  FeedbackAeadCipher,
  FeedbackPrefsPort,
  loadFeedbackRecordsSecure,
  saveFeedbackRecordsSecure
} from '../model/FeedbackVaultLogic';
import { FEEDBACK_VAULT_KEY_ALIAS, HuksFeedbackCipher } from '../crypto/HuksFeedbackCipher';
import { AppError, errorCodeOf } from '../common/Errors';
import {
  DeviceIdentity,
  PairingPayload,
  PairedDeviceRecord,
  base64UrlEncode,
  isSafeId,
  isValidBase64UrlId
} from '../model/Protocol';
import { HuksPrivateHandle } from '../crypto/HarmonyCrypto';
import { x25519RawPubFromEncoded } from '../crypto/X25519Codec';
import { encodeRelayTokenStorage, decodeRelayTokenStorage } from './RelayLogic';
// 0.2.5 直连激活接线：开关键与归一化。
import {
  LAN_DIRECT_ENABLED_KEY,
  SRFLX_ENABLED_KEY,
  isValidLanCertFp,
  normalizeHostFingerprint,
  normalizeLanDirectEnabled
} from '../model/LanTransportLogic';
import {
  OtaPrefs,
  defaultOtaPrefs,
  normalizeOtaPrefs,
  OTA_PREF_KEY_AUTO_CHECK,
  OTA_PREF_KEY_WIFI_ONLY,
  OTA_PREF_KEY_BETA_CHANNEL,
  OTA_PREF_KEY_INSTALL_ID,
  OTA_PREF_KEY_LAST_CHECK_AT
} from '../ota/OtaSettingsLogic';
import {
  FAST_PAIRING_AUTO_CONFIRM_KEY,
  normalizeFastPairingAutoConfirm
} from '../model/FastPairingLogic';
import {
  KEEPALIVE_KEY,
  KEEPALIVE_MODE_OFF,
  normalizeKeepaliveMode
} from '../model/KeepaliveLogic';
import {
  NEW_MESSAGE_SOUND_KEY,
  normalizeNewMessageSoundEnabled
} from '../model/UnreadLogic';
// 2026-12-24 语音发送方式（按住说话默认 / 按一下说话）：Preferences 键 voiceSendMode。
import {
  VOICE_MODE_HOLD,
  normalizeVoiceSendMode
} from '../model/VoiceSendLogic';
// 0.2.4 appearance-impl（合并点 K1：import 追加）——外观模式键与归一化。
import {
  APPEARANCE_MODE_KEY,
  APPEARANCE_MODE_DEFAULT,
  normalizeAppearanceMode
} from '../model/DesignTokens';
// 0.3.0 四语言全界面：界面语言设置键（追加式新键；缺省/损坏值回落 system）。
import {
  UI_LANGUAGE_KEY,
  UI_LANGUAGE_DEFAULT,
  normalizeUiLanguageSetting
} from '../model/UiTexts';
// 0.3.3 运行时可回滚开关（Preferences 布尔键 sessionListDiffEnabled；默认 false=旧整表路径）。
import {
  SESSION_LIST_DIFF_KEY,
  SESSION_LIST_DIFF_DEFAULT,
  normalizeSessionListDiffEnabled
} from '../model/SessionListLogic';
// 0.3.0 stats/feedback: new Preferences keys (opt-in default off; anonId random; draft/records app-private).
import {
  PORTRAIT_LOCK_KEY,
  PORTRAIT_LOCK_DEFAULT,
  normalizePortraitLockEnabled
} from '../model/OrientationLogic';
import {
  PRIVACY_POLICY_KEY,
  PRIVACY_ACCEPTED_DEFAULT,
  normalizePrivacyAccepted
} from '../model/PrivacyConsentLogic';
import {
  ANON_ID_KEY,
  API_BASE_URL_KEY,
  DEFAULT_API_BASE_URL,
  STATS_ENABLED_KEY,
  STATS_LAST_ATTEMPT_AT_KEY,
  STATS_LAST_ATTEMPT_VERSION_KEY,
  StatsMeta,
  isValidAnonId,
  normalizeApiBaseUrl,
  statsMetaFromPrefs
} from '../model/TelemetryLogic';

const DEVICE_KEY_ALIAS: string = 'dshmobile.device.static.x25519';
const TOKEN_ASSET_ALIAS: string = 'dshmobile.relay.token';
const PREFS_NAME: string = 'dshmobile_settings';
/** LAN TLS 证书 pin（P1 TOFU；非敏感指纹，Preferences；解除配对/清除数据时删除）。 */
const LAN_CERT_FP_PREF_KEY: string = 'lanCertFp';

export interface StoredSettings {
  relayUrl: string;
  deviceName: string;
  /** pc_offline（默认）/ phone_offline / online */
  voiceMode: string;
  onlineVoiceEnabled: boolean;
  onlineTtsEnabled: boolean;
  /** 回复朗读：off（关）/ manual（手动点读，默认）/ auto（自动朗读新回复） */
  ttsReadMode: string;
  /** 2026-12-24 语音发送方式：hold（按住说话，默认）/ tap（按一下说话）；缺省/非法回落 hold。 */
  voiceSendMode: string;
  diagnosticLogging: boolean;
  /** 会话列表显示开关：未归档默认开，已归档默认关（项目组 建议值，待最终拍板）。 */
  showActiveSessions: boolean;
  showArchivedSessions: boolean;
  /** 0.2.1 会话范围：all（默认）/ phone（仅手机端）/ pc（仅电脑端）。 */
  workspaceScope: string;
  /** 0.2.2 快速配对（自动确认 SAS）：默认 false；仅跳过人工确认交互。 */
  fastPairingAutoConfirm: boolean;
  /**
   * 0.2.2 需求② 连接保活档位：off（默认，仅前台事件驱动）/ hours / days / weeks / always。
   * 新增键（不在既有 21 键 freeze 清单内）；缺省/损坏值一律按默认 off，对老数据零影响。
   */
  keepaliveMode: string;
  /**
   * 0.2.4 需求②（unread-badge-impl）新消息提示音：默认开；与 TTS 自动朗读互不影响。
   * 新增键（不在冻结清单内）；缺省/损坏值按默认 true（normalizeNewMessageSoundEnabled）。
   */
  newMessageSoundEnabled: boolean;
  /**
   * 0.2.4 需求③（appearance-impl）外观模式：light / dark / system（默认 system）。
   * 新增键（不在冻结清单内，口径同 unread-badge-impl）；缺省/损坏值按默认 system，对老数据零影响。
   */
  appearanceMode: string;
  /**
   * 0.2.5 直连激活接线："局域网直连"总开关（连接组 toggle）。
   * 默认开（normalizeLanDirectEnabled：仅显式 false 关闭）；未配对不激活（SessionService gating）。
   * 新增键（不在冻结清单内）；缺省/损坏值按默认 true，对老数据零影响。
   */
  lanDirectEnabled: boolean;
  /**
   * 0.3.0 跨网直连开关（默认开 normalizeLanDirectEnabled 同语义；
   * 未配对不激活——SessionService 对 bridge 下发 srflx 候选的门控）。
   */
  srflxEnabled: boolean;
  /**
   * 0.3.0 四语言全界面新增键：界面语言 system / zh-Hans / zh-TW / en / ko。
   * 追加式新键（不在冻结清单内）；缺省/损坏值按默认 system，对老数据零影响。
   */
  uiLanguage: string;
  /** 0.3.0 stats/feedback: opt-in anonymous usage statistics (default false; debug/QA builds never report). */
  usageStatsEnabled: boolean;
  /** 0.3.0 stats/feedback: DSHPlug API base URL (default https://dshplug.cn; https only except loopback). */
  apiBaseUrl: string;
  /** 0.3.0 vc16 锁定竖屏开关：默认 true（锁竖屏）；false 恢复跟随系统可旋转。 */
  portraitLockEnabled: boolean;
  /** 0.3.3 会话列表 diff 局部刷新回滚开关（Preferences 键 sessionListDiffEnabled；默认 false=旧整表路径）。 */
  sessionListDiffEnabled: boolean;
  /**
   * P2 实时会话事件本地开关（Preferences 键 p2SessionEventsEnabled；默认 false，不暴露 UI，仅内部/调试配置）。
   * 可选字段：既有读取/保存点不强制补写；缺省即 false。
   */
  p2SessionEventsEnabled?: boolean;
}

/** P2 实时会话事件本地开关（默认 false；不在冻结的既有键清单内，追加式新键）。 */
export const P2_SESSION_EVENTS_KEY: string = 'p2SessionEventsEnabled';
export const P2_SESSION_EVENTS_DEFAULT: boolean = false;

/** 开关归一：仅显式 true 才开（布尔以外/缺省一律 false）。 */
export function normalizeP2SessionEventsEnabled(value: boolean): boolean {
  return value === true;
}

// ---------------------------------------------------------------------------
// HUKS 设备静态身份密钥
// ---------------------------------------------------------------------------

export class KeyStore {
  static isDeviceKeyReady(): boolean {
    try {
      // 同步检查不可用，调用方用 ensureDeviceIdentity 的异常处理
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 在 HUKS 生成不可导出 X25519 静态设备私钥（purpose=AGREE），返回公钥身份。 */
  static async ensureDeviceIdentity(deviceName: string): Promise<DeviceIdentity> {
    let exists: boolean = false;
    try {
      exists = await huks.isKeyItemExist(DEVICE_KEY_ALIAS, { properties: [] });
    } catch (e) {
      exists = false;
    }
    if (!exists) {
      const props: huks.HuksParam[] = [
        { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_X25519 },
        { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_AGREE },
        { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_CURVE25519_KEY_SIZE_256 }
      ];
      try {
        await huks.generateKeyItem(DEVICE_KEY_ALIAS, { properties: props });
      } catch (e) {
        throw new AppError('huks_error', 'generateKeyItem X25519 failed');
      }
    }
    let pub: Uint8Array;
    try {
      // HUKS exportKeyItem 通用文档称 X.509 DER，但 X25519 实现（Curve25519ToX509PublicKey）实际直接返回 raw 32B；
      // 线缆协议要求 raw 32B，x25519RawPubFromEncoded 兼容 raw 32 / SPKI 44 并归一为 raw。
      const out: huks.HuksReturnResult = await huks.exportKeyItem(DEVICE_KEY_ALIAS, { properties: [] });
      if (out.outData === undefined) {
        throw new AppError('key_invalid', 'huks public key missing');
      }
      pub = x25519RawPubFromEncoded(out.outData);
    } catch (e) {
      if (errorCodeOf(e, '').length > 0) { throw e as Error; }
      throw new AppError('huks_error', 'exportKeyItem X25519 failed');
    }
    return {
      name: deviceName,
      privateKey: new HuksPrivateHandle(DEVICE_KEY_ALIAS),
      publicKey: pub,
      deviceStaticPub: base64UrlEncode(pub)
    };
  }

  static async deleteDeviceKey(): Promise<void> {
    try {
      await huks.deleteKeyItem(DEVICE_KEY_ALIAS, { properties: [] });
    } catch (e) {
      // 不存在视为已删除
    }
  }

  // -------------------------------------------------------------------------
  // relay token（Asset Store Kit，非 Preferences）
  // -------------------------------------------------------------------------

  /**
   * 保存 relayToken：配对 finish 返回的是 32 字节随机数的 canonical 无填充 base64url
   * （43 字符），不是 32 字节 UTF-8 文本。先按 canonical 形状校验（不合法时不触碰已存资产），
   * 再以 43 个 ASCII 字节保存原串；更新失败时保留旧 token（不再“先 remove 再 add”）。
   */
  static async saveRelayToken(token: string): Promise<void> {
    const raw: Uint8Array = encodeRelayTokenStorage(token);
    const map: asset.AssetMap = new Map();
    map.set(asset.Tag.SECRET, raw);
    map.set(asset.Tag.ALIAS, stringToUtf8(TOKEN_ASSET_ALIAS));
    map.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    map.set(asset.Tag.DATA_LABEL_NORMAL_1, stringToUtf8('dsh-mobile'));
    const update: asset.AssetMap = new Map();
    update.set(asset.Tag.SECRET, raw);
    let stored: boolean = false;
    try {
      await asset.update(assetAliasQuery(), update);
      stored = true;
    } catch (e) {
      stored = false;
    }
    if (!stored) {
      try {
        await asset.add(map);
        stored = true;
      } catch (e) {
        stored = false;
      }
    }
    if (!stored) {
      // add 可能因资产已存在（24000003）失败；再试一次 update，旧 token 全程未被删除。
      try {
        await asset.update(assetAliasQuery(), update);
        stored = true;
      } catch (e) {
        stored = false;
      }
    }
    if (!stored) {
      throw new AppError('internal', 'save relay token failed');
    }
  }

  static async loadRelayToken(): Promise<string> {
    try {
      const rows: asset.AssetMap[] = await asset.query(assetTokenQuery());
      if (rows.length === 0) { return ''; }
      const value: asset.Value | undefined = rows[0].get(asset.Tag.SECRET);
      if (value === undefined || !(value instanceof Uint8Array)) { return ''; }
      // 校验并还原为 canonical 43 字符 token；形状不符返回 ''（视为未配对，不抛错）。
      return decodeRelayTokenStorage(value as Uint8Array);
    } catch (e) {
      return '';
    }
  }

  static async removeRelayToken(): Promise<void> {
    try {
      await asset.remove(assetTokenQuery());
    } catch (e) {
      // 不存在则忽略
    }
  }

  // -------------------------------------------------------------------------
  // 非敏感设置（Preferences）
  // -------------------------------------------------------------------------

  static async loadSettings(context: common.Context): Promise<StoredSettings> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    let ttsReadMode: string = prefs.getSync('ttsReadMode', '') as string;
    if (ttsReadMode !== 'off' && ttsReadMode !== 'manual' && ttsReadMode !== 'auto') {
      // 旧版本只有 autoReadEnabled 布尔：true→auto，否则默认 manual（手动点读）
      const legacyAuto: boolean = prefs.getSync('autoReadEnabled', false) as boolean;
      ttsReadMode = legacyAuto ? 'auto' : 'manual';
    }
    let showActive: boolean = prefs.getSync('showActiveSessions', true) as boolean;
    let showArchived: boolean = prefs.getSync('showArchivedSessions', false) as boolean;
    // 旧版本无这两个键（走默认值）；损坏值按默认值处理，不改变旧用户列表语义。
    if (typeof showActive !== 'boolean') { showActive = true; }
    if (typeof showArchived !== 'boolean') { showArchived = false; }
    let workspaceScope: string = prefs.getSync('workspaceScope', 'all') as string;
    if (workspaceScope !== 'all' && workspaceScope !== 'phone' && workspaceScope !== 'pc') {
      // 0.2.1 新增键：旧版本无此键/损坏值一律按默认“全部”处理。
      workspaceScope = 'all';
    }
    // 0.2.2 新增键：缺省/损坏值一律按默认关闭（仅显式 true 开启）。
    const fastPairingRaw: boolean = prefs.getSync(FAST_PAIRING_AUTO_CONFIRM_KEY, false) as boolean;
    const fastPairingAutoConfirm: boolean = normalizeFastPairingAutoConfirm(fastPairingRaw);
    // 0.2.2 需求② 新增键：缺省/损坏值一律按默认 off（既有键零改动，对老版本升级零影响）。
    const keepaliveMode: string = normalizeKeepaliveMode(prefs.getSync(KEEPALIVE_KEY, KEEPALIVE_MODE_OFF) as string);
    // 0.2.4 需求② 新增键：缺省/损坏值按默认开（仅显式 false 关闭）。
    const newMessageSoundEnabled: boolean =
      normalizeNewMessageSoundEnabled(prefs.getSync(NEW_MESSAGE_SOUND_KEY, true) as boolean);
    // 0.2.4 appearance-impl（合并点 K2）：外观模式新键；缺省/损坏值一律按默认 system。
    const appearanceMode: string =
      normalizeAppearanceMode(prefs.getSync(APPEARANCE_MODE_KEY, APPEARANCE_MODE_DEFAULT) as string);
    // 0.2.5 直连激活接线：新键；缺省/损坏值按默认开（仅显式 false 关闭；未配对不激活）。
    const lanDirectEnabled: boolean =
      normalizeLanDirectEnabled(prefs.getSync(LAN_DIRECT_ENABLED_KEY, true) as boolean);
    // 0.3.0 M4 srflx 接线：新键；缺省/损坏值按默认开（未配对不激活）。
    const srflxEnabled: boolean =
      normalizeLanDirectEnabled(prefs.getSync(SRFLX_ENABLED_KEY, true) as boolean);
    // 0.3.0 四语言全界面（合并点 K4）：界面语言新键；缺省/损坏值一律回落 system。
    const uiLanguage: string =
      normalizeUiLanguageSetting(prefs.getSync(UI_LANGUAGE_KEY, UI_LANGUAGE_DEFAULT) as string);
    // 0.3.0 stats/feedback: opt-in flag defaults to false; API base URL falls back to production default.
    const usageStatsEnabledRaw: boolean = prefs.getSync(STATS_ENABLED_KEY, false) as boolean;
    const usageStatsEnabled: boolean = usageStatsEnabledRaw === true;
    const apiBaseUrl: string =
      normalizeApiBaseUrl(prefs.getSync(API_BASE_URL_KEY, DEFAULT_API_BASE_URL) as string);
    // 0.3.0 vc16：锁竖屏开关新键，缺省/损坏值按默认开（仅显式 false 关闭）。
    const portraitLockEnabled: boolean =
      normalizePortraitLockEnabled(prefs.getSync(PORTRAIT_LOCK_KEY, PORTRAIT_LOCK_DEFAULT) as boolean);
    // 0.3.3 会话列表 diff 回滚开关：缺省/损坏/非 bool 一律回落 false（旧整表刷新路径；仅显式 true 开启）。
    const sessionListDiffEnabled: boolean =
      normalizeSessionListDiffEnabled(prefs.getSync(SESSION_LIST_DIFF_KEY, SESSION_LIST_DIFF_DEFAULT) as boolean);
    // P2 实时会话事件本地开关：缺省/损坏/非 bool 一律 false（仅显式 true 开启；不暴露 UI）。
    const p2SessionEventsEnabled: boolean =
      normalizeP2SessionEventsEnabled(prefs.getSync(P2_SESSION_EVENTS_KEY, P2_SESSION_EVENTS_DEFAULT) as boolean);
    // 2026-12-24 语音发送方式：缺省/空/非法值一律回落 hold。
    const voiceSendMode: string =
      normalizeVoiceSendMode(prefs.getSync('voiceSendMode', VOICE_MODE_HOLD) as string);
    return {
      relayUrl: prefs.getSync('relayUrl', '') as string,
      deviceName: prefs.getSync('deviceName', 'Harmony Phone') as string,
      voiceMode: prefs.getSync('voiceMode', 'pc_offline') as string,
      onlineVoiceEnabled: prefs.getSync('onlineVoiceEnabled', false) as boolean,
      onlineTtsEnabled: prefs.getSync('onlineTtsEnabled', false) as boolean,
      ttsReadMode: ttsReadMode,
      voiceSendMode: voiceSendMode,
      diagnosticLogging: prefs.getSync('diagnosticLogging', false) as boolean,
      showActiveSessions: showActive,
      showArchivedSessions: showArchived,
      workspaceScope: workspaceScope,
      fastPairingAutoConfirm: fastPairingAutoConfirm,
      keepaliveMode: keepaliveMode,
      newMessageSoundEnabled: newMessageSoundEnabled,
      appearanceMode: appearanceMode,
      lanDirectEnabled: lanDirectEnabled,
      srflxEnabled: srflxEnabled,
      uiLanguage: uiLanguage,
      usageStatsEnabled: usageStatsEnabled,
      apiBaseUrl: apiBaseUrl,
      portraitLockEnabled: portraitLockEnabled,
      sessionListDiffEnabled: sessionListDiffEnabled,
      p2SessionEventsEnabled: p2SessionEventsEnabled
    };
  }

  /** 0.4.0 首启隐私政策同意标记（Preferences 键 privacyPolicyAccepted；默认未同意）。 */
  static async loadPrivacyAccepted(context: common.Context): Promise<boolean> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    return normalizePrivacyAccepted(prefs.getSync(PRIVACY_POLICY_KEY, PRIVACY_ACCEPTED_DEFAULT) as boolean);
  }

  static async savePrivacyAccepted(context: common.Context, accepted: boolean): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync(PRIVACY_POLICY_KEY, normalizePrivacyAccepted(accepted));
    await prefs.flush();
  }

  static async saveSettings(context: common.Context, settings: StoredSettings): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync('relayUrl', settings.relayUrl);
    prefs.putSync('deviceName', settings.deviceName);
    prefs.putSync('voiceMode', settings.voiceMode);
    prefs.putSync('onlineVoiceEnabled', settings.onlineVoiceEnabled);
    prefs.putSync('onlineTtsEnabled', settings.onlineTtsEnabled);
    prefs.putSync('ttsReadMode', settings.ttsReadMode);
    prefs.putSync('autoReadEnabled', settings.ttsReadMode === 'auto');
    // 2026-12-24 语音发送方式（缺省/非法值归一为 hold）。
    prefs.putSync('voiceSendMode', normalizeVoiceSendMode(settings.voiceSendMode));
    prefs.putSync('diagnosticLogging', settings.diagnosticLogging);
    prefs.putSync('showActiveSessions', settings.showActiveSessions);
    prefs.putSync('showArchivedSessions', settings.showArchivedSessions);
    prefs.putSync('workspaceScope', settings.workspaceScope);
    prefs.putSync(FAST_PAIRING_AUTO_CONFIRM_KEY, normalizeFastPairingAutoConfirm(settings.fastPairingAutoConfirm));
    prefs.putSync(KEEPALIVE_KEY, normalizeKeepaliveMode(settings.keepaliveMode));
    // 0.2.4 需求② 新增键（新消息提示音开关）。
    prefs.putSync(NEW_MESSAGE_SOUND_KEY, normalizeNewMessageSoundEnabled(settings.newMessageSoundEnabled));
    // 0.2.4 appearance-impl（合并点 K3）：外观模式新键（appearanceMode）。
    prefs.putSync(APPEARANCE_MODE_KEY, normalizeAppearanceMode(settings.appearanceMode));
    // 0.2.5 直连激活接线：新键（局域网直连开关）。
    prefs.putSync(LAN_DIRECT_ENABLED_KEY, normalizeLanDirectEnabled(settings.lanDirectEnabled));
    // 0.3.0 M4 srflx 接线：新键（跨网直连开关）。
    prefs.putSync(SRFLX_ENABLED_KEY, normalizeLanDirectEnabled(settings.srflxEnabled));
    // 0.3.0 四语言全界面（合并点 K5）：界面语言新键（uiLanguage，追加式）。
    prefs.putSync(UI_LANGUAGE_KEY, normalizeUiLanguageSetting(settings.uiLanguage));
    // 0.3.0 stats/feedback: opt-in default false; base URL normalized (https / loopback http only).
    prefs.putSync(STATS_ENABLED_KEY, settings.usageStatsEnabled === true);
    prefs.putSync(API_BASE_URL_KEY, normalizeApiBaseUrl(settings.apiBaseUrl));
    // 0.3.0 vc16：锁竖屏开关（默认开；显式 false 才关闭）。
    prefs.putSync(PORTRAIT_LOCK_KEY, normalizePortraitLockEnabled(settings.portraitLockEnabled));
    // 0.3.3：会话列表 diff 回滚开关（默认 false；仅显式 true 开启）。
    prefs.putSync(SESSION_LIST_DIFF_KEY, normalizeSessionListDiffEnabled(settings.sessionListDiffEnabled));
    prefs.putSync(P2_SESSION_EVENTS_KEY, normalizeP2SessionEventsEnabled(settings.p2SessionEventsEnabled === true));
    await prefs.flush();
  }

  // -------------------------------------------------------------------------
  // 0.3.0 stats/feedback: anonId, 24h attempt metadata, feedback draft/records
  // (all Preferences keys are new and outside the frozen 21-key list)
  // -------------------------------------------------------------------------

  static async loadAnonId(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const raw: string = prefs.getSync(ANON_ID_KEY, '') as string;
      return isValidAnonId(raw) ? raw : '';
    } catch (e) {
      return '';
    }
  }

  static async saveAnonId(context: common.Context, anonId: string): Promise<void> {
    if (!isValidAnonId(anonId)) { return; }
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync(ANON_ID_KEY, anonId);
    await prefs.flush();
  }

  static async loadStatsMeta(context: common.Context): Promise<StatsMeta> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const at: number = prefs.getSync(STATS_LAST_ATTEMPT_AT_KEY, 0) as number;
      const version: string = prefs.getSync(STATS_LAST_ATTEMPT_VERSION_KEY, '') as string;
      return statsMetaFromPrefs(at, version);
    } catch (e) {
      return statsMetaFromPrefs(0, '');
    }
  }

  static async saveStatsMeta(context: common.Context, meta: StatsMeta): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync(STATS_LAST_ATTEMPT_AT_KEY, meta.lastAttemptAt);
    prefs.putSync(STATS_LAST_ATTEMPT_VERSION_KEY, meta.lastAttemptVersion);
    await prefs.flush();
  }

  /**
   * 0.3.1 合规修复②：重置匿名统计标识。
   * 生成新的合法 32 位十六进制随机 id 写入 Preferences；清空统计上报去抖基线
   * （statsLastAttemptAt / statsLastAttemptVersion）；不改写 usageStatsEnabled 开关。
   * 旧值缺失/非法同样可用；连续随机碰撞旧值时重试（最多 4 次）。
   */
  static async resetAnonId(context: common.Context): Promise<string> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    const port: AnonPrefsPort = new PreferencesAnonPort(prefs);
    for (let i: number = 0; i < 4; i++) {
      const bytes: Uint8Array = cryptoFramework.createRandom().generateRandomSync(16).data;
      const fresh: string = applyAnonIdReset(port, bytes);
      if (isValidAnonId(fresh)) {
        await prefs.flush();
        return fresh;
      }
    }
    throw new AppError('internal', 'anon id reset failed');
  }

  static async loadFeedbackDraft(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const raw: string = prefs.getSync('feedbackDraft', '') as string;
      return typeof raw === 'string' ? raw : '';
    } catch (e) {
      return '';
    }
  }

  static async saveFeedbackDraft(context: common.Context, raw: string): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync('feedbackDraft', raw);
    await prefs.flush();
  }

  /**
   * 0.3.1 合规修复④：反馈回执安全存储。
   * 读取密文信封（feedbackRecordsEncryptedV2）并用 HUKS 独立密钥解密；兼容迁移旧明文
   * feedbackRecords / feedbackRecordsV1（加密写新键后删除旧明文键）；坏密文返回 ''。
   */
  static async loadFeedbackRecords(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const port: FeedbackPrefsPort = new PreferencesFeedbackPort(prefs);
      const cipher: FeedbackAeadCipher = new HuksFeedbackCipher();
      return await loadFeedbackRecordsSecure(port, cipher);
    } catch (e) {
      return '';
    }
  }

  /** 反馈回执整条记录 JSON 经 HUKS AES-256-GCM 加密后写 Preferences（密文），不落明文。 */
  static async saveFeedbackRecords(context: common.Context, raw: string): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    const port: FeedbackPrefsPort = new PreferencesFeedbackPort(prefs);
    const cipher: FeedbackAeadCipher = new HuksFeedbackCipher();
    await saveFeedbackRecordsSecure(port, cipher, raw);
  }

  /** 删除反馈回执加密密钥（清除本地数据时调用；此后旧密文不可解密）。 */
  static async deleteFeedbackVaultKey(): Promise<void> {
    try {
      await huks.deleteKeyItem(FEEDBACK_VAULT_KEY_ALIAS, { properties: [] });
    } catch (e) {
      // 不存在视为已删除
    }
  }

  // -------------------------------------------------------------------------
  // OTA M3 阶段A 非敏感设置（Preferences；不含任何密钥/token）
  // -------------------------------------------------------------------------

  /** 读取 OTA 设置与安装 ID；损坏值/缺省按默认值（daily/仅WiFi/稳定渠道/无安装ID/从未检查）。 */
  static async loadOtaPrefs(context: common.Context): Promise<OtaPrefs> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const autoCheck: string = prefs.getSync(OTA_PREF_KEY_AUTO_CHECK, 'daily') as string;
      const wifiOnly: boolean = prefs.getSync(OTA_PREF_KEY_WIFI_ONLY, true) as boolean;
      const betaChannel: boolean = prefs.getSync(OTA_PREF_KEY_BETA_CHANNEL, false) as boolean;
      const installId: string = prefs.getSync(OTA_PREF_KEY_INSTALL_ID, '') as string;
      const lastCheckAt: number = prefs.getSync(OTA_PREF_KEY_LAST_CHECK_AT, 0) as number;
      return normalizeOtaPrefs(autoCheck, wifiOnly, betaChannel, installId, lastCheckAt);
    } catch (e) {
      return defaultOtaPrefs();
    }
  }

  /** 保存 OTA 设置与安装 ID（非敏感；清除本地数据 clearSync 会一并清除）。 */
  static async saveOtaPrefs(context: common.Context, ota: OtaPrefs): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync(OTA_PREF_KEY_AUTO_CHECK, ota.autoCheck);
    prefs.putSync(OTA_PREF_KEY_WIFI_ONLY, ota.wifiOnly);
    prefs.putSync(OTA_PREF_KEY_BETA_CHANNEL, ota.betaChannel);
    prefs.putSync(OTA_PREF_KEY_INSTALL_ID, ota.installId);
    prefs.putSync(OTA_PREF_KEY_LAST_CHECK_AT, ota.lastCheckAt);
    await prefs.flush();
  }

  /**
   * 0.2.1 本机隐藏会话集合：Preferences 只存 JSON 元数据（sessionId/标题/隐藏时间），
   * 不存正文；杀进程重启后仍保持隐藏，设置页可恢复。解除配对保留该本地偏好，
   * 清除本地数据（clearLocalData 的 clearSync）会一并清除。
   */
  static async loadHiddenSessions(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const raw: string = prefs.getSync('hiddenSessions', '') as string;
      return typeof raw === 'string' ? raw : '';
    } catch (e) {
      return '';
    }
  }

  static async saveHiddenSessions(context: common.Context, raw: string): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync('hiddenSessions', raw);
    await prefs.flush();
  }

  // -------------------------------------------------------------------------
  // 0.3.2 P0：新建会话未提交输入本地草稿（独立键 newSessionDraftV1；不含任何既有 sessionId 绑定；
  // 按 scope=deviceId 隔离；clearSync 清除本地数据时一并清除；空串=清空该键）。
  // -------------------------------------------------------------------------
  static async loadNewSessionDraft(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const raw: string = prefs.getSync('newSessionDraftV1', '') as string;
      return typeof raw === 'string' ? raw : '';
    } catch (e) {
      return '';
    }
  }

  static async saveNewSessionDraft(context: common.Context, raw: string): Promise<void> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      prefs.putSync('newSessionDraftV1', typeof raw === 'string' ? raw : '');
      await prefs.flush();
    } catch (e) {
      // 持久化失败不阻塞编辑；内存草稿仍保留
    }
  }

  // -------------------------------------------------------------------------
  // 2026-12-24 会话置顶/排序记录（Preferences 新键 sessionPinOrderV1；v1 JSON 由 SessionOrderLogic 归一化）
  // 只存 sessionId / pinnedAt / 顺序，不含任何正文；加载/保存失败均安全回退。
  // -------------------------------------------------------------------------

  static async loadSessionOrder(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const raw: string = prefs.getSync('sessionPinOrderV1', '') as string;
      return typeof raw === 'string' ? raw : '';
    } catch (e) {
      return '';
    }
  }

  static async saveSessionOrder(context: common.Context, raw: string): Promise<void> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      prefs.putSync('sessionPinOrderV1', typeof raw === 'string' ? raw : '');
      await prefs.flush();
    } catch (e) {
      // 持久化失败安全：仅本机偏好，失败不阻断置顶/排序的内存态生效。
    }
  }

  // -------------------------------------------------------------------------
  // 2026-12-24 置顶联动同步元数据（Preferences 字符串键 sessionPinSyncV1；v1 JSON 由 PinSyncLogic 归一化）
  // 仅本机：hostCapable/migrated/failedLocalPinIds/pendingUnpin；不含正文。加载/保存失败安全回退。
  // -------------------------------------------------------------------------

  static async loadPinSync(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const raw: string = prefs.getSync('sessionPinSyncV1', '') as string;
      return typeof raw === 'string' ? raw : '';
    } catch (e) {
      return '';
    }
  }

  static async savePinSync(context: common.Context, raw: string): Promise<void> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      prefs.putSync('sessionPinSyncV1', typeof raw === 'string' ? raw : '');
      await prefs.flush();
    } catch (e) {
      // 持久化失败安全：仅本机同步元数据，内存态继续，下次变更再写。
    }
  }

  // -------------------------------------------------------------------------
  // 2026-12-24 会话输入框草稿记忆（Preferences 字符串键 sessionDraftsV1；v1 JSON 由 DraftStoreLogic 归一化）
  // 仅存本机未发送文本（按会话独立），不跨设备同步、不发网关；加载/保存失败均安全回退。
  // -------------------------------------------------------------------------

  static async loadSessionDrafts(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const raw: string = prefs.getSync('sessionDraftsV1', '') as string;
      return typeof raw === 'string' ? raw : '';
    } catch (e) {
      return '';
    }
  }

  static async saveSessionDrafts(context: common.Context, raw: string): Promise<void> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      prefs.putSync('sessionDraftsV1', typeof raw === 'string' ? raw : '');
      await prefs.flush();
    } catch (e) {
      // 写入失败不阻塞输入：内存态继续，下次保存再试。
    }
  }

  /** 仅持久化“待确认请求元数据 + seq 游标”，不含正文（方案 §6.4）。 */
  static async savePendingState(context: common.Context, state: string): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync('pendingState', state);
    await prefs.flush();
  }

  // -------------------------------------------------------------------------
  // 0.2.4 需求①（unread-badge-impl）：会话已读位点（Preferences 新键 readPositions）
  // 只存 {sessionId, lastReadSeq} 数组 JSON，不含任何正文；容错解析/上限裁剪在 UnreadLogic。
  // -------------------------------------------------------------------------

  static async loadReadPositions(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const raw: string = prefs.getSync('readPositions', '') as string;
      return typeof raw === 'string' ? raw : '';
    } catch (e) {
      return '';
    }
  }

  static async saveReadPositions(context: common.Context, raw: string): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync('readPositions', raw);
    await prefs.flush();
  }

  static async loadPendingState(context: common.Context): Promise<string> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    const current: string = prefs.getSync('pendingState', '') as string;
    if (current.length > 0) { return current; }
    // 兼容旧版本仅 pendingRequests（无游标）
    const legacy: string = prefs.getSync('pendingRequests', '') as string;
    if (legacy.length > 0) {
      try {
        return JSON.stringify({ v: 1, requests: JSON.parse(legacy), cursors: [] });
      } catch (e) {
        return '';
      }
    }
    return '';
  }

  /** 配对非敏感元数据（deviceId/指纹/公钥/relayUrl/时间）；relayToken 单独进 Asset Store。 */
  static async savePairedMeta(context: common.Context, meta: DeviceRecordStorage): Promise<void> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.putSync('pairedMeta', JSON.stringify(meta));
    await prefs.flush();
  }

  static async loadPairedMeta(context: common.Context): Promise<DeviceRecordStorage | undefined> {
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    const raw: string = prefs.getSync('pairedMeta', '') as string;
    if (raw.length === 0) { return undefined; }
    try {
      return JSON.parse(raw) as DeviceRecordStorage;
    } catch (e) {
      return undefined;
    }
  }

  /**
   * LAN-PIN（P1）：读取本机 TOFU 的 LAN 证书 pin。
   * 不存在返回 ''（首次可学习）；读取异常/类型损坏返回 'invalid'（非空但非法 → 上层 fail-closed，不静默重学）。
   */
  static async loadLanCertFp(context: common.Context): Promise<string> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      const raw: string = prefs.getSync(LAN_CERT_FP_PREF_KEY, '') as string;
      if (typeof raw !== 'string') { return 'invalid'; }
      return raw;
    } catch (e) {
      return 'invalid';
    }
  }

  /** 持久化 LAN 证书 pin（只接收合法 64 hex；规范形小写；flush 后回读校验，失败返回 false）。 */
  static async saveLanCertFp(context: common.Context, fp: string): Promise<boolean> {
    if (!isValidLanCertFp(fp)) { return false; }
    const normalized: string = normalizeHostFingerprint(fp);
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
      prefs.putSync(LAN_CERT_FP_PREF_KEY, normalized);
      await prefs.flush();
      const readBack: string = prefs.getSync(LAN_CERT_FP_PREF_KEY, '') as string;
      return typeof readBack === 'string' && readBack === normalized;
    } catch (e) {
      return false;
    }
  }

  /** 解除配对/轮换密钥：删除 token、HUKS 设备密钥、配对元数据与待确认元数据/游标；保留非敏感界面设置。 */
  static async clearPairing(context: common.Context): Promise<void> {
    await KeyStore.removeRelayToken();
    await KeyStore.deleteDeviceKey();
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.deleteSync('pairedMeta');
    prefs.deleteSync('pendingState');
    prefs.deleteSync('pendingRequests');
    // LAN-PIN：解除配对即清除 TOFU pin（下次配对按新证书首次学习；不保留旧 pin 造成静默不匹配）。
    prefs.deleteSync(LAN_CERT_FP_PREF_KEY);
    prefs.putSync('relayUrl', '');
    await prefs.flush();
  }

  /**
   * 清除本地数据：token、HUKS 设备密钥、反馈回执加密密钥、全部应用 Preferences
   * （设置/匿名统计标识/统计去抖基线/反馈回执密文/反馈草稿/草稿/隐藏/已读/置顶排序/OTA 等）。
   * 不触碰正文缓存（本来不缓存）；不触碰 PC Host 与 DSHPlug 服务端数据。
   */
  static async clearLocalData(context: common.Context): Promise<void> {
    await KeyStore.removeRelayToken();
    await KeyStore.deleteDeviceKey();
    await KeyStore.deleteFeedbackVaultKey();
    const prefs: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    prefs.deleteSync('sessionPinOrderV1');
    prefs.deleteSync('sessionPinSyncV1');
    prefs.deleteSync('sessionDraftsV1');
    prefs.clearSync();
    await prefs.flush();
  }
}

/** Preferences -> AnonPrefsPort 适配器（匿名标识重置用）。 */
class PreferencesAnonPort implements AnonPrefsPort {
  private readonly prefs: preferences.Preferences;

  constructor(prefs: preferences.Preferences) {
    this.prefs = prefs;
  }

  getString(key: string): string {
    const value: string = this.prefs.getSync(key, '') as string;
    return typeof value === 'string' ? value : '';
  }

  putString(key: string, value: string): void {
    this.prefs.putSync(key, value);
  }

  erase(key: string): void {
    this.prefs.deleteSync(key);
  }
}

/** Preferences -> FeedbackPrefsPort 适配器（反馈回执密文存储用）。 */
class PreferencesFeedbackPort implements FeedbackPrefsPort {
  private readonly prefs: preferences.Preferences;

  constructor(prefs: preferences.Preferences) {
    this.prefs = prefs;
  }

  getString(key: string): string {
    const value: string = this.prefs.getSync(key, '') as string;
    return typeof value === 'string' ? value : '';
  }

  putString(key: string, value: string): void {
    this.prefs.putSync(key, value);
  }

  erase(key: string): void {
    this.prefs.deleteSync(key);
  }

  async flush(): Promise<void> {
    await this.prefs.flush();
  }
}

function stringToUtf8(s: string): Uint8Array {
  const out: number[] = [];
  for (let i = 0; i < s.length; i++) {
    const c: number = s.charCodeAt(i);
    if (c < 0x80) { out.push(c); } else if (c < 0x800) {
      out.push(0xc0 | (c >> 6)); out.push(0x80 | (c & 0x3f));
    } else {
      out.push(0xe0 | (c >> 12)); out.push(0x80 | ((c >> 6) & 0x3f)); out.push(0x80 | (c & 0x3f));
    }
  }
  return new Uint8Array(out);
}

function assetAliasQuery(): asset.AssetMap {
  const q: asset.AssetMap = new Map();
  q.set(asset.Tag.ALIAS, stringToUtf8(TOKEN_ASSET_ALIAS));
  return q;
}

function assetTokenQuery(): asset.AssetMap {
  const q: asset.AssetMap = new Map();
  q.set(asset.Tag.ALIAS, stringToUtf8(TOKEN_ASSET_ALIAS));
  q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  return q;
}

/** 把配对结果转成可持久化的非敏感记录（relayToken 只进 Asset Store，不进 Preferences）。 */
export interface DeviceRecordStorage {
  deviceId: string;
  deviceName: string;
  hostFingerprint: string;
  hostStaticPub: string;
  relayUrl: string;
  pairedAt: number;
}

export function toDeviceRecordStorage(payload: PairingPayload, record: PairedDeviceRecord): DeviceRecordStorage {
  if (!isSafeId(payload.deviceId) || !isValidBase64UrlId(record.hostStaticPub, 32)) {
    throw new AppError('pairing_payload_invalid', 'deviceRecord');
  }
  return {
    deviceId: record.deviceId,
    deviceName: record.deviceName,
    hostFingerprint: record.hostFingerprint,
    hostStaticPub: record.hostStaticPub,
    relayUrl: record.relayUrl,
    pairedAt: record.pairedAt
  };
}
