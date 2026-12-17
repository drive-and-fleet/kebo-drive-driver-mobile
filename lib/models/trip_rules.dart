import 'models.dart';

/// A sofőr napja: mit csinálhat most, és mi vár rá. Tiszta függvények (tesztelhetők),
/// a „Ma” képernyő és az indítás tiltása is ezekből dolgozik.

DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);

/// Későbbi napra tervezett út: ma még nem vehető át (előbb az időpontját kell módosítani).
bool plannedForLaterDay(DateTime? plannedStart, DateTime now) =>
    plannedStart != null && _day(plannedStart.toLocal()).isAfter(_day(now));

/// Korábbi napra tervezett, de még át nem vett út (lekésett): ma is elvihető.
bool isOverdue(DriverLeg leg, DateTime now) =>
    leg.status == 'ASSIGNED' && leg.plannedStart != null && _day(leg.plannedStart!.toLocal()).isBefore(_day(now));

/// Az az út, amelyikkel a sofőr éppen úton van (egyszerre legfeljebb egy lehet).
DriverLeg? runningLeg(Iterable<DriverLeg> legs, {String? except}) {
  for (final leg in legs) {
    if (leg.status == 'IN_PROGRESS' && leg.legKey != except) return leg;
  }
  return null;
}

/// Mikor kezdődik az út a sorrend szempontjából: a csak dátummal megadott út
/// („időpont egyeztetés alatt”) a nap végére számít, hogy ne előzzön meg minden mai utat.
DateTime? _orderTime(DriverLeg leg) {
  final t = leg.plannedStart?.toLocal();
  if (t == null) return null;
  return leg.plannedTimeTbd ? DateTime(t.year, t.month, t.day, 23, 59) : t;
}

/// Sorrend figyelmeztetéshez: van-e a sofőrnek a most indítandónál korábbra
/// tervezett, még át nem vett útja (mai vagy lekésett). A legkorábbit adja; ha nincs,
/// vagy az indítandó útnak nincs időpontja, null. (Így vehető észre, ha a listában
/// rossz autót nyitott meg.)
DriverLeg? earlierWaitingLeg(Iterable<DriverLeg> legs, DriverLeg starting, DateTime now) {
  final mine = _orderTime(starting);
  if (mine == null) return null;
  final earlier = legs.where((l) {
    if (l.legKey == starting.legKey || l.status != 'ASSIGNED') return false;
    if (plannedForLaterDay(l.plannedStart, now)) return false;
    final t = _orderTime(l);
    return t != null && t.isBefore(mine);
  }).toList()
    ..sort(_byStart);
  return earlier.isEmpty ? null : earlier.first;
}

int _byStart(DriverLeg a, DriverLeg b) {
  final x = a.plannedStart, y = b.plannedStart;
  if (x == null && y == null) return a.sequenceNo.compareTo(b.sequenceNo);
  if (x == null) return 1;
  if (y == null) return -1;
  final c = x.compareTo(y);
  return c != 0 ? c : a.sequenceNo.compareTo(b.sequenceNo);
}

/// A mai teendő utak időrendben: ami fut, a mára tervezett, a lekésett és az
/// időpont nélküli. Későbbi napra tervezett és kész út nincs benne.
List<DriverLeg> todaysWork(Iterable<DriverLeg> legs, DateTime now) {
  final list = legs.where((l) {
    if (l.status == 'IN_PROGRESS') return true;
    if (l.status != 'ASSIGNED') return false;
    return !plannedForLaterDay(l.plannedStart, now);
  }).toList()
    // Ami fut, az mindig elöl; utána időrendben.
    ..sort((a, b) {
      final running = (a.status == 'IN_PROGRESS' ? 0 : 1).compareTo(b.status == 'IN_PROGRESS' ? 0 : 1);
      return running != 0 ? running : _byStart(a, b);
    });
  return list;
}

/// A sofőr későbbi napra tervezett (még át nem vett) útjai, felvételi idő szerint.
List<DriverLeg> laterTrips(Iterable<DriverLeg> legs, DateTime now) =>
    legs.where((l) => l.status == 'ASSIGNED' && plannedForLaterDay(l.plannedStart, now)).toList()..sort(_byStart);

/// A következő, későbbi napra tervezett út.
DriverLeg? nextLaterTrip(Iterable<DriverLeg> legs, DateTime now) {
  final later = laterTrips(legs, now);
  return later.isEmpty ? null : later.first;
}
