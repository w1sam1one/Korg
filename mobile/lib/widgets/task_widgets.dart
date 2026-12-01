import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_scope.dart';
import '../theme.dart';
import 'bin_widgets.dart' show hhmm;
import 'common.dart';

/// Fyrkantig symbol för en ytuppgift (korgar är runda), med typens ikon eller en bock när den är klar.
class TaskPin extends StatelessWidget {
  const TaskPin({super.key, required this.task, required this.done, this.size = 52});

  final AreaTask task;
  final bool done;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bg = done ? kDone : taskColor(task.kind);
    return Semantics(
      label: '${taskKindLabel(task.kind).toLowerCase()}, ${task.name}, ${done ? 'klar' : 'inte klar'}',
      excludeSemantics: true,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(size * 0.18),
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: const [BoxShadow(color: Color(0x88000000), blurRadius: 4, offset: Offset(0, 2))],
        ),
        child: Icon(done ? Icons.check : taskIcon(task.kind), color: Colors.white, size: size * 0.58),
      ),
    );
  }
}

/// Etikett med uppgiftens typ som symbol och text, så att färgen aldrig är enda informationen.
class TaskKindChip extends StatelessWidget {
  const TaskKindChip({super.key, required this.kind});

  final TaskKind kind;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: taskColor(kind), borderRadius: BorderRadius.circular(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(taskIcon(kind), size: 18, color: Colors.white),
          const SizedBox(width: 4),
          Flexible(
            child: Text(taskKindLabel(kind),
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15)),
          ),
        ],
      ),
    );
  }
}

/// Rad i listan med en stor KLAR-knapp. En yta som är klar får en lugnare rad utan knapp.
class TaskRow extends StatelessWidget {
  const TaskRow({super.key, required this.task, required this.done});

  final AreaTask task;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final soft = Theme.of(context).colorScheme.onSurfaceVariant;
    if (done) {
      final by = task.lastDoneByName != null ? ' av ${task.lastDoneByName}' : '';
      return ListRow(
        onTap: () => showTaskSheet(context, task.id),
        leading: TaskPin(task: task, done: true, size: 46),
        title: Text(task.name, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: soft)),
        details: [Text('Klar ${hhmm(task.lastDoneAt!)}$by', style: TextStyle(fontSize: 16, color: soft))],
        trailing: const SizedBox(width: 72, child: Icon(Icons.chevron_right, size: 32)),
      );
    }
    return ListRow(
      onTap: () => showTaskSheet(context, task.id),
      leading: TaskPin(task: task, done: false, size: 54),
      title: Text(task.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
      details: [
        TaskKindChip(kind: task.kind),
        if (task.note.isNotEmpty) Text(task.note, style: const TextStyle(fontSize: 16)),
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
          onPressed: () => markTaskDoneWithUndo(context, task),
          child: const Icon(Icons.check, size: 42, semanticLabel: 'Markera ytan som klar'),
        ),
      ),
    );
  }
}

/// Markerar ytan som klar och visar en stor "ÅNGRA"-knapp i några sekunder.
Future<void> markTaskDoneWithUndo(BuildContext context, AreaTask task) async {
  final s = AppScope.read(context);
  final messenger = ScaffoldMessenger.of(context);
  if (s.isTaskDone(task)) {
    final again = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Redan klar'),
        content: Text('${task.name} blev klar ${hhmm(task.lastDoneAt!)}. Registrera en gång till?',
            style: const TextStyle(fontSize: 19)),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('NEJ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('JA')),
        ],
      ),
    );
    if (again != true) return;
  }
  final opId = await s.markTaskDone(task);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
    duration: const Duration(seconds: 6),
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
    content: Row(
      children: [
        const Icon(Icons.check_circle, color: Colors.white, size: 30),
        const SizedBox(width: 12),
        Expanded(child: Text('${task.name} – klar', maxLines: 3, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 8),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
          onPressed: () {
            messenger.hideCurrentSnackBar();
            s.undoTaskDone(opId);
          },
          child: const Text('ÅNGRA'),
        ),
      ],
    ),
  ));
}

Future<void> showTaskSheet(BuildContext context, int taskId) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => TaskSheet(taskId: taskId),
  );
}

/// Detaljvy för en yta: vad som ska göras, och stora knappar för KLAR och ÅNGRA.
class TaskSheet extends StatelessWidget {
  const TaskSheet({super.key, required this.taskId});

  final int taskId;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final task = s.taskById(taskId);
    if (task == null) return const SizedBox(height: 120, child: Center(child: Text('Ytan finns inte längre')));
    final done = s.isTaskDone(task);
    final undoOp = s.undoableTaskOpFor(task);
    final t = Theme.of(context).textTheme;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              TaskPin(task: task, done: done, size: 60),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(task.name, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w900)),
                    const SizedBox(height: 4),
                    TaskKindChip(kind: task.kind),
                  ],
                ),
              ),
            ],
          ),
          if (task.note.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(task.note, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600)),
          ],
          const SizedBox(height: 12),
          Text(
            task.lastDoneAt == null
                ? 'Inte gjord än'
                : '${done ? 'Klar i denna runda' : 'Senast klar'} ${hhmm(task.lastDoneAt!)}'
                    '${task.lastDoneByName != null ? ' av ${task.lastDoneByName}' : ''}',
            style: const TextStyle(fontSize: 18),
          ),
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
              label: Text(done ? 'KLAR IGEN' : 'MARKERA SOM KLAR'),
              onPressed: () async {
                final nav = Navigator.of(context);
                await markTaskDoneWithUndo(context, task);
                if (nav.canPop()) nav.pop();
              },
            ),
          ),
          if (undoOp != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.undo),
              label: const Text('ÅNGRA'),
              onPressed: () => s.undoTaskDone(undoOp),
            ),
          ],
        ],
      ),
    );
  }
}
