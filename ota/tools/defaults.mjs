// Shared default paths/constants for OTA tools (resolved from the tool location).
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  APP_ID_BY_PLATFORM,
  DEFAULT_APP_ID,
  DEFAULT_PRIVATE_KEY_PATH,
  DEFAULT_PROTOCOL_RANGE,
  DEFAULT_PUBKEY_PATH,
  MANIFEST_SIG_URL,
  MANIFEST_URL,
  MIN_GATEWAY_VERSION,
  OFFICIAL_DOWNLOAD_PAGE_URL,
  OTA_BASE_URL,
  PACKAGE_BASE_URL,
  PACKAGE_URL_TEMPLATE,
  PRODUCTION_PUBKEY_STATUS,
  VERSION_BASELINE,
} from '../lib/constants.mjs';

const TOOLS_DIR = path.dirname(fileURLToPath(import.meta.url));
export const OTA_ROOT = path.resolve(TOOLS_DIR, '..');
export const DSH_ROOT = path.resolve(OTA_ROOT, '..');
export const WORKSPACE_ROOT = path.resolve(DSH_ROOT, '..');

export {
  APP_ID_BY_PLATFORM,
  DEFAULT_APP_ID,
  DEFAULT_PRIVATE_KEY_PATH,
  DEFAULT_PROTOCOL_RANGE,
  DEFAULT_PUBKEY_PATH,
  MANIFEST_SIG_URL,
  MANIFEST_URL,
  MIN_GATEWAY_VERSION,
  OFFICIAL_DOWNLOAD_PAGE_URL,
  OTA_BASE_URL,
  PACKAGE_BASE_URL,
  PACKAGE_URL_TEMPLATE,
  PRODUCTION_PUBKEY_STATUS,
  VERSION_BASELINE,
};
