/**
 * FeedbackLogic: pure logic for the DSHPlug feedback API (v1) and local feedback records.
 *
 * No ArkUI/Kit dependency. All user-visible strings come from UiTexts (four languages).
 * Privacy: only the documented whitelist fields are built; content/contact are never logged.
 */
import { UiTexts, uiFormat, uiTexts } from './UiTexts';

export const FEEDBACK_SCHEMA: number = 1;
export const FEEDBACK_PLATFORM: string = 'harmony';
export const FEEDBACK_TYPES: string[] = ['bug', 'feature', 'other'];
export const FEEDBACK_TYPE_DEFAULT: string = 'bug';
export const FEEDBACK_MIN_CONTENT: number = 5;
export const FEEDBACK_MAX_CONTENT: number = 2000;
export const FEEDBACK_MAX_CONTACT: number = 120;
export const FEEDBACK_MAX_ATTACHMENTS: number = 3;
export const FEEDBACK_MAX_ATTACHMENT_BYTES: number = 5 * 1024 * 1024;
export const FEEDBACK_MAX_RECORDS: number = 20;
export const FEEDBACK_ATTACHMENT_MIMES: string[] = ['image/jpeg', 'image/png', 'image/webp'];
export const FEEDBACK_STATUSES: string[] = ['new', 'triaged', 'replied', 'closed', 'spam'];

/** Error codes used by the submission/status flows (localized by feedbackErrorMessage). */
export const FB_ERR_CONTENT: string = 'content_invalid';
export const FB_ERR_TYPE: string = 'type_invalid';
export const FB_ERR_CONTACT: string = 'contact_too_long';
export const FB_ERR_TOO_MANY: string = 'too_many_images';
export const FB_ERR_IMAGE_SIZE: string = 'image_too_large';
export const FB_ERR_ANON: string = 'anon_unavailable';
export const FB_ERR_NETWORK: string = 'network';
export const FB_ERR_RATE_LIMITED: string = 'rate_limited';
export const FB_ERR_MEDIA: string = 'unsupported_media';
export const FB_ERR_NOT_FOUND: string = 'not_found';
export const FB_ERR_INVALID_ARGUMENT: string = 'invalid_argument';
export const FB_ERR_SERVER: string = 'internal';
export const FB_ERR_BAD_RESPONSE: string = 'bad_response';
export const FB_ERR_UNKNOWN: string = 'unknown';

export interface FeedbackDraft {
  type: string;
  content: string;
  contact: string;
}

export interface FeedbackValidation {
  ok: boolean;
  code: string;
}

export interface FeedbackPayloadInput {
  type: string;
  content: string;
  contact: string;
  appVersion: string;
  os: string;
  lang: string;
  anonId: string;
  attachments: string[];
}

export interface FeedbackPayload {
  schema: number;
  type: string;
  content: string;
  contact?: string;
  appVersion: string;
  platform: string;
  os: string;
  lang: string;
  anonId: string;
  attachments?: string[];
}

export interface FeedbackRecord {
  id: string;
  ticket: string;
  type: string;
  content: string;
  createdAt: number;
  status: string;
  reply: string;
  repliedAt: number;
  updatedAt: number;
}

export interface FeedbackFlowResult {
  ok: boolean;
  stage: string;
  errorCode: string;
  retryAfterSec: number;
  attachmentIndex: number;
  id: string;
  ticket: string;
  attachmentIds: string[];
}

export function defaultFeedbackDraft(): FeedbackDraft {
  return { type: FEEDBACK_TYPE_DEFAULT, content: '', contact: '' };
}

function clampText(value: string, max: number): string {
  if (typeof value !== 'string') { return ''; }
  const s: string = value.trim();
  return s.length <= max ? s : s.substring(0, max);
}

/** Trimmed content length (the server validates 5..2000 on the trimmed text). */
export function feedbackContentLength(content: string): number {
  return typeof content === 'string' ? content.trim().length : 0;
}

export function normalizeFeedbackType(value: string): string {
  return (typeof value === 'string' && FEEDBACK_TYPES.indexOf(value) >= 0) ? value : FEEDBACK_TYPE_DEFAULT;
}

export function validateFeedbackDraft(type: string, content: string, contact: string,
  attachmentCount: number): FeedbackValidation {
  if (typeof type !== 'string' || FEEDBACK_TYPES.indexOf(type) < 0) {
    return { ok: false, code: FB_ERR_TYPE };
  }
  const len: number = feedbackContentLength(content);
  if (len < FEEDBACK_MIN_CONTENT || len > FEEDBACK_MAX_CONTENT) {
    return { ok: false, code: FB_ERR_CONTENT };
  }
  if (typeof contact === 'string' && contact.trim().length > FEEDBACK_MAX_CONTACT) {
    return { ok: false, code: FB_ERR_CONTACT };
  }
  if (typeof attachmentCount !== 'number' || attachmentCount < 0
    || attachmentCount > FEEDBACK_MAX_ATTACHMENTS) {
    return { ok: false, code: FB_ERR_TOO_MANY };
  }
  return { ok: true, code: '' };
}

export function isValidAttachmentMime(mimeType: string): boolean {
  return typeof mimeType === 'string' && FEEDBACK_ATTACHMENT_MIMES.indexOf(mimeType) >= 0;
}

export function normalizeAttachmentMime(mimeType: string): string {
  return isValidAttachmentMime(mimeType) ? mimeType : 'image/jpeg';
}

export function isValidFeedbackId(id: string): boolean {
  return typeof id === 'string' && id.startsWith('fb_') && id.length > 3 && id.length <= 80
    && !/\s/.test(id) && id.indexOf('&') < 0 && id.indexOf('?') < 0 && id.indexOf('#') < 0;
}

export function isValidAttachmentId(id: string): boolean {
  return typeof id === 'string' && /^att_[0-9a-f]{16}$/.test(id);
}

export function isValidTicket(ticket: string): boolean {
  return typeof ticket === 'string' && /^[0-9a-f]{64}$/.test(ticket);
}

/** Build the whitelist-only feedback payload (trimmed; optional empty fields omitted). */
export function buildFeedbackPayload(input: FeedbackPayloadInput): FeedbackPayload {
  const payload: FeedbackPayload = {
    schema: FEEDBACK_SCHEMA,
    type: normalizeFeedbackType(input.type),
    content: clampText(input.content, FEEDBACK_MAX_CONTENT),
    appVersion: clampText(input.appVersion, 32),
    platform: FEEDBACK_PLATFORM,
    os: clampText(input.os, 40),
    lang: clampText(input.lang, 16),
    anonId: input.anonId
  };
  const contact: string = clampText(input.contact, FEEDBACK_MAX_CONTACT);
  if (contact.length > 0) { payload.contact = contact; }
  if (Array.isArray(input.attachments) && input.attachments.length > 0) {
    const list: string[] = [];
    for (let i: number = 0; i < input.attachments.length && list.length < FEEDBACK_MAX_ATTACHMENTS; i++) {
      if (typeof input.attachments[i] === 'string' && input.attachments[i].length > 0) {
        list.push(input.attachments[i]);
      }
    }
    if (list.length > 0) { payload.attachments = list; }
  }
  return payload;
}

export function newFeedbackRecord(id: string, ticket: string, type: string, content: string,
  createdAt: number): FeedbackRecord {
  return {
    id: id,
    ticket: ticket,
    type: normalizeFeedbackType(type),
    content: clampText(content, FEEDBACK_MAX_CONTENT),
    createdAt: createdAt,
    status: 'new',
    reply: '',
    repliedAt: 0,
    updatedAt: createdAt
  };
}

export function normalizeFeedbackStatus(value: string): string {
  return (typeof value === 'string' && FEEDBACK_STATUSES.indexOf(value) >= 0) ? value : 'unknown';
}

/** Merge a status query result into a local record (never touches id/ticket/content). */
export function applyFeedbackStatus(record: FeedbackRecord, status: string, reply: string,
  repliedAt: number, updatedAt: number): FeedbackRecord {
  const out: FeedbackRecord = {
    id: record.id,
    ticket: record.ticket,
    type: record.type,
    content: record.content,
    createdAt: record.createdAt,
    status: normalizeFeedbackStatus(status),
    reply: typeof reply === 'string' ? reply : '',
    repliedAt: (typeof repliedAt === 'number' && Number.isFinite(repliedAt) && repliedAt > 0) ? repliedAt : 0,
    updatedAt: (typeof updatedAt === 'number' && Number.isFinite(updatedAt) && updatedAt > 0)
      ? updatedAt : record.updatedAt
  };
  return out;
}

export function upsertFeedbackRecord(records: FeedbackRecord[], record: FeedbackRecord): FeedbackRecord[] {
  const out: FeedbackRecord[] = [record];
  for (let i: number = 0; i < records.length; i++) {
    if (records[i].id !== record.id) { out.push(records[i]); }
  }
  return out.length > FEEDBACK_MAX_RECORDS ? out.slice(0, FEEDBACK_MAX_RECORDS) : out;
}

/** 0.3.1 合规修复⑥：删除指定 id 的本机反馈回执；其余记录保持原顺序。 */
export function deleteFeedbackRecord(records: FeedbackRecord[], id: string): FeedbackRecord[] {
  const out: FeedbackRecord[] = [];
  for (let i: number = 0; i < records.length; i++) {
    if (records[i] !== null && records[i] !== undefined && records[i].id !== id) {
      out.push(records[i]);
    }
  }
  return out;
}

export function serializeFeedbackDraft(draft: FeedbackDraft): string {
  const safe: FeedbackDraft = {
    type: normalizeFeedbackType(draft.type),
    content: clampText(draft.content, FEEDBACK_MAX_CONTENT),
    contact: clampText(draft.contact, FEEDBACK_MAX_CONTACT)
  };
  return JSON.stringify(safe);
}

export function parseFeedbackDraft(raw: string): FeedbackDraft {
  const fallback: FeedbackDraft = defaultFeedbackDraft();
  if (typeof raw !== 'string' || raw.length === 0) { return fallback; }
  try {
    const obj = JSON.parse(raw) as FeedbackDraft;
    if (obj === null || obj === undefined) { return fallback; }
    return {
      type: normalizeFeedbackType(obj.type),
      content: typeof obj.content === 'string' ? clampText(obj.content, FEEDBACK_MAX_CONTENT) : '',
      contact: typeof obj.contact === 'string' ? clampText(obj.contact, FEEDBACK_MAX_CONTACT) : ''
    };
  } catch (e) {
    return fallback;
  }
}

export function serializeFeedbackRecords(records: FeedbackRecord[]): string {
  const out: FeedbackRecord[] = [];
  for (let i: number = 0; i < records.length && out.length < FEEDBACK_MAX_RECORDS; i++) {
    const r: FeedbackRecord = records[i];
    if (r === null || r === undefined || typeof r.id !== 'string' || typeof r.ticket !== 'string') { continue; }
    out.push(r);
  }
  return JSON.stringify(out);
}

export function parseFeedbackRecords(raw: string): FeedbackRecord[] {
  const out: FeedbackRecord[] = [];
  if (typeof raw !== 'string' || raw.length === 0) { return out; }
  try {
    const arr = JSON.parse(raw) as FeedbackRecord[];
    if (!Array.isArray(arr)) { return out; }
    for (let i: number = 0; i < arr.length && out.length < FEEDBACK_MAX_RECORDS; i++) {
      const r: FeedbackRecord = arr[i];
      if (r === null || r === undefined || typeof r.id !== 'string' || r.id.length === 0
        || typeof r.ticket !== 'string' || r.ticket.length === 0) { continue; }
      out.push({
        id: r.id,
        ticket: r.ticket,
        type: normalizeFeedbackType(r.type),
        content: typeof r.content === 'string' ? clampText(r.content, FEEDBACK_MAX_CONTENT) : '',
        createdAt: (typeof r.createdAt === 'number' && r.createdAt > 0) ? r.createdAt : 0,
        status: normalizeFeedbackStatus(r.status),
        reply: typeof r.reply === 'string' ? r.reply : '',
        repliedAt: (typeof r.repliedAt === 'number' && r.repliedAt > 0) ? r.repliedAt : 0,
        updatedAt: (typeof r.updatedAt === 'number' && r.updatedAt > 0) ? r.updatedAt : 0
      });
    }
  } catch (e) {
    return out;
  }
  return out;
}

export function feedbackTypeLabel(type: string, lang: string): string {
  const tr: UiTexts = uiTexts(lang);
  if (type === 'bug') { return tr.fbTypeBug; }
  if (type === 'feature') { return tr.fbTypeFeature; }
  return tr.fbTypeOther;
}

export function feedbackStatusLabel(status: string, lang: string): string {
  const tr: UiTexts = uiTexts(lang);
  if (status === 'new') { return tr.fbMyStatusNew; }
  if (status === 'triaged') { return tr.fbMyStatusTriaged; }
  if (status === 'replied') { return tr.fbMyStatusReplied; }
  if (status === 'closed') { return tr.fbMyStatusClosed; }
  if (status === 'spam') { return tr.fbMyStatusSpam; }
  return tr.fbMyStatusUnknown;
}

/** Localized user-facing message for a flow error code. */
export function feedbackErrorMessage(code: string, retryAfterSec: number, lang: string): string {
  const tr: UiTexts = uiTexts(lang);
  if (code === FB_ERR_CONTENT) { return tr.fbErrContent; }
  if (code === FB_ERR_TYPE) { return tr.fbErrType; }
  if (code === FB_ERR_CONTACT) { return tr.fbErrContact; }
  if (code === FB_ERR_TOO_MANY) { return tr.fbErrTooMany; }
  if (code === FB_ERR_IMAGE_SIZE) { return tr.fbErrImageSize; }
  if (code === FB_ERR_ANON) { return tr.fbErrAnon; }
  if (code === FB_ERR_NETWORK) { return tr.fbErrNetwork; }
  if (code === FB_ERR_RATE_LIMITED) {
    const sec: number = (typeof retryAfterSec === 'number' && retryAfterSec > 0) ? Math.ceil(retryAfterSec) : 60;
    return uiFormat(tr.fbErrRateLimited, 'sec', String(sec));
  }
  if (code === FB_ERR_MEDIA) { return tr.fbErrMedia; }
  if (code === FB_ERR_NOT_FOUND) { return tr.fbErrNotFound; }
  if (code === FB_ERR_INVALID_ARGUMENT) { return tr.fbErrInvalid; }
  if (code === FB_ERR_SERVER) { return tr.fbErrServer; }
  if (code === FB_ERR_BAD_RESPONSE) { return tr.fbErrBadResponse; }
  return uiFormat(tr.fbErrUnknown, 'code', code.length > 0 ? code : FB_ERR_UNKNOWN);
}
