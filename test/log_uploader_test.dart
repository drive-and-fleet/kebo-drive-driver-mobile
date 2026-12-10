import 'package:fleet_driver_app/services/log_uploader.dart';
import 'package:flutter_test/flutter_test.dart';

String lines(String prefix, int n) => List.generate(n, (i) => '2026-12-10T10:${i.toString().padLeft(2, '0')}:00.000Z I sync     $prefix $i').join('\n') + '\n';

void main() {
  group('nextLogSlice', () {
    test('első küldés: az aktuális fájl vége, sorhatáron', () {
      final current = lines('a', 50);
      final s = nextLogSlice(previousText: null, currentText: current, cursorKey: null, cursorOffset: 0, firstTail: 200)!;
      expect(s.text.length <= 200, isTrue);
      expect(s.text.endsWith('\n'), isTrue);
      expect(s.text.startsWith('2026-12-10T10:'), isTrue);
      expect(s.offset, current.length);
      expect(s.fileKey, logFileKey(current));
    });

    test('folytatás: csak az új sorok, a félig kiírt utolsó sor a következő körben', () {
      final current = lines('a', 5);
      final first = nextLogSlice(previousText: null, currentText: current, cursorKey: null, cursorOffset: 0)!;
      final grown = '${current}2026-12-10T11:00:00.000Z I sync     új sor\n2026-12-10T11:00:01.000Z I sync     félig';
      final next = nextLogSlice(previousText: null, currentText: grown, cursorKey: first.fileKey, cursorOffset: first.offset)!;
      expect(next.text, '2026-12-10T11:00:00.000Z I sync     új sor\n');
      expect(nextLogSlice(previousText: null, currentText: current, cursorKey: first.fileKey, cursorOffset: first.offset), isNull);
    });

    test('fájlváltás után: előbb az előző fájl maradéka, aztán az új fájl elejétől', () {
      final old = lines('régi', 10);
      final key = logFileKey(old);
      final half = old.indexOf('\n', old.length ~/ 2) + 1;
      final current = lines('új', 3).replaceAll('T10:', 'T12:');
      final rest = nextLogSlice(previousText: old, currentText: current, cursorKey: key, cursorOffset: half)!;
      expect(rest.text, old.substring(half));
      expect(rest.fileKey, key);
      final fresh = nextLogSlice(previousText: old, currentText: current, cursorKey: rest.fileKey, cursorOffset: rest.offset)!;
      expect(fresh.text, current);
      expect(fresh.fileKey, logFileKey(current));
    });

    test('egy darab legfeljebb maxChars, sorhatáron vágva', () {
      final current = lines('x', 59);
      final s = nextLogSlice(previousText: null, currentText: current, cursorKey: logFileKey(current), cursorOffset: 0, maxChars: 500)!;
      expect(s.text.length <= 500, isTrue);
      expect(s.text.endsWith('\n'), isTrue);
      final s2 = nextLogSlice(previousText: null, currentText: current, cursorKey: s.fileKey, cursorOffset: s.offset, maxChars: 500)!;
      expect(current.startsWith(s.text + s2.text), isTrue);
    });

    test('üres napló: nincs mit küldeni; az időbélyegek a darab első és utolsó sorából', () {
      expect(nextLogSlice(previousText: null, currentText: '', cursorKey: null, cursorOffset: 0), isNull);
      final t = logSliceTimes(lines('a', 3));
      expect(t.from, '2026-12-10T10:00:00.000Z');
      expect(t.to, '2026-12-10T10:02:00.000Z');
    });
  });
}
