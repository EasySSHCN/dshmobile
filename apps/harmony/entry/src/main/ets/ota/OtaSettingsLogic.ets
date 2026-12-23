/**
 * OtaSettingsLogic：OTA 设置/安装 ID 的纯逻辑（Preferences 键名、默认值、规范化、安装 ID 校验与生成）。
 * 持久化由 services/KeyStore.ets（Preferences）完成；主机测试覆盖键名/默认值/规范化/ABI 归一/安装 ID。
 */
import { bytesToHex } from '../model/Protocol';
import { OTA_AUTO_CHECK_FREQUENCIES } from './OtaRules';

export const OTA_PREF_KEY_AUTO_CHECK: string = 'otaAutoCheck';
export const OTA_PREF_KEY_WIFI_ONLY: string = 'otaWifiOnly';
export const OTA_PREF_KEY_BETA_CHANNEL: string = 'otaBetaChannel';
export const OTA_PREF_KEY_INSTALL_ID: string = 'otaInstallId';
export const OTA_PREF_KEY_LAST_CHECK_AT: string = 'otaLastCheckAt';

/** 持久化键清单（测试与文档共用；均为非敏感设置）。 */
export const OTA_PREF_KEYS: string[] = [
  OTA_PREF_KEY_AUTO_CHECK,
  OTA_PREF_KEY_WIFI_ONLY,
  OTA_PREF_KEY_BETA_CHANNEL,
  OTA_PREF_KEY_INSTALL_ID,
  OTA_PREF_KEY_LAST_CHECK_AT
];

export interface OtaPrefs {
  autoCheck: string;
  wifiOnly: boolean;
  betaChannel: boolean;
  installId: string;
  lastCheckAt: number;
}

export function defaultOtaPrefs(): OtaPrefs {
  return {
    autoCheck: 'daily',
    wifiOnly: true,
    betaChannel: false,
    installId: '',
    lastCheckAt: 0
  };
}

export function isValidOtaInstallId(value: string): boolean {
  if (typeof value !== 'string' || value.length < 8 || value.length > 128) { return false; }
  return /^[A-Za-z0-9._-]+$/.test(value);
}

/** 16 字节随机数 → 32 位小写 hex 安装 ID（足够熵；用于灰度桶，不写日志）。 */
export function makeOtaInstallId(randomBytes: Uint8Array): string {
  if (randomBytes === null || randomBytes === undefined || randomBytes.length < 16) { return ''; }
  const slice: Uint8Array = randomBytes.subarray(0, 16);
  return bytesToHex(slice);
}

export function normalizeOtaPrefs(autoCheck: string, wifiOnly: boolean, betaChannel: boolean,
  installId: string, lastCheckAt: number): OtaPrefs {
  let freq: string = autoCheck;
  if (typeof freq !== 'string' || OTA_AUTO_CHECK_FREQUENCIES.indexOf(freq) < 0) { freq = 'daily'; }
  const wifi: boolean = typeof wifiOnly === 'boolean' ? wifiOnly : true;
  const beta: boolean = typeof betaChannel === 'boolean' ? betaChannel : false;
  const id: string = isValidOtaInstallId(installId) ? installId : '';
  const last: number = (typeof lastCheckAt === 'number' && Number.isFinite(lastCheckAt) && lastCheckAt >= 0)
    ? lastCheckAt : 0;
  return { autoCheck: freq, wifiOnly: wifi, betaChannel: beta, installId: id, lastCheckAt: last };
}

/** deviceInfo.abiList（如 arm64-v8a）→ 清单 Harmony ABI（arm64 / x86_64）；未知返回 ''（由规则报 ABI_UNSUPPORTED）。 */
export function normalizeHarmonyAbi(abiList: string): string {
  if (typeof abiList !== 'string') { return ''; }
  const s: string = abiList.trim().toLowerCase();
  if (s.startsWith('arm64')) { return 'arm64'; }
  if (s === 'x86_64' || s === 'x64') { return 'x86_64'; }
  return '';
}
