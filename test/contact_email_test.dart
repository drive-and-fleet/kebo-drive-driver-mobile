import 'package:flutter_test/flutter_test.dart';

import 'package:fleet_driver_app/models/models.dart';

Map<String, dynamic> _json([Map<String, dynamic> extra = const {}]) => {
      'legKey': 'k1', 'status': 'ASSIGNED', 'sequenceNo': 2, 'orderVehicleId': 'ov', 'registrationNumber': 'ABC123',
      'orderNo': 'O-1', 'serviceOrgId': '2', 'fromAddress': 'Szerviz, Budapest', 'toAddress': 'Telephely, Budaörs',
      'plannedStart': '2026-12-09T23:00:00.000Z',
      ...extra,
    };

void main() {
  test('az átadó és az átvevő e-mailje, és a csak napos időpont a szerverről és a gyorsítótárból is megmarad', () {
    final leg = DriverLeg.fromJson(_json({
      'fromContactEmail': 'atado@szerviz.hu', 'toContactEmail': 'atvevo@ceg.hu', 'plannedTimeTbd': 1, 'formsVersion': '20261211204904000',
    }));
    expect(leg.fromContactEmail, 'atado@szerviz.hu');
    expect(leg.toContactEmail, 'atvevo@ceg.hu');
    expect(leg.plannedTimeTbd, isTrue);
    expect(leg.formsVersion, '20261211204904000');

    final cached = DriverLeg.fromCacheMap(leg.toCacheMap());
    expect(cached.fromContactEmail, 'atado@szerviz.hu');
    expect(cached.toContactEmail, 'atvevo@ceg.hu');
    expect(cached.plannedTimeTbd, isTrue);
    expect(cached.copyWithStatus('IN_PROGRESS').toContactEmail, 'atvevo@ceg.hu');
  });

  test('a régi szervertől (a mezők nélkül) nincs e-mail és pontos az időpont', () {
    final leg = DriverLeg.fromJson(_json());
    expect(leg.fromContactEmail, isNull);
    expect(leg.toContactEmail, isNull);
    expect(leg.plannedTimeTbd, isFalse);
    expect(leg.formsVersion, isNull);
  });

  test('csak napos időpontnál a felirat „időpont egyeztetés alatt”, különben nap és óra', () {
    final tbd = DriverLeg.fromJson(_json({'plannedTimeTbd': true}));
    expect(tbd.plannedLabel, endsWith('– időpont egyeztetés alatt'));
    final exact = DriverLeg.fromJson(_json({'plannedStart': '2026-12-10T07:30:00.000Z'}));
    expect(exact.plannedLabel, matches(RegExp(r'^\d{2}\.\d{2}\. \d{2}:\d{2}$')));
    expect(DriverLeg.fromJson(_json({'plannedStart': null})).plannedLabel, '');
  });
}
