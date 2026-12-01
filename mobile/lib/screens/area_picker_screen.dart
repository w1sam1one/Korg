import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_scope.dart';
import '../widgets/common.dart';

/// Val av leg för dagen. Standard är personalens eget leg, men vid vikariat
/// eller som extrapersonal kan vilket leg som helst väljas.
class AreaPickerScreen extends StatefulWidget {
  const AreaPickerScreen({super.key, this.isSwitch = false});

  /// true = öppnad från menyn ("Byt leg") ovanpå arbetsvyn.
  final bool isSwitch;

  @override
  State<AreaPickerScreen> createState() => _AreaPickerScreenState();
}

class _AreaPickerScreenState extends State<AreaPickerScreen> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppScope.read(context).refreshAreas();
    });
  }

  Future<void> _pick(Area a) async {
    if (_busy) return;
    setState(() => _busy = true);
    final nav = Navigator.of(context);
    await AppScope.read(context).selectArea(a);
    if (!mounted) return;
    setState(() => _busy = false);
    if (widget.isSwitch) nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final me = s.staff;
    final t = Theme.of(context).textTheme;

    final defaultId = me?.defaultAreaId;
    // Finns inte listan (offline första gången) används det vi vet om eget leg.
    final Area? mine = defaultId == null
        ? null
        : s.areas.where((a) => a.id == defaultId).firstOrNull ??
            Area(id: defaultId, name: me?.defaultAreaName ?? 'Mitt leg');
    final others = s.areas.where((a) => a.id != defaultId).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isSwitch ? 'Byt leg' : 'Välj leg för idag'),
        automaticallyImplyLeading: widget.isSwitch,
        actions: [
          if (!widget.isSwitch)
            IconButton(
              tooltip: 'Logga ut',
              icon: const Icon(Icons.logout),
              onPressed: () => s.logout(),
            ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: s.refreshAreas,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text('Hej ${me?.name.split(' ').first ?? ''}!',
                  style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 16),
              if (mine != null) ...[
                Text('Ditt ordinarie leg', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                _AreaButton(area: mine, primary: true, current: s.currentArea?.id == mine.id, onTap: () => _pick(mine)),
                const SizedBox(height: 28),
                Text('Vikariat eller extrapersonal – välj annat leg',
                    style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              ] else
                Text('Välj leg', style: t.titleMedium),
              const SizedBox(height: 8),
              for (final a in others) ...[
                _AreaButton(area: a, current: s.currentArea?.id == a.id, onTap: () => _pick(a)),
                const SizedBox(height: 12),
              ],
              if (s.areas.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    s.online ? 'Hämtar leg…' : 'Ingen kontakt med servern. Dra nedåt för att försöka igen.',
                    style: t.titleMedium,
                  ),
                ),
              if (_busy) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
            ],
          ),
        ),
      ),
    );
  }
}

class _AreaButton extends StatelessWidget {
  const _AreaButton({required this.area, required this.onTap, this.primary = false, this.current = false});

  final Area area;
  final VoidCallback onTap;
  final bool primary;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = primary ? cs.onPrimary : cs.onSurface;
    final child = Row(
      children: [
        Icon(primary ? Icons.home_work : Icons.map_outlined, size: 34),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(area.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
              if (area.binCount > 0 || current) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (area.binCount > 0)
                      Text('${area.binCount} korgar',
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                    // Ombytta färger mot knappen, så att brickan syns på både fylld och vit knapp.
                    if (current)
                      Tag('VALT NU', icon: Icons.check, background: fg, foreground: primary ? cs.primary : cs.surface),
                  ],
                ),
              ],
            ],
          ),
        ),
        const Icon(Icons.chevron_right, size: 36),
      ],
    );
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size.fromHeight(88)),
      alignment: Alignment.centerLeft,
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16, vertical: 12)),
    );
    return primary
        ? FilledButton(onPressed: onTap, style: style, child: child)
        : OutlinedButton(onPressed: onTap, style: style, child: child);
  }
}
