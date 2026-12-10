import 'dart:convert';
import 'dart:io';

import '../api/driver_api.dart';
import '../local/local_repository.dart';
import '../logging/app_log.dart';

/// A napló következő, még fel nem küldött része.
class LogSlice {
  const LogSlice({required this.text, required this.fileKey, required this.offset});
  final String text;
  /// Melyik naplófájlban tart a küldés (a fájl első sorának eleje azonosítja).
  final String fileKey;
  /// Meddig ment fel (karakterben) a [fileKey] fájlból.
  final int offset;
}

/// A fájl azonosítója: az első sor időbélyege (fájlváltáskor új fájl, új első sor).
String logFileKey(String text) {
  final end = text.indexOf('\n');
  final first = end < 0 ? text : text.substring(0, end);
  return first.length > 40 ? first.substring(0, 40) : first;
}

/// Mit kell legközelebb felküldeni. A napló két fájlban él (az aktuális és az
/// előző); a küldés helye ([cursorKey], [cursorOffset]) fájlváltás után is
/// megtalálható. Ha a hely ismeretlen (első küldés, vagy közben két váltás is
/// volt), az aktuális fájl végéről legfeljebb [firstTail] karakter megy.
/// Egy darab legfeljebb [maxChars] hosszú, és mindig sorhatáron ér véget.
LogSlice? nextLogSlice({
  required String? previousText,
  required String currentText,
  required String? cursorKey,
  required int cursorOffset,
  int maxChars = 200 * 1024,
  int firstTail = 64 * 1024,
}) {
  if (currentText.isEmpty && (previousText ?? '').isEmpty) return null;
  final currentKey = logFileKey(currentText);
  String source;
  String key;
  int start;
  if (cursorKey != null && currentText.isNotEmpty && cursorKey == currentKey) {
    source = currentText;
    key = currentKey;
    start = cursorOffset.clamp(0, currentText.length);
  } else if (cursorKey != null && previousText != null && previousText.isNotEmpty && cursorKey == logFileKey(previousText)) {
    final rest = cursorOffset.clamp(0, previousText.length);
    if (rest >= previousText.length) {
      // Az előző fájl végéig már felment: az aktuális elejétől folytatjuk.
      source = currentText;
      key = currentKey;
      start = 0;
    } else {
      source = previousText;
      key = cursorKey;
      start = rest;
    }
  } else {
    source = currentText;
    key = currentKey;
    start = currentText.length > firstTail ? currentText.length - firstTail : 0;
    if (start > 0) {
      final nl = currentText.indexOf('\n', start);
      start = nl < 0 ? currentText.length : nl + 1;
    }
  }
  if (start >= source.length) return null;
  var end = source.length;
  if (end - start > maxChars) {
    final nl = source.lastIndexOf('\n', start + maxChars);
    end = nl > start ? nl + 1 : start + maxChars;
  } else {
    // Csak teljes sor megy: a félig kiírt utolsó sor a következő körben.
    final nl = source.lastIndexOf('\n');
    if (nl < start) return null;
    end = nl + 1;
  }
  return LogSlice(text: source.substring(start, end), fileKey: key, offset: end);
}

/// Az első és az utolsó sor időbélyege (a sorok ISO időponttal kezdődnek).
({String? from, String? to}) logSliceTimes(String text) {
  String? stamp(String line) {
    final space = line.indexOf(' ');
    final value = space > 0 ? line.substring(0, space) : null;
    return value != null && DateTime.tryParse(value) != null ? value : null;
  }
  final lines = const LineSplitter().convert(text).where((l) => l.isNotEmpty).toList();
  if (lines.isEmpty) return (from: null, to: null);
  return (from: stamp(lines.first), to: stamp(lines.last));
}

/// A készülék naplója a szerverre – akkumulátorkímélően: nincs saját időzítője,
/// nem ébreszti a telefont, csak akkor küld, amikor az app amúgy is a szerverrel
/// beszél (a munkalista letöltése vagy egy szinkronkör után), és legfeljebb
/// [every]-enként. Ütközéskor, elakadáskor, háttérbe kerüléskor és kijelentkezés
/// előtt azonnal küld. A sofőr ebből semmit nem lát, és semmire nem kell várnia.
class LogUploader {
  LogUploader(this.api, this.local, {this.busy});
  final DriverApi api;
  final LocalRepository local;
  /// Igaz, amíg feltöltés (szinkron) fut: akkor nem küld, nem versenyez vele.
  final bool Function()? busy;

  static const every = Duration(minutes: 15);
  static const _keyAt = 'log_upload_at';
  static const _keyFile = 'log_upload_file';
  static const _keyOffset = 'log_upload_offset';
  Future<void>? _running;

  /// [force]: az időkorláttól függetlenül (ütközés, elakadás, kijelentkezés).
  /// [interval]: a szokásos 15 perc helyett (háttérbe kerüléskor rövidebb, de nem minden alkalommal).
  Future<void> maybeSend({bool force = false, Duration? interval, String why = ''}) {
    return _running ??= _send(force, interval ?? every, why).whenComplete(() => _running = null);
  }

  Future<void> _send(bool force, Duration interval, String why) async {
    try {
      if (!force && (busy?.call() ?? false)) return;
      final last = DateTime.tryParse(await local.appState(_keyAt) ?? '');
      if (!force && last != null && DateTime.now().toUtc().difference(last) < interval) return;
      final files = await AppLog.instance.files();
      var cursorKey = await local.appState(_keyFile);
      var cursorOffset = int.tryParse(await local.appState(_keyOffset) ?? '') ?? 0;
      var sent = 0;
      // Egy körben legfeljebb 3 darab: egy hosszú offline időszak után sem terheli a hálózatot.
      for (var i = 0; i < 3; i++) {
        final slice = nextLogSlice(previousText: files.previous, currentText: files.current, cursorKey: cursorKey, cursorOffset: cursorOffset);
        if (slice == null) break;
        final gzip = GZipCodec(level: 6).encode(utf8.encode(slice.text));
        final times = logSliceTimes(slice.text);
        await api.uploadLog(gzipBase64: base64Encode(gzip), fromTs: times.from, toTs: times.to);
        cursorKey = slice.fileKey;
        cursorOffset = slice.offset;
        await local.setAppState(_keyFile, cursorKey);
        await local.setAppState(_keyOffset, '$cursorOffset');
        sent += slice.text.length;
      }
      await local.setAppState(_keyAt, DateTime.now().toUtc().toIso8601String());
      if (sent > 0) log.debug('log', 'Napló felküldve${why.isEmpty ? '' : ' ($why)'}: $sent karakter');
    } catch (e) {
      // Nem baj: a következő alkalommal viszi. Itt nincs újrapróbálás és nincs hibaüzenet.
      log.debug('log', 'A napló most nem ment fel: $e');
    }
  }
}
