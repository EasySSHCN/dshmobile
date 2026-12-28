/**
 * FeedbackPage: in-app feedback form (5-2000 chars, up to 3 images <=5MB) + local "my feedback"
 * status/reply list. All user-visible strings come from UiTexts (four languages).
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { TRev } from '../model/DesignTokens';
import { UiTexts, uiFormat, uiTexts } from '../model/UiTexts';
import { AppStore } from '../store/AppStore';
import { AppSnapshot } from '../model/AppState';
import { StatusBanner } from '../components/StatusBanner';
import { PickedImage, previewDataUrl, removeDraftImageAt } from '../model/ImageDraft';
import { ImageService } from '../services/ImageService';
import { errorCodeOf } from '../common/Errors';
import {
  FB_ERR_IMAGE_SIZE,
  FB_ERR_MEDIA,
  FEEDBACK_MAX_ATTACHMENTS,
  FeedbackDraft,
  FeedbackFlowResult,
  FeedbackRecord,
  feedbackContentLength,
  feedbackErrorMessage,
  feedbackStatusLabel,
  feedbackTypeLabel,
  validateFeedbackDraft
} from '../model/FeedbackLogic';
import { FEEDBACK_TYPES, FEEDBACK_TYPE_DEFAULT } from '../model/FeedbackLogic';

function pad2(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

function formatTime(ms: number): string {
  if (!(ms > 0)) { return '-'; }
  const d: Date = new Date(ms);
  return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' '
    + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
}

@Entry
@Component
struct FeedbackPage {
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @State snap: AppSnapshot = AppStore.instance.snapshot;
  @State themeRevSeen: number = -1;
  @State uiLangRevSeen: number = -1;
  @State fbType: string = FEEDBACK_TYPE_DEFAULT;
  @State content: string = '';
  @State contact: string = '';
  @State images: PickedImage[] = [];
  @State busy: boolean = false;
  @State busyText: string = '';
  @State message: string = '';
  @State successText: string = '';
  @State queryingId: string = '';
  @State queryMessage: string = '';
  private draftTimer: number = -1;
  private bridge: () => void = () => {
    this.snap = AppStore.instance.snapshot;
    if (AppStore.instance.snapshot.themeRev !== this.themeRevSeen) {
      this.themeRevSeen = AppStore.instance.snapshot.themeRev;
    }
    if (AppStore.instance.snapshot.uiLangRev !== this.uiLangRevSeen) {
      this.uiLangRevSeen = AppStore.instance.snapshot.uiLangRev;
    }
  };

  private tr(): UiTexts {
    return uiTexts(this.snap.uiLang);
  }

  aboutToAppear(): void {
    AppStore.instance.onChange(this.bridge);
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    AppStore.instance.init(ctx).then(() => {
      this.snap = AppStore.instance.snapshot;
      AppStore.instance.loadFeedbackDraft().then((draft: FeedbackDraft) => {
        if (this.content.length === 0 && this.contact.length === 0) {
          this.fbType = draft.type;
          this.content = draft.content;
          this.contact = draft.contact;
        }
      }).catch(() => {});
    }).catch(() => {});
  }

  aboutToDisappear(): void {
    AppStore.instance.offChange(this.bridge);
    this.flushDraft();
  }

  private flushDraft(): void {
    if (this.draftTimer >= 0) {
      clearTimeout(this.draftTimer);
      this.draftTimer = -1;
    }
    AppStore.instance.saveFeedbackDraft({ type: this.fbType, content: this.content, contact: this.contact })
      .catch(() => {});
  }

  private scheduleDraftSave(): void {
    if (this.draftTimer >= 0) { clearTimeout(this.draftTimer); }
    this.draftTimer = setTimeout(() => {
      this.draftTimer = -1;
      AppStore.instance.saveFeedbackDraft({ type: this.fbType, content: this.content, contact: this.contact })
        .catch(() => {});
    }, 400);
  }

  private async pickImages(): Promise<void> {
    if (this.busy) { return; }
    const tr: UiTexts = this.tr();
    if (this.images.length >= FEEDBACK_MAX_ATTACHMENTS) {
      this.message = tr.fbErrTooMany;
      return;
    }
    try {
      const picked: PickedImage[] = await ImageService.pickFeedbackImages(this.images.length);
      if (picked.length > 0) {
        this.images = this.images.concat(picked);
        this.message = '';
      }
    } catch (e) {
      const code: string = errorCodeOf(e as Error, '');
      this.message = code === 'too_large' ? tr.fbErrImageSize : tr.pickerFailed;
    }
  }

  private removeImage(index: number): void {
    this.images = removeDraftImageAt(this.images, index);
  }

  private async submit(): Promise<void> {
    if (this.busy) { return; }
    const tr: UiTexts = this.tr();
    const v = validateFeedbackDraft(this.fbType, this.content, this.contact, this.images.length);
    if (!v.ok) {
      this.message = feedbackErrorMessage(v.code, 0, this.snap.uiLang);
      this.successText = '';
      return;
    }
    this.busy = true;
    this.message = '';
    this.successText = '';
    this.busyText = tr.fbSubmitting;
    const result: FeedbackFlowResult = await AppStore.instance.submitFeedback(
      this.fbType, this.content, this.contact, this.images,
      (stage: string, index: number, total: number) => {
        if (stage === 'upload') {
          const tpl: string = uiFormat(tr.fbUploading, 'n', String(index));
          this.busyText = uiFormat(tpl, 'total', String(total));
        } else {
          this.busyText = tr.fbSubmitting;
        }
      });
    this.busy = false;
    if (result.ok) {
      this.successText = uiFormat(tr.fbSuccess, 'id', result.id);
      this.content = '';
      this.contact = '';
      this.images = [];
      this.fbType = FEEDBACK_TYPE_DEFAULT;
      this.flushDraft();
      this.message = '';
    } else {
      let msg: string = feedbackErrorMessage(result.errorCode, result.retryAfterSec, this.snap.uiLang);
      if (result.stage === 'attachment') { msg = tr.fbErrUploadPrefix + msg; }
      this.message = msg;
    }
  }

  private async refreshOne(record: FeedbackRecord): Promise<void> {
    if (this.queryingId.length > 0) { return; }
    const tr: UiTexts = this.tr();
    this.queryingId = record.id;
    this.queryMessage = '';
    const result: FeedbackFlowResult = await AppStore.instance.refreshFeedbackStatus(record.id);
    this.queryingId = '';
    if (!result.ok) {
      this.queryMessage = tr.fbErrQueryPrefix
        + feedbackErrorMessage(result.errorCode, result.retryAfterSec, this.snap.uiLang);
    }
  }

  private async refreshAll(): Promise<void> {
    if (this.queryingId.length > 0) { return; }
    const ids: string[] = [];
    for (let i: number = 0; i < this.snap.feedbackRecords.length; i++) {
      ids.push(this.snap.feedbackRecords[i].id);
    }
    this.queryMessage = '';
    for (let i: number = 0; i < ids.length; i++) {
      await this.refreshOneById(ids[i]);
    }
  }

  private async refreshOneById(id: string): Promise<void> {
    const tr: UiTexts = this.tr();
    this.queryingId = id;
    const result: FeedbackFlowResult = await AppStore.instance.refreshFeedbackStatus(id);
    this.queryingId = '';
    if (!result.ok) {
      this.queryMessage = tr.fbErrQueryPrefix
        + feedbackErrorMessage(result.errorCode, result.retryAfterSec, this.snap.uiLang);
    }
  }

  /** 0.3.1 合规修复⑥：删除本机回执需确认；仅删本机记录，不影响服务端已提交反馈。 */
  private confirmDelete(record: FeedbackRecord): void {
    const tr: UiTexts = this.tr();
    AlertDialog.show({
      title: tr.fbDeleteTitle,
      message: tr.fbDeleteConfirm,
      primaryButton: { value: tr.appCancel, action: () => {} },
      secondaryButton: {
        value: tr.fbDelete,
        action: () => { this.deleteOne(record.id); }
      }
    });
  }

  private async deleteOne(id: string): Promise<void> {
    const ok: boolean = await AppStore.instance.deleteFeedback(id);
    if (ok) {
      this.successText = this.tr().fbDeleteDone;
      this.queryMessage = '';
    }
  }

  @Builder
  typeButton(type: string) {
    Button(feedbackTypeLabel(type, this.snap.uiLang))
      .height(32).fontSize(12).margin({ right: 8, bottom: 6 })
      .backgroundColor(this.fbType === type ? this.c('primary') : this.c('chip'))
      .fontColor(this.fbType === type ? this.c('onPrimary') : this.c('textPrimary'))
      .onClick(() => {
        this.fbType = type;
        this.scheduleDraftSave();
      })
  }

  build() {
    Column() {
      Row() {
        Button(this.tr().appBack)
          .height(34).fontSize(13)
          .backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
          .onClick(() => { router.back(); })
        Text(this.tr().fbPageTitle).fontColor(this.c('textPrimary'))
          .fontSize(19).fontWeight(FontWeight.Bold).margin({ left: 12 })
      }
      .width('100%').padding({ left: 16, right: 16, top: 12, bottom: 8 })

      Scroll() {
        Column({ space: 14 }) {
          if (this.successText.length > 0) {
            StatusBanner({ text: this.successText, level: 'success' })
          }
          if (this.message.length > 0) {
            StatusBanner({ text: this.message, level: 'error' })
          }

          // Privacy / permission note (no gallery permission; system picker; server strips metadata).
          Column({ space: 6 }) {
            Text(this.tr().fbPrivacyNote).fontSize(12).fontColor(this.c('textSecondary')).width('100%')
          }
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // Feedback form (draft is preserved across failures / page exit).
          Column({ space: 8 }) {
            Text(this.tr().fbTypeLabel).fontColor(this.c('textPrimary')).fontSize(13).width('100%')
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(FEEDBACK_TYPES, (type: string) => {
                this.typeButton(type)
              }, (type: string) => type)
            }.width('100%')

            Text(this.tr().fbContentLabel).fontColor(this.c('textPrimary')).fontSize(13).width('100%')
            TextArea({ text: this.content, placeholder: this.tr().fbContentPlaceholder })
              .height(150).fontSize(13).width('100%')
              .backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
              .placeholderColor(this.c('textTertiary'))
              .maxLength(2000)
              .onChange((value: string) => {
                this.content = value;
                this.scheduleDraftSave();
              })
            Text(uiFormat(this.tr().fbContentCount, 'n', String(feedbackContentLength(this.content))))
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')

            Text(this.tr().fbContactLabel).fontColor(this.c('textPrimary')).fontSize(13).width('100%')
            TextInput({ text: this.contact, placeholder: this.tr().fbContactPlaceholder })
              .height(36).fontSize(12).width('100%')
              .backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
              .placeholderColor(this.c('textTertiary'))
              .maxLength(120)
              .onChange((value: string) => {
                this.contact = value;
                this.scheduleDraftSave();
              })

            Text(this.tr().fbAttachmentsLabel).fontColor(this.c('textPrimary')).fontSize(13).width('100%')
            Button(this.tr().fbPickImage)
              .id('feedbackPickImageButton')
              .height(34).fontSize(12)
              .backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
              .enabled(!this.busy && this.images.length < FEEDBACK_MAX_ATTACHMENTS)
              .onClick(() => { this.pickImages(); })

            if (this.images.length > 0) {
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.images, (img: PickedImage, index: number) => {
                  Column({ space: 4 }) {
                    Image(previewDataUrl(img))
                      .width(72).height(72).objectFit(ImageFit.Cover).borderRadius(8)
                    Button(this.tr().fbRemoveImage)
                      .height(26).fontSize(10)
                      .backgroundColor(this.c('dangerSoft')).fontColor(this.c('danger'))
                      .onClick(() => { this.removeImage(index); })
                  }.margin({ right: 8, bottom: 6 })
                }, (img: PickedImage, index: number) => img.name + index)
              }.width('100%')
            }

            Button(this.tr().fbSubmit)
              .id('feedbackSubmitButton')
              .height(40).fontSize(13).width('100%')
              .backgroundColor(this.c('primary')).fontColor(this.c('onPrimary'))
              .enabled(!this.busy)
              .onClick(() => { this.submit(); })
            if (this.busy) {
              Text(this.busyText).fontSize(12).fontColor(this.c('textSecondary')).width('100%')
            }
          }
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // My feedback: local list with status/reply queries (id+ticket never logged).
          Column({ space: 8 }) {
            Row() {
              Text(this.tr().fbMyTitle).fontColor(this.c('textPrimary')).fontSize(15)
                .fontWeight(FontWeight.Medium).layoutWeight(1)
              Button(this.tr().fbMyRefreshAll)
                .id('feedbackRefreshAllButton')
                .height(30).fontSize(11)
                .backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
                .enabled(this.queryingId.length === 0 && this.snap.feedbackRecords.length > 0)
                .onClick(() => { this.refreshAll(); })
            }.width('100%')
            if (this.queryMessage.length > 0) {
              Text(this.queryMessage).fontSize(11).fontColor(this.c('danger')).width('100%')
            }
            if (this.snap.feedbackRecords.length === 0) {
              Text(this.tr().fbMyEmpty).fontSize(12).fontColor(this.c('textTertiary')).width('100%')
            } else {
              ForEach(this.snap.feedbackRecords, (record: FeedbackRecord) => {
                Column({ space: 4 }) {
                  Row() {
                    Text(feedbackTypeLabel(record.type, this.snap.uiLang))
                      .fontSize(12).fontColor(this.c('textSecondary'))
                    Blank()
                    Text(feedbackStatusLabel(record.status, this.snap.uiLang))
                      .fontSize(12).fontColor(this.c('primary'))
                  }.width('100%')
                  Text(record.id).fontSize(12).fontColor(this.c('textPrimary')).width('100%')
                  Text(record.content).fontSize(12).fontColor(this.c('textBody')).width('100%')
                    .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(uiFormat(this.tr().fbMyCreatedAt, 'time', formatTime(record.createdAt)))
                    .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
                  if (record.updatedAt > 0) {
                    Text(uiFormat(this.tr().fbMyUpdatedAt, 'time', formatTime(record.updatedAt)))
                      .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
                  }
                  if (record.reply.length > 0) {
                    Text(this.tr().fbMyReplyLabel + record.reply)
                      .fontSize(12).fontColor(this.c('textPrimary')).width('100%')
                    if (record.repliedAt > 0) {
                      Text(uiFormat(this.tr().fbMyRepliedAt, 'time', formatTime(record.repliedAt)))
                        .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
                    }
                  }
                  Row({ space: 8 }) {
                    Button(this.queryingId === record.id ? this.tr().fbMyQuerying : this.tr().fbMyQuery)
                      .height(30).fontSize(11)
                      .backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
                      .enabled(this.queryingId.length === 0)
                      .onClick(() => { this.refreshOne(record); })
                    Button(this.tr().fbDelete)
                      .id('feedbackDelete_' + record.id)
                      .height(30).fontSize(11)
                      .backgroundColor(this.c('dangerSoft')).fontColor(this.c('danger'))
                      .accessibilityText(this.tr().fbDelete)
                      .enabled(this.queryingId.length === 0)
                      .onClick(() => { this.confirmDelete(record); })
                  }.width('100%')
                }
                .width('100%').padding(10)
                .backgroundColor(this.c('chip')).borderRadius(8)
                .margin({ bottom: 6 })
              }, (record: FeedbackRecord) => record.id + record.updatedAt + record.status)
            }
          }
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)
        }
        .width('100%').padding(16)
      }
      .backgroundColor(this.c('bg'))
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.c('bg'))
  }
}
