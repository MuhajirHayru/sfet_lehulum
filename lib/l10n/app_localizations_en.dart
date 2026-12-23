// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'sfet_lehulum';

  @override
  String get tabHome => 'Home';

  @override
  String get tabCustomers => 'Customers';

  @override
  String get tabOrders => 'Orders';

  @override
  String get tabSettings => 'Settings';

  @override
  String get openOrders => 'Open orders';

  @override
  String get totalOwed => 'Balance owed';

  @override
  String get currencyBirr => 'Birr';

  @override
  String get newCustomer => 'New customer';

  @override
  String get newOrder => 'New order';

  @override
  String get searchHint => 'Search by name or phone';

  @override
  String get noCustomers => 'No customers yet. Tap + to add one.';

  @override
  String get newCustomerTitle => 'New customer';

  @override
  String get editCustomer => 'Edit customer';

  @override
  String get fieldName => 'Full name';

  @override
  String get fieldPhone => 'Phone';

  @override
  String get fieldNotes => 'Notes';

  @override
  String get fieldDate => 'Date';

  @override
  String get save => 'Save';

  @override
  String get cancel => 'Cancel';

  @override
  String get delete => 'Delete';

  @override
  String get edit => 'Edit';

  @override
  String get areYouSure => 'Are you sure?';

  @override
  String get nameRequired => 'Please enter a name';

  @override
  String get deposit => 'Deposit';

  @override
  String get confirmDeleteCustomer =>
      'Delete this customer with all measurements and orders?';

  @override
  String get confirmDeleteOrder => 'Delete this order and its payments?';

  @override
  String get measurements => 'Measurements';

  @override
  String get noMeasurements => 'No measurements yet';

  @override
  String get addMeasurement => 'Add measurement';

  @override
  String get editMeasurement => 'Edit measurement';

  @override
  String get neck => 'Neck';

  @override
  String get chest => 'Chest';

  @override
  String get waist => 'Waist';

  @override
  String get hip => 'Hip';

  @override
  String get shoulder => 'Shoulder';

  @override
  String get sleeve => 'Sleeve length';

  @override
  String get bicep => 'Bicep';

  @override
  String get wrist => 'Wrist';

  @override
  String get thigh => 'Thigh';

  @override
  String get knee => 'Knee';

  @override
  String get trouserLength => 'Trouser length';

  @override
  String get bottomWidth => 'Bottom width';

  @override
  String get orders => 'Orders';

  @override
  String get editOrder => 'Edit order';

  @override
  String get noOrders => 'No orders yet. Tap + to create one.';

  @override
  String get allStatuses => 'All';

  @override
  String get selectCustomer => 'Customer';

  @override
  String get pickCustomer => 'Pick a customer';

  @override
  String get style => 'Style';

  @override
  String get styleOther => 'Other';

  @override
  String get styleSuit => 'Suit';

  @override
  String get styleShirt => 'Shirt';

  @override
  String get styleTrousers => 'Trousers';

  @override
  String get styleDress => 'Dress';

  @override
  String get styleTraditional => 'Traditional';

  @override
  String get fabric => 'Fabric type';

  @override
  String get totalPrice => 'Total price';

  @override
  String get depositOptional => 'Deposit (optional)';

  @override
  String get deliveryDate => 'Delivery date';

  @override
  String get dueThisWeek => 'Due this week';

  @override
  String get status => 'Status';

  @override
  String get statusPending => 'Pending';

  @override
  String get statusFitting => 'Fitting';

  @override
  String get statusSewing => 'Sewing';

  @override
  String get statusFinished => 'Finished';

  @override
  String get statusCollected => 'Collected';

  @override
  String get unknownCustomer => 'Unknown customer';

  @override
  String get overdue => 'Overdue';

  @override
  String advanceNext(String status) {
    return 'Next: $status';
  }

  @override
  String get fullyPaid => 'Fully paid';

  @override
  String get balance => 'Balance';

  @override
  String get paid => 'Paid';

  @override
  String get amount => 'Amount';

  @override
  String get payments => 'Payments';

  @override
  String get noPayments => 'No payments yet';

  @override
  String get addPayment => 'Add payment';

  @override
  String get editPayment => 'Edit payment';

  @override
  String get enterValidAmount => 'Enter a valid amount';

  @override
  String get language => 'Language';

  @override
  String get developers => 'Developers';

  @override
  String get dataStoredLocally =>
      'All data is stored on this phone only. No internet connection needed.';

  @override
  String get security => 'Security';

  @override
  String get appLock => 'App lock';

  @override
  String get appLockDesc =>
      'Ask for username and password when opening the app';

  @override
  String get createUsernamePassword => 'Create username & password';

  @override
  String get changeCredentials => 'Change username & password';

  @override
  String get fieldUsername => 'Username';

  @override
  String get fieldPassword => 'Password';

  @override
  String get fieldConfirmPassword => 'Confirm password';

  @override
  String get login => 'Login';

  @override
  String get loginTitle => 'Login to continue';

  @override
  String get wrongCredentials => 'Wrong username or password';

  @override
  String get usernameTooShort => 'Username must be at least 3 characters';

  @override
  String get passwordTooShort => 'Password must be at least 8 characters';

  @override
  String get passwordsDoNotMatch => 'Passwords do not match';

  @override
  String get exportData => 'Export backup';

  @override
  String get stepCustomer => 'Customer';

  @override
  String get stepGarments => 'Clothing';

  @override
  String get stepMeasurements => 'Measurements';

  @override
  String get stepDesign => 'Design';

  @override
  String get stepFabric => 'Fabric';

  @override
  String get stepDelivery => 'Order details';

  @override
  String get stepReview => 'Review';

  @override
  String get designReference => 'Design reference photos';

  @override
  String get openCamera => 'Open camera';

  @override
  String get uploadImage => 'Upload image';

  @override
  String get imageDescription => 'Description';

  @override
  String get removeImage => 'Remove image';

  @override
  String get orderCreated => 'Order registered';

  @override
  String get lining => 'Lining';

  @override
  String get maleWear => 'Male wear';

  @override
  String get femaleWear => 'Female wear';

  @override
  String get back => 'Back';

  @override
  String get next => 'Next';

  @override
  String get viewMeasurements => 'View measurements';

  @override
  String get orderSummary => 'Order summary';

  @override
  String get customerInfo => 'Customer information';

  @override
  String get statusTimeline => 'Order status timeline';

  @override
  String get updateStatus => 'Update status';

  @override
  String get viewAll => 'View all';

  @override
  String get statTotalOrders => 'Total orders';

  @override
  String get statCustomers => 'Customers';

  @override
  String get statCompleted => 'Completed';

  @override
  String get tagline => 'Tailor Management System';

  @override
  String get thankYou => 'Thank you for choosing sfet_lehulum';

  @override
  String get goHome => 'Go to Home';

  @override
  String get orderSuccessTitle => 'Order successfully registered!';

  @override
  String get recentOrders => 'Recent orders';

  @override
  String get tabReports => 'Reports';

  @override
  String get tabMore => 'More';

  @override
  String get statInProgress => 'In progress';

  @override
  String get viewCustomer => 'View customer';

  @override
  String get stepCategory => 'Category';

  @override
  String get viewOrder => 'View order';

  @override
  String get designViewType => 'Photo type';

  @override
  String get viewFront => 'Front view';

  @override
  String get viewBack => 'Back view';

  @override
  String get viewSide => 'Side view';

  @override
  String get viewFabric => 'Fabric sample';

  @override
  String get viewDetail => 'Detail reference';

  @override
  String get viewInspiration => 'Inspiration';

  @override
  String get registered => 'Registered';

  @override
  String welcome(String name) {
    return 'Welcome, $name';
  }

  @override
  String get fieldGender => 'Gender';

  @override
  String get fieldAltPhone => 'Alternative phone (optional)';

  @override
  String get fieldAddress => 'Address';

  @override
  String get fieldRegion => 'Region';

  @override
  String get fieldCity => 'City';

  @override
  String get fieldSubCity => 'Sub-city / Woreda';

  @override
  String get fieldKebele => 'Kebele / specific location (optional)';

  @override
  String get fieldCustomerType => 'Customer type';

  @override
  String get customerFound => 'Customer found — use existing profile?';

  @override
  String get useExistingProfile => 'Use existing profile';

  @override
  String get registerNew => 'Register as new';

  @override
  String get searchPhoneHint => 'Enter customer phone number';

  @override
  String get autoInfo => 'Automatically recorded by the system';

  @override
  String get regDate => 'Registration date';

  @override
  String get regTime => 'Registration time';

  @override
  String get customerId => 'Customer ID';

  @override
  String get orderId => 'Order ID';

  @override
  String get staff => 'Staff member';

  @override
  String get addGarment => 'Add garment';

  @override
  String get completeOutfit => 'Complete graduation outfit';

  @override
  String get quantity => 'Quantity';

  @override
  String get garment => 'Garment';

  @override
  String get noGarments => 'Add at least one garment';

  @override
  String get copyLastMeasurement => 'Copy last measurement';

  @override
  String get noPreviousMeasurement =>
      'No previous measurement saved for this garment';

  @override
  String get fabricColor => 'Fabric color';

  @override
  String get fabricPattern => 'Fabric pattern';

  @override
  String get accessories => 'Additional accessories';

  @override
  String get specialInstructions => 'Special design instructions';

  @override
  String get assignedTailor => 'Assigned tailor';

  @override
  String get statusHistory => 'Status history';

  @override
  String get orderItems => 'Garments in this order';

  @override
  String get editMeasurements => 'Edit measurements';

  @override
  String get filters => 'Filters';

  @override
  String get apply => 'Apply';

  @override
  String get clear => 'Clear';

  @override
  String get sortNewest => 'Newest first';

  @override
  String get sortOldest => 'Oldest first';

  @override
  String get dateRange => 'Date range';

  @override
  String get from => 'From';

  @override
  String get to => 'To';

  @override
  String get orderDate => 'Order date';

  @override
  String get exportExcel => 'Export filtered (Excel)';

  @override
  String get exportPdf => 'Export filtered (PDF)';

  @override
  String get printSheet => 'Print measurement sheet';

  @override
  String get noResults => 'No matching records';

  @override
  String get requiredFields => 'Please fill in phone number and name';

  @override
  String get enterValidPhone => 'Enter a valid phone number';

  @override
  String get measurementSnapshot => 'Measurements taken for this order';

  @override
  String get updated => 'Updated';

  @override
  String get sampleWears => 'Sample wears (fabric)';

  @override
  String get captureNewSample => 'New sample with camera';

  @override
  String get sampleName => 'Sample name';

  @override
  String get pickFabricSample => 'Pick a fabric sample';

  @override
  String get noSamples => 'No fabric samples yet. Capture one with the camera.';

  @override
  String get cameraError => 'Camera not available';

  @override
  String get totalPaid => 'Total paid';

  @override
  String get addStaff => 'Add staff member';

  @override
  String get staffName => 'Staff name';

  @override
  String get activeStaff => 'Active staff';

  @override
  String get noStaff => 'Add a staff member in Settings first';

  @override
  String savedPath(String path) {
    return 'Saved to:\n$path';
  }

  @override
  String exportDone(String path) {
    return 'Backup saved to:\n$path';
  }

  @override
  String get exportFailed => 'Could not create backup';

  @override
  String get createAccount => 'Create account';

  @override
  String get signUp => 'Sign up';

  @override
  String get noAccountSignUp => 'No account yet? Sign up';

  @override
  String get haveAccountSignIn => 'Already have an account? Sign in';

  @override
  String get trialNote => 'Every new account starts with a 14-day free trial.';

  @override
  String get addressRequired => 'Please enter your address';

  @override
  String get weakPassword => 'Password must be at least 8 characters';

  @override
  String get phoneInUse => 'An account with this phone number already exists';

  @override
  String get tooManyAttempts => 'Too many attempts. Please wait and try again.';

  @override
  String get noInternet =>
      'No internet connection. Check your network and try again.';

  @override
  String get genericError => 'Something went wrong. Please try again.';

  @override
  String get blockedMsg => 'This account has been blocked. Contact the admin.';

  @override
  String get deviceInUseMsg =>
      'This device is already registered to another account. Contact the admin.';

  @override
  String get devicePendingMsg =>
      'This account is locked to another device. Ask the admin to approve the change.';

  @override
  String get biometricLogin => 'Use fingerprint / Face ID';

  @override
  String get enableBiometricTitle => 'Enable biometric login';

  @override
  String get enableBiometricBody =>
      'Unlock the app with your fingerprint or Face ID instead of your password? Your credentials stay on this device only.';

  @override
  String get notNow => 'Not now';

  @override
  String get enable => 'Enable';

  @override
  String get biometricEnabled => 'Biometric login enabled';

  @override
  String get biometricFailed =>
      'Biometric login failed. Use your phone and password.';

  @override
  String get lockedTitle => 'Access locked';

  @override
  String get trialExpiredTitle => 'Trial finished';

  @override
  String get trialExpiredBody =>
      'Your 14-day free trial has ended. Contact the admin to continue using the app.';

  @override
  String get blockedTitle => 'Account blocked';

  @override
  String get revokedBody =>
      'Your access has been removed by the admin. Contact the admin for help.';

  @override
  String get devicePendingTitle => 'Device change pending';

  @override
  String get devicePendingBody =>
      'You signed in from a new device. An admin must approve this device before you can continue.';

  @override
  String get deviceInUseTitle => 'Device already registered';

  @override
  String get contactAdmin => 'Please contact the admin.';

  @override
  String get refreshAccess => 'Check again';

  @override
  String get signOut => 'Sign out';

  @override
  String get signOutConfirm =>
      'Sign out of this account? Biometric login will be removed on this device.';

  @override
  String get offlineBanner => 'Offline — using your last verified access';

  @override
  String get accountSection => 'Account';

  @override
  String get editProfile => 'Edit profile';

  @override
  String get saved => 'Saved';

  @override
  String trialStatus(int days) {
    return 'Free trial — $days days left';
  }

  @override
  String planStatus(int days) {
    return 'Subscription active — $days days left';
  }

  @override
  String get planUnlimited => 'Subscription active';

  @override
  String get approvedUnlimited => 'Access approved by admin';

  @override
  String get contactAdminRenew => 'To renew, contact the admin.';

  @override
  String get biometricDesc => 'Unlock the app with fingerprint / Face ID';

  @override
  String get biometricConfirmTitle => 'Confirm your password';

  @override
  String get dataStoredLocallyDesc =>
      'Shop records stay on this phone. Only your account status uses the internet.';

  @override
  String get subscriptionTitle => 'Subscription & payments';

  @override
  String get subscriptionSubtitle => 'Choose a plan and pay directly';

  @override
  String get signInRequired => 'Please sign in to view subscriptions.';

  @override
  String get choosePlan => 'Choose a plan';

  @override
  String get noPlans => 'No subscription plans available yet.';

  @override
  String get perMonth => 'per month';

  @override
  String get perYear => 'per year';

  @override
  String get freePlan => 'Free';

  @override
  String get subscribe => 'Subscribe';

  @override
  String get requestPlan => 'Request';

  @override
  String get myPayments => 'My payments';

  @override
  String get noPaymentsYet => 'No payments submitted yet.';

  @override
  String get statusApproved => 'Approved';

  @override
  String get statusRejected => 'Rejected';

  @override
  String get rejectionReason => 'Reason';

  @override
  String get contactSupport => 'Contact support (Telegram)';

  @override
  String get paymentMethod => 'Payment method';

  @override
  String get payInstructions =>
      'Transfer the exact amount to the account above, then submit the transaction reference below.';

  @override
  String get referenceNumber => 'Transaction / reference number';

  @override
  String get referenceHint => 'e.g. Telebirr code or bank transfer ref';

  @override
  String get referenceRequired => 'Enter the transaction reference number.';

  @override
  String get invalidReference =>
      'That reference looks invalid. Use the code from your receipt.';

  @override
  String get duplicateReference =>
      'This reference was already submitted. Check your payment history.';

  @override
  String get amountPaid => 'Amount paid (ETB)';

  @override
  String get invalidAmount => 'Enter a valid amount.';

  @override
  String get optionalNote => 'Note (optional)';

  @override
  String get attachReceipt => 'Attach receipt (optional)';

  @override
  String get receiptTooLarge =>
      'Receipt image is too large. Please attach a smaller screenshot.';

  @override
  String get submitPayment => 'Submit payment';

  @override
  String get paymentSubmittedOk => 'Payment submitted — awaiting verification.';

  @override
  String get selectMethod => 'Select how you paid.';

  @override
  String get noPaymentMethods =>
      'Payment instructions are not available right now. Contact support.';

  @override
  String get changePassword => 'Change password';

  @override
  String get currentPassword => 'Current password';

  @override
  String get newPassword => 'New password';

  @override
  String get passwordRequired => 'Enter your current password';

  @override
  String get passwordChangedOk => 'Password changed successfully.';

  @override
  String get mustChangePassword =>
      'Your password was reset by the administrator. Choose a new password to continue.';
}
