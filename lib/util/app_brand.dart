/// Product identity and on-device storage names, kept in one place so the
/// brand can never drift between the UI, the launcher and the file system.
class AppBrand {
  AppBrand._();

  /// Display name used on the splash, the launcher and generated documents.
  static const String name = 'sfet_lehulum';

  /// New order numbers use this prefix (SL-000001, ...). Numbers issued by
  /// the previous brand ("ZF-") stay valid and are counted so numbering
  /// never repeats.
  static const String orderNumberPrefix = 'SL-';
  static final RegExp orderNumberPattern = RegExp(r'(?:ZF|SL)-(\d+)');

  /// Public Android folder (survives uninstall when storage access is
  /// granted) and the SQLite file inside it.
  static const String storageFolder = 'SFET_LEHULUM';
  static const String databaseFile = 'sfet_lehulum.db';

  /// Prefix for backups, CSV exports and PDF reports.
  static const String filePrefix = 'sfet';
}
