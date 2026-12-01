import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../config.dart';
import '../models/models.dart';
import '../state/app_scope.dart';
import '../theme.dart';
import 'bin_widgets.dart';
import 'common.dart';

/// Kort längst ner på kartan: nästa korg i ordningen, med stor TÖMD-knapp.
/// När alla korgar är tömda, eller ingen ordning finns, står det i kortet i stället.
class NextBinCard extends StatelessWidget {
  const NextBinCard({super.key, required this.next});

  final Bin? next;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final cs = Theme.of(context).colorScheme;
    final total = s.bins.length;
    final done = s.doneCount;

    final Widget content;
    if (total == 0) {
      content = const Text('Inga korgar i leget', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700));
    } else if (done == total) {
      content = Row(children: [
        Icon(Icons.task_alt, size: 36, color: okOn(Theme.of(context).brightness)),
        const SizedBox(width: 12),
        const Expanded(
            child: Text('Alla korgar i leget är tömda', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
      ]);
    } else if (next == null) {
      content = Text(
          AppConfig.routeOptimizationEnabled
              ? '${total - done} korgar kvar. Tryck OPTIMERA RUTT för ett förslag på ordning.'
              : '${total - done} korgar kvar. Tryck på en korg för att tömma den.',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600));
    } else {
      content = _Next(bin: next!);
    }

    return Material(
      color: cs.surface,
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadius + 4),
        side: BorderSide(color: cs.onSurface, width: 2),
      ),
      child: Padding(padding: const EdgeInsets.all(12), child: content),
    );
  }
}

class _Next extends StatelessWidget {
  const _Next({required this.bin});

  final Bin bin;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final me = s.myPosition;
    // Avståndet är fågelvägen, därför "ca".
    final away = me == null ? null : const Distance().as(LengthUnit.Meter, me, bin.point);

    final info = InkWell(
      onTap: () => showBinSheet(context, bin.id),
      child: Row(
        children: [
          BinPin(bin: bin, done: false, number: s.routeNumber(bin), isNext: true, size: 56),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Tag('NÄSTA'),
                    if (away != null)
                      Text('ca ${formatDistance(away)}',
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                  ],
                ),
                const SizedBox(height: 4),
                Text(bin.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, height: 1.15)),
              ],
            ),
          ),
        ],
      ),
    );
    final button = FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: kOk,
        foregroundColor: Colors.white,
        minimumSize: const Size(64, 64),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        textStyle: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900, letterSpacing: 0.5),
      ),
      onPressed: () => markEmptiedWithUndo(context, bin),
      icon: const Icon(Icons.check, size: 30),
      label: const Text('TÖMD'),
    );

    // På en telefon får namnet inte plats bredvid knappen: då ligger knappen under, i full
    // bredd. Bara på breda skärmar (surfplatta, liggande telefon) står de bredvid varandra.
    return LayoutBuilder(builder: (context, box) {
      final scale = MediaQuery.textScalerOf(context).scale(1);
      if (box.maxWidth < 420 || scale > 1.15) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [info, const SizedBox(height: 10), button],
        );
      }
      return Row(children: [Expanded(child: info), const SizedBox(width: 8), button]);
    });
  }
}
