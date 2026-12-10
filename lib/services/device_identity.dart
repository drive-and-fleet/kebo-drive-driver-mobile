import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:uuid/uuid.dart';

import '../logging/app_log.dart';

/// Melyik készülékről jön a kérés. Az azonosító a készülékből jön, nem az appból,
/// így újratelepítés után is ugyanaz marad:
/// - Android: ANDROID_ID (a rendszer adja; csak gyári visszaállításkor változik).
/// - iOS: állandó készülékazonosítót a rendszer nem ad, ezért az első induláskor
///   kapott azonosító a Keychainbe kerül, ami az app törlése után is megmarad
///   (csak a telefon teljes törlésekor vész el).
/// Minden kérés fejlécben viszi (X-Device-*), így a szerveren látszik, hogy a
/// telefon vagy a tablet töltött le, küldött fel valamit.
class DeviceIdentity {
  const DeviceIdentity({required this.id, required this.platform, required this.model, required this.osVersion, required this.appVersion});

  final String id;
  final String platform;
  final String model;
  final String osVersion;
  final String appVersion;

  static const _channel = MethodChannel('hu.flottafuvar.sofor/device');
  static const _storageKey = 'ff_device_id';
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  /// Csak betű, szám és néhány jel, 8–64 karakter (a szerver ugyanígy ellenőriz).
  static bool validId(String? value) => value != null && RegExp(r'^[A-Za-z0-9._:-]{8,64}$').hasMatch(value);

  Map<String, String> get headers => {
        'X-Device-Id': id,
        'X-Device-Platform': platform,
        'X-Device-Model': _ascii(model),
        'X-Device-Os': _ascii(osVersion),
        'X-App-Version': appVersion,
      };

  /// HTTP-fejlécben csak ASCII mehet (egy ékezetes típusnév ne törje el a kérést).
  static String _ascii(String value) => value.replaceAll(RegExp(r'[^\x20-\x7E]'), '?');

  static Future<DeviceIdentity> load() async {
    final platform = Platform.isIOS ? 'ios' : 'android';
    var model = 'ismeretlen';
    var os = Platform.operatingSystemVersion;
    try {
      final info = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await info.androidInfo;
        model = '${a.manufacturer} ${a.model}'.trim();
        os = 'Android ${a.version.release}';
      } else if (Platform.isIOS) {
        final i = await info.iosInfo;
        model = i.modelName.isNotEmpty ? i.modelName : i.model;
        os = 'iOS ${i.systemVersion}';
      }
    } catch (e) {
      log.warn('device', 'A készülék típusa nem olvasható', e);
    }
    var appVersion = '';
    try {
      final p = await PackageInfo.fromPlatform();
      appVersion = '${p.version}+${p.buildNumber}';
    } catch (_) {}
    final id = await _deviceId();
    log.info('device', 'Készülék: $model, $os, app $appVersion, azonosító ${id.substring(0, 8)}…');
    return DeviceIdentity(id: id, platform: platform, model: model, osVersion: os, appVersion: appVersion);
  }

  static Future<String> _deviceId() async {
    if (Platform.isAndroid) {
      try {
        final androidId = await _channel.invokeMethod<String>('androidId');
        if (validId(androidId)) return androidId!;
      } catch (e) {
        log.warn('device', 'Az ANDROID_ID nem olvasható, tartalék azonosító', e);
      }
    }
    try {
      final stored = await _storage.read(key: _storageKey);
      if (validId(stored)) return stored!;
      final created = const Uuid().v4();
      await _storage.write(key: _storageKey, value: created);
      return created;
    } catch (e) {
      log.warn('device', 'A készülékazonosító nem tárolható', e);
      return const Uuid().v4();
    }
  }
}
