/**
 * LazySessionLogic：新建会话懒创建纯逻辑（0.3.2 P0；与 Android 同语义）。
 *  - 点「新建会话」= 仅进入本地草稿（draft=true，无 sessionId、无 session.create、无网关调用）；
 *  - 未输入返回/离开 = 丢弃草稿（0 create、0 新会话、列表无空行）；
 *  - 首次有效发送（文本/图片/语音转写文本）才懒创建：同草稿重试复用同一 requestId（网关幂等），
 *    in-flight 期间再次触发不重复创建；创建成功绑定 sessionId 并清理草稿态；失败保持草稿可重试；
 *  - 已有历史空会话不在此逻辑范围（不删除/不隐藏用户数据）。
 * 无 UI/存储/网络依赖，可 host 单测。
 */
export interface LazySessionCreateState {
  /** 当前是否为未创建的本地新建草稿。 */
  draft: boolean;
  /** 懒创建请求的幂等 requestId（失败重试复用；成功后清空）。 */
  requestId: string;
  /** 创建请求在途（防双击/并发重复创建）。 */
  inFlight: boolean;
}

export function emptyLazyCreate(): LazySessionCreateState {
  return { draft: false, requestId: '', inFlight: false };
}

/** 点「新建会话」/进入草稿：重置幂等 requestId 与在途标志，不触碰网络。 */
export function lazyBeginDraft(): LazySessionCreateState {
  return { draft: true, requestId: '', inFlight: false };
}

/** 未发送直接返回/离开草稿：丢弃草稿（幂等 requestId 一并清除）；不产生任何网关请求。 */
export function lazyDiscard(state: LazySessionCreateState): LazySessionCreateState {
  if (!state.draft && state.requestId.length === 0 && !state.inFlight) { return state; }
  return { draft: false, requestId: '', inFlight: false };
}

/** 是否允许发起懒创建（仅草稿且无在途；已有 sessionId 时调用方直接走既有发送路径）。 */
export function lazyCanCreate(state: LazySessionCreateState): boolean {
  return state.draft === true && state.inFlight === false;
}

/** 取出/生成幂等 requestId：已有（上次失败未成功）则复用，避免重试重复创建服务端会话。 */
export function lazyTakeRequestId(state: LazySessionCreateState, generatedId: string): string {
  if (state.requestId.length > 0) { return state.requestId; }
  return generatedId;
}

/** 标记创建在途（防双击/并发）；返回新状态。 */
export function lazyMarkInFlight(state: LazySessionCreateState, requestId: string): LazySessionCreateState {
  return { draft: state.draft, requestId: requestId, inFlight: true };
}

/** 创建失败：清在途标志、保留幂等 requestId 与草稿态（可重试；不产生幽灵会话/列表行）。 */
export function lazyMarkFailed(state: LazySessionCreateState): LazySessionCreateState {
  return { draft: state.draft, requestId: state.requestId, inFlight: false };
}

/** 创建成功：退出草稿态并清空幂等 requestId（进入正常会话发送）。 */
export function lazyMarkSucceeded(state: LazySessionCreateState): LazySessionCreateState {
  if (!state.draft && state.requestId.length === 0 && !state.inFlight) { return state; }
  return { draft: false, requestId: '', inFlight: false };
}
