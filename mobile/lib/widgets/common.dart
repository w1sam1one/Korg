import 'package:flutter/material.dart';

import '../theme.dart';

/// Liten bricka med text, t.ex. "NÄSTA" eller "VALT NU". Fylld i appens färg
/// så att den syns i solljus.
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.icon, this.background, this.foreground});

  final String text;
  final IconData? icon;
  final Color? background;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = foreground ?? cs.onPrimary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: background ?? cs.primary, borderRadius: BorderRadius.circular(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 18, color: fg), const SizedBox(width: 4)],
          Text(text, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, letterSpacing: 0.8, color: fg)),
        ],
      ),
    );
  }
}

/// Rubrik för en del av listan, med en grå remsa bakom så att delarna skiljs åt.
class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.title, this.trailing, this.icon});

  final String title;
  final String? trailing;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      color: cs.surfaceContainer,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        children: [
          if (icon != null) ...[Icon(icon, size: 28), const SizedBox(width: 10)],
          Expanded(child: Text(title, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900))),
          if (trailing != null) Text(trailing!, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

/// Ram runt det viktigaste på skärmen (nästa korg, valt leg).
BoxDecoration framedBox(BuildContext context, {Color? color, Color? border, double width = 2}) {
  final cs = Theme.of(context).colorScheme;
  return BoxDecoration(
    color: color ?? cs.surface,
    borderRadius: BorderRadius.circular(kRadius + 4),
    border: Border.all(color: border ?? cs.onSurface, width: width),
  );
}

/// Tjock förloppsrad: hur stor del av korgarna som är tömda.
class RoundProgress extends StatelessWidget {
  const RoundProgress({
    super.key,
    required this.done,
    required this.total,
    this.height = 14,
    this.square = false,
    this.color,
    this.track,
  });

  final int done;
  final int total;
  final double height;

  /// true = raka ändar (under appfältet), false = rundade.
  final bool square;
  final Color? color;
  final Color? track;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '$done av $total tömda',
      excludeSemantics: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(square ? 0 : height / 2),
        child: LinearProgressIndicator(
          value: total == 0 ? 0 : done / total,
          minHeight: height,
          color: color ?? okOn(Theme.of(context).brightness),
          backgroundColor: track,
        ),
      ),
    );
  }
}

/// Gemensam radlayout: symbol, namn med detaljer under, och en knapp eller pil till höger.
class ListRow extends StatelessWidget {
  const ListRow({
    super.key,
    required this.onTap,
    required this.leading,
    required this.title,
    required this.details,
    required this.trailing,
  });

  final VoidCallback onTap;
  final Widget leading;
  final Widget title;
  final List<Widget> details;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 72),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(border: Border(bottom: Divider.createBorderSide(context))),
        child: Row(
          children: [
            SizedBox(width: 60, child: Center(child: leading)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  title,
                  if (details.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: details,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            trailing,
          ],
        ),
      ),
    );
  }
}
