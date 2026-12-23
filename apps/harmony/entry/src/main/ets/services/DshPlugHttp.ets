/**
 * HarmonyHttpTransport: @kit.NetworkKit HTTP adapter for DshPlugClient.
 *
 * Only HTTPS (or loopback http used by tests) is passed by DshPlugClient's base-URL policy.
 * Failures are thrown to the client, which converts them into silent network errors.
 */
import { http } from '@kit.NetworkKit';
import { HttpRequestSpec, HttpResult, HttpTransport } from './DshPlugClient';

function toArrayBuffer(bytes: Uint8Array): ArrayBuffer {
  const copy: Uint8Array = new Uint8Array(bytes.length);
  copy.set(bytes);
  return copy.buffer;
}

function headersToObject(headers: Map<string, string>): Record<string, string> {
  const out: Record<string, string> = {};
  headers.forEach((value: string, key: string) => {
    out[key] = value;
  });
  return out;
}

function readRetryAfter(header: Object): number {
  try {
    if (header === null || header === undefined) { return 0; }
    const map = header as Record<string, string>;
    const keys: string[] = Object.keys(map);
    for (let i: number = 0; i < keys.length; i++) {
      if (keys[i].toLowerCase() === 'retry-after') {
        const n: number = Number(map[keys[i]]);
        return (Number.isFinite(n) && n > 0) ? Math.ceil(n) : 0;
      }
    }
  } catch (e) {
    return 0;
  }
  return 0;
}

export class HarmonyHttpTransport implements HttpTransport {
  async send(spec: HttpRequestSpec): Promise<HttpResult> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: spec.method === 'GET' ? http.RequestMethod.GET : http.RequestMethod.POST,
        header: headersToObject(spec.headers),
        usingCache: false,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: spec.timeoutMs
      };
      if (spec.body !== undefined) {
        options.extraData = toArrayBuffer(spec.body);
      }
      const response: http.HttpResponse = await request.request(spec.url, options);
      const status: number = response.responseCode as number;
      const text: string = typeof response.result === 'string' ? response.result as string : '';
      return { status: status, text: text, retryAfterSec: readRetryAfter(response.header) };
    } finally {
      try { request.destroy(); } catch (e) {
        // ignore cleanup failure
      }
    }
  }
}
