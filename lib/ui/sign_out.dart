import 'package:flutter/material.dart';

import '../api/http_api.dart';
import '../local/local_repository.dart';
import '../services/app_services.dart';
import 'theme.dart';

/// Kijelentkezés megerősítéssel. Amíg van a telefonon fel nem töltött adat, nem enged
/// kijelentkezni (az elveszne); egyébként rákérdez, és csak „Kijelentkezés”-re lép ki.
Future<void> confirmSignOut(BuildContext context, AppServices services) async {
  if (await _blockedByPending(context, services, 'kijelentkezni')) return;
  final name = services.auth.session?.displayName;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Kijelentkezel?'),
      content: Text(name == null || name.isEmpty
          ? 'Utána újra be kell jelentkezned.'
          : 'Bejelentkezve: $name.\nUtána újra be kell jelentkezned.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Mégsem')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.signalRed),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Kijelentkezés'),
        ),
      ],
    ),
  );
  if (ok != true) return;
  // Közben is felkerülhetett újabb művelet: akkor sem lépünk ki.
  if (await services.local.pendingCount() > 0) {
    if (context.mounted) await confirmSignOut(context, services);
    return;
  }
  if (context.mounted) await _signOutNow(context, services);
}

/// Igaz, ha a telefonon még fel nem töltött adat van – ilyenkor szól, és a művelet elmarad.
/// Ha a feltöltés egy része fél óránál régebben elakadt, felkínálja a mentést: az elakadt
/// munka elutasított másolatként felmegy az irodának (semmi nem vész el), és utána ki lehet lépni.
Future<bool> _blockedByPending(BuildContext context, AppServices services, String what) async {
  final pending = await services.local.pendingCount();
  if (!context.mounted) return true;
  if (pending == 0) return false;
  final stuck = await services.local.legsWithStuckWork();
  if (!context.mounted) return true;
  final rescue = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Előbb szinkronizálni kell'),
      content: Text('$pending művelet még csak ezen a készüléken van. Adatvédelmi okból addig nem lehet $what, amíg ezek nincsenek biztonságosan a szerveren.'
          '${stuck.isEmpty ? '' : '\n\nA feltöltés egy része elakadt. A „Mentés az irodának” gombbal ez a munka elmentve felmegy az irodához '
              '(nem lesz hivatalos jegyzőkönyv, de semmi nem vész el), és utána ki tudsz lépni. Ehhez internet kell.'}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('OK')),
        if (stuck.isNotEmpty) FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Mentés az irodának')),
      ],
    ),
  );
  if (rescue != true || !context.mounted) return true;
  await services.sync.rescueStuckWork();
  await services.logs.maybeSend(force: true, why: 'kilépés előtti mentés');
  final left = await services.local.pendingCount();
  if (!context.mounted) return true;
  if (left == 0) return false;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Még nem ment fel minden'),
      content: Text('$left művelet még a készüléken van (valószínűleg nincs internet). Próbáld újra, amikor van kapcsolat.'),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
    ),
  );
  return true;
}

Future<void> _signOutNow(BuildContext context, AppServices services) async {
  Navigator.of(context).popUntil((route) => route.isFirst);
  // A napló utolsó része még a kilépés előtt felmegy (a kilépés után már nincs jogosultság).
  await services.logs.maybeSend(force: true, why: 'kijelentkezés');
  // A telefon többé nem kap értesítést és nem küld helyzetet ennek a sofőrnek.
  await services.push.signOut();
  await services.location.signOut();
  await services.local.clearDriverData();
  await services.auth.signOut();
}

/// Fiók törlése megerősítéssel. A szerveren semmi nem törlődik: a fiókkal többé nem
/// lehet belépni, a fuvarok és jegyzőkönyvek a megőrzési ideig megmaradnak. Fel nem
/// töltött adat vagy le nem zárt, hozzá rendelt út mellett nem enged törölni.
Future<void> confirmDeleteAccount(BuildContext context, AppServices services) async {
  if (await _blockedByPending(context, services, 'törölni a fiókot')) return;
  // Two steps on purpose: the delete button only works after typing TÖRLÉS, so a slip
  // of the finger in the menu cannot delete the account.
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => const _DeleteAccountDialog(),
  );
  if (ok != true || !context.mounted) return;
  if (await _blockedByPending(context, services, 'törölni a fiókot')) return;
  try {
    await services.api.deleteAccount();
  } catch (e) {
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('A fiók nem törölhető'),
        content: Text(e is ApiException && e.statusCode != 0
            ? e.message
            : 'Nincs kapcsolat a szerverrel. Próbáld újra, amikor van internet.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
    return;
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('A fiókodat töröltük'),
      content: const Text('Ezzel a fiókkal többé nem lehet belépni. Köszönjük a munkádat!'),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
    ),
  );
  if (context.mounted) await _signOutNow(context, services);
}

class _DeleteAccountDialog extends StatefulWidget {
  const _DeleteAccountDialog();

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  bool get _confirmed => _typed.text.trim().toUpperCase() == 'TÖRLÉS';

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Biztosan törlöd a fiókodat?'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text(
            'A törlés után ezzel a fiókkal többé nem tudsz belépni, és nem kapsz új fuvart. '
            'Ez nem vonható vissza.\n\n'
            'Az eddigi fuvaraid, jegyzőkönyveid és aláírásaid megmaradnak a megrendelőnél és a sofőrszolgálatnál, '
            'mert a fuvarok bizonyítékai; ezeket a jogszabályi megőrzési idő (5 év) után anonimizáljuk.',
          ),
          const SizedBox(height: 16),
          const Text('Ha biztosan törölni akarod, írd be ide: TÖRLÉS', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          TextField(
            controller: _typed,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            decoration: const InputDecoration(hintText: 'TÖRLÉS'),
            onChanged: (_) => setState(() {}),
          ),
        ]),
      ),
      actions: [
        FilledButton(onPressed: () => Navigator.pop(context, false), child: const Text('Mégsem')),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: AppColors.signalRed),
          onPressed: _confirmed ? () => Navigator.pop(context, true) : null,
          child: const Text('Fiók végleges törlése'),
        ),
      ],
    );
  }
}
