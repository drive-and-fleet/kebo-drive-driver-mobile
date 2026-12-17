import 'package:flutter/material.dart';

import '../../models/local_models.dart';
import '../../models/models.dart';
import '../theme.dart';
import 'sync_badge.dart';

class LegCard extends StatelessWidget {
  const LegCard({super.key, required this.leg, required this.onTap, this.trailing, this.syncState, this.showStatus = true, this.color, this.borderColor});
  final DriverLeg leg;
  /// Más háttér (pl. a nem mai fuvaroké a Szabad fuvarok listáján).
  final Color? color;
  /// Vastag színes keret (a sofőr saját fuvarjai: piros úton, zöld kiosztva).
  final Color? borderColor;
  final VoidCallback onTap;
  final Widget? trailing;

  /// Csak a telefonon lévő, még fel nem töltött adatnál jelenik meg.
  final LegSyncState? syncState;

  /// A Szabad fuvarok listáján nincs állapotjelzés: ott minden felvehető.
  final bool showStatus;

  @override
  Widget build(BuildContext context) {
    final vehicle = [leg.make, leg.model].whereType<String>().where((v) => v.isNotEmpty).join(' ');
    return Card(
      color: color,
      shape: borderColor == null ? null : RoundedRectangleBorder(side: BorderSide(color: borderColor!, width: 2.5), borderRadius: BorderRadius.zero),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text(
                    leg.registrationNumber,
                    style: const TextStyle(fontFamily: 'BarlowCondensed', fontSize: AppText.plate, fontWeight: FontWeight.w700, color: AppColors.ink900),
                  ),
                ),
                if (showStatus) StatusPlate(leg.status, labelOverride: _statusLabel(leg.status)),
              ]),
              if (vehicle.isNotEmpty) Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(vehicle, style: const TextStyle(fontSize: AppText.secondary, color: AppColors.ink600)),
              ),
              if (leg.isOutbound || leg.isReturn) Padding(
                padding: const EdgeInsets.only(top: 6),
                child: _RoundTripTag(outbound: leg.isOutbound),
              ),
              if (syncState != null) Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SyncBadge(syncState),
              ),
              const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Divider(height: 1)),
              _AddressLine(icon: Icons.trip_origin, label: leg.fromLabel, note: leg.fromNote, address: leg.fromPlace, time: leg.plannedTimeTbd ? null : leg.plannedStart,
                  timeText: leg.plannedTimeTbd ? leg.plannedLabel : null, email: leg.fromContactEmail),
              const SizedBox(height: 6),
              _AddressLine(icon: leg.isOutbound ? Icons.hourglass_top : Icons.flag_outlined, label: leg.toStopTypeName ?? (leg.isOutbound ? 'Várakozás' : 'Leadás'), address: leg.toPlace,
                  time: leg.plannedTimeTbd ? null : leg.plannedEnd, email: leg.toContactEmail),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: Text(
                  'Fuvar: ${leg.orderNo} • Út ${leg.sequenceNo}${leg.legCount == null ? '' : '/${leg.legCount}'}',
                  style: const TextStyle(fontSize: 13, color: AppColors.ink400),
                )),
                if (trailing != null) trailing!,
              ]),
            ],
          ),
        ),
      ),
    );
  }

  String _statusLabel(String value) => switch (value) {
        'PLANNED' => 'Tervezett',
        'ASSIGNED' => 'Kiosztva',
        'IN_PROGRESS' => 'Folyamatban',
        'COMPLETED_PENDING_SYNC' => 'Szinkronra vár',
        'COMPLETED' => 'Teljesítve',
        'CANCELLED' => 'Lemondva',
        'FAILED' => 'Meghiúsult',
        'REVOKED' => 'Már nem a tiéd',
        _ => value,
      };
}

class _AddressLine extends StatelessWidget {
  const _AddressLine({required this.icon, required this.label, required this.address, this.time, this.note, this.timeText, this.email});
  final IconData icon;
  final String label;
  /// Kis megjegyzés a felirat után (pl. „korábban itt hagyott autó”).
  final String? note;
  final String address;
  final DateTime? time;
  /// Az idő helyett kiírt szöveg (pl. „12.10. – időpont egyeztetés alatt”).
  final String? timeText;
  /// A megálló kapcsolattartójának e-mail-címe; üresen „e-mail nincs megadva”.
  final String? email;

  @override
  Widget build(BuildContext context) {
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 20, color: AppColors.ink600),
      const SizedBox(width: 8),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$label: $address', style: const TextStyle(fontSize: AppText.body)),
          if (note != null) Text(note!, style: const TextStyle(fontSize: 13, color: AppColors.ink400, fontStyle: FontStyle.italic)),
          if (time != null) Text(_date(time!), style: const TextStyle(fontSize: 13, color: AppColors.ink600)),
          if (timeText != null) Text(timeText!, style: const TextStyle(fontSize: 13, color: AppColors.signalAmber, fontWeight: FontWeight.w600)),
          Text(email?.trim().isNotEmpty == true ? 'E-mail: ${email!.trim()}' : 'E-mail nincs megadva',
              style: TextStyle(fontSize: 13, color: email?.trim().isNotEmpty == true ? AppColors.ink600 : AppColors.signalRed)),
        ]),
      ),
    ]);
  }

  String _date(DateTime value) {
    final d = value.toLocal();
    return '${d.year}.${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')} '
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }
}

/// „Körfuvar · odaút / visszaút” címke a fuvarkártyán.
class _RoundTripTag extends StatelessWidget {
  const _RoundTripTag({required this.outbound});
  final bool outbound;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.tintAmber,
        border: Border.all(color: AppColors.signalAmber),
        borderRadius: BorderRadius.zero,
      ),
      child: Text(
        outbound ? 'Körfuvar · odaút – leadás után várj, és vidd vissza' : 'Körfuvar · visszaút',
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.ink900),
      ),
    );
  }
}
