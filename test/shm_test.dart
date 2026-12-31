import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:wayland_server/wayland_server.dart';

import 'fake_client.dart';

class _Buffers extends WlCompositorHandler {}

void main() {
  late Directory dir;
  late WaylandServer server;
  late Shm shm;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('wayland_shm');
    server = WaylandServer();
    shm = Shm(server);
    server.addGlobal(WlCompositor.iface, 6, (r) {
      (r as WlCompositor).handler = _Buffers();
    });
  });
  tearDown(() {
    server.close();
    dir.deleteSync(recursive: true);
  });

  /// A pool file of [size] bytes where byte i holds i % 251.
  Fd pool(int size) {
    final file = File('${dir.path}/pool')
      ..writeAsBytesSync([for (var i = 0; i < size; i++) i % 251]);
    return Fd(file.openSync());
  }

  FakeClient connect() => FakeClient(server)
    ..request(1, WlDisplay.iface, 1, [2])
    ..bind(2, shm.global.name, 'wl_shm', 2, 3);

  test('wl_shm announces the formats it takes', () {
    final client = connect();
    expect(client.eventsFor(3, WlShm.iface, 0), [
      [WlShmFormat.argb8888],
      [WlShmFormat.xrgb8888],
    ]);
  });

  test('a buffer reads its rows from the pool, without the padding', () {
    final fd = pool(4096);
    final client = connect()
      ..request(3, WlShm.iface, 0, [4, fd, 4096])
      // 2 × 3 pixels, 12 bytes a row (8 of them pixels), from byte 100.
      ..request(4, WlShmPool.iface, 0, [
        5,
        100,
        2,
        3,
        12,
        WlShmFormat.xrgb8888,
      ]);
    expect(client.error, isNull);
    final buffer = Shm.of(client.client[5]! as WlBuffer)!;
    expect((buffer.width, buffer.height, buffer.stride), (2, 3, 12));
    final pixels = buffer.read();
    expect(pixels, [
      for (final row in [100, 112, 124])
        for (var i = row; i < row + 8; i++) i % 251,
    ]);
    expect(buffer.read(top: 2, rows: 1), pixels.sublist(16));
  });

  test('the pool stays open while a buffer uses it', () {
    final fd = pool(64);
    final client = connect()
      ..request(3, WlShm.iface, 0, [4, fd, 64])
      ..request(4, WlShmPool.iface, 0, [5, 0, 2, 2, 8, WlShmFormat.argb8888])
      ..request(4, WlShmPool.iface, 1, []);
    expect(fd.closed, isFalse, reason: 'the buffer still uses the pool');
    expect(Shm.of(client.client[5]! as WlBuffer)!.read(), hasLength(16));
    client.request(5, WlBuffer.iface, 0, []);
    expect(fd.closed, isTrue);
  });

  test('native code gets the pool, and is told before it closes', () {
    final fd = pool(64);
    final client = connect()
      ..request(3, WlShm.iface, 0, [4, fd, 64])
      ..request(4, WlShmPool.iface, 0, [5, 0, 2, 2, 8, WlShmFormat.argb8888])
      ..request(4, WlShmPool.iface, 1, []);
    final memory = Shm.of(client.client[5]! as WlBuffer)!.pool;
    expect(memory.fd, same(fd));
    final told = <bool>[];
    memory.onClose(() => told.add(fd.closed));
    client.client.close();
    expect(told, [false]);
    expect(fd.closed, isTrue);
  });

  test('a client disconnecting closes its pools', () {
    final fd = pool(64);
    connect()
      ..request(3, WlShm.iface, 0, [4, fd, 64])
      ..client.close();
    expect(fd.closed, isTrue);
  });

  group('a buffer outside its pool is refused', () {
    for (final (what, args) in [
      ('past the end', [0, 8, 8, 32, WlShmFormat.argb8888]),
      ('a stride narrower than a row', [0, 4, 2, 8, WlShmFormat.argb8888]),
      ('a negative offset', [-4, 2, 2, 8, WlShmFormat.argb8888]),
      ('no pixels', [0, 0, 2, 8, WlShmFormat.argb8888]),
    ]) {
      test(what, () {
        final client = connect()
          ..request(3, WlShm.iface, 0, [4, pool(64), 64])
          ..request(4, WlShmPool.iface, 0, [5, ...args]);
        expect(client.error, (4, WlShmError.invalidStride));
      });
    }

    test('a format not offered', () {
      final client = connect()
        ..request(3, WlShm.iface, 0, [4, pool(64), 64])
        ..request(4, WlShmPool.iface, 0, [5, 0, 2, 2, 8, WlShmFormat.rgb565]);
      expect(client.error, (4, WlShmError.invalidFormat));
    });

    test('a pool that shrinks', () {
      final client = connect()
        ..request(3, WlShm.iface, 0, [4, pool(64), 64])
        ..request(4, WlShmPool.iface, 2, [32]);
      expect(client.error, (4, WlShmError.invalidStride));
    });
  });

  test('a pool that grows takes bigger buffers', () {
    final client = connect()
      ..request(3, WlShm.iface, 0, [4, pool(256), 64])
      ..request(4, WlShmPool.iface, 2, [256])
      ..request(4, WlShmPool.iface, 0, [5, 0, 8, 8, 32, WlShmFormat.argb8888]);
    expect(client.error, isNull);
  });

  test('pixel bytes survive as they are', () {
    final fd = pool(16);
    final client = connect()
      ..request(3, WlShm.iface, 0, [4, fd, 16])
      ..request(4, WlShmPool.iface, 0, [5, 0, 2, 2, 8, WlShmFormat.argb8888]);
    expect(
      Shm.of(client.client[5]! as WlBuffer)!.read(),
      Uint8List.fromList(List.generate(16, (i) => i)),
    );
  });
}
