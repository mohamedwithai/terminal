/// How long a modifier stays applied.
///
/// One press arms [ModifierLatch.once] for the next key, then it turns off.
/// A second press while armed moves to [ModifierLatch.locked] until pressed again.
enum ModifierLatch { off, once, locked }

/// Next latch after the modifier key is pressed.
ModifierLatch advanceModifierLatch(ModifierLatch current) {
  return switch (current) {
    ModifierLatch.off => ModifierLatch.once,
    ModifierLatch.once => ModifierLatch.locked,
    ModifierLatch.locked => ModifierLatch.off,
  };
}

/// Clears a one-shot latch after a key is sent. A lock stays on.
ModifierLatch releaseOneShotModifier(ModifierLatch current) {
  return current == ModifierLatch.once ? ModifierLatch.off : current;
}

extension ModifierLatchActivity on ModifierLatch {
  bool get isActive => this != ModifierLatch.off;

  String tooltip(String label) {
    return switch (this) {
      ModifierLatch.off => label,
      ModifierLatch.once => '$label, next key',
      ModifierLatch.locked => '$label, locked',
    };
  }
}

/// The line above the keys: "CTRL armed", "CTRL locked", or nothing.
String modifierHint(ModifierLatch ctrl, ModifierLatch alt) {
  String? part(String label, ModifierLatch latch) => switch (latch) {
    ModifierLatch.off => null,
    ModifierLatch.once => '$label armed',
    ModifierLatch.locked => '$label locked',
  };
  return [part('CTRL', ctrl), part('ALT', alt)].whereType<String>().join(' · ');
}
