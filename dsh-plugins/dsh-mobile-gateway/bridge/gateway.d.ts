import type { GatewayTransportError } from './session-errors.js';
import { type GatewayCommand } from './types.js';
export type GatewayFailureReason = 'unauthorized' | 'unavailable' | 'http_error' | 'network_error' | 'invalid_response';
export interface CommandsResult {
    readonly ok: boolean;
    readonly commands: readonly GatewayCommand[];
    readonly status?: number;
    readonly reason?: GatewayFailureReason;
}
export interface AckResult {
    readonly ok: boolean;
    readonly acked: readonly number[];
    readonly unknown: readonly number[];
    readonly status?: number;
    readonly reason?: GatewayFailureReason;
}
export interface TransportResult {
    readonly ok: boolean;
    readonly frames: readonly string[];
    readonly errors: number;
    /** Validated gateway error entries for this single-frame transport call (never logged raw). */
    readonly errorDetails: readonly GatewayTransportError[];
    readonly status?: number;
    readonly reason?: GatewayFailureReason;
}
export interface GatewayClientOptions {
    readonly port: number;
    readonly bridgeToken: string;
    readonly httpTimeoutMs: number;
    readonly transportTimeoutMs: number;
    readonly maxFrameBytes: number;
}
/** Length-bounded loopback client for the gateway's transport/control routes. */
export declare class GatewayHttpClient {
    private readonly options;
    constructor(options: GatewayClientOptions);
    private authHeaders;
    fetchCommands(): Promise<CommandsResult>;
    ack(seqs: readonly number[]): Promise<AckResult>;
    /**
     * Submit one outer frame in the gateway's documented JSON array wrapper.
     * The frame string inside `frames[0]` is exactly what the relay delivered;
     * the gateway returns outer response frames (objects or strings) to send back.
     */
    transport(raw: Buffer, meta?: {
        readonly connectionId?: string;
    }): Promise<TransportResult>;
}
