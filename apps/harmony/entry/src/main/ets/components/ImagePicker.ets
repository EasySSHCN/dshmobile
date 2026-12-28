/**
 * ImagePicker：调用系统 PhotoViewPicker 取图（不申请相册权限），本地压缩后回调。
 */
import { TRev } from '../model/DesignTokens';
import { ImageService } from '../services/ImageService';
import { PickedImage } from '../model/ImageDraft';
import { userMessageForError } from '../common/Errors';
// 0.3.0 四语言全界面：统一文案入口（页面经 lang prop 传入当前解析语言）。
import { UiTexts, uiTexts } from '../model/UiTexts';

@Component
export struct ImagePicker {
  /** r11 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
   *  ArkUI 部分更新才会在切换主题时重算（静态 T() 不依赖状态变量，会停留在初始浅色）。 */
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @State busy: boolean = false;
  @State error: string = '';
  /** 0.3.0 四语言全界面：当前解析语言（zh-Hans/zh-TW/en/ko；默认 zh-Hans）。 */
  @Prop lang: string = 'zh-Hans';
  onPicked: (images: PickedImage[]) => void = (images: PickedImage[]) => {};

  private tr(): UiTexts {
    return uiTexts(this.lang);
  }

  private async pick(): Promise<void> {
    this.busy = true;
    this.error = '';
    try {
      const batch = await ImageService.pickAndCompress(4);
      if (batch.images.length > 0) {
        this.onPicked(batch.images);
      }
    } catch (e) {
      this.error = userMessageForError(e, this.tr().pickerFailed);
    }
    this.busy = false;
  }

  build() {
    Column({ space: 4 }) {
      Button(this.busy ? this.tr().pickerProcessing : this.tr().pickerChoose)
        .height(36)
        .fontSize(13)
        .backgroundColor(this.c('chip'))
        .fontColor(this.c('textPrimary'))
        .enabled(!this.busy)
        .onClick(() => { this.pick(); })
      if (this.error.length > 0) {
        Text(this.error).fontSize(11).fontColor(this.c('danger'))
      }
    }
  }
}
