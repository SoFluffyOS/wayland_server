import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'fd.dart';
import 'resource.dart';
import 'transport.dart';

/// A [Transport] over a connected Unix socket, passing descriptors with
/// `SCM_RIGHTS`.
final class UnixSocketTransport implements Transport {
  /// A transport over [socket].
  UnixSocketTransport(this._socket);

  final RawSocket _socket;
  final _queue = Queue<(Uint8List, List<Fd>)>();
  StreamSubscription<RawSocketEvent>? _subscription;
  void Function()? _onClosed;
  bool _closed = false;

  @override
  void start(
    void Function(Uint8List bytes, List<Fd> fds) onData,
    void Function() onClosed,
  ) {
    _onClosed = onClosed;
    _socket.writeEventsEnabled = false;
    _subscription = _socket.listen(
      (event) {
        switch (event) {
          case RawSocketEvent.read:
            final message = _socket.readMessage();
            if (message == null) {
              return;
            }
            final fds = [
              for (final control in message.controlMessages) ..._fds(control),
            ];
            onData(message.data, fds);
          case RawSocketEvent.write:
            _flush();
          case RawSocketEvent.readClosed:
            _end();
          case RawSocketEvent.closed:
            _end();
        }
      },
      onError: (Object _) => _end(),
      onDone: _end,
    );
  }

  /// The descriptors in [control], which holds their numbers, four bytes
  /// each.
  static Iterable<Fd> _fds(SocketControlMessage control) {
    final data = control.data;
    final numbers = ByteData.sublistView(data);
    return [
      for (final (i, handle) in control.extractHandles().indexed)
        Fd(
          handle.toFile(),
          number: 4 * i + 4 <= data.length
              ? numbers.getInt32(4 * i, Endian.host)
              : null,
        ),
    ];
  }

  @override
  void send(Uint8List bytes, List<Fd> fds) {
    if (_closed) {
      return;
    }
    _queue.add((bytes, fds));
    _flush();
  }

  void _flush() {
    try {
      while (_queue.isNotEmpty) {
        final (bytes, fds) = _queue.first;
        final written = fds.isEmpty
            ? _socket.write(bytes)
            : _socket.sendMessage([
                SocketControlMessage.fromHandles([
                  for (final fd in fds) fd.handle,
                ]),
              ], bytes);
        if (written > 0) {
          // The client has its own copies now.
          for (final fd in fds) {
            fd.close();
          }
        }
        if (written == bytes.length) {
          _queue.removeFirst();
          continue;
        }
        if (written > 0) {
          // The descriptors went with the first bytes; the rest go alone.
          _queue
            ..removeFirst()
            ..addFirst((Uint8List.sublistView(bytes, written), const []));
        }
        _socket.writeEventsEnabled = true;
        return;
      }
      _socket.writeEventsEnabled = false;
    } on SocketException {
      _end();
    } on OSError {
      _end();
    }
  }

  void _end() {
    if (_closed) {
      return;
    }
    close();
    _onClosed?.call();
  }

  @override
  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    for (final (_, fds) in _queue) {
      for (final fd in fds) {
        fd.close();
      }
    }
    _queue.clear();
    unawaited(_subscription?.cancel());
    unawaited(_socket.close());
  }
}

/// A Wayland socket in a folder, such as `$XDG_RUNTIME_DIR/wayland-0`, that
/// connects each program that opens it to a [WaylandServer].
final class WaylandSocket {
  WaylandSocket._(this.path, this._socket, this._subscription);

  /// Where the socket is.
  final String path;

  final RawServerSocket _socket;
  final StreamSubscription<RawSocket> _subscription;

  /// Listens at [path] and connects clients to [server]. A socket file left
  /// at [path] by a compositor that's gone is replaced.
  static Future<WaylandSocket> bind(WaylandServer server, String path) async {
    final stale = File(path);
    if (stale.existsSync() ||
        FileSystemEntity.typeSync(path) ==
            FileSystemEntityType.unixDomainSock) {
      stale.deleteSync();
    }
    final socket = await RawServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    final subscription = socket.listen(
      (connection) => server.addClient(UnixSocketTransport(connection)),
    );
    return WaylandSocket._(path, socket, subscription);
  }

  /// Stops listening and removes the socket file. Connected clients stay.
  Future<void> close() async {
    await _subscription.cancel();
    await _socket.close();
    final file = File(path);
    if (FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound) {
      file.deleteSync();
    }
  }
}
