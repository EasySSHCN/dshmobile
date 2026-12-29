import http from 'node:http';
/** Strict loopback HTTP client: no redirects, no proxies, bounded response, no connection reuse. */
export function loopbackHttpRequest(options) {
    if (!Number.isInteger(options.port) || options.port <= 0 || options.port > 65535) {
        return Promise.reject(new Error('invalid port'));
    }
    if (!options.path.startsWith('/') || options.path.startsWith('//')) {
        return Promise.reject(new Error('invalid path'));
    }
    const body = options.body;
    return new Promise((resolve, reject) => {
        let settled = false;
        const fail = (error) => {
            if (settled)
                return;
            settled = true;
            reject(error);
        };
        const req = http.request({
            host: '127.0.0.1',
            port: options.port,
            path: options.path,
            method: options.method,
            headers: {
                accept: 'application/json',
                'cache-control': 'no-store',
                ...(body === undefined ? {} : { 'content-type': 'application/json', 'content-length': String(body.length) }),
                ...options.headers,
            },
            agent: false,
        }, (res) => {
            const chunks = [];
            let total = 0;
            res.on('data', (chunk) => {
                total += chunk.length;
                if (total > options.maxResponseBytes) {
                    const error = new Error('response_too_large');
                    fail(error);
                    req.destroy(error);
                    return;
                }
                chunks.push(chunk);
            });
            res.on('end', () => {
                if (settled)
                    return;
                settled = true;
                resolve({
                    status: res.statusCode ?? 0,
                    headers: res.headers,
                    body: Buffer.concat(chunks),
                });
            });
            res.on('error', (error) => fail(error));
        });
        req.setTimeout(options.timeoutMs, () => {
            const error = new Error('timeout');
            req.destroy(error);
        });
        req.on('error', (error) => fail(error));
        if (body !== undefined)
            req.write(body);
        req.end();
    });
}
