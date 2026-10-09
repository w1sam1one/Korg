import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/api_client.dart';
import '../state/app_scope.dart';
import '../widgets/bin_widgets.dart';

/// Personalens egna tömningar de senaste 7 dagarna (hämtas från servern).
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  Future<List<HistoryEntry>>? _future;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _future ??= AppScope.read(context).api.myHistory();
  }

  static String _day(DateTime t) {
    const days = ['måndag', 'tisdag', 'onsdag', 'torsdag', 'fredag', 'lördag', 'söndag'];
    final l = t.toLocal();
    return '${days[l.weekday - 1]} ${l.day}/${l.month}';
  }

  @override
  Widget build(BuildContext context) {
    final pending = AppScope.of(context).pendingCount;
    return Scaffold(
      appBar: AppBar(title: const Text('Min historik')),
      body: FutureBuilder<List<HistoryEntry>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            final e = snap.error;
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  e is ApiException && e.offline
                      ? 'Historiken kräver täckning. Försök igen senare.'
                      : 'Kunde inte hämta historiken: $e',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 19),
                ),
              ),
            );
          }
          final rows = snap.data ?? const <HistoryEntry>[];
          final children = <Widget>[
            if (pending > 0)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text('$pending händelser är inte skickade än och syns inte här förrän de synkats.',
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              ),
          ];
          String? lastDay;
          for (final r in rows) {
            final d = _day(r.emptiedAt);
            if (d != lastDay) {
              lastDay = d;
              final count = rows.where((x) => _day(x.emptiedAt) == d).length;
              children.add(Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
                child: Text('${d[0].toUpperCase()}${d.substring(1)} · $count korgar',
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
              ));
            }
            children.add(ListTile(
              minVerticalPadding: 12,
              leading: Text(hhmm(r.emptiedAt), style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
              title: Text(r.binName, style: const TextStyle(fontSize: 19)),
              subtitle: r.areaName != null ? Text(r.areaName!, style: const TextStyle(fontSize: 16)) : null,
            ));
          }
          if (rows.isEmpty) {
            children.add(const Padding(
              padding: EdgeInsets.all(24),
              child: Text('Inga tömningar de senaste 7 dagarna.', style: TextStyle(fontSize: 19)),
            ));
          }
          return ListView(children: children);
        },
      ),
    );
  }
}
