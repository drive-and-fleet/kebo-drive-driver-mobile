import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../logging/app_log.dart';
import '../models/models.dart';
import '../services/app_services.dart';
import 'widgets/address_input.dart';

/// „Adatok módosítása”: az autó (rendszám, gyártó, modell, szín), a használó, és az út két
/// megállójának kapcsolattartója (ki adja át, ki veszi át: név, telefon, e-mail) és címe
/// (amíg az autó nem indult el onnan, illetve nem ért oda). Előtte megerősítés. A telefonon
/// azonnal érvényes, a szinkron viszi fel; minden változás naplózva, az iroda a fuvar
/// oldalán egy helyen látja. Igazat ad, ha változott valami.
Future<bool> editLegData(BuildContext context, AppServices services, DriverLeg leg) async {
  final sure = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Adatok módosítása'),
      content: Text('Biztosan módosítani szeretnéd a fuvar adatait (${leg.startsMidRoute ? '' : 'rendszám, autó, '}használó, kapcsolattartó, e-mail, cím)? '
          'Minden módosítás naplózva van, az iroda látja.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Mégse')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Igen, módosítom')),
      ],
    ),
  );
  if (sure != true || !context.mounted) return false;

  final fields = <String, TextEditingController>{
    'plate': TextEditingController(text: leg.registrationNumber),
    'make': TextEditingController(text: leg.make ?? ''),
    'model': TextEditingController(text: leg.model ?? ''),
    'color': TextEditingController(text: leg.color ?? ''),
    'fromContactName': TextEditingController(text: leg.fromContactName ?? ''),
    'fromContactPhone': TextEditingController(text: leg.fromContactPhone ?? ''),
    'toContactName': TextEditingController(text: leg.toContactName ?? ''),
    'toContactPhone': TextEditingController(text: leg.toContactPhone ?? ''),
    'fromContactEmail': TextEditingController(text: leg.fromContactEmail ?? ''),
    'toContactEmail': TextEditingController(text: leg.toContactEmail ?? ''),
    'fromAddress': TextEditingController(text: leg.fromAddress),
    'toAddress': TextEditingController(text: leg.toAddress),
    'userName': TextEditingController(text: leg.vehicleUserName ?? ''),
    'userPhone': TextEditingController(text: leg.vehicleUserPhone ?? ''),
    'userEmail': TextEditingController(text: leg.vehicleUserEmail ?? ''),
    'extraEmail': TextEditingController(text: leg.vehicleExtraEmail ?? ''),
  };
  // A gyártó és a modell választólistája: a telefonon tárolt katalógus (hálózat nélkül is).
  final catalog = await _vehicleCatalog(services);
  if (!context.mounted) return false;
  final makeFocus = FocusNode();
  final modelFocus = FocusNode();
  final form = GlobalKey<FormState>();
  String? email(String? v) =>
      v == null || v.trim().isEmpty || RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(v.trim()) ? null : 'Érvénytelen e-mail-cím';
  // Egy korábbi út után (pl. körfuvar visszaútja) az autó már ugyanaz: a rendszám, gyártó,
  // modell és szín itt nem módosítható (a szerver sem engedi), csak az első úton.
  final carLocked = leg.startsMidRoute;
  // A cím ott módosítható, ahonnan az autó még nem indult el, illetve ahová még nem érkezett meg
  // (a szerver ugyanígy dönt). Egy korábbi út végpontjából induló útnál az autó már ott van.
  const closed = {'COMPLETED', 'COMPLETED_PENDING_SYNC', 'CANCELLED', 'FAILED', 'REVOKED'};
  final fromAddressOpen = !leg.startsMidRoute && (leg.status == 'ASSIGNED' || leg.status == 'PLANNED');
  final toAddressOpen = !closed.contains(leg.status);
  // Térköz a mezők között: a keret fölé kerülő felirat ne csússzon az előző mezőre.
  Widget gap(Widget child) => Padding(padding: const EdgeInsets.only(top: 8, bottom: 6), child: child);
  Widget field(String key, String label, {TextInputType? keyboard, String? Function(String?)? validator, bool upper = false, bool locked = false}) => gap(TextFormField(
        controller: fields[key],
        readOnly: locked,
        enabled: !locked,
        decoration: InputDecoration(labelText: label, suffixIcon: locked ? const Icon(Icons.lock_outline, size: 18) : null),
        keyboardType: keyboard,
        textCapitalization: upper ? TextCapitalization.characters : TextCapitalization.sentences,
        validator: validator,
      ));
  // Legördülő lista a katalógusból, de szabadon is írható (új gyártó, modell).
  Widget pickList(String key, String label, FocusNode focus, Iterable<String> Function() options, {bool locked = false}) {
    if (locked) return field(key, label, locked: true);
    return gap(RawAutocomplete<String>(
      textEditingController: fields[key]!,
      focusNode: focus,
      optionsBuilder: (value) {
        final q = value.text.trim().toLowerCase();
        final all = options();
        return q.isEmpty ? all : all.where((o) => o.toLowerCase().contains(q));
      },
      fieldViewBuilder: (_, controller, focusNode, __) => TextFormField(
        controller: controller,
        focusNode: focusNode,
        decoration: InputDecoration(labelText: label, suffixIcon: const Icon(Icons.arrow_drop_down)),
        textCapitalization: TextCapitalization.words,
      ),
      optionsViewBuilder: (listContext, onSelected, found) => Align(
        alignment: Alignment.topLeft,
        child: Material(
          elevation: 4,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: 280, maxWidth: MediaQuery.of(listContext).size.width - 32),
            child: ListView(padding: EdgeInsets.zero, shrinkWrap: true, children: [
              for (final o in found) ListTile(dense: true, title: Text(o), onTap: () => onSelected(o)),
            ]),
          ),
        ),
      ),
    ));
  }
  Iterable<String> makes() => catalog.map((r) => r.make).toSet();
  Iterable<String> models() {
    final make = fields['make']!.text.trim().toLowerCase();
    return catalog.where((r) => make.isEmpty || r.make.toLowerCase() == make).map((r) => r.model).where((m) => m.isNotEmpty).toSet();
  }
  Widget section(String text) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 2),
        child: Align(alignment: Alignment.centerLeft, child: Text(text, style: const TextStyle(fontWeight: FontWeight.w700))),
      );
  String? requiredText(String? v) => v == null || v.trim().isEmpty ? 'Kötelező' : null;
  Widget address(String key, String label, bool open) => open
      ? gap(AddressInput(controller: fields[key]!, label: label, suggest: services.api.suggestAddresses, validator: requiredText))
      : field(key, label, locked: true);
  final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (pageContext) => Scaffold(
      appBar: AppBar(title: const Text('Adatok módosítása'), actions: [
        TextButton(
          onPressed: () { if (form.currentState?.validate() ?? false) Navigator.pop(pageContext, true); },
          child: const Text('Mentés'),
        ),
      ]),
      body: SafeArea(
        child: Form(
          key: form,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            section('Autó'),
            if (carLocked)
              const Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text('Ez az út egy korábbi folytatása: az autó adatai itt nem módosíthatók, csak az első úton.',
                    style: TextStyle(fontSize: 13, color: Colors.black54)),
              ),
            field('plate', 'Rendszám', upper: true, locked: carLocked, validator: (v) => v == null || v.trim().isEmpty ? 'Kötelező' : null),
            pickList('make', 'Gyártó', makeFocus, makes, locked: carLocked),
            pickList('model', 'Modell (típus)', modelFocus, models, locked: carLocked),
            field('color', 'Szín', locked: carLocked),
            section('Átadó – ${leg.fromPlace}'),
            field('fromContactName', 'Kapcsolattartó neve'),
            field('fromContactPhone', 'Kapcsolattartó telefonja', keyboard: TextInputType.phone),
            field('fromContactEmail', 'Kapcsolattartó e-mail (ide megy a jegyzőkönyv)', keyboard: TextInputType.emailAddress, validator: email),
            address('fromAddress', 'Felvételi cím', fromAddressOpen),
            section('Átvevő – ${leg.toPlace}'),
            field('toContactName', 'Kapcsolattartó neve'),
            field('toContactPhone', 'Kapcsolattartó telefonja', keyboard: TextInputType.phone),
            field('toContactEmail', 'Kapcsolattartó e-mail (ide megy a jegyzőkönyv)', keyboard: TextInputType.emailAddress, validator: email),
            address('toAddress', 'Leadási cím', toAddressOpen),
            section('Használó'),
            field('userName', 'Használó neve'),
            field('userPhone', 'Használó telefonja', keyboard: TextInputType.phone),
            field('userEmail', 'Használó e-mail', keyboard: TextInputType.emailAddress, validator: email),
            field('extraEmail', 'További e-mail a jegyzőkönyvekhez', keyboard: TextInputType.emailAddress, validator: email),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () { if (form.currentState?.validate() ?? false) Navigator.pop(pageContext, true); },
              icon: const Icon(Icons.save_outlined),
              label: const Text('Mentés'),
            ),
          ]),
        ),
      ),
    ),
  ));
  var changed = false;
  if (ok == true) {
    String t(String key) => fields[key]!.text.trim();
    try {
      changed = await services.work.updateLegVehicle(leg,
          registrationNumber: carLocked ? null : t('plate').toUpperCase(),
          make: carLocked ? null : t('make'), model: carLocked ? null : t('model'), color: carLocked ? null : t('color'),
          userName: t('userName'), userPhone: t('userPhone'),
          userEmail: t('userEmail'), extraEmail: t('extraEmail'),
          fromContactName: t('fromContactName'), fromContactPhone: t('fromContactPhone'),
          toContactName: t('toContactName'), toContactPhone: t('toContactPhone'),
          fromContactEmail: t('fromContactEmail'), toContactEmail: t('toContactEmail'),
          fromAddress: fromAddressOpen ? t('fromAddress') : null, toAddress: toAddressOpen ? t('toAddress') : null);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(changed ? 'Mentve – az iroda naplózva látja.' : 'Nem volt változás.')));
      }
    } catch (e) {
      log.warn('work', 'Az adatok módosítása nem sikerült: ${leg.legKey}', e);
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Nem sikerült: $e')));
    }
  }
  for (final c in fields.values) {
    c.dispose();
  }
  makeFocus.dispose();
  modelFocus.dispose();
  return changed;
}

const _catalogKey = 'vehicle_models';

/// A gyártó–modell katalógus: a telefonon tárolt példány azonnal (a háttérben frissül a következő
/// alkalomra); ha még nincs, a szerverről kéri (rövid várakozással). Hiba esetén üres lista – a
/// mezők akkor is szabadon írhatók.
Future<List<({String make, String model})>> _vehicleCatalog(AppServices services) async {
  List<({String make, String model})> parse(String raw) => (jsonDecode(raw) as List<dynamic>)
      .cast<Map>()
      .map((e) => (make: '${e['make'] ?? ''}', model: '${e['model'] ?? ''}'))
      .toList();
  Future<List<({String make, String model})>> fetch() async {
    final rows = await services.api.vehicleModels();
    await services.local.setAppState(_catalogKey, jsonEncode([for (final r in rows) {'make': r.make, 'model': r.model}]));
    return rows;
  }

  try {
    final cached = await services.local.appState(_catalogKey);
    if (cached != null) {
      unawaited(fetch().catchError((Object e) {
        log.info('work', 'A gyártólista frissítése most nem sikerült: $e');
        return <({String make, String model})>[];
      }));
      return parse(cached);
    }
    return await fetch().timeout(const Duration(seconds: 5));
  } catch (e) {
    log.info('work', 'A gyártólista nem érhető el: $e');
    return const [];
  }
}
