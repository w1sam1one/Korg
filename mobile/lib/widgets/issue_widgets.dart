import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../models/models.dart';
import '../screens/issue_screens.dart';
import '../state/app_scope.dart';
import '../theme.dart';
import 'bin_widgets.dart' show formatDistance, hhmm;
import 'common.dart';

/// Nivån som symbol och text (HÖG/MEDEL/LÅG), så att färgen aldrig är enda informationen.
class SeverityChip extends StatelessWidget {
  const SeverityChip({super.key, required this.severity, this.large = false});

  final Severity severity;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final fg = onSeverityColor(severity);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: large ? 12 : 8, vertical: large ? 6 : 3),
      decoration: BoxDecoration(color: severityColor(severity), borderRadius: BorderRadius.circular(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(severityIcon(severity), size: large ? 24 : 18, color: fg),
          const SizedBox(width: 4),
          Text(severityLabel(severity),
              style: TextStyle(color: fg, fontWeight: FontWeight.w900, fontSize: large ? 19 : 15, letterSpacing: 0.8)),
        ],
      ),
    );
  }
}

/// Symbol för ett ärende på kartan och i listan: en romb (korgar är runda, ytor fyrkantiga).
class IssuePin extends StatelessWidget {
  const IssuePin({super.key, required this.issue, this.size = 52});

  final Issue issue;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bg = issue.closed ? kDone : severityColor(issue.severity);
    final fg = issue.closed ? Colors.white : onSeverityColor(issue.severity);
    final inner = size * 0.72;
    return Semantics(
      label: 'ärende, ${issue.closed ? 'avslutat' : severityLabel(issue.severity).toLowerCase()}, ${issue.description}',
      excludeSemantics: true,
      child: SizedBox(
        width: size,
        height: size,
        child: Center(
          child: Transform.rotate(
            angle: 0.785398, // 45°
            child: Container(
              width: inner,
              height: inner,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(inner * 0.16),
                border: Border.all(color: Colors.white, width: 3),
                boxShadow: const [BoxShadow(color: Color(0x88000000), blurRadius: 4, offset: Offset(0, 2))],
              ),
              child: Transform.rotate(
                angle: -0.785398,
                child: Icon(issue.closed ? Icons.check : Icons.priority_high, color: fg, size: inner * 0.7),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tre stora knappar för nivån. Den valda är fylld och har en bock.
class SeverityPicker extends StatelessWidget {
  const SeverityPicker({super.key, required this.value, required this.onChanged});

  final Severity? value;
  final ValueChanged<Severity> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget option(Severity s) {
      final selected = s == value;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Semantics(
            selected: selected,
            button: true,
            label: 'Nivå ${severityLabel(s).toLowerCase()}',
            excludeSemantics: true,
            child: Material(
              color: selected ? severityColor(s) : cs.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(kRadius),
                side: BorderSide(color: selected ? severityColor(s) : cs.onSurface, width: selected ? 4 : 2),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(kRadius),
                onTap: () => onChanged(s),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 80),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(selected ? Icons.check_circle : severityIcon(s),
                          size: 30, color: selected ? onSeverityColor(s) : cs.onSurface),
                      const SizedBox(height: 4),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          severityLabel(s),
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            color: selected ? onSeverityColor(s) : cs.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(children: [for (final s in Severity.values) option(s)]);
  }
}

/// Fliken Ärenden: knapp för nytt ärende överst, sedan öppna (allvarligast först) och avslutade.
class IssueList extends StatelessWidget {
  const IssueList({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final all = s.orderedIssues;
    final open = all.where((i) => !i.closed).toList();
    final closed = all.where((i) => i.closed).toList();
    final rows = <WidgetBuilder>[
      (_) => const _NewIssueButton(),
      (_) => SectionHeader(title: 'Öppna ärenden', trailing: '${open.length}'),
      if (open.isEmpty)
        (_) => const Padding(
              padding: EdgeInsets.all(20),
              child: Text('Inga öppna ärenden i ditt leg.', style: TextStyle(fontSize: 19)),
            ),
      for (final i in open) (_) => IssueRow(issue: i),
      if (closed.isNotEmpty) ...[
        (_) => SectionHeader(title: 'Avslutade idag', trailing: '${closed.length}'),
        for (final i in closed) (_) => IssueRow(issue: i),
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

class _NewIssueButton extends StatelessWidget {
  const _NewIssueButton();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: SizedBox(
        width: double.infinity,
        height: 72,
        child: FilledButton.icon(
          onPressed: () => openNewIssue(context),
          icon: const Icon(Icons.add_a_photo, size: 32),
          label: const Text('NYTT ÄRENDE'),
        ),
      ),
    );
  }
}

/// En rad i listan: symbol, beskrivning, nivå, vem och när, och om det väntar på att skickas.
class IssueRow extends StatelessWidget {
  const IssueRow({super.key, required this.issue});

  final Issue issue;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final soft = Theme.of(context).colorScheme.onSurfaceVariant;
    final pos = s.myPosition;
    final dist = pos == null ? null : const Distance().as(LengthUnit.Meter, pos, issue.point);
    final text = issue.description.isEmpty ? 'Ärende utan beskrivning' : issue.description;
    return ListRow(
      onTap: () => openIssue(context, issue.clientId),
      leading: IssuePin(issue: issue, size: 54),
      title: Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: issue.closed ? soft : null),
      ),
      details: [
        if (issue.closed)
          Tag('AVSLUTAT', icon: Icons.check, background: kDone, foreground: Colors.white)
        else
          SeverityChip(severity: issue.severity),
        if (issue.fromAdmin) const Tag('FRÅN ADMIN', icon: Icons.campaign),
        Text(
          issue.closed && issue.closedAt != null
              ? 'Avslutat ${hhmm(issue.closedAt!)}${issue.closedByName != null ? ' av ${issue.closedByName}' : ''}'
              : '${hhmm(issue.createdAt)}${issue.createdByName != null ? ' · ${issue.createdByName}' : ''}',
          style: TextStyle(fontSize: 16, color: soft),
        ),
        if (dist != null && !issue.closed) Text(formatDistance(dist), style: TextStyle(fontSize: 16, color: soft)),
        if (issue.photos.isNotEmpty)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.photo_camera, size: 18, color: soft),
            Text(' ${issue.photos.length}', style: TextStyle(fontSize: 16, color: soft)),
          ]),
        if (s.isIssuePending(issue)) const PendingTag(),
      ],
      trailing: const SizedBox(width: 40, child: Icon(Icons.chevron_right, size: 32)),
    );
  }
}

/// "Väntar på täckning": ärendet, avslutet eller en bild har inte nått servern än.
class PendingTag extends StatelessWidget {
  const PendingTag({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tag('EJ SKICKAT', icon: Icons.cloud_upload, background: cs.onSurface, foreground: cs.surface);
  }
}

/// Liten bild. Visar bilden från telefonen om den inte laddats upp än, annars hämtas den från servern.
class IssuePhotoThumb extends StatefulWidget {
  const IssuePhotoThumb({super.key, required this.issue, required this.photo, this.size = 120});

  final Issue issue;
  final IssuePhoto photo;
  final double size;

  @override
  State<IssuePhotoThumb> createState() => _IssuePhotoThumbState();
}

class _IssuePhotoThumbState extends State<IssuePhotoThumb> {
  Future<Uint8List?>? _future;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = AppScope.read(context);
    final local = s.localPhoto(widget.photo.clientId);
    _future ??= local != null ? Future.value(local) : s.serverPhoto(widget.issue, widget.photo);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snap) {
        final data = snap.data;
        final child = data != null
            ? Image.memory(data, fit: BoxFit.cover, width: widget.size, height: widget.size, gaplessPlayback: true)
            : Center(
                child: snap.connectionState == ConnectionState.waiting
                    ? const CircularProgressIndicator()
                    : Icon(Icons.image_not_supported, size: 40, color: cs.onSurfaceVariant),
              );
        return Semantics(
          label: widget.photo.kind == 'avslut' ? 'Bild vid avslut' : 'Bild från rapporten',
          image: true,
          child: GestureDetector(
            onTap: data == null
                ? null
                : () =>
                    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PhotoViewScreen(data: data))),
            child: Container(
              width: widget.size,
              height: widget.size,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(kRadius),
                border: Border.all(color: cs.onSurface, width: 2),
              ),
              child: child,
            ),
          ),
        );
      },
    );
  }
}
