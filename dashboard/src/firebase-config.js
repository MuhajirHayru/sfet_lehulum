// Per-environment Firebase web configuration.
//
// REPLACE these placeholders with your Firebase project's web app config
// (Firebase console → Project settings → Your apps → Web app → SDK setup).
// These values are public identifiers, not secrets; access is controlled by
// Firebase Auth + the `admin` custom claim, not by hiding this file.
window.FIREBASE_CONFIG = {
  apiKey: 'REPLACE_WITH_YOUR_API_KEY',
  authDomain: 'REPLACE_WITH_YOUR_PROJECT.firebaseapp.com',
  projectId: 'REPLACE_WITH_YOUR_PROJECT_ID',
  storageBucket: 'REPLACE_WITH_YOUR_PROJECT.appspot.com',
  messagingSenderId: 'REPLACE_WITH_YOUR_SENDER_ID',
  appId: 'REPLACE_WITH_YOUR_APP_ID',
};

// Set to true to run the dashboard against the local emulator suite.
window.USE_EMULATORS = false;
