import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../config.dart';
import '../models/models.dart';
import '../services/photo_picker.dart';
import '../state/app_scope.dart';
import '../theme.dart';
import '../widgets/bin_widgets.dart' show formatDistance, hhmm;
import '../widgets/common.dart';
import '../widgets/issue_widgets.dart';

/// Högst så här många bilder när personalen skapar ett ärende (servern tar emot 6 totalt).
const int kMaxIssuePhotos = 3;

/// Påminnelse om personuppgifter. Visas där personalen tar bilder.
const String kPhotoPrivacyHint = 'Fotografera inte personer eller registreringsskyltar.';

Future<void> openNewIssue(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const NewIssueScreen()));

Future<void> openIssue(BuildContext context, String clientId) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => IssueDetailScreen(clientId: clientId)));

/// Stor knapp som tar en bild, med en ruta för varje bild som redan är tagen.
class _PhotoPicker extends StatelessWidget {
  const _PhotoPicker({required this.photos, required this.max, required this.onAdd, required this.onRemove});

  final List<PickedPhoto> photos;
  final int max;
  final VoidCallback onAdd;
  final ValueChanged<int> onRemove;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (photos.isNotEmpty)
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (var i = 0; i < photos.length; i++)
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 110,
                      height: 110,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(kRadius),
                        border: Border.all(color: cs.onSurface, width: 2),
                      ),
                      child: Image.memory(photos[i].bytes, fit: BoxFit.cover),
                    ),
                    Positioned(
                      right: -14,
                      top: -14,
                      child: Material(
                        color: cs.onSurface,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => onRemove(i),
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: Icon(Icons.close, color: cs.surface, size: 28, semanticLabel: 'Ta bort bilden'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        if (photos.isNotEmpty) const SizedBox(height: 12),
        if (photos.length < max)
          SizedBox(
            height: 72,
            child: OutlinedButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.photo_camera, size: 32),
              label: Text(photos.isEmpty ? 'TA BILD' : 'TA EN BILD TILL'),
            ),
          ),
        const SizedBox(height: 6),
        Text(kPhotoPrivacyHint, style: TextStyle(fontSize: 16, color: cs.onSurfaceVariant)),
      ],
    );
  }
}

Future<PickedPhoto?> _takePhoto(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    return await PhotoPicker.pick();
  } catch (_) {
    messenger.showSnackBar(const SnackBar(content: Text('Kameran gick inte att öppna. Kontrollera behörigheten.')));
    return null;
  }
}

// ======================================================================= nytt ärende
class NewIssueScreen extends StatefulWidget {
  const NewIssueScreen({super.key});

  @override
  State<NewIssueScreen> createState() => _NewIssueScreenState();
}

class _NewIssueScreenState extends State<NewIssueScreen> {
  final _text = TextEditingController();
  final MapController _map = MapController();
  final List<PickedPhoto> _photos = [];
  Severity? _severity;
  LatLng? _pos;
  bool _locating = true;
  bool _gps = false;
  bool _saving = false;
  bool _mapReady = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Börja med den senast kända positionen, så att kartan syns direkt. Uppdateras sedan.
      final last = AppScope.read(context).myPosition;
      if (last != null) setState(() => _pos = last);
      _locate();
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  /// Platsen är där personen står. Utan GPS används mitten av legets korgar,
  /// och personen flyttar kartan så att pricken hamnar rätt.
  Future<void> _locate() async {
    final s = AppScope.read(context);
    setState(() => _locating = true);
    final p = await s.locate();
    if (!mounted) return;
    LatLng? fallback;
    if (p == null && _pos == null) {
      final pts = s.bins.map((b) => b.point).toList();
      fallback = pts.isEmpty
          ? AppConfig.defaultCenter
          : LatLng(pts.map((x) => x.latitude).reduce((a, b) => a + b) / pts.length,
              pts.map((x) => x.longitude).reduce((a, b) => a + b) / pts.length);
    }
    setState(() {
      _locating = false;
      _gps = p != null || _pos != null;
      _pos = p ?? _pos ?? fallback;
    });
    if (_mapReady && _pos != null) _map.move(_pos!, 18);
  }

  Future<void> _addPhoto() async {
    final p = await _takePhoto(context);
    if (p != null && mounted) setState(() => _photos.add(p));
  }

  Future<void> _save() async {
    final s = AppScope.read(context);
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final sev = _severity, pos = _pos;
    if (sev == null || pos == null) return;
    setState(() => _saving = true);
    await s.createIssue(position: pos, severity: sev, description: _text.text, photos: List.of(_photos));
    nav.pop();
    messenger.showSnackBar(SnackBar(
      content: Text(
          s.online ? 'Ärendet är skickat till arbetsledningen.' : 'Ärendet är sparat och skickas när du har täckning.'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final canSave = _severity != null && _pos != null && !_saving;
    return Scaffold(
      appBar: AppBar(title: const Text('Nytt ärende')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          const Text('1. Hur allvarligt är det?', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          SeverityPicker(value: _severity, onChanged: (v) => setState(() => _severity = v)),
          const SizedBox(height: 24),
          const Text('2. Ta en bild (valfritt)', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          _PhotoPicker(
            photos: _photos,
            max: kMaxIssuePhotos,
            onAdd: _addPhoto,
            onRemove: (i) => setState(() => _photos.removeAt(i)),
          ),
          const SizedBox(height: 24),
          const Text('3. Kort beskrivning (valfritt)', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          TextField(
            controller: _text,
            maxLength: 500,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            style: const TextStyle(fontSize: 19),
            decoration: const InputDecoration(hintText: 't.ex. Trasig bänk, glas på marken'),
          ),
          const SizedBox(height: 16),
          const Text('4. Var?', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
          const SizedBox(height: 6),
          Text(
            _locating
                ? 'Söker din position …'
                : _gps
                    ? 'Din position. Flytta kartan om pricken ska stå någon annanstans.'
                    : 'Ingen GPS-position. Flytta kartan så att pricken hamnar där ärendet är.',
            style: TextStyle(fontSize: 17, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          if (_pos != null)
            Container(
              height: 240,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(kRadius),
                border: Border.all(color: cs.onSurface, width: 2),
              ),
              child: Stack(
                children: [
                  FlutterMap(
                    mapController: _map,
                    options: MapOptions(
                      initialCenter: _pos!,
                      initialZoom: 18,
                      interactionOptions:
                          const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
                      onMapReady: () => _mapReady = true,
                      onPositionChanged: (camera, hasGesture) {
                        if (hasGesture) _pos = camera.center;
                      },
                    ),
                    children: [
                      TileLayer(urlTemplate: AppConfig.tileUrl, userAgentPackageName: AppConfig.userAgentPackageName),
                    ],
                  ),
                  // Pricken står still i mitten; kartan flyttas under den.
                  IgnorePointer(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 40),
                        child: Icon(Icons.location_on,
                            size: 48, color: _severity == null ? kBrand : severityColor(_severity!)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          SizedBox(
            height: 64,
            child: OutlinedButton.icon(
              onPressed: _locating ? null : _locate,
              icon: const Icon(Icons.my_location, size: 28),
              label: const Text('MIN POSITION'),
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            height: 72,
            child: FilledButton.icon(
              onPressed: canSave ? _save : null,
              icon: const Icon(Icons.send, size: 30),
              label: const Text('SKICKA ÄRENDE'),
            ),
          ),
          if (_severity == null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child:
                  Text('Välj först hur allvarligt det är.', style: TextStyle(fontSize: 17, color: cs.onSurfaceVariant)),
            ),
        ],
      ),
    );
  }
}

// ======================================================================= detaljer och avsluta
class IssueDetailScreen extends StatelessWidget {
  const IssueDetailScreen({super.key, required this.clientId});

  final String clientId;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final issue = s.issueByClientId(clientId);
    final cs = Theme.of(context).colorScheme;
    if (issue == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Ärende')),
        body: const Center(child: Text('Ärendet finns inte längre.', style: TextStyle(fontSize: 19))),
      );
    }
    final pos = s.myPosition;
    final dist = pos == null ? null : const Distance().as(LengthUnit.Meter, pos, issue.point);
    final reportPhotos = issue.photos.where((p) => p.kind != 'avslut').toList();
    final closePhotos = issue.photos.where((p) => p.kind == 'avslut').toList();
    final soft = TextStyle(fontSize: 17, color: cs.onSurfaceVariant);

    return Scaffold(
      appBar: AppBar(title: const Text('Ärende')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (issue.closed)
                const Tag('AVSLUTAT', icon: Icons.check, background: kDone, foreground: Colors.white)
              else
                SeverityChip(severity: issue.severity, large: true),
              if (issue.fromAdmin) const Tag('FRÅN ADMIN', icon: Icons.campaign),
              if (s.isIssuePending(issue)) const PendingTag(),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            issue.description.isEmpty ? 'Ingen beskrivning.' : issue.description,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Text(
            '${issue.fromAdmin ? 'Från' : 'Rapporterat av'} ${issue.createdByName ?? 'okänd'} kl ${hhmm(issue.createdAt)}'
            '${issue.areaName != null ? ' · ${issue.areaName}' : ''}',
            style: soft,
          ),
          if (dist != null) Text('${formatDistance(dist)} från dig', style: soft),
          const SizedBox(height: 14),
          Container(
            height: 200,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(kRadius),
              border: Border.all(color: cs.onSurface, width: 2),
            ),
            child: FlutterMap(
              options: MapOptions(
                initialCenter: issue.point,
                initialZoom: 17,
                interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
              ),
              children: [
                TileLayer(urlTemplate: AppConfig.tileUrl, userAgentPackageName: AppConfig.userAgentPackageName),
                MarkerLayer(markers: [
                  Marker(point: issue.point, width: 56, height: 56, child: IssuePin(issue: issue, size: 56)),
                  if (pos != null)
                    Marker(
                      point: pos,
                      width: 26,
                      height: 26,
                      child: Container(
                        decoration: BoxDecoration(
                          color: kMyPosition,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 4),
                        ),
                      ),
                    ),
                ]),
              ],
            ),
          ),
          if (reportPhotos.isNotEmpty) ...[
            const SizedBox(height: 16),
            Wrap(spacing: 12, runSpacing: 12, children: [
              for (final p in reportPhotos) IssuePhotoThumb(issue: issue, photo: p),
            ]),
          ],
          const SizedBox(height: 20),
          if (issue.closed) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: framedBox(context, border: kDone),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Avslutat${issue.closedAt != null ? ' kl ${hhmm(issue.closedAt!)}' : ''}'
                    '${issue.closedByName != null ? ' av ${issue.closedByName}' : ''}',
                    style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                  ),
                  if (issue.closeNote.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(issue.closeNote, style: const TextStyle(fontSize: 18)),
                  ],
                  if (closePhotos.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(spacing: 12, runSpacing: 12, children: [
                      for (final p in closePhotos) IssuePhotoThumb(issue: issue, photo: p),
                    ]),
                  ],
                ],
              ),
            ),
          ] else
            SizedBox(
              height: 76,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: kOk, foregroundColor: Colors.white),
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => CloseIssueScreen(clientId: clientId))),
                icon: const Icon(Icons.check_circle, size: 34),
                label: const Text('AVSLUTAT'),
              ),
            ),
        ],
      ),
    );
  }
}

/// Avsluta ett ärende, med valfri bild och kommentar.
class CloseIssueScreen extends StatefulWidget {
  const CloseIssueScreen({super.key, required this.clientId});

  final String clientId;

  @override
  State<CloseIssueScreen> createState() => _CloseIssueScreenState();
}

class _CloseIssueScreenState extends State<CloseIssueScreen> {
  final _text = TextEditingController();
  final List<PickedPhoto> _photos = [];
  bool _saving = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final s = AppScope.read(context);
    final issue = s.issueByClientId(widget.clientId);
    if (issue == null) return;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    await s.closeIssue(issue, note: _text.text, photo: _photos.isEmpty ? null : _photos.first);
    nav.pop();
    messenger.showSnackBar(const SnackBar(content: Text('Ärendet är avslutat.')));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Avsluta ärende')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          const Text('Bild på resultatet (valfritt)', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          _PhotoPicker(
            photos: _photos,
            max: 1,
            onAdd: () async {
              final p = await _takePhoto(context);
              if (p != null && mounted) setState(() => _photos.add(p));
            },
            onRemove: (i) => setState(() => _photos.removeAt(i)),
          ),
          const SizedBox(height: 24),
          const Text('Kommentar (valfritt)', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          TextField(
            controller: _text,
            maxLength: 500,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            style: const TextStyle(fontSize: 19),
            decoration: const InputDecoration(hintText: 't.ex. Sopat och tömt'),
          ),
          const SizedBox(height: 20),
          SizedBox(
            height: 76,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: kOk, foregroundColor: Colors.white),
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.check_circle, size: 34),
              label: const Text('MARKERA SOM AVSLUTAT'),
            ),
          ),
        ],
      ),
    );
  }
}

/// En bild i helskärm. Nyp för att zooma.
class PhotoViewScreen extends StatelessWidget {
  const PhotoViewScreen({super.key, required this.data});

  final Uint8List data;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(title: const Text('Bild')),
      body: InteractiveViewer(maxScale: 5, child: Center(child: Image.memory(data))),
    );
  }
}
