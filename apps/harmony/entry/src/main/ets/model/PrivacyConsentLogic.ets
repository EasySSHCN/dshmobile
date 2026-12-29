/**
 * 首启隐私政策同意门（0.4.0 LEAD 裁定②）：首次启动展示隐私政策摘要覆盖层弹窗，
 * 「同意并继续」写 Preferences 标记（键 privacyPolicyAccepted）后不再弹；「不同意退出」terminate。
 * 纯逻辑层：不依赖 ArkUI/Kit，主机单测直接复算；URL 常量 dshplug.cn/privacy.html。
 */

export const PRIVACY_POLICY_KEY: string = 'privacyPolicyAccepted';
export const PRIVACY_POLICY_URL: string = 'https://dshplug.cn/privacy.html';
export const PRIVACY_ACCEPTED_DEFAULT: boolean = false;

/** 归一化：仅显式 true 视为已同意，其余（缺省/损坏）回落未同意。 */
export function normalizePrivacyAccepted(v: boolean | undefined | null): boolean {
  return v === true;
}

/** 是否展示首启弹窗：未同意即展示（同意后不再弹）。 */
export function shouldShowPrivacyDialog(accepted: boolean | undefined | null): boolean {
  return !normalizePrivacyAccepted(accepted);
}
