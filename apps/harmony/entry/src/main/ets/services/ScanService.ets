/**
 * ScanService：HarmonyOS ScanKit 默认扫码 UI 封装（需求 B）。
 *
 * 权限结论（本机 HarmonyOS SDK 声明 @hms.core.scan.scanBarcode.d.ts:14-15）：
 * 默认 UI 的系统级相机权限已预授权，扫码时无需再申请 CAMERA；module.json5 保持仅 INTERNET + MICROPHONE。
 * 若改用自定义扫码 UI 才需要 ohos.permission.CAMERA；本实现不采用。
 *
 * 结果：返回 ScanResult.originalValue 的原始文本（不 trim、不重新序列化），由调用方写剪贴板/校验/填框。
 * 取消（1000500002）与错误映射为 ScanFailureInfo；不把原始内容写日志。
 */
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { ScanFailureInfo, scanFailureInfo } from '../model/PairingScanLogic';
import { activeUiTexts } from '../model/UiTexts';

export interface ScanOutcome {
  ok: boolean;
  cancelled: boolean;
  /** ScanResult.originalValue 原文（ok=true 时有效）。 */
  text: string;
  code: number;
  message: string;
}

export class ScanService {
  /** 拉起 ScanKit 默认扫码 UI（仅二维码，单码模式，允许相册）。必须在页面/组件生命周期内调用。 */
  static async scanQr(context: common.Context): Promise<ScanOutcome> {
    try {
      const result: scanBarcode.ScanResult = await scanBarcode.startScanForResult(context, {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: false,
        enableAlbum: true
      });
      if (result === undefined || result === null || typeof result.originalValue !== 'string') {
        return {
          ok: false, cancelled: false, text: '', code: 0,
          message: activeUiTexts().pairScanEmpty
        };
      }
      return { ok: true, cancelled: false, text: result.originalValue, code: 0, message: '' };
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      const code: number = (err !== undefined && err !== null && typeof err.code === 'number') ? err.code : 0;
      const fail: ScanFailureInfo = scanFailureInfo(code, '');
      return { ok: false, cancelled: fail.cancelled, text: '', code: code, message: fail.message };
    }
  }
}
