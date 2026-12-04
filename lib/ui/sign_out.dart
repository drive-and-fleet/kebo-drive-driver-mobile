import 'package:flutter/material.dart';

import '../services/app_services.dart';
import 'theme.dart';

/// Kijelentkezés megerősítéssel. Amíg van a telefonon fel nem töltött adat, nem enged
/// kijelentkezni (az elveszne); egyébként rákérdez, és csak „Kijelentkezés”-re lép ki.
Future<void> confirmSignOut(BuildContext context, AppServices services) async {
  final pending = await services.local.pendingCount();
  if (!context.mounted) return;
  if (pending > 0) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Előbb szinkronizálni kell'),
        content: Text('$pending művelet még csak ezen a készüléken van. Adatvédelmi okból addig nem lehet kijelentkezni, amíg ezek nincsenek biztonságosan a szerveren.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
    return;
  }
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
  if (context.mounted) Navigator.of(context).popUntil((route) => route.isFirst);
  // A telefon többé nem kap értesítést és nem küld helyzetet ennek a sofőrnek.
  await services.push.signOut();
  await services.location.signOut();
  await services.local.clearDriverData();
  await services.auth.signOut();
}
