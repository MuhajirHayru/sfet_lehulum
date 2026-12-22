// Per-environment Firebase web configuration.
//
// DEFAULT: the local emulator suite (project id "demo-sfet-lehulum").
//
// FOR PRODUCTION, replace the values below with your Firebase project's
// web app config (Firebase console → Project settings → Your apps → Web
// app → SDK setup) and set USE_EMULATORS to false. These values are
// public identifiers, not secrets; access is controlled by Firebase Auth
// + the `admin` custom claim, not by hiding this file.
window.FIREBASE_CONFIG = {
  apiKey: 'demo-api-key',
  authDomain: 'demo-sfet-lehulum.firebaseapp.com',
  projectId: 'demo-sfet-lehulum',
  storageBucket: 'demo-sfet-lehulum.appspot.com',
  messagingSenderId: '000000000000',
  appId: '1:000000000000:web:demo0000000000000000',
};

// Set to true only when running against the local emulator suite.
window.USE_EMULATORS = true;
