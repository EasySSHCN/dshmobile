/**
 * UiLogic：错误横幅（errorText）清理时机的纯逻辑（主机测试可直接复算，不依赖 ArkUI/Kit）。
 * 规则：
 *  - 消息状态推进到 submitted / replied / input-required（请求已被接受/已回复/交回 PC）时，旧错误不再成立，清空；
 *  - 任何一次成功的请求（会话列表刷新、新建会话、历史加载、附件读取等）成功后清空；
 *  - 切换/打开会话清空；
 *  - 用户再次编辑输入（键入文字）时清空。
 * 发送/重试开始时已有的清理逻辑保持不变；失败/节流（rate_limited）时由 onError 重新写入。
 */
export function errorTextAfterMessageState(current: string, state: string): string {
  if (state === 'submitted' || state === 'replied' || state === 'input-required') { return ''; }
  return current;
}

export function errorTextAfterSuccess(current: string, success: boolean): string {
  return success ? '' : current;
}

export function errorTextAfterSessionOpen(current: string, sessionId: string): string {
  return sessionId.length > 0 ? '' : current;
}

export function errorTextAfterUserEdit(current: string, inputLength: number): string {
  return inputLength > 0 ? '' : current;
}
