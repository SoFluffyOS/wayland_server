// Descriptors over a real Unix socket.
@TestOn('linux')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:wayland_server/wayland_server.dart';

/// Two connected sockets at a fresh path in [dir].
Future<(RawSocket, RawSocket)> _pair(Directory dir, String name) async {
  final address = InternetAddress(
    '${dir.path}/$name',
    type: InternetAddressType.unix,
  );
  final server = await RawServerSocket.bind(address, 0);
  final accepted = server.first;
  final near = await RawSocket.connect(address, 0);
  final far = await accepted;
  await server.close();
  return (near, far);
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('wayland_socket'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('a socket descriptor reaches the client, which writes through it, '
      'and the sender\'s copy is closed once it has gone out', () async {
    final (compositor, program) = await _pair(dir, 'wayland');
    final (kept, sent) = await _pair(dir, 'data');
    final transport = UnixSocketTransport(compositor)..start((_, _) {}, () {});
    final fd = Fd.socket(sent);

    transport.send(Uint8List.fromList([1, 2, 3, 4]), [fd]);
    expect(fd.closed, isTrue);

    final received = Completer<RawSocket>();
    final subscription = program.listen((event) {
      if (event != RawSocketEvent.read || received.isCompleted) {
        return;
      }
      final message = program.readMessage();
      if (message == null) {
        return;
      }
      received.complete(
        message.controlMessages.single.extractHandles().single.toRawSocket(),
      );
    });
    final theirs = await received.future;
    theirs.write('hello'.codeUnits);
    await theirs.close();

    final got = <int>[];
    await for (final event in kept) {
      if (event == RawSocketEvent.read) {
        got.addAll(kept.read() ?? const []);
      }
      if (event == RawSocketEvent.readClosed) {
        break;
      }
    }
    expect(String.fromCharCodes(got), 'hello');

    await subscription.cancel();
    transport.close();
    await program.close();
    await kept.close();
  });

  test('a received descriptor knows its number', () async {
    final (compositor, program) = await _pair(dir, 'wayland');
    final names = ['first', 'second'];
    final files = [
      for (final name in names)
        (File('${dir.path}/$name')..writeAsStringSync(name)).openSync(),
    ];
    final received = Completer<List<Fd>>();
    final transport = UnixSocketTransport(compositor)
      ..start((_, fds) => received.complete(fds), () {});
    program.sendMessage(
      [
        SocketControlMessage.fromHandles([
          for (final file in files) ResourceHandle.fromFile(file),
        ]),
      ],
      [1],
    );

    final fds = await received.future;
    expect(
      [for (final fd in fds) Link('/proc/self/fd/${fd.number}').targetSync()],
      [
        for (final name in names)
          File('${dir.path}/$name').resolveSymbolicLinksSync(),
      ],
    );

    for (final fd in fds) {
      fd.close();
    }
    for (final file in files) {
      file.closeSync();
    }
    transport.close();
    await program.close();
  });
}
