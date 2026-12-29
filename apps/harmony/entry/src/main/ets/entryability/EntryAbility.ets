import { AbilityConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { KeyboardAvoidMode, window } from '@kit.ArkUI';
import BuildProfile from 'BuildProfile';
import { setDebugLoopbackWsEnabled } from '../common/RelayUrlPolicy';
// 0.2.4 appearance-impl（合并点 E1）：跟随系统档位下系统深浅色切换即时生效。
import { AppStore } from '../store/AppStore';
// r11 暗色修复：窗口背景（系统栏/安全区/页面切换过渡时露出的窗口底）跟随主题 token。
import { T } from '../model/DesignTokens';
import { KeyStore } from '../services/KeyStore';
import { applyPortraitLockToWindow } from '../services/PortraitOrientation';
import { PORTRAIT_LOCK_DEFAULT } from '../model/OrientationLogic';

const DOMAIN: number = 0x0000;
const TAG: string = 'EntryAbility';

export default class EntryAbility extends UIAbility {
  /** r11：主窗口引用（onConfigurationUpdate 无 windowStage 参数，用于同步窗口背景色）。 */
  private mainWindow: window.Window | undefined = undefined;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'onCreate');
    // 调试构建（hvigor 生成的 BuildProfile.DEBUG=true）才允许 ws://127.0.0.1[:port] 本地隔离栈传输
    // （设备 127.0.0.1 经 `hdc rport tcp:PORT tcp:PORT` 转发到 PC 本地 relay）；release 构建 DEBUG=false，
    // 开关保持关闭，中继地址仍只接受 wss://。直接传入常量：release 下 DEBUG 为字面量 false，
    // 写 `BuildProfile.DEBUG === true` 会被 ArkTS 编译器判为无重叠比较错误（10505001）。
    setDebugLoopbackWsEnabled(BuildProfile.DEBUG);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, TAG, 'onWindowStageCreate');
    // 0.3.0 vc16：启动即恢复“锁定竖屏”设置（缺省/读取失败按默认开=锁竖屏，保持原体验）。
    try {
      const win: window.Window = windowStage.getMainWindowSync();
      this.mainWindow = win;
      KeyStore.loadSettings(this.context)
        .then((settings) => applyPortraitLockToWindow(win, settings.portraitLockEnabled))
        .catch(() => applyPortraitLockToWindow(win, PORTRAIT_LOCK_DEFAULT).catch(() => {}));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'startup portrait lock failed');
    }
    windowStage.loadContent('pages/SessionListPage', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'loadContent ok');
      // r11：窗口背景色跟随主题 token（默认窗口底为系统浅色白，页面根容器未铺满/过渡帧会露出白底）。
      try {
        const win: window.Window = windowStage.getMainWindowSync();
        this.mainWindow = win;
        win.setWindowBackgroundColor(T('bg'));
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'setWindowBackgroundColor failed');
      }
      // 软键盘避让模式：默认 OFFSET 会把整页上推，100% 高度的 SessionDetailPage 顶部（header + 消息列表）
      // 被推出窗口/截图空白；改为 RESIZE 让页面高度收缩，List 的 layoutWeight(1) 只压缩消息区，头部与输入栏保持可见。
      try {
        windowStage.getMainWindowSync().getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'setKeyboardAvoidMode(RESIZE) failed');
      }
    });
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onDestroy');
  }

  /** 0.2.4 appearance-impl（合并点 E2）：系统深浅色切换回调——外观模式=跟随系统时即时重算主题。 */
  onConfigurationUpdate(newConfig: Configuration): void {
    try {
      AppStore.instance.applySystemColorMode(newConfig.colorMode as number);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'applySystemColorMode failed');
    }
    // r11：主题重算后同步窗口背景色（系统档切换 / setColorMode 触发的配置回调都会到此处）。
    try {
      if (this.mainWindow !== undefined) {
        this.mainWindow.setWindowBackgroundColor(T('bg'));
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'onConfigurationUpdate setWindowBackgroundColor failed');
    }
    // 0.3.0 四语言全界面：系统 locale 变化回调（跟随系统档即时重算；显式档不受影响）。
    try {
      AppStore.instance.applySystemLanguage();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'applySystemLanguage failed');
    }
  }
}
