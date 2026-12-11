import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/models/keyboard_layout.dart';
import 'package:ssh_app/providers/preferences_providers.dart';

final keyGroupsProvider = NotifierProvider<KeyGroupsNotifier, List<KeyGroup>>(
  KeyGroupsNotifier.new,
);

/// The groups of keys on the toolbar and in the keys panel, in order. Saved
/// in the preferences store; nothing secret.
class KeyGroupsNotifier extends Notifier<List<KeyGroup>> {
  static const storageKey = 'key_groups';

  @override
  List<KeyGroup> build() {
    final raw = ref.watch(preferencesStoreProvider).getString(storageKey);
    if (raw == null) return defaultKeyGroups;
    try {
      final groups = keyGroupsFromJson(jsonDecode(raw));
      if (groups != null) return groups;
    } on FormatException catch (error) {
      debugPrint('Ignoring unreadable key layout: $error');
    }
    return defaultKeyGroups;
  }

  Future<void> _save(List<KeyGroup> groups) async {
    state = List.unmodifiable(groups);
    await ref
        .read(preferencesStoreProvider)
        .setString(storageKey, jsonEncode(keyGroupsToJson(groups)));
  }

  Future<void> replaceAll(List<KeyGroup> groups) => _save(groups);

  /// Moves the group at [from] so it ends up at [to] (an index in the
  /// list after the removal).
  Future<void> move(int from, int to) {
    final groups = [...state];
    final group = groups.removeAt(from);
    groups.insert(to.clamp(0, groups.length), group);
    return _save(groups);
  }

  Future<void> updateGroup(KeyGroup group) =>
      _save([for (final g in state) g.id == group.id ? group : g]);

  Future<void> addGroup(KeyGroup group) => _save([...state, group]);

  Future<void> removeGroup(String id) => _save([
    for (final g in state)
      if (g.id != id) g,
  ]);

  Future<void> reset() => _save(defaultKeyGroups);
}

/// The keys on the toolbar: every toolbar group's keys, in order.
List<KeyDef> toolbarKeys(List<KeyGroup> groups) => [
  for (final group in groups)
    if (group.inToolbar) ...group.keys,
];
