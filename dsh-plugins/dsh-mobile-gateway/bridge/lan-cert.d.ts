export interface LanCertMaterial {
    readonly keyPem: string;
    readonly certPem: string;
    /** SHA-256 of the certificate DER, lowercase hex, 64 chars（hostFp 规范形）。 */
    readonly fingerprintHex: string;
}
/** Generate a fresh self-signed ECDSA P-256 certificate (in memory). */
export declare function generateLanCertificate(now?: Date): LanCertMaterial;
/**
 * Load persisted cert material from `dir` (cert.pem + key.pem); generate and
 * persist when missing. Fingerprint is stable across bridge restarts so the
 * phone-side hostFp pin does not break.
 */
export declare function loadOrGenerateLanCertificate(dir: string, now?: Date): LanCertMaterial;
