import 'dart:convert';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';

import '../api/driver_api.dart';
import '../auth/auth_service.dart';
import '../local/local_repository.dart';
import '../logging/app_log.dart';
import 'sync_service.dart';

/// Hibajelentés a szerverre a telefon naplójával és állapotával. A sofőr a
/// Hibajelentés képernyőről küldi; a szinkron pedig magától, ha egy feltöltés elakad.
class BugReporter {
  BugReporter(this.api, this.local, this.auth, this.sync);
  final DriverApi api;
  final LocalRepository local;
  final AuthService auth;
  final SyncService sync;

  /// A szerver azonosítóját adja vissza; hálózati hibánál kivételt dob.
  Future<String> send(String description) async {
    String? version;
    try {
      final info = await PackageInfo.fromPlatform();
      version = '${info.version}+${info.buildNumber}';
    } catch (_) {}
    final session = auth.session;
    String state;
    try {
      state = await local.diagnostics();
    } catch (e) {
      state = 'Az állapot nem olvasható ki: $e\n';
    }
    final text = '${await AppLog.instance.collect()}'
        '\n===== Állapot a beküldéskor (${DateTime.now().toUtc().toIso8601String()}) =====\n'
        'App: ${version ?? '?'} · ${Platform.operatingSystem} ${Platform.operatingSystemVersion}\n'
        'Munkamenet: sofőr ${session?.driverId ?? '-'}, felhasználó ${session?.userId ?? '-'}\n'
        'Szinkron: ${sync.running ? 'fut' : 'áll'}, függő: ${sync.pending}\n'
        '$state';
    final trimmed = description.length > 5000 ? description.substring(0, 5000) : description;
    return api.submitBugReport({
      'description': trimmed,
      'logGzipBase64': base64Encode(gzip.encode(utf8.encode(text))),
      if (version != null) 'appVersion': version,
      'platform': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'pendingSyncOps': sync.pending,
      'clientTime': DateTime.now().toUtc().toIso8601String(),
    });
  }
}
