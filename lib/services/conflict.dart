import '../api/http_api.dart';

/// Mit jelent egy sikertelen szinkronlépés – ebből dől el, hogy a sor vár,
/// újrapróbál, vagy a munkát félreteszi (elutasított másolatként felküldi).
enum SyncErrorKind {
  /// Nincs hálózat vagy a szerver nem válaszolt: magától rendeződik.
  offline,
  /// Lejárt belépés vagy felfüggesztett fiók: belépés után megy tovább.
  waitAuth,
  /// Egy másik feltöltésre / másik útra vár: magától rendeződik.
  waitOther,
  /// A fuvar közben máshol lezárult, vagy már nem a sofőré: soha nem fog
  /// sikerülni, a munka elutasított másolatként felmegy, és a sor továbbmegy.
  elsewhere,
  /// Valódi hiba: számít a 3 sikertelen próbába.
  failure,
}

String? _code(ApiException e) {
  final body = e.body;
  return body is Map && body['code'] != null ? '${body['code']}' : null;
}

/// Az eredeti (angol) szerverüzenet: a régi szerver még kód nélkül küldte.
String _detail(ApiException e) {
  final body = e.body;
  final detail = body is Map ? body['detail'] : null;
  return '${detail is List ? detail.join(' ') : detail ?? ''} ${e.message}';
}

SyncErrorKind classifySyncError(Object error, {bool isSyncWait = false}) {
  if (isSyncWait) return SyncErrorKind.waitOther;
  if (error is! ApiException) return SyncErrorKind.failure;
  final code = _code(error);
  if (error.statusCode == 0) return SyncErrorKind.offline;
  if (error.statusCode == 401) return SyncErrorKind.waitAuth;
  if (code == 'LEG_NOT_ASSIGNED' || code == 'INSPECTION_EXISTS' || code == 'LEG_CLOSED') return SyncErrorKind.elsewhere;
  if (code == 'OTHER_LEG_IN_PROGRESS') return SyncErrorKind.waitOther;
  if (code == 'ACCOUNT_INACTIVE') return SyncErrorKind.waitAuth;
  if (error.statusCode == 403) {
    final detail = _detail(error);
    // A régi szerver: a „már nem a tiéd” is 403 volt – ez nem belépési hiba.
    if (detail.contains('not assigned to current leg') || detail.contains('not assigned to driver')) return SyncErrorKind.elsewhere;
    if (detail.contains('not ACTIVE') || detail.contains('driver identity required')) return SyncErrorKind.waitAuth;
    return SyncErrorKind.failure;
  }
  return SyncErrorKind.failure;
}

/// A szerver ütközési oka a felküldött másolathoz (INSPECTION_EXISTS / LEG_NOT_ASSIGNED).
String conflictReasonCode(ApiException e) => _code(e) == 'INSPECTION_EXISTS' ? 'INSPECTION_EXISTS' : 'LEG_NOT_ASSIGNED';

String _when(Object? iso) {
  final t = iso == null ? null : DateTime.tryParse('$iso')?.toLocal();
  if (t == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.month)}.${two(t.day)}. ${two(t.hour)}:${two(t.minute)}';
}

String _protocolDetail(Object? protocol) {
  if (protocol is! Map) return '';
  final parts = [_when(protocol['completedAt']), if (protocol['deviceModel'] != null) '${protocol['deviceModel']}'].where((x) => x.isNotEmpty).toList();
  return parts.isEmpty ? '' : ' (${parts.join(', ')})';
}

/// Mi lett a fuvarral a szerver szerint – a sofőrnek szóló mondat, vagy null, ha
/// a fuvar még az övé, és (ha [phase] adott) ennek a fázisnak nincs lezárt jegyzőkönyve.
/// [state]: a `legs/:legKey/state` válasza.
String? describeLegElsewhere(Map<String, dynamic> state, {String? phase}) {
  switch ('${state['state']}') {
    case 'DONE':
      return state['dropoff'] != null
          ? 'Ezt a fuvart már leadtad${_protocolDetail(state['dropoff'])}.'
          : 'Ezt a fuvart már lezártad.';
    case 'CANCELLED':
      return 'Ezt a fuvart közben lemondták.';
    case 'FAILED':
      return 'Ezt a fuvart az iroda meghiúsultként lezárta.';
    case 'NOT_MINE':
      return 'Ez a fuvar közben már nem a tiéd (másik sofőr kapta meg, vagy levették rólad).';
    case 'MINE':
      if (phase == null) return null;
      final protocol = phase == 'PICKUP' ? state['pickup'] : state['dropoff'];
      if (protocol == null) return null;
      final kind = phase == 'PICKUP' ? 'átvételét' : 'leadását';
      final where = protocol is Map && protocol['byMe'] == true ? ' (lehet, hogy a másik készülékeden)' : '';
      return 'Ennek a fuvarnak az $kind már lezárták$where${_protocolDetail(protocol)}.';
    default:
      return null;
  }
}
