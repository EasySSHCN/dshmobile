/**
 * dsh-mobile-pairing-tool — DSH Host plugin.
 *
 * Registers the `dsh_mobile_pairing` tool. Optional services (`skills`,
 * `systemPrompt`) are wired through child inject scopes so the plugin still
 * loads when they are absent or become available later.
 */
import fs from 'node:fs'
import { fileURLToPath } from 'node:url'
import {
  TOOL_NAME,
  TOOL_DESCRIPTION,
  TOOL_PARAMETERS,
  TOOL_OUTPUT_SCHEMA,
  createPairingService,
  renderToolResult,
} from './lib/pairing-core.js'

export const name = 'dsh-mobile-pairing-tool'
export const inject = ['tools']

const SKILL_NAME = 'dsh-mobile-pairing'
const SKILL_DESCRIPTION = '连接/配对 DSH 手机（DSH Mobile）：当用户说“我要连接手机”“让手机连接我”“手机连电脑”“手机连过来”“连手机”“配对手机”等时，调用 dsh_mobile_pairing 生成一次性配对二维码 PNG 与手机操作说明，并在回复中展示二维码图片。'

const SKILL_PATH = fileURLToPath(new URL('./skill/dsh-mobile-pairing/SKILL.md', import.meta.url))

const FALLBACK_SKILL_CONTENT = [
  '# 手机配对（DSH Mobile）',
  '',
  '当用户表达连接/配对手机的意图时，立即调用工具 `dsh_mobile_pairing`。',
  '成功后，最终回复必须原样包含工具返回的 `qrMarkdown`（独占一行，绝对路径不变），并附 8 位口令（若有）、本机核对卡片链接（若有）、有效期与手机操作步骤。',
  '电脑端本机核对卡片与手机端任一先确认均可；两端都核对 SAS 与 PC 指纹一致后各点“一致，确认配对”，先确认的一端等待另一端。若手机或电脑为旧版，按页面提示操作或升级。快速配对说明：手机设置里若已开启「快速配对（自动确认 SAS）」：手机端会自动确认 SAS（无需手工核对/点击）；未开启：需在手机端手工核对 SAS 并点“一致，确认配对”。电脑端是否仍需确认（本机确认卡门）按当前版本行为说明；快速配对开启时应免手机手工 SAS。打开一次性本机核对卡片，核对 6 位 SAS 与 PC 指纹；SAS 只在卡片页面显示，不要在对话中输出 SAS。',
  '不要编造二维码或路径，不要只给路径，不要输出任何令牌、私钥或邀请原始 JSON。',
].join('\n')

const PROMPT_SECTION_TEXT = [
  '【DSH Mobile 手机配对】当用户表达想把手机连接到这台电脑/DSH（例如“我要连接手机”“让手机连接我”“手机连电脑”“手机连过来”“连手机”“配对手机”“手机配对”等）时，',
  '必须立即调用工具 dsh_mobile_pairing 生成配对邀请，不要先追问。',
  '调用成功后，最终回复必须原样包含工具返回的 qrMarkdown 整行（独占一行，保持绝对路径），并写出 8 位口令（若有）、本机核对卡片链接（若有）、有效期与手机操作步骤；不要只给路径，不要编造二维码或路径，不要输出任何管理令牌、私钥或邀请原始 JSON。',
  '本机确认门流程：电脑端本机核对卡片与手机端任一先确认均可；两端都核对 SAS 与 PC 指纹一致后各点“一致，确认配对”，先确认的一端等待另一端。若手机或电脑为旧版，按页面提示操作或升级。快速配对说明：手机设置里若已开启「快速配对（自动确认 SAS）」：手机端会自动确认 SAS（无需手工核对/点击）；未开启：需在手机端手工核对 SAS 并点“一致，确认配对”。电脑端是否仍需确认（本机确认卡门）按当前版本行为说明；快速配对开启时应免手机手工 SAS。打开一次性本机核对卡片，核对 6 位 SAS 与 PC 指纹；SAS 只在卡片页面显示；不要向工具或用户索要 SAS 文本，不要把 SAS 写进对话。卡片过期或用户说“打开/刷新本机核对卡片”时，用 action="card" 并带上 pairingId 重新获取卡片链接。',
  '工具失败时用中文说明原因与建议，不要伪造成功。',
].join('')

function readSkillContent() {
  try {
    const raw = fs.readFileSync(SKILL_PATH, 'utf8')
    const stripped = raw.replace(/^---\r?\n[\s\S]*?\r?\n---\r?\n?/, '')
    return stripped.trim() === '' ? FALLBACK_SKILL_CONTENT : stripped
  } catch {
    return FALLBACK_SKILL_CONTENT
  }
}

export function apply(ctx, config) {
  if (config?.enabled === false) return
  const service = createPairingService(config)

  ctx.effect(() => ctx.tools.register({
    name: TOOL_NAME,
    description: TOOL_DESCRIPTION,
    parameters: TOOL_PARAMETERS,
    output: {
      schema: TOOL_OUTPUT_SCHEMA,
      render: (_args, value) => renderToolResult(value),
    },
    isConcurrencySafe: () => false,
    timeoutMs: 30000,
    execute: (args, exec) => (args?.action === 'card' ? service.card(args, exec) : service.generate(args, exec)),
  }))

  // Optional: runtime skill (same content as skill/dsh-mobile-pairing/SKILL.md).
  if (typeof ctx.inject === 'function') {
    ctx.inject(['skills'], (skillCtx) => {
      skillCtx.effect(() => skillCtx.skills.register({
        name: SKILL_NAME,
        description: SKILL_DESCRIPTION,
        content: readSkillContent(),
        invocation: { modelInvocable: true, userInvocable: true },
      }))
    })
    ctx.inject(['systemPrompt'], (promptCtx) => {
      promptCtx.effect(() => promptCtx.systemPrompt.section({
        name: 'dsh-mobile-pairing',
        order: 950,
        text: PROMPT_SECTION_TEXT,
        interpolate: false,
      }))
    })
  }
}
