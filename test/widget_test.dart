import 'package:flutter_test/flutter_test.dart';

import 'package:fleet_driver_app/api/http_api.dart';
import 'package:fleet_driver_app/models/local_models.dart';
import 'package:fleet_driver_app/services/sync_service.dart';

SyncOperation op({required String state, required int attempts, required DateTime updatedAt}) => SyncOperation(
      id: 'op-1',
      operationType: 'SYNC_INSPECTION',
      entityId: 'draft-1',
      state: state,
      attempts: attempts,
      createdAt: updatedAt,
      updatedAt: updatedAt,
    );

void main() {
  final now = DateTime.utc(2026, 1, 1, 12, 0, 0);

  test('a PENDING művelet mindig esedékes', () {
    expect(syncOperationDue(op(state: 'PENDING', attempts: 0, updatedAt: now), now), isTrue);
  });

  test('sikertelen próbák után: 1 perc, majd 5 perc várakozás', () {
    final first = op(state: 'ERROR', attempts: 1, updatedAt: now);
    expect(syncOperationDue(first, now.add(const Duration(seconds: 59))), isFalse);
    expect(syncOperationDue(first, now.add(const Duration(minutes: 1))), isTrue);
    final second = op(state: 'ERROR', attempts: 2, updatedAt: now);
    expect(syncOperationDue(second, now.add(const Duration(minutes: 4))), isFalse);
    expect(syncOperationDue(second, now.add(const Duration(minutes: 5))), isTrue);
  });

  test('az elakadt művelet nem ragad be: félóránként újra próbálkozik', () {
    final stuck = op(state: 'CONFLICT', attempts: 3, updatedAt: now);
    expect(syncOperationDue(stuck, now.add(const Duration(minutes: 29))), isFalse);
    expect(syncOperationDue(stuck, now.add(const Duration(minutes: 30))), isTrue);
  });

  test('nem számít sikertelen próbának: nincs hálózat, lejárt belépés, várakozás', () {
    expect(countsAsSyncFailure(ApiException(0, 'A szerver nem érhető el')), isFalse);
    expect(countsAsSyncFailure(ApiException(401, 'unauthorized')), isFalse);
    expect(countsAsSyncFailure(ApiException(409, 'másik út fut', body: {'code': 'OTHER_LEG_IN_PROGRESS'})), isFalse);
    expect(countsAsSyncFailure(const SyncWait('a forrás még nincs fent')), isFalse);
  });

  test('számít: a szerver elutasította (pl. lemondott út), szerverhiba, hiányzó fájl', () {
    expect(countsAsSyncFailure(ApiException(409, 'leg cannot start')), isTrue);
    expect(countsAsSyncFailure(ApiException(500, 'Internal server error')), isTrue);
    expect(countsAsSyncFailure(StateError('Fotófájl nem található')), isTrue);
    expect(syncMaxFailures, 3);
  });
}
