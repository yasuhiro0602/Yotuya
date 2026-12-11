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
    // Splash hold (round47, 2026-12-11): keep the native launch
    // illustration up until the web splash releases it
    // (SplashScreen.hide, fadeOutDuration 0, in the splash IIFE).
    // Without the plugin iOS dropped the illustration before first web
    // paint and the claret WebView underlay showed as a solid frame
    // (illustration -> solid claret -> illustration, real-device report
    // on builds 42-45; same fix as Komazawa master38 / Aoyama master44).
    // JS failsafes bound the hold (hide path + 4s timer), so the app
    // always opens.
    SplashScreen: {
      launchAutoHide: false,
      backgroundColor: '#450c16',
      showSpinner: false,
    },
    // Native sign-in (2026-12-04): the plugin only fetches the provider
    // credential natively; the app finishes sign-in with the Firebase JS
    // SDK (signInWithCredential) so web and native share one auth state.
    FirebaseAuthentication: {
      skipNativeAuth: true,
      providers: ['google.com', 'apple.com'],
    },
    // CapacitorHttp global patch INTENTIONALLY NOT ENABLED (2026-12-09):
    // Enabling the CapacitorHttp plugin config turns on a global
    // fetch/XHR patch that broke Firebase Auth signInWithCredential
    // on Komazawa build 11 and Aoyama build 24. The iCal import calls
    // the CapacitorHttp plugin
    // API directly (window.Capacitor.Plugins.CapacitorHttp) instead, which
    // needs no config entry. Do not re-add this block.
  },
};

export default config;
