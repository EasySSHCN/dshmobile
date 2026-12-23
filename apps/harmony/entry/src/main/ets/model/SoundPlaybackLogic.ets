/**
 * SoundPlaybackLogic：新消息提示音播放状态机纯逻辑（2026-12-23 sound-fix）。
 *
 * 依据 SDK 类型注释（@ohos.multimedia.media.d.ts · AVPlayer）：
 *   - createAVPlayer() 后处于 idle；
 *   - fdSrc 只能在 idle 态设置；设置后进入 initialized；
 *   - initialized 态调用 prepare() → prepared；
 *   - prepared 态调用 play() → playing → completed。
 *
 * 2026-12-23 根因（项目组 实测提示音从来不响）：旧实现在 'initialized' 事件回调里才赋 fdSrc，
 * 但是不先赋 fdSrc 就永远不会产生 'initialized' 事件 —— 死锁在 idle，无任何播放/错误日志。
 * 本模块把状态→动作的表抽成纯逻辑，主机单测可复算、可回归。
 */

/** AVPlayer 状态 → 下一步动作；idle 态由调用方立即赋 fdSrc（不在本表）。 */
export type SoundStep = 'none' | 'prepare' | 'play' | 'release';

/** 提示音 rawfile 资源名（与 resources/rawfile/new_message.wav 对齐）。 */
export const SOUND_ASSET_NAME: string = 'new_message.wav';

/** 相对音量 1.0 = 100%（通知流；0.0~1.0）。 */
export const SOUND_VOLUME: number = 1.0;

/**
 * AVPlayer 状态 → 下一步动作：
 *  initialized → prepare；prepared → play；completed/error → release；其余无动作。
 */
export function soundStepForState(state: string): SoundStep {
  if (state === 'initialized') { return 'prepare'; }
  if (state === 'prepared') { return 'play'; }
  if (state === 'completed' || state === 'error') { return 'release'; }
  return 'none';
}

/** 只有 idle 态允许赋 fdSrc（触达 initialized 的唯一入口）。 */
export function canAssignFdSrc(state: string): boolean {
  return state === 'idle';
}
