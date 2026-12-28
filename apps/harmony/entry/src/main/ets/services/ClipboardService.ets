/**
 * ClipboardService：系统剪贴板封装（需求 B）。
 *
 * 权限结论（本机 SDK @ohos.pasteboard.d.ts）：
 *  - 写：getSystemPasteboard().setData(...) 无权限注解 → 扫码成功后直接写入完整原始 JSON；
 *  - 读：getData() 标注 @permission ohos.permission.READ_PASTEBOARD（受限权限）→ 不申请；
 *    仅由 PairPage 的 PasteButton 安全控件用户手势触发（系统临时授权）后调用 readText()；
 *  - 清空：clearData() 无权限注解，由用户主动点击“清空剪贴板”触发，不自动清用户剪贴板。
 * 剪贴板内容（v1 offer / v2 code+邀请）属一次性配对秘密：不写日志，配对完成后提示用户清除。
 */
import { pasteboard } from '@kit.BasicServicesKit';

export class ClipboardService {
  /** 原样写入纯文本（不修改/不重新序列化）。成功 true；失败 false（调用方不阻断后续流程）。 */
  static async writeText(text: string): Promise<boolean> {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      await pasteboard.getSystemPasteboard().setData(data);
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 读取剪贴板主文本：仅允许在 PasteButton 授权成功（用户手势）后调用；失败返回 ''。 */
  static async readText(): Promise<string> {
    try {
      const data: pasteboard.PasteData = await pasteboard.getSystemPasteboard().getData();
      if (data === undefined || data === null) { return ''; }
      const text: string = data.getPrimaryText();
      return typeof text === 'string' ? text : '';
    } catch (e) {
      return '';
    }
  }

  /** 用户主动清空系统剪贴板；失败返回 false。 */
  static async clear(): Promise<boolean> {
    try {
      await pasteboard.getSystemPasteboard().clearData();
      return true;
    } catch (e) {
      return false;
    }
  }
}
