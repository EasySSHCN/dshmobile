/**
 * NotificationSound：0.2.4 需求②「新消息提示音」的短音播放（unread-badge-impl）。
 * - 数据层事件驱动：由 AppStore.applyItems（新消息入库统一入口）在“确有新 assistant
 *   回复”时调用，不依赖任何 UI 渲染（与保活绿点同口径）；
 * - 资源：rawfile/new_message.wav（r15 起为双音「叮铃」C6→E6 钟声，620ms 44.1kHz/16bit 单声道 WAV，峰值 16383≈-6dBFS）；
 * - 播放器用完即释放（AVPlayer state=released），连续多消息不堆积实例；
 * - 息屏/后台行为如实标注：不申请长时任务（背景音频类长时任务），APP 在后台/息屏时
 *   系统可能不发声 —— 本类不做任何伪装，能播就播、不能播静默失败（diagRecord 留证）。
 *
 * 2026-12-23 sound-fix（需求方 实测“有 sound_trigger 日志但从来没听到”根因修复）：
 *   AVPlayer 状态机要求 fdSrc 只能在 idle 态设置（SDK 注释原文），设置后才会进入 initialized。
 *   旧实现在 stateChange('initialized') 回调里才赋 fdSrc —— 该事件永远不会发生，播放器
 *   死锁在 idle；且 `playing` 标志首调后永远为 true，后续调用全部短路。
 *   现在：注册完监听后立即在 idle 态赋 fdSrc（触发 idle→initialized），
 *   stateChange 里 initialized→prepare()、prepared→setVolume(1.0)+play()、completed/error→release()。
 *   同时补常开生命周期锚点（sound_state / sound_start / sound_done / sound_error code）便于真机判据。
 */
import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { diagRecord, lifecycleLog } from '../services/DiagLog';
import { soundStepForState, SOUND_ASSET_NAME, SOUND_VOLUME } from '../model/SoundPlaybackLogic';

export class NotificationSound {
  private static playing: boolean = false;

  /** 播放一次短提示音；任何失败静默吞掉并留 diag（声音永远不能打断主流程）。调用方 fire-and-forget。 */
  static async play(context: common.Context): Promise<void> {
    if (NotificationSound.playing) { return; }
    NotificationSound.playing = true;
    let fdAcquired: boolean = false;
    let avPlayer: media.AVPlayer | undefined = undefined;
    try {
      const rawFd = await context.resourceManager.getRawFd(SOUND_ASSET_NAME);
      fdAcquired = true;
      avPlayer = await media.createAVPlayer();
      const player: media.AVPlayer = avPlayer;
      let finished: boolean = false;

      const closeFd = (): void => {
        if (!fdAcquired) { return; }
        fdAcquired = false;
        try {
          context.resourceManager.closeRawFd(SOUND_ASSET_NAME).catch(() => {});
        } catch (e) {
          // rawFd 关闭失败不追究
        }
      };

      const finish = (why: string): void => {
        if (finished) { return; }
        finished = true;
        try {
          // 先 release 播放器，再关 rawFd（避免释放过程中描述符被提前关闭）
          player.release().then(() => {
            closeFd();
          }).catch(() => {
            closeFd();
          });
        } catch (e) {
          closeFd();
        }
        NotificationSound.playing = false;
        lifecycleLog('sound_done', why);
        diagRecord('sound', 'done_' + why, 0, 0);
      };

      player.on('stateChange', (state: string) => {
        lifecycleLog('sound_state', state);
        const step: string = soundStepForState(state);
        if (step === 'prepare') {
          try {
            // initialized 态才能设置音频渲染场景（第一次 prepare 之前生效）：走通知流而非默认媒体流
            const rendererInfo: audio.AudioRendererInfo = {
              usage: audio.StreamUsage.STREAM_USAGE_NOTIFICATION,
              rendererFlags: 0
            };
            player.audioRendererInfo = rendererInfo;
            player.prepare().catch((err: BusinessError) => {
              lifecycleLog('sound_error', 'prepare code=' + String(err.code));
              finish('prepare_failed');
            });
          } catch (e) {
            lifecycleLog('sound_error', 'prepare_exception');
            finish('prepare_failed');
          }
        } else if (step === 'play') {
          try {
            // prepared 态可设相对音量（0.0~1.0）；显式设 1.0，排除默认音量异常
            player.setVolume(SOUND_VOLUME);
            lifecycleLog('sound_start', 'volume=' + String(SOUND_VOLUME));
            player.play().catch((err: BusinessError) => {
              lifecycleLog('sound_error', 'play code=' + String(err.code));
              finish('play_failed');
            });
          } catch (e) {
            lifecycleLog('sound_error', 'play_exception');
            finish('play_failed');
          }
        } else if (step === 'release') {
          finish(state);
        }
      });
      player.on('error', (err: BusinessError) => {
        lifecycleLog('sound_error', 'event code=' + String(err.code));
        finish('error_event');
      });
      // 关键修复（2026-12-23）：注册监听后立即在 idle 态赋 fdSrc，触发 idle→initialized；
      // 绝不能在 stateChange('initialized') 回调里才赋（那样永远到不了 initialized）。
      player.fdSrc = { fd: rawFd.fd, offset: rawFd.offset, length: rawFd.length };
    } catch (e) {
      NotificationSound.playing = false;
      lifecycleLog('sound_error', 'start');
      diagRecord('sound', 'play_failed', 0, 0);
      if (avPlayer !== undefined) {
        try {
          avPlayer.release().catch(() => {});
        } catch (e2) {
          // 释放失败不追究
        }
      }
      if (fdAcquired) {
        try {
          context.resourceManager.closeRawFd(SOUND_ASSET_NAME).catch(() => {});
        } catch (e2) {
          // rawFd 关闭失败不追究
        }
      }
    }
  }
}
