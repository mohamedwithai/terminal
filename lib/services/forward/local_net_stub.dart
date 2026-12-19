import 'package:dartssh2/dartssh2.dart';
import 'package:ssh_app/services/forward/local_net.dart';

/// The web has no sockets, so port forwarding is unavailable there.
class PlatformLocalNet implements LocalNet {
  const PlatformLocalNet();

  @override
  Future<LocalListener> listen(int port) =>
      throw UnsupportedError('Port forwarding needs the app, not the web.');

  @override
  Future<SSHSocket> connect(String host, int port) =>
      throw UnsupportedError('Port forwarding needs the app, not the web.');
}
