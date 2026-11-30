import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_scope.dart';
import '../theme.dart';
import 'bin_widgets.dart';

/// Avbockningslista i ruttordning. Tömda korgar hamnar sist.
class BinList extends StatelessWidget {
  const BinList({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final list = s.orderedBins;
    final total = s.bins.length;
    final done = s.doneCount;
    final route = s.route;

    return RefreshIndicator(
      onRefresh: s.syncNow,
      child: ListView.separated(
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: list.length + 1,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (context, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('$done av $total tömda', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: total == 0 ? 0 : done / total,
                      minHeight: 14,
                      color: kOk,
                    ),
                  ),
                  if (route != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Rutt: ${formatDistance(route.distanceM)}'
                      '${route.durationS != null ? ' · ca ${(route.durationS! / 60).round()} min gång' : ''}'
                      '${route.roadGeometry ? '' : ' (fågelvägen)'}',
                      style: const TextStyle(fontSize: 17),
                    ),
                  ],
                ],
              ),
            );
          }
          final b = list[i - 1];
          return _BinRow(bin: b, done: s.isDone(b), number: s.routeNumber(b), isNext: b.id == s.nextBin?.id);
        },
      ),
    );
  }
}

class _BinRow extends StatelessWidget {
  const _BinRow({required this.bin, required this.done, required this.number, required this.isNext});

  final Bin bin;
  final bool done;
  final int? number;
  final bool isNext;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sub = done
        ? 'Tömd ${hhmm(bin.lastEmptiedAt!)}${bin.lastEmptiedByName != null ? ' av ${bin.lastEmptiedByName}' : ''}'
        : bin.lastEmptiedAt != null
            ? 'Senast tömd ${hhmm(bin.lastEmptiedAt!)}'
            : 'Ingen tömning registrerad';

    return Material(
      color: isNext ? cs.primary.withAlpha(30) : Colors.transparent,
      child: InkWell(
        onTap: () => showBinSheet(context, bin.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              BinPin(bin: bin, done: done, number: number, isNext: isNext, size: 56),
              const SizedBox(width: 14),
              Expanded(
                child: Opacity(
                  opacity: done ? 0.6 : 1,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (isNext)
                        const Text('NÄSTA',
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w900, letterSpacing: 1)),
                      Text(bin.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (!done) StatusChip(status: bin.status),
                          Text(sub, style: const TextStyle(fontSize: 16)),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 76,
                height: 76,
                child: done
                    ? Icon(Icons.check_circle, size: 48, color: kDone, semanticLabel: 'Tömd')
                    : FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: kOk,
                          foregroundColor: Colors.white,
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(76, 76),
                        ),
                        onPressed: () => markEmptiedWithUndo(context, bin),
                        child: const Icon(Icons.check, size: 44, semanticLabel: 'Markera som tömd'),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
