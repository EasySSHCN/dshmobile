import type { ImageMediaType } from './types.js'

/** Defensive dimension ceilings applied after header decoding. */
export const MAX_IMAGE_DIMENSION = 16384
export const MAX_IMAGE_PIXELS = 33_554_432

export type ImageCheck =
  | {
    readonly ok: true
    readonly mediaType: ImageMediaType
    readonly bytes: Buffer
    readonly width: number
    readonly height: number
  }
  | { readonly ok: false; readonly reason: 'invalid' | 'too_large'; readonly message: string }

/** Strict canonical base64 decode (rejects non-canonical padding and bad alphabets). */
export function decodeBase64Strict(value: unknown): Buffer | undefined {
  if (typeof value !== 'string' || value.length === 0 || value.length % 4 !== 0) return undefined
  if (!/^[A-Za-z0-9+/]*={0,2}$/.test(value)) return undefined
  const bytes = Buffer.from(value, 'base64')
  if (bytes.length === 0 || bytes.toString('base64') !== value) return undefined
  return bytes
}

export function detectImageMediaType(bytes: Uint8Array): ImageMediaType | undefined {
  if (bytes.length >= 8
    && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47
    && bytes[4] === 0x0d && bytes[5] === 0x0a && bytes[6] === 0x1a && bytes[7] === 0x0a) return 'image/png'
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return 'image/jpeg'
  if (bytes.length >= 6) {
    const head = Buffer.from(bytes.subarray(0, 6)).toString('ascii')
    if (head === 'GIF87a' || head === 'GIF89a') return 'image/gif'
  }
  if (bytes.length >= 12
    && Buffer.from(bytes.subarray(0, 4)).toString('ascii') === 'RIFF'
    && Buffer.from(bytes.subarray(8, 12)).toString('ascii') === 'WEBP') return 'image/webp'
  return undefined
}

function pngDimensions(bytes: Uint8Array): { width: number; height: number } | undefined {
  if (bytes.length < 24) return undefined
  // Bytes 8..11 length, 12..15 'IHDR', 16..19 width BE, 20..23 height BE.
  if (Buffer.from(bytes.subarray(12, 16)).toString('ascii') !== 'IHDR') return undefined
  const view = Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  const width = view.readUInt32BE(16)
  const height = view.readUInt32BE(20)
  return width > 0 && height > 0 ? { width, height } : undefined
}

function jpegDimensions(bytes: Uint8Array): { width: number; height: number } | undefined {
  if (bytes.length < 4) return undefined
  let index = 2
  while (index + 3 < bytes.length) {
    if (bytes[index] !== 0xff) return undefined
    let marker = bytes[index + 1] as number
    while (marker === 0xff) {
      index += 1
      if (index + 2 >= bytes.length) return undefined
      marker = bytes[index + 1] as number
    }
    index += 2
    if (marker === 0xd8 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue
    if (marker === 0xd9 || marker === 0xda) return undefined
    if (index + 1 >= bytes.length) return undefined
    const segmentLength = ((bytes[index] as number) << 8) | (bytes[index + 1] as number)
    if (segmentLength < 2 || index + segmentLength > bytes.length) return undefined
    const isSof = (marker >= 0xc0 && marker <= 0xc3) || (marker >= 0xc5 && marker <= 0xc7)
      || (marker >= 0xc9 && marker <= 0xcb) || (marker >= 0xcd && marker <= 0xcf)
    if (isSof) {
      if (segmentLength < 7) return undefined
      const height = ((bytes[index + 3] as number) << 8) | (bytes[index + 4] as number)
      const width = ((bytes[index + 5] as number) << 8) | (bytes[index + 6] as number)
      return width > 0 && height > 0 ? { width, height } : undefined
    }
    index += segmentLength
  }
  return undefined
}

function gifDimensions(bytes: Uint8Array): { width: number; height: number } | undefined {
  if (bytes.length < 10) return undefined
  const width = (bytes[6] as number) | ((bytes[7] as number) << 8)
  const height = (bytes[8] as number) | ((bytes[9] as number) << 8)
  return width > 0 && height > 0 ? { width, height } : undefined
}

function webpDimensions(bytes: Uint8Array): { width: number; height: number } | undefined {
  if (bytes.length < 16) return undefined
  const view = Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  const chunk = Buffer.from(bytes.subarray(12, 16)).toString('ascii')
  if (chunk === 'VP8X') {
    if (bytes.length < 30) return undefined
    const width = 1 + (bytes[24] as number) + ((bytes[25] as number) << 8) + ((bytes[26] as number) << 16)
    const height = 1 + (bytes[27] as number) + ((bytes[28] as number) << 8) + ((bytes[29] as number) << 16)
    return { width, height }
  }
  if (chunk === 'VP8 ') {
    if (bytes.length < 30) return undefined
    if (bytes[23] !== 0x9d || bytes[24] !== 0x01 || bytes[25] !== 0x2a) return undefined
    const width = view.readUInt16LE(26) & 0x3fff
    const height = view.readUInt16LE(28) & 0x3fff
    return width > 0 && height > 0 ? { width, height } : undefined
  }
  if (chunk === 'VP8L') {
    if (bytes.length < 25) return undefined
    if (bytes[20] !== 0x2f) return undefined
    const bits = view.readUInt32LE(21)
    const width = 1 + (bits & 0x3fff)
    const height = 1 + ((bits >>> 14) & 0x3fff)
    return { width, height }
  }
  return undefined
}

function readDimensions(mediaType: ImageMediaType, bytes: Uint8Array): { width: number; height: number } | undefined {
  switch (mediaType) {
    case 'image/png': return pngDimensions(bytes)
    case 'image/jpeg': return jpegDimensions(bytes)
    case 'image/gif': return gifDimensions(bytes)
    case 'image/webp': return webpDimensions(bytes)
  }
}

/**
 * Validate one declared image: canonical base64, decoded size limit, magic
 * bytes matching the declared media type, and format-header dimensions within
 * defensive bounds. Full pixel decoding is not performed (no codec dependency).
 */
export function checkImage(input: {
  readonly mediaType: unknown
  readonly data: unknown
  readonly maxBytes: number
}): ImageCheck {
  const { mediaType, data, maxBytes } = input
  if (mediaType !== 'image/png' && mediaType !== 'image/jpeg' && mediaType !== 'image/webp' && mediaType !== 'image/gif') {
    return { ok: false, reason: 'invalid', message: 'unsupported image media type' }
  }
  if (typeof data !== 'string' || data.length === 0) {
    return { ok: false, reason: 'invalid', message: 'image data must be non-empty base64' }
  }
  // Reject oversized payloads before decoding: base64 expands bytes by 4/3.
  if (Math.floor((data.length * 3) / 4) > maxBytes + 3) {
    return { ok: false, reason: 'too_large', message: 'image exceeds size limit' }
  }
  const bytes = decodeBase64Strict(data)
  if (bytes === undefined) return { ok: false, reason: 'invalid', message: 'image data is not canonical base64' }
  if (bytes.length > maxBytes) return { ok: false, reason: 'too_large', message: 'image exceeds size limit' }
  const detected = detectImageMediaType(bytes)
  if (detected === undefined) return { ok: false, reason: 'invalid', message: 'unrecognized image format' }
  if (detected !== mediaType) return { ok: false, reason: 'invalid', message: 'image data does not match declared media type' }
  const dimensions = readDimensions(mediaType, bytes)
  if (dimensions === undefined) return { ok: false, reason: 'invalid', message: 'image dimensions could not be decoded' }
  if (dimensions.width > MAX_IMAGE_DIMENSION || dimensions.height > MAX_IMAGE_DIMENSION
    || dimensions.width * dimensions.height > MAX_IMAGE_PIXELS) {
    return { ok: false, reason: 'too_large', message: 'image dimensions exceed limit' }
  }
  return { ok: true, mediaType, bytes, width: dimensions.width, height: dimensions.height }
}

/** Minimal RIFF/WAVE container check for voice input. */
export function isWav(bytes: Uint8Array): boolean {
  if (bytes.length < 44) return false
  const head = Buffer.from(bytes.subarray(0, 4)).toString('ascii')
  const form = Buffer.from(bytes.subarray(8, 12)).toString('ascii')
  return head === 'RIFF' && form === 'WAVE' && Buffer.from(bytes.subarray(12, 16)).toString('ascii') === 'fmt '
}
