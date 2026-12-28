/**
 * OtaStateMachine：OTA 更新 UX 状态机 reducer（纯逻辑，与 DshMobile/ota/lib/state-machine.mjs 对齐）。
 * Harmony 阶段A：update_available --START_DOWNLOAD--> manual_download_opened（只跳官网，不下载/不安装）；
 * awaiting_market_update 为 AppGallery 上架后预留在状态机中，当前运行路径不调用任何 updateManager 能力。
 * 主机测试读取 vectors/state-machine.json（含 Android 场景保持 p57 对齐 + Harmony 阶段A/市场预留）。
 */
import { OtaVariant } from './OtaManifest';
import { OtaCheckResult, otaReasonMeta, OtaReasonMeta } from './OtaRules';
import { otaCopyText, formatOtaCopy } from './OtaCopy';

export const OTA_UPDATE_STATES: string[] = [
  'idle',
  'checking',
  'up_to_date',
  'update_available',
  'downloading',
  'verifying',
  'permission_required',
  'ready_to_install',
  'awaiting_system_install',
  'awaiting_market_update',
  'installed_pending_restart',
  'manual_download_opened',
  'failed',
  'blocked',
  'cancelled'
];

export interface OtaUpdateState {
  state: string;
  platform: string;
  variant?: OtaVariant;
  progress: number;
  reason?: string;
  message?: string;
  errorStage?: string;
  canRetry: boolean;
  manualDownload: boolean;
}

export interface OtaUpdateEvent {
  type: string;
  result?: OtaCheckResult;
  reason?: string;
  percent?: number;
  installed?: boolean;
}

export interface OtaTransition {
  ok: boolean;
  state: OtaUpdateState;
  error: string;
}

export function initialOtaUpdateState(platform: string): OtaUpdateState {
  return {
    state: 'idle',
    platform: platform,
    progress: 0,
    canRetry: false,
    manualDownload: false
  };
}

function buildState(platform: string, state: string, variant: OtaVariant | undefined, progress: number,
  reason: string | undefined, message: string | undefined, errorStage: string | undefined,
  canRetry: boolean, manualDownload: boolean): OtaUpdateState {
  const next: OtaUpdateState = {
    state: state,
    platform: platform,
    progress: progress,
    canRetry: canRetry,
    manualDownload: manualDownload
  };
  if (variant !== undefined) { next.variant = variant; }
  if (reason !== undefined) { next.reason = reason; }
  if (message !== undefined) { next.message = message; }
  if (errorStage !== undefined) { next.errorStage = errorStage; }
  return next;
}

function idleFrom(s: OtaUpdateState): OtaUpdateState {
  return buildState(s.platform, 'idle', undefined, 0, undefined, undefined, undefined, false, false);
}

function failedState(s: OtaUpdateState, reason: string, errorStage: string): OtaUpdateState {
  const meta: OtaReasonMeta = otaReasonMeta(reason);
  return buildState(s.platform, 'failed', s.variant, s.progress, reason,
    formatOtaCopy(meta.copyKey), errorStage, meta.retryable, meta.manual);
}

function okTransition(next: OtaUpdateState): OtaTransition {
  return { ok: true, state: next, error: '' };
}

function invalidTransition(s: OtaUpdateState): OtaTransition {
  return { ok: false, state: s, error: 'invalid_transition' };
}

function checkingState(platform: string): OtaUpdateState {
  return buildState(platform, 'checking', undefined, 0, undefined, otaCopyText('checking'),
    undefined, false, false);
}

function updateMessage(r: OtaCheckResult): string {
  if (typeof r.message === 'string') { return r.message; }
  const vars: Map<string, string> = new Map<string, string>();
  let version: string = '';
  if (r.variant !== undefined && r.variant !== null) { version = r.variant.version; }
  vars.set('version', version);
  vars.set('size', '');
  return formatOtaCopy('update_available_message', vars);
}

export function transitionOtaUpdate(s: OtaUpdateState, event: OtaUpdateEvent): OtaTransition {
  if (s === null || s === undefined || typeof s.state !== 'string'
    || event === null || event === undefined || typeof event.type !== 'string') {
    return invalidTransition(s);
  }
  if (event.type === 'RESET') { return okTransition(idleFrom(s)); }

  if (s.state === 'idle') {
    if (event.type === 'CHECK_START') { return okTransition(checkingState(s.platform)); }
    return invalidTransition(s);
  }
  if (s.state === 'up_to_date') {
    if (event.type === 'CHECK_START') { return okTransition(checkingState(s.platform)); }
    if (event.type === 'DISMISS') { return okTransition(idleFrom(s)); }
    return invalidTransition(s);
  }
  if (s.state === 'checking') {
    if (event.type === 'CHECK_FAIL') {
      const reason: string = typeof event.reason === 'string' ? event.reason : 'UNKNOWN';
      return okTransition(failedState(s, reason, 'check'));
    }
    if (event.type === 'CHECK_CANCEL') { return okTransition(idleFrom(s)); }
    if (event.type !== 'CHECK_RESULT' || event.result === undefined
      || typeof event.result.status !== 'string') {
      return invalidTransition(s);
    }
    const r: OtaCheckResult = event.result;
    const status: string = r.status;
    if (status === 'UPDATE_AVAILABLE') {
      const variant: OtaVariant | undefined = r.variant;
      return okTransition(buildState(s.platform, 'update_available', variant, 0, undefined,
        updateMessage(r), undefined, false, true));
    }
    if (status === 'UP_TO_DATE') {
      return okTransition(buildState(s.platform, 'up_to_date', undefined, 0, undefined,
        otaCopyText('up_to_date'), undefined, false, false));
    }
    if (status === 'CHECK_FAILED') {
      const reasonFail: string = typeof r.reason === 'string' ? r.reason : 'UNKNOWN';
      return okTransition(failedState(s, reasonFail, 'check'));
    }
    if (status === 'DOWNGRADE_BLOCKED' || status === 'MIN_VERSION_BLOCKED'
      || status === 'ROLLOUT_DEFERRED' || status === 'CHANNEL_NOT_ALLOWED'
      || status === 'NO_COMPATIBLE_VARIANT') {
      const reasonBlocked: string = typeof r.reason === 'string' ? r.reason : status;
      const meta: OtaReasonMeta = otaReasonMeta(reasonBlocked);
      const msg: string = typeof r.message === 'string' ? r.message : formatOtaCopy(meta.copyKey);
      const canRetry: boolean = r.retryable === true;
      const manual: boolean = r.manualDownload !== false;
      return okTransition(buildState(s.platform, 'blocked', r.variant, 0, reasonBlocked,
        msg, 'check', canRetry, manual));
    }
    return okTransition(failedState(s, 'UNKNOWN', 'check'));
  }
  if (s.state === 'update_available') {
    if (event.type === 'START_DOWNLOAD') {
      if (s.platform === 'harmony') {
        return okTransition(buildState(s.platform, 'manual_download_opened', s.variant, s.progress,
          s.reason, otaCopyText('manual_opened'), undefined, false, true));
      }
      const vars: Map<string, string> = new Map<string, string>();
      vars.set('percent', '0');
      return okTransition(buildState(s.platform, 'downloading', s.variant, 0, undefined,
        formatOtaCopy('downloading', vars), undefined, false, false));
    }
    if (event.type === 'MANUAL_DOWNLOAD_OPENED') {
      return okTransition(buildState(s.platform, 'manual_download_opened', s.variant, s.progress,
        s.reason, otaCopyText('manual_opened'), undefined, false, true));
    }
    if (event.type === 'OPEN_MARKET_UPDATE') {
      return okTransition(buildState(s.platform, 'awaiting_market_update', s.variant, s.progress,
        undefined, otaCopyText('awaiting_market_update'), undefined, false, false));
    }
    if (event.type === 'DISMISS') { return okTransition(idleFrom(s)); }
    return invalidTransition(s);
  }
  if (s.state === 'downloading') {
    if (event.type === 'DOWNLOAD_PROGRESS') {
      if (typeof event.percent !== 'number' || !Number.isFinite(event.percent)) {
        return invalidTransition(s);
      }
      const percent: number = Math.max(0, Math.min(100, Math.round(event.percent)));
      const vars: Map<string, string> = new Map<string, string>();
      vars.set('percent', String(percent));
      return okTransition(buildState(s.platform, 'downloading', s.variant, percent, undefined,
        formatOtaCopy('downloading', vars), undefined, false, false));
    }
    if (event.type === 'DOWNLOAD_COMPLETE') {
      return okTransition(buildState(s.platform, 'verifying', s.variant, 100, undefined,
        otaCopyText('verifying'), undefined, false, false));
    }
    if (event.type === 'DOWNLOAD_FAIL') {
      const reason: string = typeof event.reason === 'string' ? event.reason : 'DOWNLOAD_FAILED';
      return okTransition(failedState(s, reason, 'download'));
    }
    if (event.type === 'DOWNLOAD_CANCEL') {
      return okTransition(buildState(s.platform, 'cancelled', s.variant, s.progress, 'DOWNLOAD_CANCELLED',
        otaCopyText('download_cancelled'), 'download', true, false));
    }
    return invalidTransition(s);
  }
  if (s.state === 'verifying') {
    if (event.type === 'VERIFY_OK') {
      return okTransition(buildState(s.platform, 'ready_to_install', s.variant, 100, undefined,
        otaCopyText('ready_to_install'), undefined, false, false));
    }
    if (event.type === 'VERIFY_FAIL') {
      const reason: string = typeof event.reason === 'string' ? event.reason : 'SHA256_MISMATCH';
      return okTransition(failedState(s, reason, 'verify'));
    }
    return invalidTransition(s);
  }
  if (s.state === 'ready_to_install') {
    if (event.type === 'INSTALL_PERMISSION_REQUIRED') {
      return okTransition(buildState(s.platform, 'permission_required', s.variant, s.progress,
        'INSTALL_PERMISSION_REQUIRED', otaCopyText('install_permission_required'), 'install', true, true));
    }
    if (event.type === 'INSTALL_START') {
      return okTransition(buildState(s.platform, 'awaiting_system_install', s.variant, s.progress,
        undefined, otaCopyText('awaiting_system_install'), undefined, false, false));
    }
    return invalidTransition(s);
  }
  if (s.state === 'permission_required') {
    if (event.type === 'INSTALL_PERMISSION_GRANTED') {
      return okTransition(buildState(s.platform, 'ready_to_install', s.variant, s.progress, undefined,
        otaCopyText('ready_to_install'), undefined, false, false));
    }
    if (event.type === 'INSTALL_PERMISSION_DENIED') {
      return okTransition(failedState(s, 'INSTALL_PERMISSION_REQUIRED', 'install'));
    }
    return invalidTransition(s);
  }
  if (s.state === 'awaiting_system_install' || s.state === 'awaiting_market_update') {
    if (event.type === 'INSTALL_RETURN') {
      if (event.installed === true) {
        return okTransition(buildState(s.platform, 'installed_pending_restart', s.variant, 100,
          undefined, otaCopyText('installed_pending_restart'), undefined, false, false));
      }
      return okTransition(buildState(s.platform, 'cancelled', s.variant, s.progress, 'INSTALL_CANCELLED',
        otaCopyText('install_cancelled'), 'install', true, false));
    }
    return invalidTransition(s);
  }
  if (s.state === 'installed_pending_restart') {
    if (event.type === 'DISMISS') { return okTransition(idleFrom(s)); }
    return invalidTransition(s);
  }
  if (s.state === 'manual_download_opened') {
    if (event.type === 'DISMISS') { return okTransition(idleFrom(s)); }
    if (event.type === 'CHECK_START') { return okTransition(checkingState(s.platform)); }
    return invalidTransition(s);
  }
  if (s.state === 'failed') {
    if (event.type === 'RETRY') {
      if (s.variant !== undefined && (s.errorStage === 'download' || s.errorStage === 'verify')
        && s.platform === 'android') {
        const vars: Map<string, string> = new Map<string, string>();
        vars.set('percent', '0');
        return okTransition(buildState(s.platform, 'downloading', s.variant, 0, undefined,
          formatOtaCopy('downloading', vars), undefined, false, false));
      }
      return okTransition(checkingState(s.platform));
    }
    if (event.type === 'MANUAL_DOWNLOAD_OPENED') {
      return okTransition(buildState(s.platform, 'manual_download_opened', s.variant, s.progress,
        s.reason, otaCopyText('manual_opened'), undefined, false, true));
    }
    if (event.type === 'DISMISS') { return okTransition(idleFrom(s)); }
    return invalidTransition(s);
  }
  if (s.state === 'blocked') {
    if (event.type === 'CHECK_START') { return okTransition(checkingState(s.platform)); }
    if (event.type === 'MANUAL_DOWNLOAD_OPENED') {
      return okTransition(buildState(s.platform, 'manual_download_opened', s.variant, s.progress,
        s.reason, otaCopyText('manual_opened'), undefined, false, true));
    }
    if (event.type === 'DISMISS') { return okTransition(idleFrom(s)); }
    return invalidTransition(s);
  }
  if (s.state === 'cancelled') {
    if (event.type === 'RETRY') {
      if (s.variant !== undefined && s.platform === 'android') {
        const vars: Map<string, string> = new Map<string, string>();
        vars.set('percent', '0');
        return okTransition(buildState(s.platform, 'downloading', s.variant, 0, undefined,
          formatOtaCopy('downloading', vars), undefined, false, false));
      }
      return okTransition(checkingState(s.platform));
    }
    if (event.type === 'DISMISS') { return okTransition(idleFrom(s)); }
    if (event.type === 'MANUAL_DOWNLOAD_OPENED') {
      return okTransition(buildState(s.platform, 'manual_download_opened', s.variant, s.progress,
        s.reason, otaCopyText('manual_opened'), undefined, false, true));
    }
    return invalidTransition(s);
  }
  return invalidTransition(s);
}
