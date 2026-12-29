import type { BridgeQueueConfig } from './config.js';
export interface QueuedFrame {
    readonly raw: Buffer;
    readonly enqueuedAt: number;
    readonly pairingId?: string;
    readonly routeId?: string;
}
/** Bounded in-memory FIFO: 256 frames / maxFrameBytes (16 MiB default) / 10 s; never written to disk. */
export declare class BoundedFrameQueue {
    private readonly items;
    private bytes;
    private readonly config;
    private readonly now;
    constructor(config: BridgeQueueConfig, now?: () => number);
    get size(): number;
    get byteLength(): number;
    private expired;
    prune(now?: number): number;
    enqueue(raw: Buffer, meta?: {
        readonly pairingId?: string;
        readonly routeId?: string;
    }, now?: number): boolean;
    dequeue(now?: number): QueuedFrame | undefined;
    /** Put a failed frame back at the head if it is still within its TTL and limits. */
    requeueFront(item: QueuedFrame, now?: number): boolean;
    clear(): void;
}
