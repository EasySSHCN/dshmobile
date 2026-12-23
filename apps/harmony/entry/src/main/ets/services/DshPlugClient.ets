/**
 * DshPlugClient: DSHPlug API v1 client (stats report + feedback attachments/submit/status).
 *
 * Network is injected via HttpTransport so the flow can be unit-tested on the host with a mock
 * transport/server. This file imports no Harmony Kit modules and is copied into host tests as .ts.
 */
import { utf8Encode } from '../model/Protocol';
import {
  API_PATH_FEEDBACK,
  API_PATH_FEEDBACK_ATTACHMENTS,
  API_PATH_FEEDBACK_STATUS,
  API_PATH_STATS_REPORT,
  StatsPayload,
  normalizeApiBaseUrl
} from '../model/TelemetryLogic';
import {
  FEEDBACK_MAX_ATTACHMENTS,
  FeedbackPayload,
  FB_ERR_BAD_RESPONSE,
  FB_ERR_SERVER,
  FB_ERR_INVALID_ARGUMENT,
  FB_ERR_MEDIA,
  FB_ERR_NETWORK,
  FB_ERR_NOT_FOUND,
  FB_ERR_RATE_LIMITED,
  FB_ERR_UNKNOWN,
  isValidAttachmentId,
  isValidAttachmentMime,
  isValidFeedbackId,
  isValidTicket,
  normalizeAttachmentMime,
  normalizeFeedbackStatus
} from '../model/FeedbackLogic';

export interface HttpRequestSpec {
  method: string;
  url: string;
  headers: Map<string, string>;
  body?: Uint8Array;
  timeoutMs: number;
}

export interface HttpResult {
  status: number;
  text: string;
  retryAfterSec: number;
}

export interface HttpTransport {
  send(spec: HttpRequestSpec): Promise<HttpResult>;
}

export interface StatsReportResult {
  ok: boolean;
  status: number;
  dedup: boolean;
  error: string;
  retryAfterSec: number;
  network: boolean;
}

export interface AttachmentResult {
  ok: boolean;
  status: number;
  id: string;
  mime: string;
  error: string;
  retryAfterSec: number;
  network: boolean;
}

export interface FeedbackSubmitResult {
  ok: boolean;
  status: number;
  id: string;
  ticket: string;
  error: string;
  retryAfterSec: number;
  network: boolean;
}

export interface FeedbackStatusResult {
  ok: boolean;
  status: number;
  feedbackStatus: string;
  reply: string;
  repliedAt: number;
  updatedAt: number;
  error: string;
  retryAfterSec: number;
  network: boolean;
}

interface GenericEnvelope {
  ok?: boolean;
  error?: string;
  message?: string;
  dedup?: boolean;
  id?: string;
  ticket?: string;
  thumb?: boolean;
  mime?: string;
  width?: number;
  height?: number;
  status?: string;
  reply?: string | null;
  repliedAt?: number | null;
  updatedAt?: number;
}

function emptyStatsResult(status: number, error: string, network: boolean): StatsReportResult {
  return { ok: false, status: status, dedup: false, error: error, retryAfterSec: 0, network: network };
}

function emptyAttachmentResult(status: number, error: string, network: boolean): AttachmentResult {
  return { ok: false, status: status, id: '', mime: '', error: error, retryAfterSec: 0, network: network };
}

function emptySubmitResult(status: number, error: string, network: boolean): FeedbackSubmitResult {
  return { ok: false, status: status, id: '', ticket: '', error: error, retryAfterSec: 0, network: network };
}

function emptyStatusResult(status: number, error: string, network: boolean): FeedbackStatusResult {
  return {
    ok: false, status: status, feedbackStatus: '', reply: '', repliedAt: 0, updatedAt: 0,
    error: error, retryAfterSec: 0, network: network
  };
}

/** Map HTTP status / envelope error code to the spec error vocabulary. */
export function mapHttpError(status: number, envelopeError: string): string {
  if (typeof envelopeError === 'string' && envelopeError.length > 0) { return envelopeError; }
  if (status === 400) { return FB_ERR_INVALID_ARGUMENT; }
  if (status === 404) { return FB_ERR_NOT_FOUND; }
  if (status === 415) { return FB_ERR_MEDIA; }
  if (status === 429) { return FB_ERR_RATE_LIMITED; }
  if (status >= 500) { return FB_ERR_SERVER; }
  return FB_ERR_UNKNOWN;
}

function parseEnvelope(text: string): GenericEnvelope | undefined {
  if (typeof text !== 'string' || text.length === 0) { return undefined; }
  try {
    return JSON.parse(text) as GenericEnvelope;
  } catch (e) {
    return undefined;
  }
}

function errorOfEnvelope(env: GenericEnvelope | undefined): string {
  if (env !== undefined && env !== null && typeof env.error === 'string') { return env.error; }
  return '';
}

export class DshPlugClient {
  private transport: HttpTransport;
  private baseUrl: string;

  constructor(transport: HttpTransport, baseUrl: string = 'https://dshplug.cn') {
    this.transport = transport;
    this.baseUrl = normalizeApiBaseUrl(baseUrl);
  }

  setBaseUrl(baseUrl: string): void {
    this.baseUrl = normalizeApiBaseUrl(baseUrl);
  }

  getBaseUrl(): string {
    return this.baseUrl;
  }

  private jsonHeaders(): Map<string, string> {
    const headers: Map<string, string> = new Map();
    headers.set('Content-Type', 'application/json; charset=utf-8');
    headers.set('Accept', 'application/json');
    return headers;
  }

  private async sendJson(method: string, path: string, payload: Object | undefined, timeoutMs: number): Promise<HttpResult | undefined> {
    const headers: Map<string, string> = this.jsonHeaders();
    const spec: HttpRequestSpec = {
      method: method,
      url: this.baseUrl + path,
      headers: headers,
      timeoutMs: timeoutMs
    };
    if (payload !== undefined) {
      spec.body = utf8Encode(JSON.stringify(payload));
    }
    try {
      return await this.transport.send(spec);
    } catch (e) {
      return undefined;
    }
  }

  /** POST /api/v1/stats/report */
  async reportStats(payload: StatsPayload): Promise<StatsReportResult> {
    const res: HttpResult | undefined = await this.sendJson('POST', API_PATH_STATS_REPORT, payload, 8000);
    if (res === undefined) { return emptyStatsResult(0, FB_ERR_NETWORK, true); }
    const env: GenericEnvelope | undefined = parseEnvelope(res.text);
    if (res.status === 200 && env !== undefined && env.ok === true) {
      return {
        ok: true, status: res.status, dedup: env.dedup === true, error: '',
        retryAfterSec: res.retryAfterSec, network: false
      };
    }
    const out: StatsReportResult = emptyStatsResult(res.status,
      mapHttpError(res.status, errorOfEnvelope(env)), false);
    out.retryAfterSec = res.retryAfterSec;
    return out;
  }

  /** POST /api/v1/feedback/attachments (raw image bytes, X-Client-Id: anonId). */
  async uploadAttachment(anonId: string, bytes: Uint8Array, mimeType: string, timeoutMs: number = 20000): Promise<AttachmentResult> {
    if (typeof anonId !== 'string' || anonId.length === 0) {
      return emptyAttachmentResult(0, FB_ERR_INVALID_ARGUMENT, false);
    }
    if (!(bytes instanceof Uint8Array) || bytes.length === 0) {
      return emptyAttachmentResult(0, FB_ERR_INVALID_ARGUMENT, false);
    }
    if (!isValidAttachmentMime(mimeType)) {
      return emptyAttachmentResult(0, FB_ERR_MEDIA, false);
    }
    const headers: Map<string, string> = new Map();
    headers.set('Content-Type', normalizeAttachmentMime(mimeType));
    headers.set('Accept', 'application/json');
    headers.set('X-Client-Id', anonId);
    const spec: HttpRequestSpec = {
      method: 'POST',
      url: this.baseUrl + API_PATH_FEEDBACK_ATTACHMENTS,
      headers: headers,
      body: bytes,
      timeoutMs: timeoutMs
    };
    let res: HttpResult;
    try {
      res = await this.transport.send(spec);
    } catch (e) {
      return emptyAttachmentResult(0, FB_ERR_NETWORK, true);
    }
    const env: GenericEnvelope | undefined = parseEnvelope(res.text);
    if (res.status !== 200 || env === undefined || env.ok !== true) {
      const failed: AttachmentResult = emptyAttachmentResult(res.status,
        mapHttpError(res.status, errorOfEnvelope(env)), false);
      failed.retryAfterSec = res.retryAfterSec;
      return failed;
    }
    const id: string = typeof env.id === 'string' ? env.id : '';
    if (!isValidAttachmentId(id)) {
      return emptyAttachmentResult(res.status, FB_ERR_BAD_RESPONSE, false);
    }
    return {
      ok: true, status: res.status, id: id, mime: typeof env.mime === 'string' ? env.mime : '',
      error: '', retryAfterSec: res.retryAfterSec, network: false
    };
  }

  /** POST /api/v1/feedback */
  async submitFeedback(payload: FeedbackPayload, timeoutMs: number = 15000): Promise<FeedbackSubmitResult> {
    const res: HttpResult | undefined = await this.sendJson('POST', API_PATH_FEEDBACK, payload, timeoutMs);
    if (res === undefined) { return emptySubmitResult(0, FB_ERR_NETWORK, true); }
    const env: GenericEnvelope | undefined = parseEnvelope(res.text);
    if (res.status !== 200 || env === undefined || env.ok !== true) {
      const failed: FeedbackSubmitResult = emptySubmitResult(res.status,
        mapHttpError(res.status, errorOfEnvelope(env)), false);
      failed.retryAfterSec = res.retryAfterSec;
      return failed;
    }
    const id: string = typeof env.id === 'string' ? env.id : '';
    const ticket: string = typeof env.ticket === 'string' ? env.ticket : '';
    if (!isValidFeedbackId(id) || !isValidTicket(ticket)) {
      return emptySubmitResult(res.status, FB_ERR_BAD_RESPONSE, false);
    }
    return {
      ok: true, status: res.status, id: id, ticket: ticket, error: '',
      retryAfterSec: res.retryAfterSec, network: false
    };
  }

  /** GET /api/v1/feedback/status?id&ticket */
  async queryFeedbackStatus(id: string, ticket: string, timeoutMs: number = 15000): Promise<FeedbackStatusResult> {
    if (!isValidFeedbackId(id) || !isValidTicket(ticket)) {
      return emptyStatusResult(0, FB_ERR_INVALID_ARGUMENT, false);
    }
    const path: string = API_PATH_FEEDBACK_STATUS + '?id=' + encodeURIComponent(id)
      + '&ticket=' + encodeURIComponent(ticket);
    const spec: HttpRequestSpec = {
      method: 'GET',
      url: this.baseUrl + path,
      headers: this.jsonHeaders(),
      timeoutMs: timeoutMs
    };
    let res: HttpResult;
    try {
      res = await this.transport.send(spec);
    } catch (e) {
      return emptyStatusResult(0, FB_ERR_NETWORK, true);
    }
    const env: GenericEnvelope | undefined = parseEnvelope(res.text);
    if (res.status !== 200 || env === undefined || env.ok !== true) {
      const failed: FeedbackStatusResult = emptyStatusResult(res.status,
        mapHttpError(res.status, errorOfEnvelope(env)), false);
      failed.retryAfterSec = res.retryAfterSec;
      return failed;
    }
    const status: string = typeof env.status === 'string' ? env.status : '';
    if (status.length === 0) {
      return emptyStatusResult(res.status, FB_ERR_BAD_RESPONSE, false);
    }
    const reply: string = typeof env.reply === 'string' ? env.reply : '';
    const repliedAt: number = (typeof env.repliedAt === 'number' && Number.isFinite(env.repliedAt))
      ? env.repliedAt : 0;
    const updatedAt: number = (typeof env.updatedAt === 'number' && Number.isFinite(env.updatedAt))
      ? env.updatedAt : 0;
    return {
      ok: true, status: res.status, feedbackStatus: normalizeFeedbackStatus(status), reply: reply,
      repliedAt: repliedAt, updatedAt: updatedAt, error: '', retryAfterSec: res.retryAfterSec, network: false
    };
  }
}

/** Feedback attachments are at most 3 per submission; exported for UI/tests. */
export const FEEDBACK_CLIENT_MAX_ATTACHMENTS: number = FEEDBACK_MAX_ATTACHMENTS;
