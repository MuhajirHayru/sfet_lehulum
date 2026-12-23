// Copy this file to firebase-config.js and fill in the values from
// Firebase console -> Project settings -> Your apps -> Web app -> SDK setup.
// firebase-config.js is git-ignored. These are public identifiers, not
// secrets: access is protected by Firebase Auth + the admin custom claim.
window.FIREBASE_CONFIG = {
  apiKey: 'REPLACE_WITH_YOUR_API_KEY',
  authDomain: 'REPLACE_WITH_YOUR_PROJECT.firebaseapp.com',
  projectId: 'REPLACE_WITH_YOUR_PROJECT_ID',
  storageBucket: 'REPLACE_WITH_YOUR_PROJECT.appspot.com',
  messagingSenderId: 'REPLACE_WITH_YOUR_SENDER_ID',
  appId: 'REPLACE_WITH_YOUR_APP_ID',
};

// true only when running against the local emulator suite.
window.USE_EMULATORS = false;
