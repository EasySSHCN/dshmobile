import type { IncomingHttpHeaders } from 'node:http';
export interface LoopbackHttpOptions {
    readonly port: number;
    readonly path: string;
    readonly method: 'GET' | 'POST';
    readonly headers?: Readonly<Record<string, string>>;
    readonly body?: Buffer;
    readonly timeoutMs: number;
    readonly maxResponseBytes: number;
}
export interface LoopbackHttpResponse {
    readonly status: number;
    readonly headers: IncomingHttpHeaders;
    readonly body: Buffer;
}
/** Strict loopback HTTP client: no redirects, no proxies, bounded response, no connection reuse. */
export declare function loopbackHttpRequest(options: LoopbackHttpOptions): Promise<LoopbackHttpResponse>;
