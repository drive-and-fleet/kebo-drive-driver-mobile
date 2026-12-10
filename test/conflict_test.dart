import 'package:fleet_driver_app/api/http_api.dart';
import 'package:fleet_driver_app/services/conflict.dart';
import 'package:fleet_driver_app/services/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('classifySyncError', () {
    test('hálózat nélkül és lejárt belépésnél vár, nem számít hibának', () {
      expect(classifySyncError(const ApiException(0, 'nincs hálózat')), SyncErrorKind.offline);
      expect(classifySyncError(const ApiException(401, 'unauthorized')), SyncErrorKind.waitAuth);
      expect(classifySyncError(const ApiException(403, 'x', body: {'code': 'ACCOUNT_INACTIVE'})), SyncErrorKind.waitAuth);
      expect(classifySyncError(const ApiException(403, 'Ehhez nincs jogosultságod.', body: {'detail': 'driver/user is not ACTIVE'})), SyncErrorKind.waitAuth);
    });

    test('a máshol lezárt vagy már nem a sofőré lévő fuvar: félreteszi, nem próbálkozik végtelenül', () {
      expect(classifySyncError(const ApiException(409, 'x', body: {'code': 'INSPECTION_EXISTS'})), SyncErrorKind.elsewhere);
      expect(classifySyncError(const ApiException(409, 'x', body: {'code': 'LEG_NOT_ASSIGNED'})), SyncErrorKind.elsewhere);
      expect(classifySyncError(const ApiException(409, 'x', body: {'code': 'LEG_CLOSED'})), SyncErrorKind.elsewhere);
      // A régi szerver ugyanezt 403-mal mondta: ez okozta a tablet végtelen próbálkozását.
      expect(classifySyncError(const ApiException(403, 'Ez az út már nem hozzád tartozik.', body: {'detail': 'driver is not assigned to current leg'})),
          SyncErrorKind.elsewhere);
    });

    test('az ismeretlen 403 valódi hiba: 3 próba után elakad és hibajelentés megy', () {
      expect(classifySyncError(const ApiException(403, 'Ehhez nincs jogosultságod.', body: {'detail': 'forbidden'})), SyncErrorKind.failure);
      expect(countsAsSyncFailure(const ApiException(403, 'Ehhez nincs jogosultságod.')), isTrue);
    });

    test('másik útra vár, és a régi besorolás továbbra is igaz', () {
      expect(classifySyncError(const ApiException(409, 'x', body: {'code': 'OTHER_LEG_IN_PROGRESS'})), SyncErrorKind.waitOther);
      expect(countsAsSyncFailure(const ApiException(409, 'x', body: {'code': 'INSPECTION_EXISTS'})), isFalse);
      expect(countsAsSyncFailure(const ApiException(500, 'x')), isTrue);
    });

    test('az ütközés oka a másolathoz', () {
      expect(conflictReasonCode(const ApiException(409, 'x', body: {'code': 'INSPECTION_EXISTS'})), 'INSPECTION_EXISTS');
      expect(conflictReasonCode(const ApiException(403, 'x', body: {'detail': 'driver is not assigned to current leg'})), 'LEG_NOT_ASSIGNED');
    });
  });

  group('describeLegElsewhere', () {
    test('a fuvar még a sofőré és nincs lezárt jegyzőkönyv: nincs üzenet', () {
      expect(describeLegElsewhere({'state': 'MINE', 'pickup': null, 'dropoff': null}, phase: 'PICKUP'), isNull);
      expect(describeLegElsewhere({'state': 'UNKNOWN'}), isNull);
    });

    test('a másik készüléken már lezárt átvétel: érthető mondat, időponttal és készülékkel', () {
      final text = describeLegElsewhere({
        'state': 'MINE',
        'pickup': {'completedAt': '2026-12-09T11:29:18Z', 'deviceModel': 'samsung SM-A546B', 'byMe': true},
      }, phase: 'PICKUP')!;
      expect(text, contains('átvételét már lezárták'));
      expect(text, contains('másik készülékeden'));
      expect(text, contains('samsung SM-A546B'));
    });

    test('lezárt, lemondott, meghiúsult, elvett fuvar', () {
      expect(describeLegElsewhere({'state': 'DONE', 'dropoff': {'completedAt': '2026-12-09T12:09:52Z'}}), startsWith('Ezt a fuvart már leadtad'));
      expect(describeLegElsewhere({'state': 'CANCELLED'}), contains('lemondták'));
      expect(describeLegElsewhere({'state': 'FAILED'}), contains('meghiúsult'));
      expect(describeLegElsewhere({'state': 'NOT_MINE'}), contains('már nem a tiéd'));
    });
  });
}
