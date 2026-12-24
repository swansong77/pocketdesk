/// Client release version kept in sync with `client/pubspec.yaml`.
///
/// Stored as a pure Dart constant (rather than via `package_info_plus`) so no
/// extra native framework is pulled into macOS/iOS bundles (preserving macOS 12
/// Monterey compatibility).
const String kPocketDeskClientVersion = '0.1.26';
const String kPocketDeskClientVersionLabel = 'v$kPocketDeskClientVersion';
