import 'dart:typed_data';

import 'fd.dart';

/// Moves bytes and file descriptors between the compositor and one client.
abstract interface class Transport {
  /// Starts delivering what the client sends to [onData], with the
  /// descriptors that came with the bytes, and calls [onClosed] once when
  /// the connection ends.
  void start(
    void Function(Uint8List bytes, List<Fd> fds) onData,
    void Function() onClosed,
  );

  /// Sends [bytes], with [fds] beside them. The transport owns [fds] from
  /// here, and closes them once they've gone out or the connection ends.
  void send(Uint8List bytes, List<Fd> fds);

  /// Ends the connection.
  void close();
}
