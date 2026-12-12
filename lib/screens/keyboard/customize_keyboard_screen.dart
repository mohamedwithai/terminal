import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/models/keyboard_layout.dart';
import 'package:ssh_app/providers/keyboard_providers.dart';
import 'package:ssh_app/screens/terminal/terminal_keys.dart';
import 'package:ssh_app/screens/terminal_keyboard_bar.dart';
import 'package:ssh_app/screens/widgets/text_prompt_dialog.dart';
import 'package:ssh_app/theme/tokens.dart';
import 'package:uuid/uuid.dart';

/// Order the key groups, pick which ones sit in the row above the keyboard,
/// and open a group to edit its keys.
class CustomizeKeyboardScreen extends ConsumerWidget {
  const CustomizeKeyboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(keyGroupsProvider);
    final notifier = ref.read(keyGroupsProvider.notifier);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Customize keys'),
        actions: [
          TextButton(
            key: const ValueKey('reset-keys'),
            onPressed: () async {
              final reset = await showDialog<bool>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: const Text('Reset the keys?'),
                  content: const Text(
                    'Your groups and keys go back to the defaults.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                      child: const Text('Cancel'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                      child: const Text('Reset'),
                    ),
                  ],
                ),
              );
              if (reset == true) await notifier.reset();
            },
            child: const Text('Reset'),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('new-key-group'),
        onPressed: () async {
          final name = await TextPromptDialog.show(
            context,
            title: 'New group',
            confirmLabel: 'Create',
            hint: 'Name',
          );
          if (name == null || name.trim().isEmpty) return;
          final group = KeyGroup(
            id: const Uuid().v4(),
            name: name.trim(),
            keys: const [],
          );
          await notifier.addGroup(group);
          if (!context.mounted) return;
          unawaited(
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => KeyGroupScreen(groupId: group.id),
              ),
            ),
          );
        },
        icon: const Icon(Icons.add),
        label: const Text('New group'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text(
              'The row above the keyboard',
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: AppColors.muted),
            ),
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: KeyToolbar(
                groups: groups,
                ctrl: ModifierLatch.off,
                alt: ModifierLatch.off,
                haptics: false,
                onKey: (_) {},
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Groups · drag to reorder',
                    style: Theme.of(context).textTheme.labelMedium
                        ?.copyWith(color: AppColors.muted),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
              itemCount: groups.length,
              onReorderItem: (from, to) => unawaited(notifier.move(from, to)),
              itemBuilder: (context, index) {
                final group = groups[index];
                return Padding(
                  key: ValueKey('group-${group.id}'),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Material(
                    color: AppColors.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.button),
                      side: const BorderSide(color: AppColors.border),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      contentPadding: const EdgeInsets.only(left: 4, right: 8),
                      leading: ReorderableDragStartListener(
                        index: index,
                        child: const Padding(
                          padding: EdgeInsets.all(12),
                          child: Icon(Icons.drag_indicator),
                        ),
                      ),
                      title: Text(group.name),
                      subtitle: Text(
                        group.keys.isEmpty
                            ? 'No keys yet'
                            : group.keys
                                  .take(6)
                                  .map((k) => k.shownLabel)
                                  .join('  '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontFamily: AppFonts.mono),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Tooltip(
                            message: 'Show in the row above the keyboard',
                            child: Switch(
                              key: ValueKey('toolbar-${group.id}'),
                              value: group.inToolbar,
                              onChanged: (on) => unawaited(
                                notifier.updateGroup(
                                  group.copyWith(inToolbar: on),
                                ),
                              ),
                            ),
                          ),
                          const Icon(Icons.chevron_right),
                        ],
                      ),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => KeyGroupScreen(groupId: group.id),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// One group's keys: reorder, add, remove; rename or delete the group.
class KeyGroupScreen extends ConsumerWidget {
  const KeyGroupScreen({super.key, required this.groupId});

  final String groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(keyGroupsProvider);
    final notifier = ref.read(keyGroupsProvider.notifier);
    KeyGroup? group;
    for (final g in groups) {
      if (g.id == groupId) group = g;
    }
    if (group == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('This group was deleted.')),
      );
    }
    final current = group;
    return Scaffold(
      appBar: AppBar(
        title: Text(current.name),
        actions: [
          IconButton(
            tooltip: 'Rename',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () async {
              final name = await TextPromptDialog.show(
                context,
                title: 'Rename group',
                confirmLabel: 'Save',
                initialText: current.name,
                hint: 'Name',
              );
              if (name == null || name.trim().isEmpty) return;
              await notifier.updateGroup(current.copyWith(name: name.trim()));
            },
          ),
          IconButton(
            tooltip: 'Delete group',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              final delete = await showDialog<bool>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: Text('Delete "${current.name}"?'),
                  content: Text(
                    current.keys.isEmpty
                        ? 'The group is empty.'
                        : 'Its ${current.keys.length} keys go with it.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                      child: const Text('Cancel'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                      child: const Text('Delete'),
                    ),
                  ],
                ),
              );
              if (delete != true) return;
              await notifier.removeGroup(current.id);
              if (context.mounted) Navigator.of(context).pop();
            },
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('add-key'),
        onPressed: () async {
          final key = await showAddKeySheet(context);
          if (key == null) return;
          await notifier.updateGroup(
            current.copyWith(keys: [...current.keys, key]),
          );
        },
        icon: const Icon(Icons.add),
        label: const Text('Add key'),
      ),
      body: current.keys.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'No keys yet. Add one, like ctrl+c, a tmux combo such as '
                  'ctrl+b %, or text you type often.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
              itemCount: current.keys.length,
              onReorderItem: (from, to) {
                final keys = [...current.keys];
                final key = keys.removeAt(from);
                keys.insert(to, key);
                unawaited(notifier.updateGroup(current.copyWith(keys: keys)));
              },
              itemBuilder: (context, index) {
                final key = current.keys[index];
                return ListTile(
                  key: ValueKey('key-row-$index-${key.spec}'),
                  contentPadding: const EdgeInsets.only(left: 0, right: 0),
                  leading: ReorderableDragStartListener(
                    index: index,
                    child: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Icon(Icons.drag_indicator),
                    ),
                  ),
                  title: Align(
                    alignment: Alignment.centerLeft,
                    child: IgnorePointer(
                      child: TerminalKeyButton(
                        keyDef: key,
                        compact: true,
                        onPressed: () {},
                      ),
                    ),
                  ),
                  subtitle: Text(
                    describeKeySpec(key.spec),
                    style: const TextStyle(color: AppColors.muted),
                  ),
                  trailing: IconButton(
                    tooltip: 'Remove ${key.shownLabel}',
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () {
                      final keys = [...current.keys]..removeAt(index);
                      unawaited(
                        notifier.updateGroup(current.copyWith(keys: keys)),
                      );
                    },
                  ),
                );
              },
            ),
    );
  }
}

/// What [spec] does, in words.
String describeKeySpec(String spec) {
  final KeyAction action;
  try {
    action = parseKeySpec(spec);
  } on KeySpecException catch (error) {
    return error.message;
  }
  return switch (action) {
    ModifierAction(ctrl: true) => 'Holds CTRL for the next key (twice locks)',
    ModifierAction(ctrl: false) => 'Holds ALT for the next key (twice locks)',
    PasteAction() => 'Pastes the clipboard',
    SnippetsAction() => 'Opens your snippets',
    UploadAction() => 'Uploads files and types their paths',
    HistoryAction() => "Opens this host's command history",
    TextAction(:final text) => 'Types "$text"',
    StrokesAction(:final strokes) when strokes.length == 1 =>
      'Sends ${keyLabelFor(spec)}',
    StrokesAction(:final strokes) =>
      'Sends ${strokes.length} keys in a row: ${keyLabelFor(spec)}',
  };
}

/// Asks for a new key: a spec with a live preview, or one of the
/// suggestions. Returns null when cancelled.
Future<KeyDef?> showAddKeySheet(BuildContext context) {
  return showModalBottomSheet<KeyDef>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const _AddKeySheet(),
  );
}

class _AddKeySheet extends StatefulWidget {
  const _AddKeySheet();

  @override
  State<_AddKeySheet> createState() => _AddKeySheetState();
}

class _AddKeySheetState extends State<_AddKeySheet> {
  final _spec = TextEditingController();
  final _label = TextEditingController();

  @override
  void dispose() {
    _spec.dispose();
    _label.dispose();
    super.dispose();
  }

  String? get _error {
    if (_spec.text.trim().isEmpty) return null;
    try {
      parseKeySpec(_spec.text);
      return null;
    } on KeySpecException catch (error) {
      return error.message;
    }
  }

  void _submit() {
    if (_spec.text.trim().isEmpty || _error != null) return;
    final spec = _spec.text.startsWith('text:')
        ? _spec.text
        : _spec.text.trim();
    Navigator.of(context).pop(
      KeyDef(
        spec,
        label: _label.text.trim().isEmpty ? null : _label.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final valid = _spec.text.trim().isNotEmpty && _error == null;
    final preview = valid
        ? KeyDef(
            _spec.text,
            label: _label.text.trim().isEmpty ? null : _label.text,
          )
        : null;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Add key', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('key-spec-field'),
              controller: _spec,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: AppFonts.mono),
              decoration: InputDecoration(
                labelText: 'Key',
                hintText: 'ctrl+c, shift+tab, ctrl+b %, text:ls -la',
                errorText: _error,
                errorMaxLines: 3,
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('key-label-field'),
              controller: _label,
              decoration: const InputDecoration(
                labelText: 'Label (optional)',
                hintText: 'Shown on the key',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (preview != null) ...[
                  IgnorePointer(
                    child: TerminalKeyButton(
                      keyDef: preview,
                      compact: true,
                      onPressed: () {},
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      describeKeySpec(preview.spec),
                      style: const TextStyle(color: AppColors.muted),
                    ),
                  ),
                ] else
                  const Expanded(
                    child: Text(
                      'Join modifiers with +, and keys pressed one after '
                      'another with a space. Start with text: to type text.',
                      style: TextStyle(color: AppColors.muted),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              'Suggestions',
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: AppColors.muted),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final spec in keySuggestions)
                  ActionChip(
                    label: Text(
                      keyLabelFor(spec),
                      style: const TextStyle(fontFamily: AppFonts.mono),
                    ),
                    onPressed: () => setState(() {
                      _spec.text = spec;
                      _spec.selection = TextSelection.collapsed(
                        offset: spec.length,
                      );
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('add-key-confirm'),
                onPressed: valid ? _submit : null,
                child: const Text('Add'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
