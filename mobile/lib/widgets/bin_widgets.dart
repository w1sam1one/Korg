import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/models.dart';
import '../state/app_scope.dart';
import '../theme.dart';

String hhmm(DateTime t) {
  final l = t.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

String formatDistance(double m) => m < 1000 ? '${m.round()} m' : '${(m / 1000).toStringAsFixed(1)} km';

/// Korgens symbol på kartan och i listan: en papperskorg i statusfärgen.
/// I övre högra hörnet sitter en bricka med numret i tömningsordningen, en bock
/// när korgen är tömd, eller statussymbolen när korgen saknar nummer och inte är OK.
class BinPin extends StatelessWidget {
  const BinPin({super.key, required this.bin, required this.done, this.number, this.isNext = false, this.size = 52});

  final Bin bin;
  final bool done;
  final int? number;
  final bool isNext;

  /// Hela symbolens bredd och höjd, brickan inräknad.
  final double size;

  @override
  Widget build(BuildContext context) {
    final bg = done ? kDone : statusColor(bin.status);
    final fg = done ? Colors.white : onStatusColor(bin.status);
    final circle = size * 0.86;
    final badge = size * 0.5;

    Widget? badgeChild;
    var badgeBg = Colors.black;
    if (done) {
      badgeBg = kOk;
      badgeChild = Icon(Icons.check, color: Colors.white, size: badge * 0.72);
    } else if (number != null) {
      badgeChild = Text('$number',
          style: TextStyle(
              color: Colors.white,
              fontSize: badge * (number! > 99 ? 0.42 : 0.58),
              height: 1,
              fontWeight: FontWeight.w900));
    } else if (bin.status != BinStatus.ok) {
      badgeChild = Icon(statusIcon(bin.status), color: Colors.white, size: badge * 0.72);
    }

    // Skärmläsare: läs upp nummer, status och om korgen är tömd.
    final label = [
      if (isNext) 'Nästa',
      'Papperskorg',
      if (number != null) 'nummer $number',
      bin.name,
      done ? 'tömd' : binStatusLabel(bin.status).toLowerCase(),
    ].join(', ');
    return Semantics(
      label: label,
      excludeSemantics: true,
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              bottom: 0,
              child: Container(
                width: circle,
                height: circle,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: bg,
                  shape: BoxShape.circle,
                  border: Border.all(color: isNext ? Colors.black : Colors.white, width: isNext ? 5 : 3),
                  boxShadow: const [BoxShadow(color: Color(0x88000000), blurRadius: 4, offset: Offset(0, 2))],
                ),
                child: Icon(kBinIcon, color: fg, size: circle * 0.58),
              ),
            ),
            if (badgeChild != null)
              Positioned(
                right: 0,
                top: 0,
                child: Container(
                  width: badge,
                  height: badge,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: badgeBg,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                  child: badgeChild,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Statusetikett med symbol och text, så att färg aldrig är enda informationen.
/// "OK" är en ram utan fyllning, så att SNART FULL och FULL är det som sticker ut.
class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.status});

  final BinStatus status;

  @override
  Widget build(BuildContext context) {
    final ok = status == BinStatus.ok;
    final fill = statusColor(status);
    final fg = ok ? okOn(Theme.of(context).brightness) : onStatusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: ok ? Colors.transparent : fill,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: ok ? fg : fill, width: 2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(statusIcon(status), size: 18, color: fg),
          const SizedBox(width: 4),
          Flexible(
            child: Text(binStatusLabel(status), style: TextStyle(color: fg, fontWeight: FontWeight.w900, fontSize: 15)),
          ),
        ],
      ),
    );
  }
}

// ================================================================ handlingar
/// Markerar en korg som tömd och visar en stor "ÅNGRA"-knapp i några sekunder.
Future<void> markEmptiedWithUndo(BuildContext context, Bin bin) async {
  final s = AppScope.read(context);
  final messenger = ScaffoldMessenger.of(context);
  if (s.isDone(bin)) {
    final again = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Redan tömd'),
        content: Text('${bin.name} tömdes ${hhmm(bin.lastEmptiedAt!)}. Registrera en tömning till?',
            style: const TextStyle(fontSize: 19)),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('NEJ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('JA')),
        ],
      ),
    );
    if (again != true) return;
  }
  final opId = await s.markEmptied(bin);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
    duration: const Duration(seconds: 6),
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
    content: Row(
      children: [
        const Icon(Icons.check_circle, color: Colors.white, size: 30),
        const SizedBox(width: 12),
        Expanded(child: Text('${bin.name} – tömd', maxLines: 3, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 8),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
          onPressed: () {
            messenger.hideCurrentSnackBar();
            s.undoEmptied(opId);
          },
          child: const Text('ÅNGRA'),
        ),
      ],
    ),
  ));
}

Future<void> openDirections(Bin b) async {
  final uri = Platform.isIOS
      ? Uri.parse('https://maps.apple.com/?daddr=${b.lat},${b.lng}&dirflg=w')
      : Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${b.lat},${b.lng}&travelmode=walking');
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

// ================================================================ detaljvy
Future<void> showBinSheet(BuildContext context, int binId) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => BinSheet(binId: binId),
  );
}

class BinSheet extends StatelessWidget {
  const BinSheet({super.key, required this.binId});

  final int binId;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final bin = s.binById(binId);
    if (bin == null) return const SizedBox(height: 120, child: Center(child: Text('Korgen finns inte längre')));
    final done = s.isDone(bin);
    final number = s.routeNumber(bin);
    final undoOp = s.undoableOpFor(bin);
    final t = Theme.of(context).textTheme;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              BinPin(bin: bin, done: done, number: number, size: 60),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(bin.name, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w900)),
                    const SizedBox(height: 6),
                    StatusChip(status: bin.status),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _InfoLine(
            icon: Icons.schedule,
            text: bin.lastEmptiedAt == null
                ? 'Ingen tömning registrerad'
                : '${done ? 'Tömd i denna runda' : 'Senast tömd'} ${_dayLabel(bin.lastEmptiedAt!)} ${hhmm(bin.lastEmptiedAt!)}'
                    '${bin.lastEmptiedByName != null ? ' av ${bin.lastEmptiedByName}' : ''}',
          ),
          const SizedBox(height: 6),
          _InfoLine(icon: Icons.key, text: 'Lås: ${bin.lockMethod}'),
          const SizedBox(height: 20),
          // Minsta höjd, inte fast: med stor text får knappens text två rader.
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 80),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: done ? kDone : kOk,
                foregroundColor: Colors.white,
                textStyle: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
              ),
              icon: const Icon(Icons.check, size: 34),
              label: Text(done ? 'TÖMD IGEN' : 'MARKERA SOM TÖMD'),
              onPressed: () async {
                final nav = Navigator.of(context);
                await markEmptiedWithUndo(context, bin);
                if (nav.canPop()) nav.pop();
              },
            ),
          ),
          if (undoOp != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.undo),
              label: const Text('ÅNGRA MIN TÖMNING'),
              onPressed: () => s.undoEmptied(undoOp),
            ),
          ],
          const SizedBox(height: 24),
          Text('Rapportera fyllnadsgrad', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          // Lika höga knappar även när texten i en av dem får två rader.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final st in BinStatus.values) ...[
                  Expanded(
                    child: _StatusButton(status: st, selected: bin.status == st, onTap: () => s.reportStatus(bin, st)),
                  ),
                  if (st != BinStatus.values.last) const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          const SizedBox(height: 24),
          OutlinedButton.icon(
            icon: const Icon(Icons.directions_walk),
            label: const Text('VÄGBESKRIVNING'),
            onPressed: () => openDirections(bin),
          ),
        ],
      ),
    );
  }

  static String _dayLabel(DateTime t) {
    final l = t.toLocal();
    final n = DateTime.now();
    if (l.year == n.year && l.month == n.month && l.day == n.day) return 'idag';
    final y = n.subtract(const Duration(days: 1));
    if (l.year == y.year && l.month == y.month && l.day == y.day) return 'igår';
    return '${l.day}/${l.month}';
  }
}

class _StatusButton extends StatelessWidget {
  const _StatusButton({required this.status, required this.selected, required this.onTap});

  final BinStatus status;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = statusColor(status);
    final child = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(statusIcon(status), size: 28),
        const SizedBox(height: 2),
        Text(binStatusLabel(status), textAlign: TextAlign.center),
      ],
    );
    return Semantics(
      selected: selected,
      child: ConstrainedBox(
        // Minsta höjd, inte fast: med stor text får "SNART FULL" två rader.
        constraints: const BoxConstraints(minHeight: 84),
        child: selected
            ? FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: color,
                  foregroundColor: onStatusColor(status),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
                ),
                onPressed: onTap,
                child: child,
              )
            : OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: color, width: 3),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
                onPressed: onTap,
                child: child,
              ),
      ),
    );
  }
}

/// En rad med symbol och text i detaljvyn.
class _InfoLine extends StatelessWidget {
  const _InfoLine({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 24),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 18))),
      ],
    );
  }
}
