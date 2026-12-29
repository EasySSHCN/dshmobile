/**
 * 0.4.0 首启隐私政策覆盖层弹窗（LEAD 裁定②）：摘要 + 全文链接（点击经 openLink 打开浏览器）+
 * 「同意并继续」/「不同意退出」。文案随四语言 UiTexts（privacy* 字段，页面注入）。
 * 覆盖层由 SessionListPage 以 Stack 兄弟节点条件渲染（未同意时展示）。
 */
import { common } from '@kit.AbilityKit';
import { UI_TEXTS_ZH_HANS, UiTexts } from '../model/UiTexts';
import { PRIVACY_POLICY_URL } from '../model/PrivacyConsentLogic';

@Component
export struct PrivacyConsentOverlay {
  texts: UiTexts = UI_TEXTS_ZH_HANS;
  onAgree: () => void = (): void => {};
  onDecline: () => void = (): void => {};

  build() {
    Stack() {
      Column() {
        Text(this.texts.privacyTitle)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1F2937')
          .margin({ bottom: 12 })
        Text(this.texts.privacyBody)
          .fontSize(14)
          .fontColor('#6B7280')
          .margin({ bottom: 8 })
        Text(this.texts.privacyLinkText)
          .fontSize(13)
          .fontColor('#2563EB')
          .margin({ bottom: 16 })
          .onClick(() => {
            try {
              (getContext(this) as common.UIAbilityContext).openLink(PRIVACY_POLICY_URL);
            } catch (e) {
              // 打开失败不打断首启门流程（弹窗保持）
            }
          })
        Row({ space: 12 }) {
          Button(this.texts.privacyDecline)
            .fontSize(14)
            .fontColor('#1F2937')
            .backgroundColor('#EEF2F7')
            .layoutWeight(1)
            .onClick(() => { this.onDecline(); })
          Button(this.texts.privacyAgree)
            .fontSize(14)
            .fontColor('#FFFFFF')
            .backgroundColor('#2563EB')
            .layoutWeight(1)
            .onClick(() => { this.onAgree(); })
        }
        .width('100%')
      }
      .padding(20)
      .borderRadius(12)
      .backgroundColor('#FFFFFF')
      .margin({ left: 24, right: 24 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#66000000')
    .alignContent(Alignment.Center)
  }
}
