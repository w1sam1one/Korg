import 'package:flutter/material.dart';

import '../config.dart';
import '../state/app_scope.dart';
import '../widgets/bin_list.dart';
import '../widgets/bin_map.dart';
import '../widgets/bin_widgets.dart';
import '../widgets/common.dart';
import '../widgets/issue_widgets.dart';
import '../widgets/status_widgets.dart';
import 'area_picker_screen.dart';
import 'history_screen.dart';

enum HomeMenuAction { switchArea, newRound, history, theme, logout }

/// Flikarna i arbetsvyn.
abstract final class HomeTab {
  static const int map = 0;
  static const int list = 1;
  static const int issues = 2;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tab = 0;
  late final AppLifecycleListener _lifecycle;
  ValueNotifier<int?>? _tabRequest;

  /// Visa fliken som någon bett om (t.ex. Ärenden efter ett tryck på en notis).
  void _onTabRequest() {
    final t = _tabRequest?.value;
    if (t == null || !mounted) return;
    setState(() => _tab = t);
    _tabRequest!.value = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final req = AppScope.read(context).tabRequest;
    if (!identical(req, _tabRequest)) {
      _tabRequest?.removeListener(_onTabRequest);
      _tabRequest = req..addListener(_onTabRequest);
      WidgetsBinding.instance.addPostFrameCallback((_) => _onTabRequest());
    }
  }

  @override
  void initState() {
    super.initState();
    // Synka och kontrollera ny dag när appen öppnas igen.
    _lifecycle = AppLifecycleListener(onResume: () {
      if (!mounted) return;
      final s = AppScope.read(context);
      s.checkNewDay();
      s.syncNow();
    });
  }

  @override
  void dispose() {
    _tabRequest?.removeListener(_onTabRequest);
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _optimize() async {
    final s = AppScope.read(context);
    final messenger = ScaffoldMessenger.of(context);
    if (s.bins.where((b) => !s.isDone(b)).isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('Alla korgar är redan tömda')));
      return;
    }
    final plan = await s.optimizeRoute();
    if (plan == null || !mounted) return;
    final mins = plan.durationS != null ? ' · ca ${(plan.durationS! / 60).round()} min' : '';
    // Utan position börjar rutten vid en ytterkant av leget – säg varför.
    final noPos = s.lastRouteUsedPosition
        ? ''
        : '\nDin position saknas, så rutten börjar i utkanten av leget. Slå på platstjänster för ett bättre förslag.';
    messenger.showSnackBar(SnackBar(
      duration: Duration(seconds: s.lastRouteUsedPosition ? 4 : 8),
      content: Text('Rutt klar: ${plan.order.length} korgar, ${formatDistance(plan.distanceM)}$mins$noPos'),
    ));
  }

  Future<void> _onMenu(HomeMenuAction a) async {
    final s = AppScope.read(context);
    final nav = Navigator.of(context);
    switch (a) {
      case HomeMenuAction.switchArea:
        await nav.push(MaterialPageRoute<void>(builder: (_) => const AreaPickerScreen(isSwitch: true)));
      case HomeMenuAction.newRound:
        final okRound = await _confirm(
          'Starta ny runda?',
          'Alla korgar visas som otömda igen (t.ex. inför eftermiddagens runda). Historiken påverkas inte.',
          'STARTA',
        );
        if (okRound) await s.startNewRound();
      case HomeMenuAction.history:
        await nav.push(MaterialPageRoute<void>(builder: (_) => const HistoryScreen()));
      case HomeMenuAction.theme:
        final dark = Theme.of(context).brightness == Brightness.dark;
        await s.setThemeMode(dark ? ThemeMode.light : ThemeMode.dark);
      case HomeMenuAction.logout:
        final pending = s.pendingCount;
        final okLogout = await _confirm(
          'Logga ut?',
          pending > 0
              ? '$pending händelser är inte skickade än. De sparas i telefonen och skickas när du loggar in igen.'
              : 'Du kan logga in igen när som helst.',
          'LOGGA UT',
        );
        if (okLogout) await s.logout();
    }
  }

  Future<bool> _confirm(String title, String body, String yes) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body, style: const TextStyle(fontSize: 18)),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('AVBRYT')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
        ],
      ),
    );
    return r == true;
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final area = s.currentArea;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(area?.name ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
            Text('${s.doneCount} av ${s.bins.length} tömda',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Colors.white)),
          ],
        ),
        // Förloppet syns på både kartan och listan.
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(10),
          child: RoundProgress(
            done: s.doneCount,
            total: s.bins.length,
            height: 10,
            square: true,
            color: const Color(0xFF5FD68A),
            track: Colors.white.withAlpha(70),
          ),
        ),
        actions: [
          const SyncIndicator(),
          HomeMenuButton(onSelected: _onMenu),
        ],
      ),
      body: Column(
        children: [
          const StatusBanners(),
          Expanded(
            child: IndexedStack(
              index: _tab,
              children: const [BinMap(), BinList(), IssueList()],
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // "Optimera rutt" är avstängd så länge admin bestämmer ordningen (AppConfig).
            if (AppConfig.routeOptimizationEnabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: SizedBox(
                  width: double.infinity,
                  height: 72,
                  child: FilledButton.icon(
                    onPressed: s.routing ? null : _optimize,
                    icon: s.routing
                        ? const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3))
                        : const Icon(Icons.route, size: 32),
                    label: Text(s.routing ? 'BERÄKNAR…' : 'OPTIMERA RUTT'),
                  ),
                ),
              ),
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant, width: 2)),
              ),
              child: NavigationBar(
                selectedIndex: _tab,
                onDestinationSelected: (i) => setState(() => _tab = i),
                destinations: [
                  const NavigationDestination(
                      icon: Icon(Icons.map_outlined), selectedIcon: Icon(Icons.map), label: 'Karta'),
                  const NavigationDestination(icon: Icon(Icons.checklist), label: 'Lista'),
                  NavigationDestination(
                    icon: Badge(
                      isLabelVisible: s.openIssueCount > 0,
                      label: Text('${s.openIssueCount}', style: const TextStyle(fontSize: 13)),
                      child: const Icon(Icons.report_outlined),
                    ),
                    selectedIcon: Badge(
                      isLabelVisible: s.openIssueCount > 0,
                      label: Text('${s.openIssueCount}', style: const TextStyle(fontSize: 13)),
                      child: const Icon(Icons.report),
                    ),
                    label: 'Ärenden',
                    tooltip: '${s.openIssueCount} öppna ärenden',
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Menyn uppe till höger. Egen widget så att den går att testa utan kartan.
class HomeMenuButton extends StatelessWidget {
  const HomeMenuButton({super.key, required this.onSelected});

  final ValueChanged<HomeMenuAction> onSelected;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    PopupMenuItem<HomeMenuAction> item(HomeMenuAction a, IconData icon, String text) => PopupMenuItem(
          value: a,
          height: 64,
          child: Row(children: [
            // Färgen sätts här: annars ärver symbolen appfältets vita färg och syns inte mot menyn.
            Builder(builder: (context) => Icon(icon, size: 30, color: Theme.of(context).colorScheme.onSurface)),
            const SizedBox(width: 16),
            Flexible(child: Text(text, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600))),
          ]),
        );
    return PopupMenuButton<HomeMenuAction>(
      tooltip: 'Meny',
      icon: const Icon(Icons.more_vert, size: 34),
      onSelected: onSelected,
      itemBuilder: (_) => [
        item(HomeMenuAction.switchArea, Icons.swap_horiz, 'Byt leg'),
        item(HomeMenuAction.newRound, Icons.restart_alt, 'Starta ny runda'),
        item(HomeMenuAction.history, Icons.history, 'Min historik'),
        item(HomeMenuAction.theme, dark ? Icons.light_mode : Icons.dark_mode, dark ? 'Ljust tema' : 'Mörkt tema'),
        item(HomeMenuAction.logout, Icons.logout, 'Logga ut'),
      ],
    );
  }
}
