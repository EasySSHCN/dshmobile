/**
 * OtaService：Harmony 侧 OTA 平台适配（网络 GET / CryptoArchitectureKit Ed25519 验签 / 打开官网）。
 *
 * 依据与结论：
 *  - 网络：@kit.NetworkKit http，仅 https；显式 usingCache:false + 请求头 Cache-Control: no-cache，
 *    不复用旧缓存伪装“最新”；HTTP 非 200/404 → HTTP_ERROR/HTTP_NOT_FOUND；超时/断线 → TIMEOUT/NETWORK_ERROR。
 *  - Ed25519：SDK API 26 @ohos.security.cryptoFramework.d.ts 明确 createVerify/createSign 支持 Ed25519（API 11+），
 *    AsyKeyGenerator('Ed25519').convertKey({data: SPKI DER}, null) 导入 publicKeySpkiDerBase64（44B），
 *    createVerify('Ed25519') init/update/verify(null, sig) 验证 manifest 原始字节。优先原生，不引入纯 JS 验签。
 *  - 打开官网：UIAbilityContext.openLink(url, { appLinkingOnly:false })，失败回退
 *    startAbility({action:'ohos.want.action.viewData', entities:['entity.system.browsable'], uri})；
 *    不申请新权限、不下载/落盘安装包、不调用任何 updateManager 能力。
 */
import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { huks } from '@kit.UniversalKeystoreKit';
import { common, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { OtaPublicKeyDoc, otaSpkiDerBase64FromRaw, OTA_SIGNATURE_BYTES } from '../ota/OtaCrypto';
import { OtaVerifyPort } from '../ota/OtaChecker';
import { uiTexts } from '../model/UiTexts';
import {
  OtaCryptoFallbackPort, OtaCryptoPrimaryPort, OtaCryptoStepResult, OtaVerifyDiagnostics,
  runOtaVerifyWithFallback, otaVerifyDiagText
} from '../ota/OtaVerifyFallback';
import {
  OTA_MANIFEST_URL,
  OTA_MANIFEST_SIG_URL,
  OTA_OFFICIAL_DOWNLOAD_PAGE_URL,
  OtaCheckResult,
  otaFailure,
  otaHttpFailureFromStatus
} from '../ota/OtaRules';
import { base64Decode, utf8Decode, utf8Encode } from '../model/Protocol';
import { diagRecord } from './DiagLog';

export interface OtaEndpoints {
  manifestUrl: string;
  sigUrl: string;
  downloadPageUrl: string;
}

export function defaultOtaEndpoints(): OtaEndpoints {
  return {
    manifestUrl: OTA_MANIFEST_URL,
    sigUrl: OTA_MANIFEST_SIG_URL,
    downloadPageUrl: OTA_OFFICIAL_DOWNLOAD_PAGE_URL
  };
}

export interface OtaFetchResult {
  ok: boolean;
  status: number;
  bytes: Uint8Array;
  failure?: OtaCheckResult;
}

export interface OtaManifestFetchResult {
  ok: boolean;
  manifestBytes: Uint8Array;
  signatureText: string;
  failure?: OtaCheckResult;
}

interface OtaHttpHeader {
  'Cache-Control': string;
}

/** HUKS raw 32B 回退验签的临时密钥别名（导入后即删，不落持久用途）。 */
const OTA_HUKS_FALLBACK_ALIAS: string = 'dshmobile_ota_verify_fallback';

/** 主路径：cryptoFramework 44B SPKI convertKey + Ed25519 verify（P0 根因报告 §4 断点候选 1）。 */
class PrimaryCryptoVerifier implements OtaCryptoPrimaryPort {
  async verifyPrimary(manifestBytes: Uint8Array, signature: Uint8Array, spkiDer: Uint8Array,
    rawKey: Uint8Array): Promise<OtaCryptoStepResult> {
    try {
      const generator: cryptoFramework.AsyKeyGenerator = cryptoFramework.createAsyKeyGenerator('Ed25519');
      let keyPair: cryptoFramework.KeyPair;
      try {
        keyPair = await generator.convertKey({ data: spkiDer }, null);
      } catch (e) {
        return { ok: false, stage: 'convert_key', retCode: OtaService.businessErrorCode(e) };
      }
      let verifier: cryptoFramework.Verify;
      try {
        verifier = cryptoFramework.createVerify('Ed25519');
        await verifier.init(keyPair.pubKey);
      } catch (e) {
        return { ok: false, stage: 'init', retCode: OtaService.businessErrorCode(e) };
      }
      try {
        await verifier.update({ data: manifestBytes });
      } catch (e) {
        return { ok: false, stage: 'update', retCode: OtaService.businessErrorCode(e) };
      }
      try {
        const ok: boolean = await verifier.verify(null, { data: signature });
        return { ok: ok === true, stage: 'verify', retCode: ok === true ? '' : 'verify_false' };
      } catch (e) {
        return { ok: false, stage: 'verify', retCode: OtaService.businessErrorCode(e) };
      }
    } catch (e) {
      return { ok: false, stage: 'primary_uncaught', retCode: OtaService.businessErrorCode(e) };
    }
  }
}

/**
 * 回退：HUKS raw 32B 公钥导入 + 三阶段 Ed25519 verify（对照窗-02 实证：Curve25519 系
 * 拒 44B SPKI 须 raw 32B，HUKS ret=-19）。密钥导入后即删（finally deleteKeyItem）。
 */
class HuksFallbackVerifier implements OtaCryptoFallbackPort {
  async verifyFallback(manifestBytes: Uint8Array, signature: Uint8Array,
    rawKey: Uint8Array): Promise<OtaCryptoStepResult> {
    try {
      const importProps: huks.HuksParam[] = [
        { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ED25519 },
        { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_CURVE25519_KEY_SIZE_256 },
        { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_VERIFY },
        { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_NONE },
        { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE }
      ];
      try {
        await huks.importKeyItem(OTA_HUKS_FALLBACK_ALIAS,
          { properties: importProps, inData: rawKey });
      } catch (e) {
        return { ok: false, stage: 'huks_import', retCode: OtaService.businessErrorCode(e) };
      }
      try {
        const verifyProps: huks.HuksParam[] = [
          { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ED25519 },
          { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_VERIFY },
          { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_NONE },
          { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE }
        ];
        const session: huks.HuksSessionHandle =
          await huks.initSession(OTA_HUKS_FALLBACK_ALIAS, { properties: verifyProps, inData: new Uint8Array(0) });
        await huks.updateSession(session.handle, { properties: verifyProps, inData: manifestBytes });
        await huks.finishSession(session.handle, { properties: [], inData: signature });
        return { ok: true, stage: 'huks_finish', retCode: '0' };
      } catch (e) {
        return { ok: false, stage: 'huks_verify', retCode: OtaService.businessErrorCode(e) };
      }
    } catch (e) {
      return { ok: false, stage: 'fallback_uncaught', retCode: OtaService.businessErrorCode(e) };
    } finally {
      try { await huks.deleteKeyItem(OTA_HUKS_FALLBACK_ALIAS, { properties: [] }); } catch (e2) { /* 回退清理失败不影响结论 */ }
    }
  }
}

/**
 * 原生 Ed25519 验签（CryptoArchitectureKit 主路径 + HUKS raw 32B 确定性回退）：
 *  - 主路径 44B SPKI convertKey 失败或 verify false 时回退 HUKS raw 32B 导入再验；
 *    两路径任一 verify=true 即通过（P0 根因报告 §6 修复方案）。
 *  - 每阶段结果进 diag（DshMobileDiag：ota.verify.primary_ok/fallback_ok/both_fail + 失败环与 ret 码）
 *    与 lastVerifyDiagnostics 返回结构，不再静默吞异常；保守总语义不变（失败仍判 false）。
 */
export class HarmonyOtaVerifier implements OtaVerifyPort {
  private readonly primaryPort: OtaCryptoPrimaryPort = new PrimaryCryptoVerifier();
  private readonly fallbackPort: OtaCryptoFallbackPort = new HuksFallbackVerifier();
  /** 最近一次 verify 的阶段级诊断（不携带密钥/签名内容）。 */
  lastVerifyDiagnostics: OtaVerifyDiagnostics | undefined = undefined;

  async verify(manifestBytes: Uint8Array, signature: Uint8Array, publicKey: OtaPublicKeyDoc): Promise<boolean> {
    if (signature.length !== OTA_SIGNATURE_BYTES) {
      this.lastVerifyDiagnostics = {
        ok: false, path: 'both_fail',
        primary: { ok: false, stage: 'sig_length', retCode: String(signature.length) },
        fallback: { ok: false, stage: 'sig_length', retCode: String(signature.length) }
      };
      diagRecord('ota.verify.both_fail', 'sig_length_invalid(' + signature.length + ')', 0, 0);
      return false;
    }
    let spkiDer: Uint8Array;
    let rawKey: Uint8Array;
    try {
      spkiDer = base64Decode(otaSpkiDerBase64FromRaw(publicKey.publicKey), false);
      rawKey = base64Decode(publicKey.publicKey, false);
    } catch (e) {
      this.lastVerifyDiagnostics = {
        ok: false, path: 'both_fail',
        primary: { ok: false, stage: 'spki_decode', retCode: '' },
        fallback: { ok: false, stage: 'spki_decode', retCode: '' }
      };
      diagRecord('ota.verify.both_fail', 'spki_decode_fail', 0, 0);
      return false;
    }
    const startedAt: number = Date.now();
    const diag: OtaVerifyDiagnostics =
      await runOtaVerifyWithFallback(manifestBytes, signature, spkiDer, rawKey, this.primaryPort, this.fallbackPort);
    this.lastVerifyDiagnostics = diag;
    const durationMs: number = Date.now() - startedAt;
    if (diag.path === 'primary_ok') {
      diagRecord('ota.verify.primary_ok', 'primary:ok', manifestBytes.length, durationMs);
    } else {
      diagRecord('ota.verify.' + diag.path, otaVerifyDiagText(diag), manifestBytes.length, durationMs);
    }
    return diag.ok === true;
  }
}

export class OtaService {
  /** 提取 BusinessError.code 为安全诊断文本（不含密钥/签名内容）。 */
  static businessErrorCode(e: Object | undefined): string {
    if (e === undefined || e === null) { return ''; }
    const be: BusinessError = e as BusinessError;
    if (be !== null && be !== undefined && typeof be.code === 'number') { return String(be.code); }
    if (be !== null && be !== undefined && typeof be.message === 'string') { return 'msg'; }
    return '';
  }

  private static isHttpsUrl(url: string): boolean {
    return typeof url === 'string' && url.startsWith('https://');
  }

  private static errorIsTimeout(e: Object): boolean {
    const be: BusinessError = e as BusinessError;
    if (be !== null && be !== undefined && typeof be.message === 'string') {
      const m: string = be.message.toLowerCase();
      if (m.indexOf('timeout') >= 0 || m.indexOf(uiTexts('zh-Hans').msgStateTimeout) >= 0) { return true; }
    }
    return false;
  }

  /** GET 单个 URL，返回原始字节；非 200 映射 HTTP_NOT_FOUND/HTTP_ERROR；异常映射 TIMEOUT/NETWORK_ERROR。 */
  async fetchBytes(url: string, readTimeoutMs: number): Promise<OtaFetchResult> {
    if (!OtaService.isHttpsUrl(url)) {
      return { ok: false, status: 0, bytes: new Uint8Array(0), failure: otaFailure('NETWORK_ERROR') };
    }
    const header: OtaHttpHeader = { 'Cache-Control': 'no-cache' };
    const request: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: header,
        usingCache: false,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: readTimeoutMs
      };
      const response: http.HttpResponse = await request.request(url, options);
      const status: number = response.responseCode as number;
      if (status !== 200) {
        return {
          ok: false,
          status: status,
          bytes: new Uint8Array(0),
          failure: otaHttpFailureFromStatus(status)
        };
      }
      if (response.result instanceof ArrayBuffer) {
        return { ok: true, status: status, bytes: new Uint8Array(response.result as ArrayBuffer) };
      }
      if (typeof response.result === 'string') {
        return { ok: true, status: status, bytes: utf8Encode(response.result as string) };
      }
      return { ok: false, status: status, bytes: new Uint8Array(0), failure: otaFailure('NETWORK_ERROR') };
    } catch (e) {
      const errObj: Object = e as Object;
      const reason: string = OtaService.errorIsTimeout(errObj) ? 'TIMEOUT' : 'NETWORK_ERROR';
      return { ok: false, status: 0, bytes: new Uint8Array(0), failure: otaFailure(reason) };
    } finally {
      try { request.destroy(); } catch (e2) { /* ignore */ }
    }
  }

  /** 依次获取 manifest.json 原始字节与 manifest.json.sig（严格按字节读取，不重排 JSON）。 */
  async fetchManifestAndSig(endpoints: OtaEndpoints, readTimeoutMs: number): Promise<OtaManifestFetchResult> {
    const empty: Uint8Array = new Uint8Array(0);
    if (!OtaService.isHttpsUrl(endpoints.manifestUrl) || !OtaService.isHttpsUrl(endpoints.sigUrl)) {
      return {
        ok: false, manifestBytes: empty, signatureText: '',
        failure: otaFailure('NETWORK_ERROR')
      };
    }
    const manifestRes: OtaFetchResult = await this.fetchBytes(endpoints.manifestUrl, readTimeoutMs);
    if (!manifestRes.ok) {
      return {
        ok: false, manifestBytes: empty, signatureText: '',
        failure: manifestRes.failure !== undefined ? manifestRes.failure : otaFailure('NETWORK_ERROR')
      };
    }
    const sigRes: OtaFetchResult = await this.fetchBytes(endpoints.sigUrl, readTimeoutMs);
    if (!sigRes.ok) {
      return {
        ok: false, manifestBytes: manifestRes.bytes, signatureText: '',
        failure: sigRes.failure !== undefined ? sigRes.failure : otaFailure('NETWORK_ERROR')
      };
    }
    let sigText: string;
    try {
      sigText = utf8Decode(sigRes.bytes);
    } catch (e) {
      return {
        ok: false, manifestBytes: manifestRes.bytes, signatureText: '',
        failure: otaFailure('SIGNATURE_ENCODING_INVALID')
      };
    }
    return { ok: true, manifestBytes: manifestRes.bytes, signatureText: sigText };
  }

  /**
   * 打开官网下载页（系统浏览器/应用链接）。仅允许 https；openLink 失败回退 startAbility(viewData+browsable)。
   * 不下载、不落盘、不调用安装器/updateManager。当前官网下载页可能 404（占位），返回 true 只表示已发起打开请求。
   */
  async openOfficialDownloadPage(context: common.UIAbilityContext, url: string): Promise<boolean> {
    if (!OtaService.isHttpsUrl(url)) { return false; }
    try {
      await context.openLink(url, { appLinkingOnly: false });
      return true;
    } catch (e) {
      try {
        const want: Want = {
          action: 'ohos.want.action.viewData',
          entities: ['entity.system.browsable'],
          uri: url
        };
        await context.startAbility(want);
        return true;
      } catch (e2) {
        return false;
      }
    }
  }
}
