import { type DiscoveryResult, type InstanceFile, type SystemProbe } from './types.js';
export interface InstanceFileRead {
    readonly ok: true;
    readonly raw: Buffer;
    readonly instance: InstanceFile;
}
export interface InstanceFileError {
    readonly ok: false;
    readonly reason: 'instance_file_missing' | 'instance_file_invalid';
}
export declare function readInstanceFile(filePath: string): InstanceFileRead | InstanceFileError;
export interface DiscoverOptions {
    readonly instanceFile: string;
    readonly profileId: string;
    readonly probe: SystemProbe;
    readonly httpTimeoutMs: number;
}
/**
 * Four-way validation: PID exists, that PID listens on the instance-file port,
 * its command line is a DSH Host entry, and authenticated health reports the
 * same instanceId. The file is untrusted input; nothing is guessed or scanned.
 */
export declare function discoverGateway(options: DiscoverOptions): Promise<DiscoveryResult>;
