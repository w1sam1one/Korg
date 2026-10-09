import 'package:flutter/material.dart';

import '../screens/login_screen.dart';
import '../state/app_scope.dart';
import 'bin_widgets.dart';

/// Ikon i appfältet som visar synkstatus och antal osynkade händelser.
class SyncIndicator extends StatelessWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final pending = s.pendingCount;
    final IconData icon;
    if (s.syncing) {
      icon = Icons.sync;
    } else if (!s.online) {
      icon = Icons.cloud_off;
    } else if (pending > 0) {
      icon = Icons.cloud_upload;
    } else {
      icon = Icons.cloud_done;
    }
    return IconButton(
      tooltip: 'Synkstatus',
      onPressed: () => _showDialog(context),
      icon: Badge(
        isLabelVisible: pending > 0,
        label: Text('$pending', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
        child: Icon(icon),
      ),
    );
  }

  void _showDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) {
        final s = AppScope.of(ctx);
        final pending = s.pendingCount;
        return AlertDialog(
          title: Text(s.online ? 'Ansluten' : 'Ingen kontakt med servern'),
          content: Text(
            '${pending == 0 ? 'Allt är sparat på servern.' : '$pending händelser väntar på att skickas. De ligger säkert i telefonen tills täckningen är tillbaka.'}'
            '\n\nSenast synkad: ${s.lastSyncAt != null ? hhmm(s.lastSyncAt!) : '–'}',
            style: const TextStyle(fontSize: 18),
          ),
          actions: [
            OutlinedButton(onPressed: () => Navigator.pop(ctx), child: const Text('STÄNG')),
            FilledButton(
              onPressed: s.syncing ? null : () => s.syncNow(),
              child: const Text('SYNKA NU'),
            ),
          ],
        );
      },
    );
  }
}

/// Informationsremsor ovanför kartan/listan.
class StatusBanners extends StatelessWidget {
  const StatusBanners({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final warnings = s.route?.warnings ?? const <String>[];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (s.authExpired)
          _Banner(
            color: const Color(0xFFC62828),
            textColor: Colors.white,
            icon: Icons.lock_clock,
            text: 'Inloggningen har gått ut. Tömningarna sparas i telefonen tills du loggar in igen.',
            action: 'LOGGA IN',
            onAction: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const LoginScreen(reauth: true)),
            ),
          ),
        if (!s.online && !s.authExpired)
          const _Banner(
            color: Color(0xFFF2B600),
            textColor: Colors.black,
            icon: Icons.cloud_off,
            text: 'Offline – tömningar sparas och skickas när täckningen är tillbaka.',
          ),
        if (s.lastError != null)
          _Banner(
            color: const Color(0xFF333333),
            textColor: Colors.white,
            icon: Icons.error_outline,
            text: s.lastError!,
            action: 'OK',
            onAction: s.clearError,
          ),
        for (final w in warnings)
          _Banner(color: const Color(0xFFE3F2FD), textColor: Colors.black, icon: Icons.info_outline, text: w),
      ],
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.color,
    required this.textColor,
    required this.icon,
    required this.text,
    this.action,
    this.onAction,
  });

  final Color color;
  final Color textColor;
  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(icon, color: textColor, size: 28),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, style: TextStyle(color: textColor, fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            if (action != null)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: textColor),
                onPressed: onAction,
                child: Text(action!),
              ),
          ],
        ),
      ),
    );
  }
}
