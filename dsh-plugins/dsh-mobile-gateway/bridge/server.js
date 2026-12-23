import { Bridge } from './bridge.js';
import { loadBridgeConfig } from './config.js';
function configPathFromArgs(argv) {
    for (let index = 0; index < argv.length; index += 1) {
        const arg = argv[index];
        if (arg === '--config')
            return argv[index + 1];
        if (arg?.startsWith('--config='))
            return arg.slice('--config='.length);
    }
    return undefined;
}
async function main() {
    const configPath = configPathFromArgs(process.argv.slice(2));
    const config = loadBridgeConfig(configPath);
    const bridge = new Bridge(config);
    const managed = typeof process.send === 'function' || process.channel !== undefined;
    let keepAlive;
    let closing = false;
    const shutdown = (signal) => {
        if (closing)
            return;
        closing = true;
        process.stdout.write(`${JSON.stringify({ event: 'shutdown', signal })}\n`);
        if (keepAlive !== undefined)
            clearInterval(keepAlive);
        void bridge.stop().then(() => process.exit(0), () => process.exit(1));
    };
    // Managed-parent mode: when spawned with an IPC channel, exit cleanly on an
    // IPC 'shutdown' message or when the parent's channel disconnects. This
    // prevents orphan bridges if the DSH Host exits or is killed.
    if (managed) {
        process.on('message', (message) => {
            if (typeof message === 'object' && message !== null
                && message.type === 'shutdown') {
                shutdown('ipc_shutdown');
            }
        });
        process.on('disconnect', () => shutdown('parent_disconnect'));
    }
    await bridge.start();
    process.stdout.write(`${JSON.stringify({ event: 'started', profileId: config.profileId })}\n`);
    if (managed) {
        process.stdout.write(`${JSON.stringify({ event: 'parent_managed', result: 'ok' })}\n`);
    }
    keepAlive = setInterval(() => undefined, 1 << 30);
    process.on('SIGINT', () => shutdown('SIGINT'));
    process.on('SIGTERM', () => shutdown('SIGTERM'));
}
main().catch((error) => {
    const name = error instanceof Error ? error.name : 'Error';
    process.stderr.write(`${JSON.stringify({ event: 'start_failed', error: name })}\n`);
    process.exit(1);
});
