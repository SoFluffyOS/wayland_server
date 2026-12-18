import 'dart:io';

/// A file descriptor a client sent, or one to send to it, open as a file.
///
/// The compositor owns a received descriptor and closes it when done, such
/// as when the shared-memory pool it backs is destroyed.
final class Fd {
  /// Wraps [file], which the [Fd] now owns.
  Fd(this.file);

  /// The open file the descriptor refers to.
  final RandomAccessFile file;

  bool _closed = false;

  /// Whether [close] was called.
  bool get closed => _closed;

  /// Closes the descriptor. Closing it twice does nothing.
  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    file.closeSync();
  }
}
