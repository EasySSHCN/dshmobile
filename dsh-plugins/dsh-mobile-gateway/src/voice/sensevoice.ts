/**
 * Gateway {@link VoiceAdapter} backed by the DSH experimental speech-to-text
 * Cordis service (`ctx.get('speechToText')`).
 *
 * The service is owned by the installed voice-input bundle
 * (`@deepseek-ai/dsh-experimental-voice-input-bundle`), whose local provider is
 * `sensevoice-local`. This adapter deliberately:
 *  - resolves the provider by exact id and requires `location === 'host-local'`;
 *  - never falls back to the composition default provider (which could be a
 *    cloud provider) and never calls prepare/download;
 *  - holds audio only as the caller-provided `Uint8Array` for the duration of
 *    the call and returns only the transcript text.
 *
 * The interfaces below are field-for-field mirrors of the installed package
 * `@deepseek-ai/dsh-experimental-speech-to-text/src/types.ts` (0.2.2-rc.5).
 * They exist so tests can build fakes with `satisfies` against the same shape
 * the real Cordis service exposes.
 */

import type { VoiceAdapter, VoiceTranscribeOptions, VoiceTranscription } from '../types.js'

export type SpeechProviderId = string

export interface SpeechSetupEstimate {
  readonly recommendedDiskBytes: number
  readonly expectedMemoryBytes: number
  readonly minimumMinutes: number
  readonly maximumMinutes: number
}

export interface SpeechProviderInfo {
  readonly id: SpeechProviderId
  readonly name: string
  readonly location: 'host-local' | 'cloud'
  readonly languages: readonly string[]
  readonly setupEstimate?: SpeechSetupEstimate
  readonly downloadSources?: readonly string[]
}

export type SpeechPreparationStepKind = 'check' | 'model' | 'vad' | 'verify' | 'load'

export interface SpeechPreparationStep {
  readonly kind: SpeechPreparationStepKind
  readonly status: 'pending' | 'running' | 'complete' | 'failed' | 'cancelled'
  readonly startedAt?: number
}

export interface SpeechDownloadFailure {
  readonly resource: string
  readonly source: string
  readonly reason: 'network' | 'dns' | 'timeout' | 'certificate' | 'http' | 'integrity' | 'storage' | 'unknown'
  readonly code?: string
  readonly status?: number
}

export type SpeechPreparationState = (
  | { readonly phase: 'unprepared' | 'ready' | 'standby' | 'cancelled' }
  | { readonly phase: 'downloading'; readonly resource: string; readonly completedBytes: number; readonly totalBytes?: number }
  | { readonly phase: 'checking' | 'loading' | 'waking' | 'cancelling'; readonly startedAt: number }
  | { readonly phase: 'failed'; readonly message: string; readonly download?: SpeechDownloadFailure }
) & {
  readonly step?: SpeechPreparationStepKind
  readonly steps?: readonly SpeechPreparationStep[]
}

export interface SpeechProviderView extends SpeechProviderInfo {
  readonly preparation: SpeechPreparationState
}

export interface SpeechSelection {
  readonly providerId: SpeechProviderId
  readonly language: string
}

export interface SpeechSnapshot {
  readonly providers: readonly SpeechProviderView[]
  readonly selection: SpeechSelection
}

export interface SpeechPreparationOptions {
  readonly downloadSource?: string
}

export interface SpeechPreparation {
  snapshot(): SpeechPreparationState
  subscribe(listener: () => void): () => void
  prepare(options?: SpeechPreparationOptions): void
  cancel(): Promise<void>
}

export interface SpeechInput {
  readonly audio: Uint8Array
  readonly language: string
}

export interface Transcript {
  readonly text: string
  readonly audioSeconds: number
  readonly inferenceSeconds: number
}

export interface SpeechProvider {
  readonly info: SpeechProviderInfo
  readonly preparation?: SpeechPreparation
  transcribe(input: SpeechInput, signal: AbortSignal): Promise<Transcript>
}

export interface SpeechRequest {
  readonly audio: Uint8Array
  readonly providerId?: SpeechProviderId
  readonly language?: string
}

export interface SpeechSpec extends SpeechInput {
  readonly provider: SpeechProvider
}

/** Subset of the real `SpeechToText` Cordis service used by this adapter. */
export interface SpeechToTextService {
  listProviders(): readonly SpeechProviderInfo[]
  snapshot(): SpeechSnapshot
  resolve(request: SpeechRequest): SpeechSpec
  transcribe(spec: SpeechSpec, signal: AbortSignal): Promise<Transcript>
}

export interface SpeechServiceVoiceAdapterOptions {
  /**
   * Late-bound lookup (`() => ctx.get('speechToText')`). Returning `undefined`
   * means the voice bundle is not loaded; the call fails and the dispatcher
   * maps it to `voice_unavailable`.
   */
  readonly getService: () => SpeechToTextService | undefined
  /** Exact host-local provider id; default `sensevoice-local`. */
  readonly providerId?: string
  /** Language hint; default `auto`. */
  readonly language?: string
}

const NEVER_ABORTED = new AbortController().signal

/** VoiceAdapter over the DSH speech-to-text registry; no cloud fallback. */
export class SpeechServiceVoiceAdapter implements VoiceAdapter {
  private readonly getService: () => SpeechToTextService | undefined
  private readonly providerId: string
  private readonly language: string

  constructor(options: SpeechServiceVoiceAdapterOptions) {
    this.getService = options.getService
    this.providerId = options.providerId ?? 'sensevoice-local'
    this.language = options.language ?? 'auto'
  }

  async transcribe(audio: Uint8Array, options?: VoiceTranscribeOptions): Promise<VoiceTranscription> {
    const signal = options?.signal ?? NEVER_ABORTED
    signal.throwIfAborted()
    const service = this.getService()
    if (
      service === undefined
      || typeof service.listProviders !== 'function'
      || typeof service.resolve !== 'function'
      || typeof service.transcribe !== 'function'
    ) {
      throw new Error('local speech service is unavailable')
    }
    const info = service.listProviders().find(provider => provider.id === this.providerId)
    if (info === undefined || info.location !== 'host-local') {
      throw new Error('local speech provider is unavailable')
    }
    // Pin providerId explicitly: resolve() must not fall back to the configured default provider.
    const spec = service.resolve({ audio, providerId: this.providerId, language: this.language })
    if (spec.provider === undefined || spec.provider.info === undefined || spec.provider.info.location !== 'host-local') {
      throw new Error('local speech provider is unavailable')
    }
    const transcript = await service.transcribe(spec, signal)
    signal.throwIfAborted()
    if (typeof transcript.text !== 'string') throw new Error('invalid speech transcript')
    return { text: transcript.text }
  }
}

export function createSpeechServiceVoiceAdapter(
  options: SpeechServiceVoiceAdapterOptions,
): SpeechServiceVoiceAdapter {
  return new SpeechServiceVoiceAdapter(options)
}
