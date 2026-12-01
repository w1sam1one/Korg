import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_scope.dart';
import '../theme.dart';
import 'bin_widgets.dart';
import 'common.dart';
import 'task_widgets.dart';

/// Avbockningslista i tömningsordning (admins). Överst står hur mycket som är kvar,
/// sedan nästa korg som ett eget kort, resten av korgarna, de tömda och sist legets ytor.
class BinList extends StatelessWidget {
  const BinList({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final ordered = s.orderedBins;
    final pending = ordered.where((b) => !s.isDone(b)).toList();
    final emptied = ordered.where(s.isDone).toList();
    final next = s.nextBin;
    final tasks = s.orderedTasks;

    // Raderna byggs först när de rullas fram.
    final rows = <WidgetBuilder>[
      (_) => _Summary(left: pending.length, total: ordered.length),
      for (final b in pending)
        if (b.id == next?.id)
          (_) => _NextBinCard(bin: b, number: s.routeNumber(b))
        else
          (_) => _BinRow(bin: b, number: s.routeNumber(b)),
      if (emptied.isNotEmpty) ...[
        (_) => SectionHeader(title: 'Tömda', trailing: '${emptied.length} av ${ordered.length}'),
        for (final b in emptied) (_) => _EmptiedRow(bin: b, number: s.routeNumber(b)),
      ],
      if (tasks.isNotEmpty) ...[
        (_) => SectionHeader(title: 'Ytor att städa', trailing: '${s.taskDoneCount} av ${tasks.length} klara'),
        for (final t in tasks) (_) => TaskRow(task: t, done: s.isTaskDone(t)),
      ],
    ];

    return RefreshIndicator(
      onRefresh: s.syncNow,
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: rows.length,
        itemBuilder: (context, i) => rows[i](context),
      ),
    );
  }
}

/// Överst i listan: hur många korgar som är kvar, och varifrån ordningen kommer.
class _Summary extends StatelessWidget {
  const _Summary({required this.left, required this.total});

  final int left;
  final int total;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final route = s.route;
    final done = total - left;
    final String headline;
    if (total == 0) {
      headline = 'Inga korgar i leget';
    } else if (left == 0) {
      headline = 'Alla korgar är tömda';
    } else {
      headline = left == 1 ? '1 korg kvar' : '$left korgar kvar';
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Wrap: med stor text hamnar "x av y tömda" på egen rad i stället för att tränga ihop rubriken.
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: 12,
              runSpacing: 2,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (total > 0 && left == 0) ...[
                      Icon(Icons.task_alt, size: 34, color: okOn(Theme.of(context).brightness)),
                      const SizedBox(width: 10),
                    ],
                    Flexible(
                      child: Text(headline, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900)),
                    ),
                  ],
                ),
                if (total > 0)
                  Text('$done av $total tömda', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          const SizedBox(height: 10),
          RoundProgress(done: done, total: total),
          if (route == null && s.hasAdminOrder) ...[
            const SizedBox(height: 10),
            const Row(
              children: [
                Icon(Icons.format_list_numbered, size: 22),
                SizedBox(width: 8),
                Expanded(child: Text('Ordningen är bestämd av arbetsledningen.', style: TextStyle(fontSize: 17))),
              ],
            ),
          ],
          if (route != null) ...[
            const SizedBox(height: 10),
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
}

String? _lastEmptied(Bin bin) => bin.lastEmptiedAt != null ? 'Senast tömd ${hhmm(bin.lastEmptiedAt!)}' : null;

/// Nästa korg i ordningen: ett inramat kort med en bred TÖMD-knapp.
class _NextBinCard extends StatelessWidget {
  const _NextBinCard({required this.bin, required this.number});

  final Bin bin;
  final int? number;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sub = _lastEmptied(bin);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: framedBox(context, color: cs.primary.withAlpha(24), border: cs.primary, width: 3),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => showBinSheet(context, bin.id),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
              child: Row(
                children: [
                  BinPin(bin: bin, done: false, number: number, isNext: true, size: 64),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Tag('NÄSTA'),
                        const SizedBox(height: 6),
                        Text(bin.name, style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w900, height: 1.15)),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            StatusChip(status: bin.status),
                            if (sub != null) Text(sub, style: const TextStyle(fontSize: 16)),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right, size: 34),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: SizedBox(
              height: 72,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: kOk,
                  foregroundColor: Colors.white,
                  textStyle: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 0.5),
                ),
                onPressed: () => markEmptiedWithUndo(context, bin),
                icon: const Icon(Icons.check, size: 34),
                label: const Text('TÖMD'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// En korg som är kvar att tömma.
class _BinRow extends StatelessWidget {
  const _BinRow({required this.bin, required this.number});

  final Bin bin;
  final int? number;

  @override
  Widget build(BuildContext context) {
    final sub = _lastEmptied(bin);
    return ListRow(
      onTap: () => showBinSheet(context, bin.id),
      leading: BinPin(bin: bin, done: false, number: number, size: 56),
      title: Text(bin.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
      details: [
        StatusChip(status: bin.status),
        if (sub != null) Text(sub, style: const TextStyle(fontSize: 16)),
      ],
      trailing: SizedBox(
        width: 72,
        height: 72,
        child: FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: kOk,
            foregroundColor: Colors.white,
            padding: EdgeInsets.zero,
            minimumSize: const Size(72, 72),
          ),
          onPressed: () => markEmptiedWithUndo(context, bin),
          child: const Icon(Icons.check, size: 42, semanticLabel: 'Markera som tömd'),
        ),
      ),
    );
  }
}

/// En korg som redan är tömd i den här rundan. Lugnare rad utan knapp:
/// tryck på raden för att ångra eller tömma igen.
class _EmptiedRow extends StatelessWidget {
  const _EmptiedRow({required this.bin, required this.number});

  final Bin bin;
  final int? number;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final soft = t.colorScheme.onSurfaceVariant;
    final by = bin.lastEmptiedByName != null ? ' av ${bin.lastEmptiedByName}' : '';
    return ListRow(
      onTap: () => showBinSheet(context, bin.id),
      leading: BinPin(bin: bin, done: true, number: number, size: 48),
      title: Text(bin.name, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: soft)),
      details: [Text('Tömd ${hhmm(bin.lastEmptiedAt!)}$by', style: TextStyle(fontSize: 16, color: soft))],
      trailing: const SizedBox(width: 72, child: Icon(Icons.chevron_right, size: 32)),
    );
  }
}
