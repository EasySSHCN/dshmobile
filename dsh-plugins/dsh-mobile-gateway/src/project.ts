import { b64urlDecode } from './e2e/keys.js'
import type { SourceMapRecorder } from './source-map.js'
import type {
  AttachmentId,
  ImageAttachmentRef,
  ImageMediaType,
  MessageSource,
  NormalizedTurnEndReason,
  ProjectedImageRef,
  ProjectedItem,
  ProjectedMessageItem,
  SessionHistoryRecord,
} from './types.js'

const SAFE_REF_RE = /^[A-Za-z0-9_.:-]{1,512}$/
const PROTOCOL_MAX_PROJECTED_IMAGES = 4

/** Protocol `requestId` is a 16-byte base64url id; Host rpcIds of another shape are dropped. */
function protocolRequestId(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined
  try {
    b64urlDecode(value, { bytes: 16, field: 'requestId' })
    return value
  } catch {
    return undefined
  }
}

/** Plan §5.4: assistant text over 16KiB is truncated and flagged. */
export const ASSISTANT_TEXT_MAX_BYTES = 16384

const IMAGE_MEDIA_TYPES: ReadonlySet<string> = new Set(['image/png', 'image/jpeg', 'image/webp', 'image/gif'])

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function finiteNumber(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isFinite(value) ? value : undefined
}

function isImageMediaType(value: unknown): value is ImageMediaType {
  return typeof value === 'string' && IMAGE_MEDIA_TYPES.has(value)
}

/**
 * Validate one wire ImageBlock.attachment into the exact ImageAttachmentRef
 * shape (dsh-attachment/src/types.ts) so the Host attachment API only ever
 * receives a reference that a message actually carried.
 */
export function readImageAttachmentRef(value: unknown): ImageAttachmentRef | undefined {
  if (!isRecord(value)) return undefined
  const attachmentId = value.attachmentId
  const mediaType = value.mediaType
  const bytes = finiteNumber(value.bytes)
  const width = finiteNumber(value.width)
  const height = finiteNumber(value.height)
  if (typeof attachmentId !== 'string' || attachmentId.length === 0) return undefined
  if (!isImageMediaType(mediaType)) return undefined
  if (bytes === undefined || bytes < 0 || width === undefined || width <= 0 || height === undefined || height <= 0) return undefined
  const name = typeof value.name === 'string' ? value.name : undefined
  const original = isRecord(value.originalDimensions)
    ? (() => {
        const ow = finiteNumber(value.originalDimensions.width)
        const oh = finiteNumber(value.originalDimensions.height)
        return ow !== undefined && oh !== undefined && ow > 0 && oh > 0 ? { width: ow, height: oh } : undefined
      })()
    : undefined
  if (value.originalDimensions !== undefined && original === undefined) return undefined
  return {
    attachmentId: attachmentId as AttachmentId,
    mediaType,
    bytes,
    width,
    height,
    ...(name === undefined ? {} : { name }),
    ...(original === undefined ? {} : { originalDimensions: original }),
  }
}

/** Truncate text to at most `maxBytes` UTF-8 bytes without splitting a code point. */
export function truncateUtf8(text: string, maxBytes: number): { readonly text: string; readonly truncated: boolean } {
  if (Buffer.byteLength(text, 'utf8') <= maxBytes) return { text, truncated: false }
  let used = 0
  let out = ''
  for (const ch of text) {
    const size = Buffer.byteLength(ch, 'utf8')
    if (used + size > maxBytes) break
    out += ch
    used += size
  }
  return { text: out, truncated: true }
}

function concatText(content: readonly unknown[]): string {
  let text = ''
  for (const block of content) {
    if (!isRecord(block)) continue
    if (block.type === 'text' && typeof block.text === 'string') text += block.text
  }
  return text
}

function projectUser(seq: number, time: number, data: unknown, maxBytes: number): ProjectedMessageItem | undefined {
  if (!isRecord(data)) return undefined
  const source = data.source
  if (!isRecord(source)) return undefined
  // Synthetic injected context (agent.inject, cron, AGENTS.md, …) uses other
  // source kinds and must not be exposed as a human message.
  if (source.kind !== 'user') return undefined
  if (!Array.isArray(data.content)) return undefined
  const content = data.content
  const fullText = concatText(content)
  // Protocol projected message text is capped at 16KiB for both roles. A
  // session.prompt may carry up to 32KiB, so an over-long user message must be
  // truncated here or the whole history/await response fails schema validation.
  const { text, truncated } = truncateUtf8(fullText, maxBytes)
  let attachments = 0
  for (const block of content) {
    if (isRecord(block) && block.type === 'image') attachments += 1
  }
  const requestId = protocolRequestId(source.rpcId)
  return {
    type: 'message',
    seq,
    role: 'user',
    time,
    text,
    ...(truncated ? { truncated: true } : {}),
    ...(requestId === undefined ? {} : { requestId }),
    ...(attachments > 0 ? { attachments: Math.min(attachments, PROTOCOL_MAX_PROJECTED_IMAGES) } : {}),
  }
}

/**
 * Project one validated ImageAttachmentRef to the protocol image ref shape
 * (same width/height/size bounds as assistant image projection).
 */
export function projectImageRef(ref: ImageAttachmentRef): ProjectedImageRef {
  const image: {
    attachmentRef: string
    mediaType: ImageMediaType
    width?: number
    height?: number
    size?: number
  } = {
    attachmentRef: ref.attachmentId,
    mediaType: ref.mediaType,
  }
  // Protocol schema caps width/height at 100000 and size at 4 MiB.
  if (ref.width <= 100_000) image.width = ref.width
  if (ref.height <= 100_000) image.height = ref.height
  if (ref.bytes >= 0 && ref.bytes <= 4 * 1024 * 1024) image.size = ref.bytes
  return image
}

function projectAssistantImage(block: Record<string, unknown>): ProjectedImageRef | undefined {
  const ref = readImageAttachmentRef(block.attachment)
  if (ref === undefined) return undefined
  if (!SAFE_REF_RE.test(ref.attachmentId)) return undefined
  return projectImageRef(ref)
}

function projectAssistant(
  seq: number,
  time: number,
  data: unknown,
  maxBytes: number,
): ProjectedMessageItem | undefined {
  if (!isRecord(data)) return undefined
  const message = data.message
  if (!isRecord(message) || !Array.isArray(message.content)) return undefined
  const content = message.content
  const fullText = concatText(content)
  const images: ProjectedImageRef[] = []
  for (const block of content) {
    if (!isRecord(block) || block.type !== 'image') continue
    const image = projectAssistantImage(block)
    if (image !== undefined) images.push(image)
  }
  const { text, truncated } = truncateUtf8(fullText, maxBytes)
  if (text.length === 0 && images.length === 0) return undefined
  const keptImages = images.slice(0, PROTOCOL_MAX_PROJECTED_IMAGES)
  const interrupted = data.interrupted === true
  return {
    type: 'message',
    seq,
    role: 'assistant',
    time,
    text,
    ...(truncated ? { truncated: true } : {}),
    ...(interrupted ? { interrupted: true } : {}),
    ...(keptImages.length > 0 ? { images: keptImages } : {}),
  }
}

/** Map Host turn/end reasons onto the protocol enum {completed,failed,cancelled,interrupted}. */
function normalizeTurnEndReason(reason: unknown): NormalizedTurnEndReason {
  if (!isRecord(reason) || typeof reason.kind !== 'string') return 'failed'
  switch (reason.kind) {
    case 'completed': return 'completed'
    case 'aborted': return 'cancelled'
    case 'interrupted': return 'interrupted'
    case 'forked': return 'interrupted'
    case 'error': return 'failed'
    case 'blocked': return 'failed'
    case 'max-tokens': return 'failed'
    default: return 'failed'
  }
}

function projectTurnEnd(seq: number, data: unknown): ProjectedItem | undefined {
  if (!isRecord(data)) return undefined
  const turn = finiteNumber(data.turn)
  if (turn === undefined) return undefined
  return { type: 'turn_end', seq, turn, reason: normalizeTurnEndReason(data.reason) }
}

/**
 * Unified event projection (§5.4 + §10.3): whitelist user/message,
 * assistant/message and turn/end; everything else (tool payloads, steps,
 * streams, usage, reasoning, system/developer messages) is dropped.
 * Input order is preserved; callers order by seq before calling.
 */
export function projectEvents(
  records: readonly SessionHistoryRecord[],
  options: {
    readonly assistantMaxTextBytes?: number
    /**
     * 0.3.0 opt-in : tag projected user messages with
     * `source: 'phone' | 'pc'`. Without it items keep the exact legacy shape
     * (old exact-key phone clients must never see the new field).
     */
    readonly includeSource?: boolean
    /**
     * requestId→deviceId map written ONLY by dispatcher.handlePrompt — the
     * single mobile entry point (PC prompts go straight to the Host and never
     * traverse the gateway), so any hit proves phone origin.
     */
    readonly sourceMap?: SourceMapRecorder
  } = {},
): ProjectedItem[] {
  const maxBytes = options.assistantMaxTextBytes ?? ASSISTANT_TEXT_MAX_BYTES
  const includeSource = options.includeSource === true
  const sourceMap = options.sourceMap
  const items: ProjectedItem[] = []
  for (const record of records) {
    if (!isRecord(record) || record.type !== 'event') continue
    const event = record.event
    if (!isRecord(event)) continue
    const type = event.type
    const seq = finiteNumber(event.seq)
    const time = finiteNumber(event.time)
    if (typeof type !== 'string' || seq === undefined || time === undefined) continue
    switch (type) {
      case 'user/message': {
        const item = projectUser(seq, time, event.data, maxBytes)
        if (item !== undefined) items.push(includeSource ? withMessageSource(item, sourceMap) : item)
        break
      }
      case 'assistant/message': {
        const item = projectAssistant(seq, time, event.data, maxBytes)
        if (item !== undefined) items.push(item)
        break
      }
      case 'turn/end': {
        const item = projectTurnEnd(seq, event.data)
        if (item !== undefined) items.push(item)
        break
      }
      default:
        // All other event types are intentionally dropped.
        break
    }
  }
  return items
}

/**
 * Attach the opt-in `source` tag to one projected user message. Decision rule
 * : requestId hit in the source map → 'phone'; miss, absent
 * rpcId, or a rpcId outside the 16B protocol shape → 'pc'. No DeviceStore
 * reverse lookup: source-map entries are only ever written from the mobile
 * prompt path, so a hit is by construction phone-origin (device ids are
 * hashes; the projected tag is the coarse phone|pc enum only). Assistant and
 * turn_end items never get the field.
 */
function withMessageSource(
  item: ProjectedMessageItem,
  sourceMap: SourceMapRecorder | undefined,
): ProjectedMessageItem {
  const source: MessageSource = item.requestId !== undefined && sourceMap?.has(item.requestId) === true
    ? 'phone'
    : 'pc'
  return { ...item, source }
}
