/**
 * ListenerHub：AppStore.emit 通知循环的纯逻辑实现（rootcause-sas-ui-20261221 F1）。
 * - per-listener try/catch：单个 listener 抛错不再中断其余 listener 的通知
 *   （此前 AppStore.ets:511-516 裸循环，先注册 listener 抛错 ⇒ PairPage 之后收不到任何 emit）。
 * - 抛错经 diagHook 上报（AppStore 注入 diagRecord('pair','emit_listener_error')），
 *   把"通知失败"单独取证。
 * - applyHostHello：host_hello 完成事件 → SAS 态迁移的纯逻辑（F3 单测对象），
 *   AppStore.handlePairingFrame host_hello 分支调用它，保证产品代码与单测同一份实现。
 * 纯逻辑无 @kit 依赖，可被 test/run-host-tests.mjs 以 .ts 副本编译。
 */

export type ListenerFn = () => void;

export interface HostHelloApplied {
  pairingState: string;
  pairingSas: string;
  pairingHostFp: string;
}

/** host_hello 完成事件（SAS 已派生返回）→ 配对态置 'sas'、SAS/指纹落地。 */
export function applyHostHello(sas: string, hostFp: string): HostHelloApplied {
  return {
    pairingState: 'sas',
    pairingSas: sas,
    pairingHostFp: hostFp
  };
}

export class ListenerHub {
  private listeners: ListenerFn[] = [];
  private diagOnListenerError: (e: Error) => void = () => {};

  /** 注入诊断钩子（AppStore 侧接 diagRecord('pair','emit_listener_error',0,0)；单测侧断言）。 */
  setDiagOnListenerError(hook: (e: Error) => void): void {
    this.diagOnListenerError = hook;
  }

  add(listener: ListenerFn): void {
    this.listeners.push(listener);
  }

  remove(listener: ListenerFn): void {
    const idx: number = this.listeners.indexOf(listener);
    if (idx >= 0) { this.listeners.splice(idx, 1); }
  }

  count(): number {
    return this.listeners.length;
  }

  /** 逐个通知；单个抛错被隔离并上报 diagHook，不影响其余 listener（F1 语义）。 */
  notify(): void {
    for (let i = 0; i < this.listeners.length; i++) {
      try {
        this.listeners[i]();
      } catch (e) {
        try {
          this.diagOnListenerError(e instanceof Error ? e : new Error(String(e)));
        } catch (diagErr) {
          // 诊断钩子自身抛错也必须吞掉：通知循环绝不能因诊断失败而中断。
        }
      }
    }
  }
}
