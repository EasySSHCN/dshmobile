import type { ProcessProbeResult, SystemProbe } from './types.js';
/**
 * Matches only the known DSH Host entry paths:
 *  - desktop: .../dsh-desktop-host/lib/index.js (inside app.asar or a resource dir)
 *  - CLI:    .../@deepseek-ai/dsh/lib/bin.js (or node_modules/dsh/lib/bin.js)
 */
export declare function isDshHostCommandLine(commandLine: string): boolean;
/** Real OS probe; Windows is the target platform, other platforms get a best-effort `ps`/`ss` probe. */
export declare class NativeSystemProbe implements SystemProbe {
    probeProcess(pid: number): Promise<ProcessProbeResult>;
}
