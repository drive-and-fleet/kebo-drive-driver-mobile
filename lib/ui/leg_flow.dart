import 'package:flutter/material.dart';

import '../local/local_repository.dart';
import '../logging/app_log.dart';
import '../models/models.dart';
import '../models/trip_rules.dart';
import '../services/app_services.dart';
import 'screens/inspection_editor_screen.dart';
import 'screens/leg_detail_screen.dart';
import 'theme.dart';

/// A fuvar lépései egy helyen, hogy a „Most” képernyő és a fuvar adatlapja
/// ugyanúgy működjön: jegyzőkönyv indítása közvetlenül (külön Jegyzőkönyv oldal
/// nélkül), a lezárt jegyzőkönyv megtekintése és a fuvar leadása.

/// Az út következő lépése: átvétel (ASSIGNED) vagy leadás (IN_PROGRESS).
String? nextPhase(DriverLeg leg) => switch (leg.status) {
      'ASSIGNED' => 'PICKUP',
      'IN_PROGRESS' => 'DROPOFF',
      _ => null,
    };

/// Megnyitja a fázis jegyzőkönyvét: a meglévőt folytatja (vagy csak megmutatja, ha
/// már lezárt), különben újat kezd a szolgálat aktív típusával. A másolás alapból
/// be van kapcsolva ([copy]); ha nincs mit másolni, üresen indul.
/// A fuvar indítását / lezárását a jegyzőkönyv lezárása végzi (egy lokális tranzakció).
Future<void> runPhase(BuildContext context, AppServices services, DriverLeg leg, String phase, {bool copy = true}) async {
  log.info('work', '${phase == 'PICKUP' ? 'Fuvar indítása' : 'Fuvar lezárása'}: ${leg.legKey} (${leg.status}), másolás: ${copy ? 'be' : 'ki'}');
  if (phase == 'PICKUP') {
    final allowed = await _mayStart(context, services, leg);
    if (!allowed || !context.mounted) return;
    // Az időpont-módosítás után a friss adattal megy tovább.
    leg = await services.local.cachedLeg(leg.legKey) ?? leg;
    if (!context.mounted) return;
  }
  final existing = await services.local.inspectionForLeg(leg.legKey, phase);
  if (existing != null && existing.status != 'DRAFT') {
    // A jegyzőkönyv már lezárt, csak az állapotváltás maradt el (korábbi appverzió):
    // nem nyitjuk újra, csak a hiányzó lépést végezzük el.
    if (phase == 'PICKUP') {
      await services.work.startLeg(leg);
    } else {
      await services.work.completeLeg(leg);
    }
    return;
  }
  if (!context.mounted) return;
  // A leadás lezárása után a szerkesztő a „Kész” képernyőre vált (körfuvarnál ott a várakozás).
  await openInspection(context, services, leg, phase, copy: copy);
}

/// Átveheti-e most az autót. Ha nem, megmondja miért, és a megoldást is felkínálja:
/// a futó fuvar megnyitását, vagy későbbi napra tervezett útnál az időpont módosítását.
Future<bool> _mayStart(BuildContext context, AppServices services, DriverLeg leg) async {
  final blocker = await services.work.startBlocker(leg);
  if (blocker == null) return _confirmOrder(context, services, leg);
  log.info('work', 'Indítás nem engedélyezett: ${leg.legKey} – ${blocker.message}');
  if (!context.mounted) return false;
  final running = blocker.running;
  final action = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: const Icon(Icons.block, color: AppColors.signalRed, size: 36),
      title: Text(running != null ? 'Már úton vagy egy autóval' : 'Ez a fuvar még nem mára szól'),
      content: Text(blocker.laterDay ? '${blocker.message}\nHa mégis ma kell elvinni, módosítsd a felvétel időpontját.' : blocker.message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Rendben')),
        if (running != null)
          FilledButton(onPressed: () => Navigator.pop(dialogContext, 'open'), child: Text('${running.registrationNumber} megnyitása')),
        if (blocker.laterDay)
          FilledButton(onPressed: () => Navigator.pop(dialogContext, 'reschedule'), child: const Text('Időpont módosítása')),
      ],
    ),
  );
  if (!context.mounted) return false;
  if (action == 'open' && running != null) {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => LegDetailScreen(services: services, legKey: running.legKey)));
    return false;
  }
  if (action == 'reschedule') {
    final changed = await rescheduleDialog(context, services, leg);
    if (!changed || !context.mounted) return false;
    final fresh = await services.local.cachedLeg(leg.legKey) ?? leg;
    return await services.work.startBlocker(fresh) == null;
  }
  return false;
}

/// Sorrend figyelmeztetés: ha van korábbra tervezett, még át nem vett útja, rákérdez,
/// hogy tényleg ezt az autót veszi-e át (így nem kerül a jegyzőkönyv rossz fuvarra).
/// Nem tilt: szándékos sorrendcserénél a „Mégis…” gombbal továbbmehet. Naplózva.
Future<bool> _confirmOrder(BuildContext context, AppServices services, DriverLeg leg) async {
  final earlier = earlierWaitingLeg(await services.local.cachedLegs(), leg, DateTime.now());
  if (earlier == null || !context.mounted) return true;
  log.info('work', 'Sorrend figyelmeztetés: ${leg.registrationNumber} (${leg.legKey}, ${leg.plannedLabel}) indítása előtt korábbi út vár: '
      '${earlier.registrationNumber} (${earlier.legKey}, ${earlier.plannedLabel})');
  final action = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: const Icon(Icons.warning_amber_rounded, color: AppColors.signalRed, size: 36),
      title: const Text('Van korábbi fuvarod'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(earlier.registrationNumber, style: Theme.of(dialogContext).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
        Text('${earlier.plannedLabel} · ${earlier.fromPlace} → ${earlier.toPlace}'),
        const SizedBox(height: 16),
        const Text('Most ezt indítanád:'),
        Text(leg.registrationNumber, style: Theme.of(dialogContext).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
        Text('${leg.plannedLabel} · ${leg.fromPlace} → ${leg.toPlace}'),
        const SizedBox(height: 12),
        const Text('Nézd meg az autó rendszámát: azt a fuvart indítsd, amelyik autó előtted áll.'),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, 'continue'), child: Text('Mégis a ${leg.registrationNumber}-t veszem át')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, 'open'), child: Text('${earlier.registrationNumber} megnyitása')),
      ],
    ),
  );
  log.info('work', 'Sorrend figyelmeztetés döntés: ${switch (action) {
    'continue' => 'mégis ${leg.registrationNumber} indul',
    'open' => '${earlier.registrationNumber} megnyitva',
    _ => 'bezárta, nem indított',
  }}');
  if (!context.mounted) return false;
  if (action == 'open') {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => LegDetailScreen(services: services, legKey: earlier.legKey)));
    return false;
  }
  return action == 'continue';
}

/// A felvétel időpontjának módosítása (még el nem indított útnál): nap, óra, és
/// nem kötelező indok. A módosítás naplózva megy fel, az iroda látja.
Future<bool> rescheduleDialog(BuildContext context, AppServices services, DriverLeg leg) async {
  var at = (leg.plannedStart ?? DateTime.now()).toLocal();
  final reason = TextEditingController();
  String two(int v) => v.toString().padLeft(2, '0');
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialog) => AlertDialog(
        title: const Text('Felvétel időpontja'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('${leg.registrationNumber} · ${leg.fromPlace}'),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.calendar_today),
                  label: Text('${at.year}.${two(at.month)}.${two(at.day)}.'),
                  onPressed: () async {
                    final now = DateTime.now();
                    final first = DateTime(now.year, now.month, now.day);
                    final day = await showDatePicker(context: dialogContext, initialDate: at.isBefore(first) ? first : at, firstDate: first, lastDate: DateTime(now.year + 1, 12, 31));
                    if (day != null) setDialog(() => at = DateTime(day.year, day.month, day.day, at.hour, at.minute));
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.schedule),
                  label: Text('${two(at.hour)}:${two(at.minute)}'),
                  onPressed: () async {
                    final time = await showTimePicker(context: dialogContext, initialTime: TimeOfDay.fromDateTime(at));
                    if (time != null) setDialog(() => at = DateTime(at.year, at.month, at.day, time.hour, time.minute));
                  },
                ),
              ),
            ]),
            TextButton(onPressed: () => setDialog(() => at = DateTime.now()), child: const Text('Most')),
            TextField(controller: reason, maxLength: 300, decoration: const InputDecoration(labelText: 'Indok (nem kötelező)')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Mégse')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Mentés')),
        ],
      ),
    ),
  );
  final text = reason.text;
  reason.dispose();
  if (ok != true) return false;
  try {
    await services.work.rescheduleLeg(leg, at, reason: text);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Új felvételi időpont: ${at.year}.${two(at.month)}.${two(at.day)}. ${two(at.hour)}:${two(at.minute)}')));
    }
    return true;
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Nem sikerült: $e')));
    return false;
  }
}

/// A fázis jegyzőkönyve: a meglévő (lezártnál csak megtekintés), vagy új.
Future<void> openInspection(BuildContext context, AppServices services, DriverLeg leg, String phase, {bool copy = true}) async {
  final existing = await services.local.inspectionForLeg(leg.legKey, phase);
  if (existing != null) {
    final form = (await services.work.formsFor(leg)).where((f) => f.id == existing.formTypeId).firstOrNull;
    if (form == null) {
      throw StateError('A jegyzőkönyv űrlapja nincs a telefonon. Frissítsd a munkalistát hálózat mellett.');
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => InspectionEditorScreen(services: services, leg: leg, draftId: existing.localId, form: form),
    ));
    return;
  }
  // Több készülék: új jegyzőkönyv előtt a szerver megmondja, hogy a fuvar még a
  // sofőré-e, és nincs-e már lezárva ez a fázis (pl. a másik készüléken).
  if (!await _mayOpenNew(context, services, leg, phase) || !context.mounted) return;
  // A sofőr nem választ: a megrendeléshez választott jegyzőkönyv-típust kapja,
  // ha az iroda nem választott, a szolgálat alapértelmezettjét.
  final forms = await services.work.formsFor(leg, activeOnly: true);
  if (forms.isEmpty) {
    throw StateError('Nincs aktív jegyzőkönyv-típus a telefonon. Frissítsd a Munkáim listát hálózat mellett; '
        'ha így sem jelenik meg, a sofőrszolgálat még nem állította be.');
  }
  final form = pickForm(forms, leg.formTypeId);
  final source = copy ? await services.local.copySourceFor(leg, phase) : null;
  final draft = await services.work.openInspection(
    leg: leg,
    phase: phase,
    formTypeId: form.id,
    copyFromServerId: source?.serverId,
    copyFromLocalId: source?.localId,
  );
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => InspectionEditorScreen(services: services, leg: leg, draftId: draft.localId, form: form),
  ));
}

/// Megnyitható-e új jegyzőkönyv. Hálózattal a szerver dönt (máshol lezárt fuvarnál
/// nem nyílik meg); hálózat nélkül, ha a lista több mint egy órája frissült, a sofőr
/// figyelmeztetést kap, de dolgozhat tovább (offline is el kell tudni végezni a munkát).
Future<bool> _mayOpenNew(BuildContext context, AppServices services, DriverLeg leg, String phase) async {
  final check = await services.work.checkBeforeOpen(leg, phase);
  if (!context.mounted) return false;
  if (check.blocker != null) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ez a jegyzőkönyv itt nem nyitható meg'),
        content: Text('${check.blocker}\n\nA lista most frissül.'),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Rendben'))],
      ),
    );
    return false;
  }
  if (check.reached) return true;
  final last = services.work.lastRefreshAt.value;
  final age = last == null ? null : DateTime.now().toUtc().difference(last);
  if (age != null && age < const Duration(hours: 1)) return true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Nincs kapcsolat a szerverrel'),
      content: Text('A fuvar adatai ${age == null ? 'még nem frissültek ezen a készüléken' : '${freshnessText(age)} frissültek'}. '
          'Ha közben másik készüléken dolgoztál ezzel a fuvarral, itt ne töltsd ki.\n\nFolytatod?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Mégsem')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Folytatom')),
      ],
    ),
  );
  return ok == true;
}

/// „9 órája”, „25 perce”, „2 napja”.
String freshnessText(Duration age) {
  if (age.inDays >= 1) return '${age.inDays} napja';
  if (age.inHours >= 1) return '${age.inHours} órája';
  return '${age.inMinutes < 1 ? 1 : age.inMinutes} perce';
}

String shortTime(DateTime? t) {
  if (t == null) return '';
  final l = t.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(l.month)}.${two(l.day)}. ${two(l.hour)}:${two(l.minute)}';
}

/// Leadható-e az út a telefonról: kiosztott, még el nem indított, a szerveren is létező,
/// és nincs rajta megkezdett jegyzőkönyv.
Future<bool> canRelease(AppServices services, DriverLeg leg) async {
  if (leg.status != 'ASSIGNED') return false;
  // Az elkezdett, de le nem zárt (fel sem küldött) jegyzőkönyv nem akadály: leadáskor törlődik.
  final pickup = await services.local.inspectionForLeg(leg.legKey, 'PICKUP');
  return pickup == null || pickup.status == 'DRAFT';
}

/// „Lemondom ezt a fuvart”: megerősítés, indoklás (az iroda látja), és csak hálózattal.
/// Igazat ad, ha az út lekerült a sofőrről.
Future<bool> releaseLeg(BuildContext context, AppServices services, DriverLeg leg) async {
  final draft = await services.local.inspectionForLeg(leg.legKey, 'PICKUP');
  if (!context.mounted) return false;
  final reason = TextEditingController();
  final onlyHere = LocalRepository.isLocalLeg(leg.legKey);
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Lemondod ezt a fuvart?'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${leg.registrationNumber} · ${leg.fromPlace} → ${leg.toPlace}'
              '${leg.plannedStart == null ? '' : '\n${leg.plannedLabel}'}'),
          const SizedBox(height: 12),
          Text(
              onlyHere
                  ? 'Ezt a fuvart te vetted fel, és még nem ment fel a szerverre: a telefonról törlődik.'
                  : 'A fuvar lekerül rólad, és újra szabad lesz: az iroda vagy egy másik sofőr veheti fel.',
              style: const TextStyle(fontSize: AppText.secondary, color: AppColors.ink600)),
          if (draft != null) ...[
            const SizedBox(height: 8),
            const Text('Az elkezdett átvételi jegyzőkönyv törlődik (még nem ment fel).',
                style: TextStyle(fontSize: AppText.secondary, fontWeight: FontWeight.w600, color: AppColors.signalAmber)),
          ],
          const SizedBox(height: 12),
          if (!onlyHere) TextField(
            controller: reason,
            maxLines: 3,
            minLines: 2,
            maxLength: 400,
            decoration: const InputDecoration(
              labelText: 'Miért mondod le? (az iroda látja)',
              hintText: 'pl. megbetegedtem, elromlott a vonat',
              helperText: 'Nem kötelező, de segít az irodának.',
            ),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Mégse')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.signalRed),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Lemondom'),
        ),
      ],
    ),
  );
  final text = reason.text;
  reason.dispose();
  if (ok != true) return false;
  try {
    await services.work.releaseLeg(leg, reason: text);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('A fuvart lemondtad, lekerült rólad. Az iroda látja az indokot.')));
    }
    return true;
  } catch (e) {
    log.warn('work', 'A fuvar leadása nem sikerült: ${leg.legKey}', e);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('A lemondás nem sikerült (internet kell hozzá): $e'),
        duration: const Duration(seconds: 6),
      ));
    }
    return false;
  }
}

/// A fuvar jegyzőkönyv-típusa a telefonon lévők közül: a megrendelésé, különben
/// az alapértelmezett, végső esetben az első.
FormTypeConfig pickForm(List<FormTypeConfig> forms, String? orderFormTypeId) =>
    forms.where((f) => f.id == orderFormTypeId).firstOrNull ?? forms.where((f) => f.isDefault).firstOrNull ?? forms.first;
