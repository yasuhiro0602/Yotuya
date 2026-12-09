import type { CapacitorConfig } from '@capacitor/cli';

// NOTE: appId FINALIZED on 2026-12-04 — the team created the Apple App ID
// "com.yotuya.mikata" in the Apple Developer portal, so this value is final.
// A bundle ID / applicationId cannot be changed after store submission.
// See README.md ("Placeholder decisions").
const config: CapacitorConfig = {
  appId: 'com.yotuya.mikata',
  appName: '上智生のミカタ',
  webDir: 'www',
  // Startup smoothness (2026-12-09): the LaunchScreen / in-page splash
  // background is Sophia claret (#450c16); without this the WebView's
  // default background is black, which showed as a black flash between
  // the splash and the first web paint. CAPBridgeViewController applies
  // this to the webView + scrollView (verified against Capacitor 8).
  backgroundColor: '#450c16',
  plugins: {
    // Native sign-in (2026-12-04): the plugin only fetches the provider
    // credential natively; the app finishes sign-in with the Firebase JS
    // SDK (signInWithCredential) so web and native share one auth state.
    FirebaseAuthentication: {
      skipNativeAuth: true,
      providers: ['google.com', 'apple.com'],
    },
    // iCal calendar import (2026-12-09): without this, the CapacitorHttp
    // plugin never appears on the native bridge and the Tasks tab falls
    // back to WebView fetch, which Moodle's calendar-export endpoint
    // rejects via CORS. Takes effect from the next native build.
    CapacitorHttp: {
      enabled: true,
    },
  },
};

export default config;
