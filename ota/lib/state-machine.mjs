// 阶段 UX state machine reference implementation (pure reducer for Android/Harmony ports).
// State shape:
// { state, platform, variant, progress, reason, message, errorStage, canRetry, manualDownload }
// transition(state, event) -> { ok, state, error? } ; invalid events leave state untouched.

import { COPY, formatCopy } from './copy.mjs';
import { failure } from './client-rules.mjs';

export const STATES = Object.freeze([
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
  'cancelled',
]);

export function initialUpdateState(platform = 'android', overrides = {}) {
  return {
    state: 'idle',
    platform,
    variant: null,
    progress: 0,
    reason: null,
    message: null,
    errorStage: null,
    canRetry: false,
    manualDownload: false,
    ...overrides,
  };
}

function idleFrom(state) {
  return {
    ...state,
    state: 'idle',
    variant: null,
    progress: 0,
    reason: null,
    message: null,
    errorStage: null,
    canRetry: false,
    manualDownload: false,
  };
}

function failedState(state, reason, errorStage) {
  const info = failure(reason);
  return {
    ...state,
    state: 'failed',
    reason,
    message: info.message,
    errorStage,
    canRetry: info.retryable,
    manualDownload: info.manualDownload,
  };
}

function ok(state, next) {
  return { ok: true, state: next };
}

function invalid(state) {
  return { ok: false, state, error: 'invalid_transition' };
}

export function transition(state, event) {
  if (!state || typeof state.state !== 'string' || !event || typeof event.type !== 'string') return invalid(state);
  if (event.type === 'RESET') return ok(state, idleFrom(state));

  const s = state;
  switch (s.state) {
    case 'idle': {
      if (event.type === 'CHECK_START') {
        return ok(s, {
          ...idleFrom(s),
          state: 'checking',
          message: COPY.checking,
        });
      }
      return invalid(s);
    }
    case 'up_to_date': {
      if (event.type === 'CHECK_START') return ok(s, { ...idleFrom(s), state: 'checking', message: COPY.checking });
      if (event.type === 'DISMISS') return ok(s, idleFrom(s));
      return invalid(s);
    }
    case 'checking': {
      if (event.type === 'CHECK_FAIL') {
        const reason = typeof event.reason === 'string' ? event.reason : 'UNKNOWN';
        return ok(s, failedState(s, reason, 'check'));
      }
      if (event.type === 'CHECK_CANCEL') return ok(s, idleFrom(s));
      if (event.type !== 'CHECK_RESULT' || !event.result || typeof event.result.status !== 'string') return invalid(s);
      const r = event.result;
      switch (r.status) {
        case 'UPDATE_AVAILABLE':
          return ok(s, {
            ...s,
            state: 'update_available',
            variant: r.variant,
            progress: 0,
            reason: null,
            message: r.message ?? formatCopy('update_available_message', { version: r.variant?.version, size: '' }),
            errorStage: null,
            canRetry: false,
            manualDownload: true,
          });
        case 'UP_TO_DATE':
          return ok(s, {
            ...s,
            state: 'up_to_date',
            variant: null,
            progress: 0,
            reason: null,
            message: COPY.up_to_date,
            errorStage: null,
            canRetry: false,
            manualDownload: false,
          });
        case 'CHECK_FAILED':
          return ok(s, failedState(s, typeof r.reason === 'string' ? r.reason : 'UNKNOWN', 'check'));
        case 'DOWNGRADE_BLOCKED':
        case 'MIN_VERSION_BLOCKED':
        case 'ROLLOUT_DEFERRED':
        case 'CHANNEL_NOT_ALLOWED':
        case 'NO_COMPATIBLE_VARIANT': {
          const info = failure(typeof r.reason === 'string' ? r.reason : 'UNKNOWN');
          return ok(s, {
            ...s,
            state: 'blocked',
            variant: r.variant ?? null,
            progress: 0,
            reason: typeof r.reason === 'string' ? r.reason : r.status,
            message: r.message ?? info.message,
            errorStage: 'check',
            canRetry: r.retryable === true,
            manualDownload: r.manualDownload !== false,
          });
        }
        default:
          return ok(s, failedState(s, 'UNKNOWN', 'check'));
      }
    }
    case 'update_available': {
      if (event.type === 'START_DOWNLOAD') {
        if (s.platform === 'harmony') {
          return ok(s, {
            ...s,
            state: 'manual_download_opened',
            message: COPY.manual_opened,
            errorStage: null,
            canRetry: false,
            manualDownload: true,
          });
        }
        return ok(s, {
          ...s,
          state: 'downloading',
          progress: 0,
          reason: null,
          message: formatCopy('downloading', { percent: 0 }),
          errorStage: null,
          canRetry: false,
          manualDownload: false,
        });
      }
      if (event.type === 'MANUAL_DOWNLOAD_OPENED') {
        return ok(s, { ...s, state: 'manual_download_opened', message: COPY.manual_opened, errorStage: null, canRetry: false, manualDownload: true });
      }
      if (event.type === 'OPEN_MARKET_UPDATE') {
        return ok(s, { ...s, state: 'awaiting_market_update', message: COPY.awaiting_market_update, errorStage: null, canRetry: false, manualDownload: false });
      }
      if (event.type === 'DISMISS') return ok(s, idleFrom(s));
      return invalid(s);
    }
    case 'downloading': {
      if (event.type === 'DOWNLOAD_PROGRESS') {
        if (typeof event.percent !== 'number' || !Number.isFinite(event.percent)) return invalid(s);
        const percent = Math.max(0, Math.min(100, Math.round(event.percent)));
        return ok(s, { ...s, progress: percent, message: formatCopy('downloading', { percent }) });
      }
      if (event.type === 'DOWNLOAD_COMPLETE') {
        return ok(s, { ...s, state: 'verifying', progress: 100, message: COPY.verifying, errorStage: null, canRetry: false, manualDownload: false });
      }
      if (event.type === 'DOWNLOAD_FAIL') {
        const reason = typeof event.reason === 'string' ? event.reason : 'DOWNLOAD_FAILED';
        return ok(s, failedState(s, reason, 'download'));
      }
      if (event.type === 'DOWNLOAD_CANCEL') {
        return ok(s, {
          ...s,
          state: 'cancelled',
          reason: 'DOWNLOAD_CANCELLED',
          message: COPY.download_cancelled,
          errorStage: 'download',
          canRetry: true,
          manualDownload: false,
        });
      }
      return invalid(s);
    }
    case 'verifying': {
      if (event.type === 'VERIFY_OK') {
        return ok(s, {
          ...s,
          state: 'ready_to_install',
          progress: 100,
          reason: null,
          message: COPY.ready_to_install,
          errorStage: null,
          canRetry: false,
          manualDownload: false,
        });
      }
      if (event.type === 'VERIFY_FAIL') {
        const reason = typeof event.reason === 'string' ? event.reason : 'SHA256_MISMATCH';
        return ok(s, failedState(s, reason, 'verify'));
      }
      return invalid(s);
    }
    case 'ready_to_install': {
      if (event.type === 'INSTALL_PERMISSION_REQUIRED') {
        return ok(s, {
          ...s,
          state: 'permission_required',
          reason: 'INSTALL_PERMISSION_REQUIRED',
          message: COPY.install_permission_required,
          errorStage: 'install',
          canRetry: true,
          manualDownload: true,
        });
      }
      if (event.type === 'INSTALL_START') {
        return ok(s, {
          ...s,
          state: 'awaiting_system_install',
          reason: null,
          message: COPY.awaiting_system_install,
          errorStage: null,
          canRetry: false,
          manualDownload: false,
        });
      }
      return invalid(s);
    }
    case 'permission_required': {
      if (event.type === 'INSTALL_PERMISSION_GRANTED') {
        return ok(s, {
          ...s,
          state: 'ready_to_install',
          reason: null,
          message: COPY.ready_to_install,
          errorStage: null,
          canRetry: false,
          manualDownload: false,
        });
      }
      if (event.type === 'INSTALL_PERMISSION_DENIED') {
        return ok(s, failedState(s, 'INSTALL_PERMISSION_REQUIRED', 'install'));
      }
      return invalid(s);
    }
    case 'awaiting_system_install':
    case 'awaiting_market_update': {
      if (event.type === 'INSTALL_RETURN') {
        if (event.installed === true) {
          return ok(s, {
            ...s,
            state: 'installed_pending_restart',
            progress: 100,
            reason: null,
            message: COPY.installed_pending_restart,
            errorStage: null,
            canRetry: false,
            manualDownload: false,
          });
        }
        return ok(s, {
          ...s,
          state: 'cancelled',
          reason: 'INSTALL_CANCELLED',
          message: COPY.install_cancelled,
          errorStage: 'install',
          canRetry: true,
          manualDownload: false,
        });
      }
      return invalid(s);
    }
    case 'installed_pending_restart': {
      if (event.type === 'DISMISS') return ok(s, idleFrom(s));
      return invalid(s);
    }
    case 'manual_download_opened': {
      if (event.type === 'DISMISS') return ok(s, idleFrom(s));
      if (event.type === 'CHECK_START') return ok(s, { ...idleFrom(s), state: 'checking', message: COPY.checking });
      return invalid(s);
    }
    case 'failed': {
      if (event.type === 'RETRY') {
        if (s.variant && (s.errorStage === 'download' || s.errorStage === 'verify') && s.platform === 'android') {
          return ok(s, {
            ...s,
            state: 'downloading',
            progress: 0,
            reason: null,
            message: formatCopy('downloading', { percent: 0 }),
            errorStage: null,
            canRetry: false,
            manualDownload: false,
          });
        }
        return ok(s, { ...idleFrom(s), state: 'checking', message: COPY.checking });
      }
      if (event.type === 'MANUAL_DOWNLOAD_OPENED') {
        return ok(s, { ...s, state: 'manual_download_opened', message: COPY.manual_opened, errorStage: null, canRetry: false, manualDownload: true });
      }
      if (event.type === 'DISMISS') return ok(s, idleFrom(s));
      return invalid(s);
    }
    case 'blocked': {
      if (event.type === 'CHECK_START') return ok(s, { ...idleFrom(s), state: 'checking', message: COPY.checking });
      if (event.type === 'MANUAL_DOWNLOAD_OPENED') {
        return ok(s, { ...s, state: 'manual_download_opened', message: COPY.manual_opened, errorStage: null, canRetry: false, manualDownload: true });
      }
      if (event.type === 'DISMISS') return ok(s, idleFrom(s));
      return invalid(s);
    }
    case 'cancelled': {
      if (event.type === 'RETRY') {
        if (s.variant && s.platform === 'android') {
          return ok(s, {
            ...s,
            state: 'downloading',
            progress: 0,
            reason: null,
            message: formatCopy('downloading', { percent: 0 }),
            errorStage: null,
            canRetry: false,
            manualDownload: false,
          });
        }
        return ok(s, { ...idleFrom(s), state: 'checking', message: COPY.checking });
      }
      if (event.type === 'DISMISS') return ok(s, idleFrom(s));
      if (event.type === 'MANUAL_DOWNLOAD_OPENED') {
        return ok(s, { ...s, state: 'manual_download_opened', message: COPY.manual_opened, errorStage: null, canRetry: false, manualDownload: true });
      }
      return invalid(s);
    }
    default:
      return invalid(s);
  }
}
