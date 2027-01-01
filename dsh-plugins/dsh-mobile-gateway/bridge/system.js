import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
const execFileAsync = promisify(execFile);
/**
 * Matches only the known DSH Host entry paths:
 *  - desktop: .../dsh-desktop-host/lib/index.js (inside app.asar or a resource dir)
 *  - CLI:    .../@deepseek-ai/dsh/lib/bin.js (or node_modules/dsh/lib/bin.js)
 */
export function isDshHostCommandLine(commandLine) {
    const normalized = commandLine.replace(/\\/g, '/').toLowerCase();
    if (/dsh-desktop-host\/lib\/index\.js(?=["'\s]|$)/.test(normalized))
        return true;
    if (/\/@deepseek-ai\/dsh\/lib\/bin\.js(?=["'\s]|$)/.test(normalized))
        return true;
    if (/\/node_modules\/dsh\/lib\/bin\.js(?=["'\s]|$)/.test(normalized))
        return true;
    return false;
}
function parseListeningPorts(value) {
    const list = Array.isArray(value) ? value : value === undefined || value === null ? [] : [value];
    const ports = [];
    for (const item of list) {
        const numeric = typeof item === 'number' ? item : typeof item === 'string' ? Number(item) : Number.NaN;
        if (Number.isInteger(numeric) && numeric > 0 && numeric <= 65535)
            ports.push(numeric);
    }
    return ports;
}
function parseProbeJson(stdout) {
    const trimmed = stdout.trim();
    if (trimmed === '')
        return null;
    try {
        const parsed = JSON.parse(trimmed);
        if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed))
            return null;
        const record = parsed;
        if (typeof record.exists !== 'boolean')
            return null;
        const commandLine = typeof record.commandLine === 'string' ? record.commandLine : null;
        return {
            exists: record.exists,
            commandLine,
            listeningPorts: parseListeningPorts(record.listeningPorts),
        };
    }
    catch {
        return null;
    }
}
function parseNetstatListeningPorts(stdout, pid) {
    const ports = [];
    for (const line of stdout.split(/\r?\n/)) {
        const fields = line.trim().split(/\s+/);
        if (fields.length < 5)
            continue;
        if ((fields[0] ?? '').toUpperCase() !== 'TCP')
            continue;
        if ((fields[3] ?? '').toUpperCase() !== 'LISTENING')
            continue;
        if (Number(fields[4]) !== pid)
            continue;
        const local = fields[1] ?? '';
        const colon = local.lastIndexOf(':');
        if (colon < 0)
            continue;
        const port = Number(local.slice(colon + 1));
        if (Number.isInteger(port) && port > 0 && port <= 65535)
            ports.push(port);
    }
    return ports;
}
function decodeWmicOutput(stdout) {
    if (stdout.length >= 2 && stdout[0] === 0xff && stdout[1] === 0xfe) {
        return stdout.subarray(2).toString('utf16le');
    }
    return stdout.toString('utf8');
}
async function probeWindowsWithWmic(pid) {
    try {
        const result = await execFileAsync('wmic.exe', ['process', 'where', `ProcessId=${String(pid)}`, 'get', 'CommandLine', '/value'], { timeout: 3000, maxBuffer: 256 * 1024, windowsHide: true, encoding: 'buffer' });
        const stdout = result.stdout;
        if (!Buffer.isBuffer(stdout))
            return null;
        const text = decodeWmicOutput(stdout);
        if (/No Instance\(s\) Available/i.test(text)) {
            return { exists: false, commandLine: null, listeningPorts: [] };
        }
        const line = text.split(/\r?\n/).find((candidate) => candidate.startsWith('CommandLine='));
        if (line === undefined) {
            // WMIC returns empty/whitespace output (exit 0) when the process does not exist.
            return { exists: false, commandLine: null, listeningPorts: [] };
        }
        const commandLine = line.slice('CommandLine='.length).trim();
        return {
            exists: true,
            commandLine: commandLine === '' ? null : commandLine,
            listeningPorts: [],
        };
    }
    catch {
        return null;
    }
}
async function probeWindowsWithPowerShell(pid) {
    // Windows PowerShell 5.1's Get-WmiObject is much faster than Get-CimInstance on this host.
    const script = [
        "$ErrorActionPreference='SilentlyContinue'",
        '[Console]::OutputEncoding=[System.Text.UTF8Encoding]::new($false)',
        `$p=Get-WmiObject Win32_Process -Filter "ProcessId = ${String(pid)}" -ErrorAction SilentlyContinue`,
        'if($null -eq $p){@{exists=$false;commandLine=$null}|ConvertTo-Json -Compress;exit 0}',
        '@{exists=$true;commandLine=[string]$p.CommandLine}|ConvertTo-Json -Compress',
    ].join('; ');
    try {
        const { stdout } = await execFileAsync('powershell.exe', ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', script], { timeout: 5000, maxBuffer: 256 * 1024, windowsHide: true, encoding: 'utf8' });
        return parseProbeJson(stdout);
    }
    catch {
        return null;
    }
}
async function probeWindows(pid) {
    // wmic is fast when present; PowerShell is the fallback for hosts where WMIC was removed.
    const processResult = (await probeWindowsWithWmic(pid)) ?? (await probeWindowsWithPowerShell(pid));
    if (processResult === null) {
        // lan-flap 根修（2027-01-01）：wmic 与 PowerShell 都失败（高负载下 spawn/超时）
        // 只说明探测手段本轮不可用，不能断言进程死亡。旧实现返回 exists:false，会被
        // discovery 判成 gateway_invalid 并首击拆除健康中继会话（本机 2027-01-01
        // 17:50/18:11/18:20 三次实测误拆均由此而来，Host PID 全程未变）。
        return { exists: true, commandLine: null, listeningPorts: [], probeFailed: true };
    }
    if (!processResult.exists)
        return processResult;
    let ports = [];
    try {
        const { stdout } = await execFileAsync('netstat.exe', ['-ano', '-p', 'tcp'], { timeout: 5000, maxBuffer: 1024 * 1024, windowsHide: true, encoding: 'utf8' });
        ports = parseNetstatListeningPorts(stdout, pid);
    }
    catch {
        // netstat 失败（超时/被杀）时端口面不可知：标记 probeFailed 交 discovery 按
        // probe_unavailable 容忍，而不是把端口误判为未监听（首击强断）。
        return { exists: true, commandLine: processResult.commandLine, listeningPorts: [], probeFailed: true };
    }
    return { exists: true, commandLine: processResult.commandLine, listeningPorts: ports };
}
async function probePosix(pid) {
    try {
        process.kill(pid, 0);
    }
    catch {
        return { exists: false, commandLine: null, listeningPorts: [] };
    }
    let commandLine = null;
    try {
        const { stdout } = await execFileAsync('ps', ['-p', String(pid), '-o', 'args='], { timeout: 3000, encoding: 'utf8' });
        commandLine = stdout.trim() || null;
    }
    catch {
        commandLine = null;
    }
    const ports = [];
    try {
        const { stdout } = await execFileAsync('ss', ['-ltnp'], { timeout: 3000, maxBuffer: 512 * 1024, encoding: 'utf8' });
        for (const line of stdout.split(/\r?\n/)) {
            if (!line.includes(`pid=${String(pid)},`))
                continue;
            const fields = line.trim().split(/\s+/);
            const local = fields[3];
            if (local === undefined)
                continue;
            const match = /:(\d+)$/.exec(local);
            if (match?.[1] !== undefined) {
                const port = Number(match[1]);
                if (Number.isInteger(port) && port > 0 && port <= 65535)
                    ports.push(port);
            }
        }
    }
    catch {
        // `ss` unavailable: fail closed (no listening ports).
    }
    return { exists: true, commandLine, listeningPorts: ports };
}
/** Real OS probe; Windows is the target platform, other platforms get a best-effort `ps`/`ss` probe. */
export class NativeSystemProbe {
    async probeProcess(pid) {
        if (!Number.isInteger(pid) || pid <= 0)
            return { exists: false, commandLine: null, listeningPorts: [] };
        return process.platform === 'win32' ? probeWindows(pid) : probePosix(pid);
    }
}
