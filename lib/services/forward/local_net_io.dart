import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:ssh_app/services/forward/local_net.dart';

/// [LocalNet] over `dart:io`.
class PlatformLocalNet implements LocalNet {
  const PlatformLocalNet();

  @override
  Future<LocalListener> listen(int port) async {
    try {
      final server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      return _IoListener(server);
    } on SocketException catch (error) {
      final code = error.osError?.errorCode;
      // EADDRINUSE: 98 on Linux/Android, 48 on macOS/iOS.
      final text = error.osError?.message ?? '';
      // Dart reports a port this app already holds with code -1.
      if (code == 98 ||
          code == 48 ||
          text.contains('in use') ||
          text.contains('multiple times')) {
        throw LocalPortException(
          'Port $port on this phone is already in use. Pick another.',
        );
      }
      if (code == 13) {
        throw LocalPortException('Not allowed to use port $port here.');
      }
      throw LocalPortException('Could not open port $port: ${error.message}');
    }
  }

  @override
  Future<SSHSocket> connect(String host, int port) =>
      SSHSocket.connect(host, port, timeout: const Duration(seconds: 10));
}

class _IoListener implements LocalListener {
  _IoListener(this._server);

  final ServerSocket _server;

  @override
  int get port => _server.port;

  @override
  Stream<SSHSocket> get connections => _server.map(_IoSocket.new);

  @override
  Future<void> close() => _server.close();
}

class _IoSocket implements SSHSocket {
  _IoSocket(this._socket);

  final Socket _socket;

  @override
  Stream<Uint8List> get stream => _socket;

  @override
  StreamSink<List<int>> get sink => _socket;

  @override
  Future<void> get done => _socket.done;

  @override
  Future<void> close() => _socket.close();

  @override
  void destroy() => _socket.destroy();

  @override
  Future<void> flush() => _socket.flush();
}
