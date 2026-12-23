import { loadRelayConfig } from './config.js';
import { Relay } from './relay.js';

function configPathFromArgs(argv: readonly string[]): string | undefined {
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === '--config') return argv[index + 1];
    if (arg?.startsWith('--config=')) return arg.slice('--config='.length);
  }
  return undefined;
}

async function main(): Promise<void> {
  const configPath = configPathFromArgs(process.argv.slice(2));
  const config = loadRelayConfig(configPath);
  const relay = new Relay(config);
  const address = await relay.start();
  process.stdout.write(`${JSON.stringify({ event: 'listening', host: address.host, port: address.port })}\n`);
  let closing = false;
  const shutdown = (signal: string): void => {
    if (closing) return;
    closing = true;
    process.stdout.write(`${JSON.stringify({ event: 'shutdown', signal })}\n`);
    void relay.stop().then(() => process.exit(0), () => process.exit(1));
  };
  process.on('SIGINT', () => shutdown('SIGINT'));
  process.on('SIGTERM', () => shutdown('SIGTERM'));
}

main().catch((error: unknown) => {
  const name = error instanceof Error ? error.name : 'Error';
  process.stderr.write(`${JSON.stringify({ event: 'start_failed', error: name })}\n`);
  process.exit(1);
});
