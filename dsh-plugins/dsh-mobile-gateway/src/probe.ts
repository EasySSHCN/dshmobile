import { randomUUID } from 'node:crypto'
import type {
  ProbeError,
  ProbeEventsValue,
  ProbeStep,
  SessionControllerApi,
  SessionControllerProbeResult,
  SessionCreateValue,
  SessionEventsPage,
  SessionId,
  SessionListCompatFn,
  SessionListProbeValue,
  SessionListValue,
  SessionPromptRequest,
  SessionPromptValue,
  SessionRequestId,
} from './types.js'

export const PROBE_PROMPT_TEXT = 'ping'
export const PROBE_EVENTS_MAX_MESSAGES = 10

function toProbeError(error: unknown): ProbeError {
  if (error instanceof Error) {
    const coded = error as Error & { readonly code?: unknown }
    const code = typeof coded.code === 'string' ? coded.code : undefined
    return code === undefined
      ? { name: error.name, message: error.message }
      : { name: error.name, code, message: error.message }
  }
  return { name: 'UnknownError', message: typeof error === 'string' ? error : 'non-Error thrown value' }
}

function skippedAfterCreateFailure(what: string): ProbeStep<never> {
  return {
    ok: false,
    skipped: true,
    error: { name: 'Skipped', code: 'create_failed', message: `create failed; ${what} skipped` },
  }
}

/** Summarize a history page without event `data` (no message body leaves the host). */
function summarizeEvents(page: SessionEventsPage): ProbeEventsValue {
  return {
    cursor: page.cursor,
    hasMore: page.hasMore,
    records: page.records.map((record) => ({
      type: record.type,
      eventType: record.event.type,
      seq: record.event.seq,
      time: record.event.time,
    })),
  }
}

/**
 * Minimal real-API probe, in order:
 *   list(signal | {}, signal; 0.4.0 returns the items array itself) -> create({cwd}) -> prompt({requestId, sessionId, mode:'queue', content:[text:'ping']}, signal)
 *   -> events({address:{kind:'session', sessionId}, maxMessages:10}, signal)
 *
 * `events` is a cold history-page read in DSH 0.2.2-rc.5 (not a stream), so it
 * is called directly with an AbortSignal. Every step's value or error is kept.
 */
export async function runSessionControllerProbe(
  sessionController: SessionControllerApi,
  cwd: string,
  timeoutMs: number,
): Promise<SessionControllerProbeResult> {
  const controller = new AbortController()
  const timer = setTimeout(() => { controller.abort() }, timeoutMs)
  timer.unref()
  const { signal } = controller

  let list: ProbeStep<SessionListProbeValue>
  let create: ProbeStep<SessionCreateValue>
  let prompt: ProbeStep<SessionPromptValue>
  let events: ProbeStep<ProbeEventsValue>

  try {
    try {
      list = { ok: true, value: await ((sessionController.list as SessionListCompatFn).length <= 1
        ? (sessionController.list as SessionListCompatFn)(signal)
        : sessionController.list({}, signal)) }
    } catch (error) {
      list = { ok: false, error: toProbeError(error) }
    }

    try {
      create = { ok: true, value: await sessionController.create({ cwd }) }
    } catch (error) {
      create = { ok: false, error: toProbeError(error) }
    }

    const sessionId: SessionId | undefined = create.ok ? create.value.sessionId : undefined
    if (sessionId === undefined) {
      prompt = skippedAfterCreateFailure('prompt')
      events = skippedAfterCreateFailure('events')
    } else {
      const request: SessionPromptRequest = {
        requestId: randomUUID() as SessionRequestId,
        sessionId,
        mode: 'queue',
        content: [{ type: 'text', text: PROBE_PROMPT_TEXT }],
      }
      try {
        prompt = { ok: true, value: await sessionController.prompt(request, signal) }
      } catch (error) {
        prompt = { ok: false, error: toProbeError(error) }
      }

      try {
        const page = await sessionController.events(
          { address: { kind: 'session', sessionId }, maxMessages: PROBE_EVENTS_MAX_MESSAGES },
          signal,
        )
        events = { ok: true, value: summarizeEvents(page) }
      } catch (error) {
        events = { ok: false, error: toProbeError(error) }
      }
    }
  } finally {
    clearTimeout(timer)
  }

  const ok = list.ok && create.ok && prompt.ok && events.ok
  return { ok, steps: { list, create, prompt, events } }
}
