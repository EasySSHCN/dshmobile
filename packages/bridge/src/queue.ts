import type { BridgeQueueConfig } from './config.js';

export interface QueuedFrame {
  readonly raw: Buffer;
  readonly enqueuedAt: number;
  readonly pairingId?: string;
  readonly routeId?: string;
}

/** Bounded in-memory FIFO: 256 frames / maxFrameBytes (16 MiB default) / 10 s; never written to disk. */
export class BoundedFrameQueue {
  private readonly items: QueuedFrame[] = [];
  private bytes = 0;
  private readonly config: BridgeQueueConfig;
  private readonly now: () => number;

  constructor(config: BridgeQueueConfig, now: () => number = Date.now) {
    this.config = config;
    this.now = now;
  }

  get size(): number {
    return this.items.length;
  }

  get byteLength(): number {
    return this.bytes;
  }

  private expired(item: QueuedFrame, now: number): boolean {
    return now - item.enqueuedAt >= this.config.ttlMs;
  }

  prune(now = this.now()): number {
    let dropped = 0;
    while (this.items.length > 0) {
      const first = this.items[0];
      if (first === undefined || !this.expired(first, now)) break;
      this.items.shift();
      this.bytes -= first.raw.length;
      dropped += 1;
    }
    return dropped;
  }

  enqueue(raw: Buffer, meta: { readonly pairingId?: string; readonly routeId?: string } = {}, now = this.now()): boolean {
    this.prune(now);
    if (raw.length > this.config.maxBytes) return false;
    if (this.items.length >= this.config.maxFrames) return false;
    if (this.bytes + raw.length > this.config.maxBytes) return false;
    this.items.push({ raw, enqueuedAt: now, ...meta });
    this.bytes += raw.length;
    return true;
  }

  dequeue(now = this.now()): QueuedFrame | undefined {
    this.prune(now);
    const item = this.items.shift();
    if (item === undefined) return undefined;
    this.bytes -= item.raw.length;
    return item;
  }

  /** Put a failed frame back at the head if it is still within its TTL and limits. */
  requeueFront(item: QueuedFrame, now = this.now()): boolean {
    if (this.expired(item, now)) return false;
    if (this.items.length >= this.config.maxFrames) return false;
    if (this.bytes + item.raw.length > this.config.maxBytes) return false;
    this.items.unshift(item);
    this.bytes += item.raw.length;
    return true;
  }

  clear(): void {
    this.items.length = 0;
    this.bytes = 0;
  }
}
