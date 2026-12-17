import 'package:flutter_test/flutter_test.dart';

import 'package:fleet_driver_app/models/models.dart';
import 'package:fleet_driver_app/models/trip_rules.dart';

DriverLeg _leg(String key, String status, DateTime? start) => DriverLeg.fromJson({
      'legKey': key,
      'status': status,
      'sequenceNo': 1,
      'orderVehicleId': 'ov-$key',
      'registrationNumber': 'ABC-$key',
      'orderNo': 'FO-1',
      'serviceOrgId': '2',
      'fromAddress': 'A',
      'toAddress': 'B',
      'plannedStart': start?.toUtc().toIso8601String(),
    });

void main() {
  final now = DateTime(2026, 9, 28, 9, 0);

  test('sorrend figyelmeztetés: a korábbra tervezett, még át nem vett út (mai vagy lekésett)', () {
    final aimg = _leg('aimg', 'ASSIGNED', DateTime(2026, 9, 28, 13, 30));
    final aahk = _leg('aahk', 'ASSIGNED', DateTime(2026, 9, 28, 15, 0));
    final lekesett = _leg('lekesett', 'ASSIGNED', DateTime(2026, 9, 27, 10));
    expect(earlierWaitingLeg([aimg, aahk], aahk, now)?.legKey, 'aimg');
    expect(earlierWaitingLeg([aimg, aahk], aimg, now), isNull);
    expect(earlierWaitingLeg([aimg, aahk, lekesett], aahk, now)?.legKey, 'lekesett');
  });

  test('sorrend figyelmeztetés nincs: elindult, kész, holnapi, időpont nélküli vagy csak dátumos korábbi út', () {
    final aahk = _leg('aahk', 'ASSIGNED', DateTime(2026, 9, 28, 15, 0));
    expect(earlierWaitingLeg([aahk, _leg('uton', 'IN_PROGRESS', DateTime(2026, 9, 28, 8))], aahk, now), isNull);
    expect(earlierWaitingLeg([aahk, _leg('kesz', 'COMPLETED', DateTime(2026, 9, 28, 8))], aahk, now), isNull);
    expect(earlierWaitingLeg([aahk, _leg('nincs', 'ASSIGNED', null)], aahk, now), isNull);
    final tbd = DriverLeg.fromJson({
      'legKey': 'tbd', 'status': 'ASSIGNED', 'sequenceNo': 1, 'orderVehicleId': 'ov-tbd', 'registrationNumber': 'TBD-1', 'orderNo': 'FO-1',
      'serviceOrgId': '2', 'fromAddress': 'A', 'toAddress': 'B', 'plannedStart': DateTime(2026, 9, 28).toUtc().toIso8601String(), 'plannedTimeTbd': 1,
    });
    expect(earlierWaitingLeg([aahk, tbd], aahk, now), isNull);
    // Az időpont nélküli indítandó útnál nincs mihez mérni.
    final idoNelkul = _leg('x', 'ASSIGNED', null);
    expect(earlierWaitingLeg([idoNelkul, aahk], idoNelkul, now), isNull);
    // Holnapi út indításakor (időpont módosítás után) a mai korábbi út figyelmeztet.
    final holnap = _leg('holnap', 'ASSIGNED', DateTime(2026, 9, 29, 8));
    expect(earlierWaitingLeg([holnap, aahk], holnap, now)?.legKey, 'aahk');
  });

  test('későbbi napra tervezett út ma nem indítható; ma este és a lekésett igen', () {
    expect(plannedForLaterDay(DateTime(2026, 9, 30, 8), now), isTrue);
    expect(plannedForLaterDay(DateTime(2026, 9, 29, 0, 5), now), isTrue);
    expect(plannedForLaterDay(DateTime(2026, 9, 28, 23, 30), now), isFalse);
    expect(plannedForLaterDay(DateTime(2026, 9, 27, 8), now), isFalse);
    expect(plannedForLaterDay(null, now), isFalse);
  });

  test('a mai munka: ami fut elöl, aztán időrendben a mai és a lekésett; holnapi és kész nincs benne', () {
    final legs = [
      _leg('holnap', 'ASSIGNED', DateTime(2026, 9, 29, 8)),
      _leg('delutan', 'ASSIGNED', DateTime(2026, 9, 28, 15)),
      _leg('lekesett', 'ASSIGNED', DateTime(2026, 9, 27, 10)),
      _leg('kesz', 'COMPLETED', DateTime(2026, 9, 28, 7)),
      _leg('uton', 'IN_PROGRESS', DateTime(2026, 9, 28, 16)),
    ];
    expect(todaysWork(legs, now).map((l) => l.legKey), ['uton', 'lekesett', 'delutan']);
    expect(nextLaterTrip(legs, now)?.legKey, 'holnap');
    expect(laterTrips([...legs, _leg('holnapuan', 'ASSIGNED', DateTime(2026, 9, 30, 7))], now).map((l) => l.legKey), ['holnap', 'holnapuan']);
    expect(isOverdue(legs[2], now), isTrue);
    expect(isOverdue(legs[1], now), isFalse);
  });

  test('egyszerre egy út fut: a másik indítását ez tiltja', () {
    final legs = [_leg('a', 'IN_PROGRESS', null), _leg('b', 'ASSIGNED', null)];
    expect(runningLeg(legs, except: 'b')?.legKey, 'a');
    expect(runningLeg(legs, except: 'a'), isNull);
  });
}
