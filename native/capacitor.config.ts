import type { CapacitorConfig } from '@capacitor/cli';

// NOTE: appId FINALIZED on 2026-12-04 — the team created the Apple App ID
// "com.yotuya.mikata" in the Apple Developer portal, so this value is final.
// A bundle ID / applicationId cannot be changed after store submission.
// See README.md ("Placeholder decisions").
const config: CapacitorConfig = {
  appId: 'com.yotuya.mikata',
  appName: '上智生のミカタ',
  webDir: 'www',
  plugins: {
    // Native sign-in (2026-12-04): the plugin only fetches the provider
    // credential natively; the app finishes sign-in with the Firebase JS
    // SDK (signInWithCredential) so web and native share one auth state.
    FirebaseAuthentication: {
      skipNativeAuth: true,
      providers: ['google.com', 'apple.com'],
    },
  },
};

export default config;
