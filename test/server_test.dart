import 'package:test/test.dart';
import 'package:wayland_server/wayland_server.dart';

import 'fake_client.dart';

class _Compositor extends WlCompositorHandler {
  final surfaces = <WlSurface>[];

  @override
  void createSurface(WlCompositor resource, WlSurface id) => surfaces.add(id);
}

void main() {
  late WaylandServer server;
  late _Compositor compositor;
  late Global global;

  setUp(() {
    server = WaylandServer();
    compositor = _Compositor();
    global = server.addGlobal(WlCompositor.iface, 6, (resource) {
      (resource as WlCompositor).handler = compositor;
    });
  });

  test('a registry lists the globals, and later ones as they come', () {
    final client = FakeClient(server)..request(1, WlDisplay.iface, 1, [2]);
    expect(client.globals(2), {global.name: ('wl_compositor', 6)});

    final shm = server.addGlobal(WlShm.iface, 2, (_) {});
    expect(client.globals(2)[shm.name], ('wl_shm', 2));

    server.removeGlobal(shm);
    expect(client.eventsFor(2, WlRegistry.iface, 1), [
      [shm.name],
    ]);
  });

  test('sync answers with done, then frees the callback id', () {
    final client = FakeClient(server)..request(1, WlDisplay.iface, 0, [5]);
    expect(client.eventsFor(5, WlCallback.iface, 0), hasLength(1));
    expect(client.eventsFor(1, WlDisplay.iface, 1), [
      [5],
    ]);
    expect(client.client[5], isNull);
  });

  test('a bound global creates objects the handler gets', () {
    final client = FakeClient(server)
      ..request(1, WlDisplay.iface, 1, [2])
      ..bind(2, global.name, 'wl_compositor', 4, 3)
      ..request(3, WlCompositor.iface, 0, [4]);
    final surface = compositor.surfaces.single;
    expect(surface.id, 4);
    expect(surface.version, 4, reason: 'new objects take their parent version');
    expect(client.client[4], same(surface));
    expect(client.error, isNull);
  });

  test('a bound object knows the registry it came through', () {
    final client = FakeClient(server)
      ..request(1, WlDisplay.iface, 1, [2])
      ..request(1, WlDisplay.iface, 1, [3])
      ..bind(2, global.name, 'wl_compositor', 6, 4)
      ..bind(3, global.name, 'wl_compositor', 6, 5)
      ..request(4, WlCompositor.iface, 0, [6]);
    expect(client.client[4]!.registry, same(client.client[2]));
    expect(client.client[5]!.registry, same(client.client[3]));
    expect(compositor.surfaces.single.registry, isNull);
  });

  test('a destructor request removes the object and frees its id', () {
    final client = FakeClient(server)
      ..request(1, WlDisplay.iface, 1, [2])
      ..bind(2, global.name, 'wl_compositor', 6, 3)
      ..request(3, WlCompositor.iface, 0, [4]);
    final surface = compositor.surfaces.single;
    var told = false;
    surface.onDestroy(() => told = true);
    client.request(4, WlSurface.iface, 0, []);
    expect(surface.destroyed, isTrue);
    expect(told, isTrue);
    expect(client.client[4], isNull);
    expect(client.eventsFor(1, WlDisplay.iface, 1), contains(equals([4])));
  });

  test('disconnecting destroys every object', () {
    final client = FakeClient(server)
      ..request(1, WlDisplay.iface, 1, [2])
      ..bind(2, global.name, 'wl_compositor', 6, 3)
      ..request(3, WlCompositor.iface, 0, [4]);
    client.client.close();
    expect(compositor.surfaces.single.destroyed, isTrue);
    expect(server.clients, isEmpty);
    expect(client.closedByServer, isTrue);
  });

  group('a client that breaks the protocol is disconnected', () {
    test('for an object it does not have', () {
      final client = FakeClient(server)..request(9, WlSurface.iface, 0, []);
      expect(client.error, (1, WlDisplayError.invalidObject));
      expect(client.closedByServer, isTrue);
    });

    test('for an opcode the interface lacks', () {
      final client = FakeClient(server);
      final bytes = encodeMessage(1, 7, const [], [], []);
      FakeClient.deliverRaw(client, bytes);
      expect(client.error, (1, WlDisplayError.invalidMethod));
    });

    test('for an id already in use', () {
      final client = FakeClient(server)
        ..request(1, WlDisplay.iface, 1, [2])
        ..request(1, WlDisplay.iface, 1, [2]);
      expect(client.error, (1, WlDisplayError.invalidObject));
    });

    test('for binding a global with the wrong interface', () {
      final client = FakeClient(server)
        ..request(1, WlDisplay.iface, 1, [2])
        ..bind(2, global.name, 'wl_shm', 1, 3);
      expect(client.error, (1, WlDisplayError.invalidObject));
    });

    test('for a version newer than offered', () {
      final client = FakeClient(server)
        ..request(1, WlDisplay.iface, 1, [2])
        ..bind(2, global.name, 'wl_compositor', 7, 3);
      expect(client.error, (1, WlDisplayError.invalidObject));
    });

    test('for a request newer than its object', () {
      final client = FakeClient(server)
        ..request(1, WlDisplay.iface, 1, [2])
        ..bind(2, global.name, 'wl_compositor', 6, 3)
        ..request(3, WlCompositor.iface, 0, [4]);
      final surface = compositor.surfaces.single;
      expect(surface.version, 6);
      // wl_surface.offset came in version 5; a version-4 surface can't send it.
      final old = FakeClient(server)
        ..request(1, WlDisplay.iface, 1, [2])
        ..bind(2, global.name, 'wl_compositor', 4, 3)
        ..request(3, WlCompositor.iface, 0, [4])
        ..request(4, WlSurface.iface, 10, [0, 0]);
      expect(old.error, (1, WlDisplayError.invalidMethod));
      expect(client.error, isNull);
    });

    test('for an object of the wrong interface', () {
      final client = FakeClient(server)
        ..request(1, WlDisplay.iface, 1, [2])
        ..bind(2, global.name, 'wl_compositor', 6, 3)
        ..request(3, WlCompositor.iface, 0, [4])
        // wl_surface.attach expects a wl_buffer; object 3 is the compositor.
        ..request(4, WlSurface.iface, 1, [3, 0, 0]);
      expect(client.error, (1, WlDisplayError.invalidObject));
    });

    test('for a malformed message', () {
      final client = FakeClient(server);
      FakeClient.deliverRaw(client, encodeMessage(1, 1, const [], [], []));
      expect(client.error, (1, WlDisplayError.invalidMethod));
    });
  });

  test('a handler can post an error on its object', () {
    final client = FakeClient(server)
      ..request(1, WlDisplay.iface, 1, [2])
      ..bind(2, global.name, 'wl_compositor', 6, 3)
      ..request(3, WlCompositor.iface, 0, [4]);
    compositor.surfaces.single.postError(WlSurfaceError.invalidScale, 'no');
    expect(client.error, (4, WlSurfaceError.invalidScale));
    expect(client.closedByServer, isTrue);
  });
}
