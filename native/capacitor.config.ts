import type { CapacitorConfig } from '@capacitor/cli';

// NOTE: appId FINALIZED on 2026-12-04 — the team created the Apple App ID
// "com.yotuya.mikata" in the Apple Developer portal, so this value is final.
// A bundle ID / applicationId cannot be changed after store submission.
// See README.md ("Placeholder decisions").
const config: CapacitorConfig = {
  appId: 'com.yotuya.mikata',
  appName: '上智生のミカタ',
  webDir: 'www',
};

export default config;
