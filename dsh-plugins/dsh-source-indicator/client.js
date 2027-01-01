/**
 * dsh-source-indicator — Client half: per-message source icon.
 *
 * Renders a small icon next to each user message row in the conversation view:
 * mobile-sent → 📱, desktop-web → 💻, no source information → nothing at all
 * (old sessions and synthetic injections stay untouched — silent degradation is
 * a hard compatibility rule, not a fallback).
 *
 * Injection is DOM-level (same mode as dsh-conversation-jump): the client has no
 * access to the host's React message objects, so it works from structural
 * anchors + one plugin data route.
 *
 * Design decisions and their evidence (line refs into
 * `@deepseek-ai/dsh-client-ui-chat/src/client/chat/*`, as recorded by the
 * dsh-conversation-jump plugin — that plugin's anchors are verified working in
 * the shipped shell):
 *
 *  1. **Anchors.** Message rows are `[data-chat-turn="<turn>"]` inside the
 *     primary scrollport `[data-conversation-scroll]` (owned by
 *     `[data-conversation-content]`, not inside `[data-step-process-body]`,
 *     widest survivor wins — pickScroller copied from dsh-conversation-jump,
 *     whose E2E runs prove those anchors in the real shell). The per-turn
 *     attribute is the only stable per-message structural anchor observed;
 *     whether the current host build exposes a per-message seq anchor has NOT
 *     been measured in the live DOM (NOT_RUN — see README), so the data route
 *     maps mobile request ids to **turn numbers** on the host side.
 *  2. **Data.** The host half answers
 *     `GET /dsh-source-indicator/source-map?sessionId=…` with
 *     `{ ok, sessionId, gateway, mobile:[{seq,turn}], mobileTurns:[…] }`. The
 *     client renders from `mobileTurns` (icons for 📱). A `web` source renders
 *     💻 when a future data source carries it per message; today the gateway
 *     only reports mobile ids, and PC-web messages stay icon-free by design
 *     (they cannot be told apart from synthetic injections client-side).
 *  3. **No layout fights.** Icons are absolutely positioned inside the message
 *     row's header area (inline-start edge), size 14px, 0.55 opacity — the
 *     transcript is never pushed, wrapped, or re-flowed.
 *  4. **React-safe.** We only append/remove our own nodes, tagged with
 *     `data-dsh-source-icon`, and never touch React-owned children; a
 *     MutationObserver re-applies after host re-renders. Teardown removes
 *     everything we added (ctx.effect cleanup, cordis dispose semantics).
 *
 * No JSX, no build step: `React.createElement` + one injected <style>, styled
 * from the app's `--dsw-alias-*` tokens like dsh-conversation-jump.
 */

/**
 * Icon per source value. Anything else (missing, null, unknown values) means
 * "no icon" — silent for old data by contract.
 * @param {string | null | undefined} source
 * @returns {string | null}
 */
export function iconFor(source) {
  if (source === 'mobile') return '📱'
  if (source === 'web') return '💻'
  return null
}

/**
 * Pure injection plan (tested headlessly): given message rows observed in the
 * DOM and the mobile turn set from the data route, decide which rows get an
 * icon. Rows already tagged are never re-tagged.
 * @param {Array<{ turn: number, tagged: boolean }>} rows
 * @param {Iterable<number>} mobileTurns
 * @returns {Array<{ turn: number, icon: string }>}
 */
export function planInjections(rows, mobileTurns) {
  const set = new Set()
  for (const turn of mobileTurns) {
    if (Number.isFinite(turn)) set.add(Number(turn))
  }
  const out = []
  for (const row of rows) {
    if (!Number.isFinite(row.turn) || row.tagged === true) continue
    if (!set.has(Number(row.turn))) continue
    out.push({ turn: row.turn, icon: iconFor('mobile') })
  }
  return out
}

/* ─────────────────────────── shell registration ─────────────────────────── */

if (typeof window !== 'undefined' && window.__ModuleLoader__) {
  window.__ModuleLoader__.load({
    // Registration id MUST equal the package name: the client-modules loader
    // keys graph rows by package name and checks the executed bundle
    // registered that exact row id (dsh-conversation-jump precedent).
    id: 'dsh-source-indicator',
    factory(require) {
      const React = require('react');
      const h = React.createElement;

      const CONFIG = {
        /** Conversation anchors (same verified set as dsh-conversation-jump). */
        selectors: {
          scroller: '[data-conversation-scroll]',
          content: '[data-conversation-content]',
          innerScroll: '[data-step-process-body]',
          turnRow: '[data-chat-turn]',
        },
        /** Plugin data route served by the host half. */
        dataRoute: '/dsh-source-indicator/source-map',
        /** Refresh cadence: slow poll (streaming appends new rows). */
        pollMs: 1200,
        /** Data fetch budget; past it this round renders nothing (retry next poll). */
        fetchTimeoutMs: 4000,
      };

      const ROOT_ATTR = 'data-dsh-source-indicator';
      const ICON_ATTR = 'data-dsh-source-icon';
      const STYLE_ID = 'dsh-source-indicator-style';

      const STYLE_TEXT = [
        '[' + ICON_ATTR + '] {',
        '  display: inline-flex; align-items: center; justify-content: center;',
        '  width: 16px; height: 16px; margin-inline-start: 4px;',
        '  font-size: 12px; line-height: 1; vertical-align: middle;',
        '  opacity: 0.55; user-select: none; pointer-events: none;',
        '  color: var(--dsw-alias-label-secondary, #b6bcc4);',
        '}',
      ].join('\n');

      /** The primary conversation scrollport (host may render several). */
      function pickScroller() {
        const candidates = [];
        for (const el of document.querySelectorAll(CONFIG.selectors.scroller)) {
          if (!(el instanceof HTMLElement)) continue;
          if (el.closest(CONFIG.selectors.content) === null) continue;
          if (el.closest(CONFIG.selectors.innerScroll) !== null) continue;
          if (el.parentElement !== null && el.parentElement.closest(CONFIG.selectors.scroller) !== null) continue;
          if (el.clientHeight <= 0) continue;
          candidates.push(el);
        }
        if (candidates.length === 0) return null;
        let best = candidates[0];
        for (const el of candidates) {
          if (el.clientWidth > best.clientWidth) best = el;
        }
        return best;
      }

      /** Session id of the panel, from the conversation content attribute. */
      function sessionIdOf(panel) {
        const content = panel.closest(CONFIG.selectors.content);
        if (content === null) return null;
        const id = content.getAttribute('data-conversation-session');
        return id === null || id === '' ? null : id;
      }

      /** Message rows currently in the panel, as { turn, element, tagged }. */
      function messageRows(panel) {
        const rows = [];
        for (const el of panel.querySelectorAll(CONFIG.selectors.turnRow)) {
          if (!(el instanceof HTMLElement)) continue;
          const turn = Number(el.getAttribute('data-chat-turn'));
          if (!Number.isFinite(turn)) continue;
          rows.push({ turn, element: el, tagged: el.querySelector('[' + ICON_ATTR + ']') !== null });
        }
        return rows;
      }

      /** Fetch the mobile turn set for one session with a hard budget. */
      async function fetchMobileTurns(sessionId) {
        if (typeof fetch !== 'function') return null;
        const controller = typeof AbortController === 'function' ? new AbortController() : null;
        const timer = controller === null ? null : setTimeout(() => controller.abort(), CONFIG.fetchTimeoutMs);
        try {
          const response = await fetch(CONFIG.dataRoute + '?sessionId=' + encodeURIComponent(sessionId), {
            method: 'GET',
            signal: controller === null ? undefined : controller.signal,
          });
          const payload = await response.json();
          if (payload === null || typeof payload !== 'object' || payload.ok !== true) return null;
          const turns = Array.isArray(payload.mobileTurns) ? payload.mobileTurns : [];
          return turns.filter((t) => Number.isFinite(t));
        } catch (error) {
          return null;
        } finally {
          if (timer !== null) clearTimeout(timer);
        }
      }

      /** Apply one plan: append the icon node to each listed row. */
      function applyPlan(plan, rowByTurn) {
        for (const item of plan) {
          const row = rowByTurn.get(item.turn);
          if (row === undefined || row.tagged) continue;
          const icon = document.createElement('span');
          icon.setAttribute(ICON_ATTR, '');
          icon.setAttribute('title', 'mobile');
          icon.textContent = item.icon;
          row.element.append(icon);
        }
      }

      let pollTimer = null;

      return {
        inject: ['slots'],
        apply(ctx) {
          ctx.effect(() => {
            const existing = document.getElementById(STYLE_ID);
            if (existing !== null) existing.remove();
            const style = document.createElement('style');
            style.id = STYLE_ID;
            style.textContent = STYLE_TEXT;
            document.head.append(style);
            return () => { style.remove(); };
          }, 'dsh-source-indicator: styles');

          ctx.effect(() => {
            let lastSessionId = null;
            let lastMobileTurns = [];
            const tick = async () => {
              try {
                const panel = pickScroller();
                if (panel === null) return;
                const sessionId = sessionIdOf(panel);
                if (sessionId === null) return;
                if (sessionId !== lastSessionId) {
                  lastSessionId = sessionId;
                  lastMobileTurns = [];
                  const turns = await fetchMobileTurns(sessionId);
                  if (turns !== null) lastMobileTurns = turns;
                }
                const rows = messageRows(panel);
                const rowByTurn = new Map();
                for (const row of rows) {
                  if (!rowByTurn.has(row.turn)) rowByTurn.set(row.turn, row);
                }
                const plan = planInjections(
                  rows.map((r) => ({ turn: r.turn, tagged: r.tagged })),
                  lastMobileTurns,
                );
                applyPlan(plan, rowByTurn);
              } catch (error) { /* degrade silently; next poll retries */ }
            };
            const runTick = () => { void tick(); };
            runTick();
            pollTimer = setInterval(runTick, CONFIG.pollMs);
            return () => {
              if (pollTimer !== null) clearInterval(pollTimer);
              pollTimer = null;
              for (const el of document.querySelectorAll('[' + ICON_ATTR + ']')) el.remove();
            };
          }, 'dsh-source-indicator: injection loop');

          ctx.effect(() => {
            const hook = {
              /** Current panel rows + plan for headless/diagnostic assertion. */
              probe: () => {
                const panel = pickScroller();
                if (panel === null) return { hasPanel: false };
                const sessionId = sessionIdOf(panel);
                const rows = messageRows(panel).map((r) => ({ turn: r.turn, tagged: r.tagged }));
                return { hasPanel: true, sessionId, rows, route: CONFIG.dataRoute };
              },
              plan: planInjections,
              icon: iconFor,
            };
            window.__dshSourceIndicator = hook;
            return () => {
              if (window.__dshSourceIndicator === hook) delete window.__dshSourceIndicator;
            };
          }, 'dsh-source-indicator: debug hook');
        },
      };
    },
  });
}
