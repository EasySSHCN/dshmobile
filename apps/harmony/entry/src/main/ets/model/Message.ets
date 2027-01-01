/**
 * 本地消息状态机（方案 §6.4）。
 * draft → sending → submitted → processing → replied
 * 旁支：input_required / timeout / failed / cancelled
 * 迁移只由协议响应/await 结果驱动（draft→sending 为用户动作）；replied 不再重发。
 */
import { ProjectedImage, ProjectedItem, ProjectedMessage, ProjectedTurnEnd } from './Protocol';

export class MessageState {
  static readonly DRAFT: string = 'draft';
  static readonly SENDING: string = 'sending';
  static readonly SUBMITTED: string = 'submitted';
  static readonly PROCESSING: string = 'processing';
  static readonly REPLIED: string = 'replied';
  static readonly INPUT_REQUIRED: string = 'input_required';
  static readonly TIMEOUT: string = 'timeout';
  static readonly FAILED: string = 'failed';
  static readonly CANCELLED: string = 'cancelled';
}

const ALLOWED: string[] = [
  'draft>sending',
  'sending>submitted', 'sending>failed', 'sending>cancelled', 'sending>timeout',
  'submitted>processing', 'submitted>replied', 'submitted>input_required', 'submitted>timeout',
  'submitted>failed', 'submitted>cancelled',
  'processing>replied', 'processing>input_required', 'processing>timeout', 'processing>failed',
  'processing>cancelled',
  'input_required>processing', 'input_required>replied', 'input_required>timeout', 'input_required>cancelled',
  'timeout>sending', 'timeout>cancelled',
  'failed>sending', 'failed>cancelled',
  'cancelled>sending'
];

export function canTransition(from: string, to: string): boolean {
  if (from === to) { return true; }
  return ALLOWED.indexOf(from + '>' + to) >= 0;
}

export function transitionState(from: string, to: string): string {
  if (!canTransition(from, to)) {
    // 非法迁移保持原状态（调用方应只按协议结果驱动）
    return from;
  }
  return to;
}

/** 协议状态 → 本地状态（仅 accepted / await status 驱动）。 */
export function stateFromAccepted(accepted: boolean): string {
  return accepted ? MessageState.SUBMITTED : MessageState.FAILED;
}

export function stateFromAwaitStatus(status: string, hasAssistantReply: boolean): string {
  if (status === 'idle') {
    return hasAssistantReply ? MessageState.REPLIED : MessageState.SUBMITTED;
  }
  if (status === 'input-required') { return MessageState.INPUT_REQUIRED; }
  if (status === 'timeout') { return MessageState.TIMEOUT; }
  return MessageState.PROCESSING;
}

export interface ChatImageRef {
  attachmentRef: string;
  mediaType: string;
  width?: number;
  height?: number;
  size?: number;
  /** 已通过 attachments.get 拉取的 base64 数据（仅内存，不持久化）。 */
  data?: string;
}

export interface ChatMessage {
  localId: string;
  seq: number;
  role: string; // 'user' | 'assistant'
  text: string;
  time: number;
  state: string;
  requestId: string;
  /**
   * 0.4.4 消息来源标记：'phone'|'pc'（仅 user 投影项；请求带 includeSource 时
   * 由网关下发）。缺失 = 旧网关降级/合成注入/系统消息 → UI 无来源图标（静默降级为硬规则）。
   */
  source?: string;
  truncated: boolean;
  interrupted: boolean;
  attachmentCount: number;
  images: ChatImageRef[];
  /** 本地乐观显示（未落 seq 的待发送内容，仅 UI 用）。 */
  optimistic: boolean;
}

/**
 * 投影消息 → 本地消息。
 * 缺陷②修复：user 投影消息不再恒 submitted——assistant 恒 replied；
 * user 按“页内其后有无 assistant 消息”推导 replied（由 mergeHistory 计算传入）。
 */
export function fromProjectedMessage(item: ProjectedMessage, assistantAfter: boolean = false): ChatMessage {
  const imgs: ChatImageRef[] = [];
  if (item.images !== undefined) {
    for (let i = 0; i < item.images.length; i++) {
      const pi: ProjectedImage = item.images[i];
      const ref: ChatImageRef = {
        attachmentRef: pi.attachmentRef,
        mediaType: pi.mediaType
      };
      if (pi.width !== undefined) { ref.width = pi.width; }
      if (pi.height !== undefined) { ref.height = pi.height; }
      if (pi.size !== undefined) { ref.size = pi.size; }
      imgs.push(ref);
    }
  }
  const msg: ChatMessage = {
    localId: 'm_' + item.seq + '_' + item.time,
    seq: item.seq,
    role: item.role,
    text: item.text,
    time: item.time,
    state: item.role === 'assistant' ? MessageState.REPLIED
      : (assistantAfter ? MessageState.REPLIED : MessageState.SUBMITTED),
    requestId: item.requestId !== undefined ? item.requestId : '',
    truncated: item.truncated === true,
    interrupted: item.interrupted === true,
    attachmentCount: item.attachments !== undefined ? item.attachments : 0,
    images: imgs,
    optimistic: false
  };
  if (item.role === 'user' && item.source !== undefined) {
    // 0.4.4 来源标记透传（枚举/角色合法性已由 Protocol.validateProjectedItem fail-closed 校验）。
    msg.source = item.source;
  }
  return msg;
}

export function newLocalMessage(text: string, requestId: string, time: number): ChatMessage {
  const msg: ChatMessage = {
    localId: 'local_' + time + '_' + requestId.substring(0, 6),
    seq: 0,
    role: 'user',
    text: text,
    time: time,
    state: MessageState.DRAFT,
    requestId: requestId,
    truncated: false,
    interrupted: false,
    attachmentCount: 0,
    images: [],
    optimistic: true
  };
  return msg;
}

export function isProjectedMessage(item: ProjectedItem): boolean {
  return item.type === 'message';
}

export function asProjectedMessage(item: ProjectedItem): ProjectedMessage {
  return item as ProjectedMessage;
}

export function asProjectedTurnEnd(item: ProjectedItem): ProjectedTurnEnd {
  return item as ProjectedTurnEnd;
}
