import 'dart:io';

/// A file descriptor a client sent, or one to send to it, open as a file or
/// as a socket.
///
/// The compositor owns a received descriptor and closes it when done, such
/// as when the shared-memory pool it backs is destroyed. A descriptor sent
/// in an event belongs to the connection, which closes it once it's gone
/// out, as libwayland does.
final class Fd {
  /// Wraps [file], which the [Fd] now owns.
  Fd(RandomAccessFile file) : _file = file, _socket = null;

  /// Wraps [socket], which the [Fd] now owns: one end of a connected pair,
  /// say, to send a client in place of a pipe.
  Fd.socket(RawSocket socket) : _file = null, _socket = socket;

  final RandomAccessFile? _file;
  final RawSocket? _socket;

  /// The open file the descriptor refers to. Throws a [StateError] for a
  /// socket.
  RandomAccessFile get file =>
      _file ?? (throw StateError('the descriptor is a socket'));

  /// The descriptor, to pass in a [SocketControlMessage].
  ResourceHandle get handle => switch (_file) {
    final file? => ResourceHandle.fromFile(file),
    null => ResourceHandle.fromRawSocket(_socket!),
  };

  bool _closed = false;

  /// Whether [close] was called.
  bool get closed => _closed;

  /// Closes the descriptor. Closing it twice does nothing.
  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    _file?.closeSync();
    _socket?.close();
  }
}
