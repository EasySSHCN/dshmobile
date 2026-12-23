// Tiny zero-dependency CLI argument parser.

export function parseArgs(argv) {
  const options = {};
  const positionals = [];
  const camel = (s) => s.replace(/-([a-z0-9])/g, (_, c) => c.toUpperCase());
  for (let i = 0; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--') {
      positionals.push(...argv.slice(i + 1));
      break;
    }
    if (token.startsWith('--')) {
      const body = token.slice(2);
      const eq = body.indexOf('=');
      if (eq >= 0) {
        const key = camel(body.slice(0, eq));
        options[key] = body.slice(eq + 1);
      } else {
        const key = camel(body);
        const next = argv[i + 1];
        if (next !== undefined && !next.startsWith('--')) {
          options[key] = next;
          i += 1;
        } else {
          options[key] = true;
        }
      }
    } else {
      positionals.push(token);
    }
  }
  return { options, positionals };
}

export function requireString(options, key, label = key) {
  const value = options[key];
  if (typeof value !== 'string' || value.length === 0) throw new Error(`missing --${label}`);
  return value;
}

export function optionalString(options, key) {
  const value = options[key];
  return typeof value === 'string' && value.length > 0 ? value : undefined;
}

export function requireInt(options, key, label = key) {
  const raw = requireString(options, key, label);
  if (!/^-?[0-9]+$/.test(raw)) throw new Error(`--${label} must be an integer`);
  const value = Number(raw);
  if (!Number.isSafeInteger(value)) throw new Error(`--${label} is out of range`);
  return value;
}

export function optionalInt(options, key, label = key) {
  if (options[key] === undefined) return undefined;
  return requireInt(options, key, label);
}

export function parseRangeArg(value, label) {
  const m = /^([0-9]+)-([0-9]+)$/.exec(typeof value === 'string' ? value : '');
  if (m === null) throw new Error(`--${label} must be MIN-MAX (e.g. 1-2)`);
  return [Number(m[1]), Number(m[2])];
}

export function parseCsvArg(value) {
  if (typeof value !== 'string') return undefined;
  return value.split(',').map((s) => s.trim()).filter((s) => s.length > 0);
}
