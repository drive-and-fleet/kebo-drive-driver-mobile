import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../api/driver_api.dart';
import '../api/http_api.dart';
import '../local/local_repository.dart';
import '../logging/app_log.dart';
import '../models/local_models.dart';
import 'conflict.dart';
import 'log_uploader.dart';

/// Ennyi sikertelen próba után a művelet elakadtnak számít: hibára áll, és
/// az app automatikus hibajelentést küld.
const syncMaxFailures = 3;

/// Mikor próbálja újra a szinkron a műveletet a legutóbbi próba után.
/// - PENDING: azonnal.
/// - ERROR: az 1. sikertelen próba után 1 perc, a 2. után 5 perc; a nem számító
///   hiba (nincs hálózat, másik útra vár) után fél perc.
/// - CONFLICT (elakadt, 3 sikertelen próba után): félóránként csendben újra, mert
///   az iroda közben rendbe teheti (pl. visszaállítja a véletlenül lemondott utat).
///   Újabb hibajelentést nem küld.
/// Pure and top-level so it can be checked without a database or a server.
Duration syncRetryDelay(SyncOperation operation) => switch (operation.state) {
      'PENDING' => Duration.zero,
      'CONFLICT' => const Duration(minutes: 30),
      _ => switch (operation.attempts) {
          0 => const Duration(seconds: 30),
          1 => const Duration(minutes: 1),
          _ => const Duration(minutes: 5),
        },
    };

bool syncOperationDue(SyncOperation operation, DateTime now) =>
    now.difference(operation.updatedAt) >= syncRetryDelay(operation);

/// Nem hiba, hanem várakozás: a művelet egy másik feltöltésre vár (pl. a
/// másolás forrására). Nem számít sikertelen próbának.
class SyncWait implements Exception {
  const SyncWait(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Számít-e a hiba a 3 sikertelen próbába. Nem számít: nincs hálózat vagy a
/// szerver nem válaszolt (0), lejárt bejelentkezés (401/403), vagy a művelet
/// egy másik útra / feltöltésre vár — ezek maguktól rendeződnek, és nem
/// szabad miattuk hibajelentést küldeni.
/// Az üzenet vége, ha a készüléken rögzített munka elutasított másolatként felment.
const savedForOffice = 'Az ezen a készüléken rögzített adatokat elmentettük az irodának, itt nincs vele teendőd.';

/// A „máshol lezárt / már nem a tiéd” ütközés sem számít: soha nem sikerülne, ezért
/// a munka elutasított másolatként felmegy, és a sor továbbmegy (lásd [classifySyncError]).
bool countsAsSyncFailure(Object error) =>
    classifySyncError(error, isSyncWait: error is SyncWait) == SyncErrorKind.failure;

/// A szerver stabil hibakóddal jelzi a lezárt jegyzőkönyvet; a régi szerver
/// csak az üzenetet küldte.
bool isInspectionClosed(ApiException e) {
  if (e.statusCode != 409) return false;
  final body = e.body;
  if (body is Map && body['code'] == 'INSPECTION_CLOSED') return true;
  return e.message.contains('inspection closed');
}

/// Az indítást a szerver visszautasította, mert egy másik út még fut nála (a
/// lezárása még nem ért fel). Ez nem hiba: az előző út lezárása után magától
/// sikerül, ezért nem számít a sikertelen próbák közé.
bool waitsForOtherLeg(ApiException e) {
  final body = e.body;
  return e.statusCode == 409 && body is Map && body['code'] == 'OTHER_LEG_IN_PROGRESS';
}

/// A saveValues payload: csak a jegyzőkönyv fázisába tartozó mezők (ha a form
/// ismert), és üres értéket nem küld — mindkettőt véglegesen elutasítaná a
/// szerver, és a teljes feltöltés elakadna.
List<Map<String, dynamic>> inspectionValuesPayload(Map<String, Map<String, dynamic>> values, Set<String> phaseFieldIds) {
  final result = <Map<String, dynamic>>[];
  for (final entry in values.entries) {
    if (phaseFieldIds.isNotEmpty && !phaseFieldIds.contains(entry.key)) continue;
    final row = entry.value;
    final optionIds = (row['option_ids'] as List? ?? const []).map((id) => '$id').toList();
    final number = LocalRepository.normalizeNumber(row['value_number']);
    final text = row['value_text'];
    final item = <String, dynamic>{
      'fieldDefinitionId': entry.key,
      if (text != null && '$text'.isNotEmpty) 'valueText': text,
      if (number != null) 'valueNumber': number,
      if (row['value_boolean'] != null) 'valueBoolean': row['value_boolean'] == 1 || row['value_boolean'] == true,
      if (row['value_date'] != null && '${row['value_date']}'.isNotEmpty) 'valueDate': row['value_date'],
      if (row['value_datetime'] != null && '${row['value_datetime']}'.isNotEmpty) 'valueDatetime': row['value_datetime'],
      if (optionIds.isNotEmpty) 'optionIds': optionIds,
    };
    if (item.length == 1) continue;
    result.add(item);
  }
  return result;
}

class SyncService extends ChangeNotifier {
  SyncService(this.api, this.local);
  final DriverApi api;
  final LocalRepository local;

  bool _running = false;
  bool _again = false;
  Future<void>? _inFlight;
  int _pending = 0;
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  Timer? _timer;

  bool get running => _running;
  int get pending => _pending;

  /// Elakadt feltöltésnél hívódik (a hibajelentés szövegével); az AppServices köti be.
  Future<Object?> Function(String description)? onStuck;

  /// A készülék naplója: egy szinkronkör után (ritkítva), ütközéskor és elakadáskor azonnal megy.
  LogUploader? logs;

  /// Ütközéskor (a fuvart máshol lezárták / már nem a sofőré): a munkalista frissül, és a sofőr üzenetet kap.
  void Function(String legKey, String message)? onConflict;
  final List<String> _unsentReports = [];

  Future<void> initialize() async {
    await local.resetStuckRunningOperations();
    await refreshCount();
    log.info('sync', 'Indulás: $_pending függő művelet');
    _connectivity = Connectivity().onConnectivityChanged.listen((results) {
      log.info('net', 'Hálózat: ${results.map((r) => r.name).join(', ')}');
      if (!results.contains(ConnectivityResult.none)) unawaited(run());
    });
    // ponytail: foreground periodic retry, not a background task. A closed-app
    // sync needs WorkManager/BGTaskScheduler; add that if drivers need it.
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => unawaited(run()));
  }

  Future<void> disposeService() async {
    await _connectivity?.cancel();
    _timer?.cancel();
  }

  Future<void> refreshCount() async {
    _pending = await local.pendingCount();
    notifyListeners();
  }

  /// Ha épp fut egy szinkron, a hívás nem vész el: megjelöli, hogy még egy kör
  /// kell, és a futó szinkronra várakozik. Enélkül a "Jegyzőkönyv lezárása"
  /// első megnyomása csendben nem csinált semmit, ha a percenkénti időzítő
  /// épp benne volt egy körben.
  Future<void> run() {
    if (_running) {
      _again = true;
      return _inFlight!;
    }
    return _inFlight = _drain();
  }

  Future<void> _drain() async {
    _running = true;
    notifyListeners();
    try {
      do {
        _again = false;
        await _pass();
      } while (_again);
    } finally {
      _running = false;
      await refreshCount();
    }
    // Csak ha volt mit feltölteni (a hálózat amúgy is aktív volt): nem kelt külön forgalmat.
    if (_didWork) unawaited(logs?.maybeSend(why: 'szinkron'));
    _didWork = false;
  }

  bool _didWork = false;

  Future<void> _pass() async {
    // A sorrend utanként kötelező (jegyzőkönyv → indítás → jegyzőkönyv →
    // lezárás): egy út első el nem végzett művelete (ütközés, hiba vagy
    // még le nem telt backoff) az út összes későbbi műveletét visszatartja.
    // Más utak műveleteit viszont nem — azok függetlenek.
    final blocked = <String>{};
    final operations = await local.pendingOperations();
    if (operations.isNotEmpty) {
      _didWork = true;
      log.info('sync', 'Szinkron kör: ${operations.length} függő művelet');
    }
    for (final operation in operations) {
      final leg = operation.legKey ?? operation.entityId;
      final what = '${operation.operationType} ${operation.entityId} (út $leg, eddig ${operation.attempts} sikertelen próba)';
      if (blocked.contains(leg)) continue;
      if (!_isDue(operation)) {
        blocked.add(leg);
        continue;
      }
      if (operation.state == 'CONFLICT') log.info('sync', 'Elakadt művelet újrapróbálása: $what');
      log.info('sync', 'Indul: $what');
      await local.operationRunning(operation.id);
      await refreshCount();
      try {
        switch (operation.operationType) {
          case 'START_LEG':
            await _legTransition(operation.entityId, 'IN_PROGRESS', () => api.start(operation.entityId));
            break;
          case 'SYNC_INSPECTION':
            await _syncInspection(operation.entityId);
            break;
          case 'COMPLETE_LEG':
            await _legTransition(operation.entityId, 'COMPLETED', () => api.complete(operation.entityId));
            break;
          case 'UPDATE_VEHICLE':
            final changes = Map<String, dynamic>.from(jsonDecode(operation.payload ?? '{}') as Map);
            await api.updateLegVehicle(operation.entityId, {for (final e in changes.entries) e.key: e.value?.toString()});
            break;
          case 'RESCHEDULE_LEG':
            await api.rescheduleLeg(operation.entityId, Map<String, dynamic>.from(jsonDecode(operation.payload ?? '{}') as Map));
            break;
          case 'CORRECT_INSPECTION':
            await _correctInspection(operation.entityId, Map<String, dynamic>.from(jsonDecode(operation.payload ?? '{}') as Map));
            break;
          case 'UPLOAD_REJECTED_COPY':
            await _uploadRejectedCopy(operation);
            break;
          case 'CREATE_ORDER':
            final created = await api.createOrder(Map<String, dynamic>.from(jsonDecode(operation.payload ?? '{}') as Map));
            final realKey = '${created['legKey']}';
            await local.remapLegKey(operation.entityId, realKey, orderNo: '${created['orderNo']}');
            log.info('sync', 'Új fuvar létrehozva a szerveren: ${created['orderNo']} (út $realKey)');
            // Az út többi művelete még a régi azonosítót ismeri ebben a körben:
            // a következő kör már a szerverével viszi tovább.
            blocked.add(leg);
            _again = true;
            break;
          default:
            throw StateError('Ismeretlen sync művelet: ${operation.operationType}');
        }
        await local.operationDone(operation.id);
        log.info('sync', 'Kész: $what');
      } catch (e, stack) {
        blocked.add(leg);
        if (e is ApiException &&
            operation.operationType != LocalRepositoryConflicts.conflictOperation &&
            classifySyncError(e) == SyncErrorKind.elsewhere) {
          // A fuvart közben máshol lezárták, vagy már nem a sofőré: ez soha nem sikerülne.
          // A munka elutasított másolatként felmegy (semmi nem vész el), és a sor továbbmegy.
          final cached = await local.cachedLeg(leg);
          final base = '${cached?.registrationNumber ?? 'Fuvar'}: ${e.message}';
          final copies = await local.convertLegToRejectedCopies(leg, reasonCode: conflictReasonCode(e), message: base);
          final text = copies > 0 ? '$base $savedForOffice' : base;
          await local.addConflictNotice(leg, text);
          log.warn('sync', 'Ütközés, a fuvar munkája félretéve ($copies másolat felküldésre vár): $what — HTTP ${e.statusCode}', e.message);
          _again = true;
          onConflict?.call(leg, text);
          unawaited(logs?.maybeSend(force: true, why: 'ütközés'));
          await refreshCount();
          continue;
        }
        final message = e is ApiException ? e.message : e.toString();
        final counted = countsAsSyncFailure(e);
        final failures = operation.attempts + (counted ? 1 : 0);
        final stuck = counted && failures >= syncMaxFailures;
        final code = e is ApiException ? ' — HTTP ${e.statusCode}' : '';
        if (e is ApiException || e is SyncWait) {
          log.warn('sync', '${counted ? 'Hiba ($failures. sikertelen próba)' : 'Vár'}: $what$code', message);
        } else {
          log.error('sync', 'Hiba ($failures. sikertelen próba): $what', e, stack);
        }
        await local.operationError(operation.id, message, counted: counted, stuck: stuck);
        if (stuck && failures == syncMaxFailures) {
          unawaited(logs?.maybeSend(force: true, why: 'elakadás'));
          log.warn('sync', 'Elakadt $syncMaxFailures sikertelen próba után, automatikus hibajelentés: $what', message);
          _unsentReports.add('Automatikus hibajelentés: a feltöltés elakadt $syncMaxFailures sikertelen próba után.\n'
              'Művelet: ${operation.operationType} ${operation.entityId}\n'
              'Út: $leg\n'
              'Utolsó hiba$code: $message');
        }
        if (e is ApiException && e.statusCode == 0) break; // no network: keep the remaining queue untouched
      } finally {
        await refreshCount();
      }
    }
    await _sendReports();
  }

  /// A hibajelentés hálózat nélkül nem megy el: a következő körben újra próbálja.
  Future<void> _sendReports() async {
    final send = onStuck;
    while (send != null && _unsentReports.isNotEmpty) {
      try {
        final id = await send(_unsentReports.first);
        _unsentReports.removeAt(0);
        log.info('bug', 'Automatikus hibajelentés beküldve: $id');
      } catch (e) {
        log.warn('bug', 'Automatikus hibajelentés beküldése nem sikerült, később újra', e);
        break;
      }
    }
  }

  /// A szerver oldali indítás/lezárás idempotens (a már célállapotban lévő
  /// útra sem dob ütközést), így itt elég a hívás után a lokális státuszt
  /// a szerveréhez igazítani.
  Future<void> _legTransition(String legKey, String target, Future<void> Function() call) async {
    await call();
    await local.updateLegStatus(legKey, target);
  }

  bool _isDue(SyncOperation operation) => syncOperationDue(operation, DateTime.now().toUtc());

  /// A lezárt jegyzőkönyv javítása: a telefonon lévő (már javított) értékek mennek fel.
  /// A jegyzőkönyv maga ugyanazon az úton korábban áll a sorban, így itt már fent van.
  Future<void> _correctInspection(String localId, Map<String, dynamic> payload) async {
    final draft = await local.inspection(localId);
    if (draft == null) throw StateError('Hiányzó lokális jegyzőkönyv: $localId');
    final serverId = draft.serverId;
    if (serverId == null) throw const SyncWait('A jegyzőkönyv még nincs fent a szerveren; a javítás utána megy.');
    final result = await api.correctInspection(
      serverId,
      inspectionValuesPayload(await local.inspectionValues(localId), await local.phaseFieldIds(draft.formTypeId, draft.inspectionType)),
      generalNote: draft.generalNote,
      reason: payload['reason'] as String?,
      deviceOperationId: '${payload['deviceOperationId']}',
    );
    log.info('sync', 'Jegyzőkönyv javítva a szerveren: $serverId (${result['changed'] == true ? '${result['correctionNo']}. javítás' : 'nem volt változás'})');
  }

  Future<void> _syncInspection(String localId) async {
    final draft = await local.inspection(localId);
    if (draft == null) throw StateError('Hiányzó lokális jegyzőkönyv: $localId');
    if (draft.status == 'SYNCED') return;
    try {
      await _uploadInspection(localId);
    } on ApiException catch (e) {
      if (!isInspectionClosed(e)) rethrow;
      // A szerveren már lezárt (pl. a lezárás válasza elveszett). Ez csak akkor
      // jelenti, hogy minden fent van, ha a telefonon nem maradt feltöltetlen
      // elem — különben ütközés, amit a sofőrnek látnia kell.
      final left = await local.unsyncedItemCount(localId);
      if (left > 0) {
        throw ApiException(409, 'A jegyzőkönyv a szerveren már lezárt, de $left elem nem került fel.', body: e.body);
      }
    }
    await local.markInspectionSynced(localId);
  }

  /// Lokális forrásból másolt jegyzőkönyv: a szerver a forrás szerveroldali
  /// példányából másol. A forrás az autó közvetlenül előző jegyzőkönyve; ha az
  /// egy másik úté és még nincs fent, ez a művelet hibával visszalép, és a
  /// következő körben (a forrás feltöltése után) megy tovább.
  Future<String?> _copySource(LocalInspectionDraft draft) async {
    if (draft.copyFromServerId != null) return draft.copyFromServerId;
    final sourceId = draft.copyFromLocalId;
    if (sourceId == null) return null;
    final source = await local.inspection(sourceId);
    if (source == null || source.status == 'REJECTED') {
      // A forrás egy máshol lezárt fuvar félretett példánya volt: nem vár rá a végtelenségig,
      // másolás nélkül megy fel (a kitöltött adatok így is a jegyzőkönyvben vannak).
      log.warn('sync', 'A másolás forrása félretett vagy hiányzik ($sourceId): másolás nélkül megy fel');
      return null;
    }
    if (source.status != 'SYNCED' || source.serverId == null) {
      throw const SyncWait('A másolás forrása még nincs feltöltve a szerverre.');
    }
    return source.serverId;
  }

  Future<void> _uploadInspection(String localId) async {
    var draft = await local.inspection(localId);
    if (draft == null) throw StateError('Hiányzó lokális jegyzőkönyv: $localId');

    var serverId = draft.serverId;
    log.info('sync', 'Jegyzőkönyv feltöltése: ${draft.inspectionType} $localId, út ${draft.legKey}${serverId == null ? '' : ', szerver $serverId'}');
    if (serverId == null) {
      serverId = await api.createInspection(
        legKey: draft.legKey,
        formTypeId: draft.formTypeId,
        inspectionType: draft.inspectionType,
        deviceOperationId: draft.localId,
        copyFromInspectionId: await _copySource(draft),
      );
      await local.markInspectionServerId(localId, serverId);
      log.info('sync', 'Jegyzőkönyv létrehozva a szerveren: $serverId');
      draft = (await local.inspection(localId))!;
    }

    await api.saveValues(serverId, inspectionValuesPayload(
      await local.inspectionValues(localId),
      await local.phaseFieldIds(draft.formTypeId, draft.inspectionType),
    ), generalNote: draft.generalNote);

    var damages = await local.damages(localId);
    for (final damage in damages.where((d) => !d.baseline && d.serverId == null)) {
      final id = await api.addDamage(serverId, {
        if (damage.damageType != null) 'damageType': damage.damageType,
        if (damage.location != null) 'location': damage.location,
        'description': damage.description,
        if (damage.severity != null) 'severity': damage.severity,
        if (damage.isPreexisting != null) 'isPreexisting': damage.isPreexisting,
        'deviceOperationId': damage.localId,
      });
      await local.setDamageServerId(damage.localId, id);
    }
    damages = await local.damages(localId);
    final damageServerIds = {for (final d in damages) d.localId: d.serverId};

    for (final photo in (await local.photos(localId)).where((p) => !p.baseline && p.serverId == null)) {
      if (photo.localPath == null) throw StateError('Lokális fotófájl hiányzik: ${photo.localId}');
      final file = File(photo.localPath!);
      if (!await file.exists()) throw StateError('Fotófájl nem található: ${photo.localPath}');
      final contentType = p.extension(file.path).toLowerCase() == '.png' ? 'image/png' : 'image/jpeg';
      var storageKey = photo.storageKey;
      final presign = await api.presign(serverId, p.basename(file.path), contentType,
          kind: photo.damageLocalId == null ? 'PHOTO' : 'DAMAGE', storageKey: storageKey);
      if (storageKey == null) {
        storageKey = '${presign['storageKey']}';
        await local.reservePhotoKey(photo.localId, storageKey);
      }
      await api.uploadToPresignedUrl('${presign['uploadUrl']}', file, contentType);
      final damageId = photo.damageLocalId == null ? null : damageServerIds[photo.damageLocalId];
      final photoId = await api.addPhoto(serverId, {
        if (damageId != null) 'damageId': damageId,
        'storageKey': storageKey,
        'photoType': photo.photoType,
        'capturedAt': photo.capturedAt.toUtc().toIso8601String(),
      });
      await local.updatePhotoUpload(photo.localId, serverId: photoId, storageKey: storageKey);
      log.info('sync', 'Fotó feltöltve: ${photo.photoType}${photo.damageLocalId == null ? '' : ' (sérülés)'} → $photoId');
    }

    for (final signature in (await local.signatures(localId)).where((s) => s.serverId == null)) {
      final file = File(signature.localPath);
      if (!await file.exists()) throw StateError('Aláírásfájl nem található');
      var storageKey = signature.storageKey;
      final presign = await api.presign(serverId, p.basename(file.path), 'image/png', kind: 'SIGNATURE', storageKey: storageKey);
      if (storageKey == null) {
        storageKey = '${presign['storageKey']}';
        await local.reserveSignatureKey(signature.localId, storageKey);
      }
      await api.uploadToPresignedUrl('${presign['uploadUrl']}', file, 'image/png');
      final signatureId = await api.addSignature(serverId, {
        'signerName': signature.signerName,
        if (signature.signerRole != null) 'signerRole': signature.signerRole,
        'storageKey': storageKey,
        'signedAt': signature.signedAt.toUtc().toIso8601String(),
      });
      await local.updateSignatureUpload(signature.localId, serverId: signatureId, storageKey: storageKey);
      log.info('sync', 'Aláírás feltöltve → $signatureId');
    }

    // Hol volt a telefon a lezáráskor: a pont nélküli megálló innen kap térképi pontot.
    await api.completeInspection(serverId,
        position: await local.inspectionCompletionPosition(localId), signatureWaiver: (await local.inspection(localId))?.signatureWaiver);
    log.info('sync', 'Jegyzőkönyv lezárva a szerveren: $serverId');
  }

  /// Elutasított másolat: a készüléken maradt jegyzőkönyv (vagy függő módosítás)
  /// olvasható tartalma és a fotói, aláírásai a szerverre, utána törlődik a készülékről.
  /// Minden lépése megismételhető (a másolat a műveletazonosítóra idempotens).
  Future<void> _uploadRejectedCopy(SyncOperation operation) async {
    final legKey = operation.legKey;
    if (legKey == null) throw StateError('Az elutasított másolathoz nincs fuvar.');
    final meta = Map<String, dynamic>.from(jsonDecode(operation.payload ?? '{}') as Map);
    final entity = operation.entityId;
    final draft = await local.inspection(entity);
    final body = draft == null ? <String, dynamic>{} : await local.rejectedCopyPayload(entity);
    if (meta['pendingChanges'] != null) body['pendingChanges'] = meta['pendingChanges'];
    if (meta['message'] != null) body['message'] = meta['message'];
    if (meta['kind'] != null) body['kind'] = meta['kind'];
    if (meta['correctionReason'] != null) body['correctionReason'] = meta['correctionReason'];
    final copyId = await api.createRejectedCopy(legKey, {
      'deviceOperationId': 'rej-$entity',
      if (draft != null) 'inspectionType': draft.inspectionType,
      'reasonCode': '${meta['reasonCode'] ?? 'LEG_NOT_ASSIGNED'}',
      'payload': body,
      if (draft != null) 'localCompletedAt': draft.updatedAt.toUtc().toIso8601String(),
    });
    final media = <Map<String, dynamic>>[];
    if (draft != null) {
      for (final photo in (await local.photos(entity)).where((x) => !x.baseline && x.localPath != null)) {
        final file = File(photo.localPath!);
        if (!await file.exists()) continue;
        final contentType = p.extension(file.path).toLowerCase() == '.png' ? 'image/png' : 'image/jpeg';
        final presign = await api.presignRejected(copyId, p.basename(file.path), contentType);
        await api.uploadToPresignedUrl('${presign['uploadUrl']}', file, contentType);
        media.add({
          'kind': photo.damageLocalId == null ? 'PHOTO' : 'DAMAGE',
          'storageKey': '${presign['storageKey']}',
          'photoType': photo.photoType,
          'capturedAt': photo.capturedAt.toUtc().toIso8601String(),
        });
      }
      for (final signature in await local.signatures(entity)) {
        final file = File(signature.localPath);
        if (!await file.exists()) continue;
        final presign = await api.presignRejected(copyId, p.basename(file.path), 'image/png');
        await api.uploadToPresignedUrl('${presign['uploadUrl']}', file, 'image/png');
        media.add({'kind': 'SIGNATURE', 'storageKey': '${presign['storageKey']}', 'signerName': signature.signerName});
      }
    }
    await api.completeRejected(copyId, media);
    if (draft != null) {
      for (final path in await local.deleteInspectionCompletely(entity)) {
        try {
          await File(path).delete();
        } catch (_) {}
      }
    }
    log.info('sync', 'Elutasított másolat felküldve: $copyId (fuvar $legKey, ${media.length} kép), a készülékről törölve');
  }

  /// Kilépés mentőgombja: a 30 percnél régebben elakadt munka elutasított másolatként
  /// felmegy (semmi nem vész el), hogy a sofőr ki tudjon lépni. Visszaadja, hány fuvart érintett.
  Future<int> rescueStuckWork() async {
    final legs = await local.legsWithStuckWork();
    for (final leg in legs) {
      await local.convertLegToRejectedCopies(leg,
          reasonCode: 'RESCUE', message: 'A sofőr a kilépéskor mentette el a készüléken elakadt munkát.');
    }
    log.warn('sync', 'Kilépés előtti mentés: ${legs.length} fuvar elakadt munkája elutasított másolatként felküldésre vár');
    await run();
    return legs.length;
  }

  Future<void> retry(String operationId) async {
    log.info('sync', 'Kézi újrapróbálás: $operationId (a sikertelen próbák száma nulláról indul)');
    await local.retryOperation(operationId);
    await run();
  }
}
