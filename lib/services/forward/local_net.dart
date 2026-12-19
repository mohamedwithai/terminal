import 'package:dartssh2/dartssh2.dart';

/// Sockets on the phone, behind an interface so the forwarder has no
/// `dart:io` import (the web build has none) and tests can fake them.
abstract interface class LocalNet {
  /// Listens on [port] of the loopback address, so only apps on this phone
  /// can connect.
  Future<LocalListener> listen(int port);

  /// Connects out from the phone.
  Future<SSHSocket> connect(String host, int port);
}

/// A listening socket on the phone.
abstract interface class LocalListener {
  int get port;

  /// Each connection that comes in.
  Stream<SSHSocket> get connections;

  Future<void> close();
}

/// A phone port could not be opened; [message] is safe to show.
class LocalPortException implements Exception {
  const LocalPortException(this.message);

  final String message;

  @override
  String toString() => message;
}
