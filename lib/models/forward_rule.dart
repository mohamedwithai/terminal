import 'package:uuid/uuid.dart';

/// The three kinds of SSH port forwarding.
enum ForwardType {
  /// `-L`: a port on the phone reaches a host:port seen from the server.
  local,

  /// `-R`: a port on the server reaches a host:port seen from the phone.
  remote,

  /// `-D`: a SOCKS proxy on the phone that connects out from the server.
  dynamic;

  static ForwardType parse(Object? value) => ForwardType.values.firstWhere(
    (type) => type.name == value,
    orElse: () => throw FormatException('Unknown forward type "$value".'),
  );

  String get flag => switch (this) {
    local => '-L',
    remote => '-R',
    dynamic => '-D',
  };

  String get title => switch (this) {
    local => 'Local',
    remote => 'Remote',
    dynamic => 'Dynamic (SOCKS)',
  };
}

/// One forwarding rule of a host.
///
/// [bindPort] is where connections come in: a port on the phone for
/// [ForwardType.local] and [ForwardType.dynamic], a port on the server for
/// [ForwardType.remote]. [targetHost] and [targetPort] are where they go;
/// a dynamic rule has none (the SOCKS client names the target).
class ForwardRule {
  const ForwardRule({
    required this.id,
    required this.type,
    required this.bindPort,
    this.targetHost = defaultTargetHost,
    this.targetPort = 0,
    this.name = '',
    this.enabled = true,
  });

  factory ForwardRule.create({
    required ForwardType type,
    required int bindPort,
    String targetHost = defaultTargetHost,
    int targetPort = 0,
    String name = '',
    bool enabled = true,
  }) => ForwardRule(
    id: const Uuid().v4(),
    type: type,
    bindPort: bindPort,
    targetHost: targetHost,
    targetPort: targetPort,
    name: name,
    enabled: enabled,
  );

  factory ForwardRule.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final bind = json['bindPort'];
    if (id is! String || bind is! num) {
      throw const FormatException('Forward rule is missing fields.');
    }
    final target = json['targetPort'];
    return ForwardRule(
      id: id,
      type: ForwardType.parse(json['type']),
      bindPort: bind.toInt(),
      targetHost: json['targetHost'] is String
          ? json['targetHost'] as String
          : defaultTargetHost,
      targetPort: target is num ? target.toInt() : 0,
      name: json['name'] is String ? json['name'] as String : '',
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
    );
  }

  final String id;
  final ForwardType type;
  final int bindPort;
  final String targetHost;
  final int targetPort;

  /// What the user calls it, e.g. "Web app". May be empty.
  final String name;

  /// Whether it runs while a terminal to the host is open.
  final bool enabled;

  /// Where a local rule connects, as seen from the server, unless set.
  static const defaultTargetHost = '127.0.0.1';

  /// Phone ports below this need root on Android.
  static const lowestPhonePort = 1024;

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.name,
    'bindPort': bindPort,
    if (type != ForwardType.dynamic) 'targetHost': targetHost,
    if (type != ForwardType.dynamic) 'targetPort': targetPort,
    if (name.isNotEmpty) 'name': name,
    'enabled': enabled,
  };

  ForwardRule copyWith({
    ForwardType? type,
    int? bindPort,
    String? targetHost,
    int? targetPort,
    String? name,
    bool? enabled,
  }) => ForwardRule(
    id: id,
    type: type ?? this.type,
    bindPort: bindPort ?? this.bindPort,
    targetHost: targetHost ?? this.targetHost,
    targetPort: targetPort ?? this.targetPort,
    name: name ?? this.name,
    enabled: enabled ?? this.enabled,
  );

  /// `127.0.0.1:8080 → 127.0.0.1:3000`, the way the rule reads.
  String get summary => switch (type) {
    ForwardType.local => '127.0.0.1:$bindPort → $targetHost:$targetPort',
    ForwardType.remote =>
      'server :$bindPort → $targetHost:$targetPort (from the phone)',
    ForwardType.dynamic => 'SOCKS proxy on phone :$bindPort',
  };

  /// The address to open on the phone, for local and dynamic rules.
  String? get phoneAddress =>
      type == ForwardType.remote ? null : '127.0.0.1:$bindPort';

  /// What "Open in browser" opens, for local rules.
  String? get browserUrl =>
      type == ForwardType.local ? 'http://127.0.0.1:$bindPort' : null;

  /// [name], or the address when it has none.
  String get title => name.trim().isEmpty ? summary : name.trim();

  /// Whether [other] opens the same thing: equal but for [name] and
  /// [enabled]. A running rule is restarted only when this changes.
  bool sameForward(ForwardRule other) =>
      other.id == id &&
      other.type == type &&
      other.bindPort == bindPort &&
      other.targetHost == targetHost &&
      other.targetPort == targetPort;

  /// Field name → problem, empty when the rule can be used. [others] are
  /// the host's other rules, so two never claim the same phone port.
  Map<String, String> validate({List<ForwardRule> others = const []}) {
    final errors = <String, String>{};
    final phoneSide = type != ForwardType.remote;
    final low = phoneSide ? lowestPhonePort : 1;
    if (bindPort < low || bindPort > 65535) {
      errors['bindPort'] = phoneSide
          ? 'Use a port from $lowestPhonePort to 65535 (lower ones need '
                'root on Android).'
          : 'Use a port from 1 to 65535.';
    } else if (phoneSide &&
        others.any(
          (rule) =>
              rule.id != id &&
              rule.type != ForwardType.remote &&
              rule.bindPort == bindPort,
        )) {
      errors['bindPort'] = 'Another rule already uses port $bindPort.';
    }
    if (type != ForwardType.dynamic) {
      final host = targetHost.trim();
      if (host.isEmpty || host.contains(RegExp(r'\s'))) {
        errors['targetHost'] = 'Enter a host name or address.';
      }
      if (targetPort < 1 || targetPort > 65535) {
        errors['targetPort'] = 'Use a port from 1 to 65535.';
      }
    }
    return errors;
  }

  @override
  bool operator ==(Object other) =>
      other is ForwardRule &&
      other.id == id &&
      other.type == type &&
      other.bindPort == bindPort &&
      other.targetHost == targetHost &&
      other.targetPort == targetPort &&
      other.name == name &&
      other.enabled == enabled;

  @override
  int get hashCode =>
      Object.hash(id, type, bindPort, targetHost, targetPort, name, enabled);

  @override
  String toString() => 'ForwardRule(${type.flag} $summary)';
}

/// Reads a list written by [forwardRulesToJson]; skips unreadable rules.
List<ForwardRule> forwardRulesFromJson(Object? json) {
  if (json is! List) return const [];
  final rules = <ForwardRule>[];
  for (final item in json) {
    if (item is Map<String, dynamic>) {
      try {
        rules.add(ForwardRule.fromJson(item));
      } on FormatException {
        // Skip it; the others still work.
      }
    }
  }
  return rules;
}

List<Map<String, dynamic>> forwardRulesToJson(List<ForwardRule> rules) => [
  for (final rule in rules) rule.toJson(),
];
