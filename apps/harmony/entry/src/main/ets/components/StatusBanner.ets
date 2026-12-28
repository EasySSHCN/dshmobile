/**
 * StatusBanner：状态条（运行中/需回 PC/超时/失败/离线等）。
 */
import { TRev } from '../model/DesignTokens';

@Component
export struct StatusBanner {
  /** r11 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
   *  ArkUI 部分更新才会在切换主题时重算（静态 T() 不依赖状态变量，会停留在初始浅色）。 */
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @Prop text: string = '';
  /** info | success | warn | error */
  @Prop level: string = 'info';

  private color(): string {
    if (this.level === 'success') { return this.c('success'); }
    if (this.level === 'warn') { return this.c('warning'); }
    if (this.level === 'error') { return this.c('danger'); }
    return this.c('primary');
  }

  build() {
    if (this.text.length > 0) {
      Row() {
        Text(this.text)
          .fontSize(13)
          .fontColor(this.color())
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      }
      .width('100%')
      .backgroundColor(this.c('bannerBg'))
      .justifyContent(FlexAlign.Center)
    }
  }
}
