// Real Wayland programs against the server, over a Unix socket.
//
// Needs Linux with wayland-utils and weston's demo clients installed; each
// test is skipped when its program is missing.
@TestOn('linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:wayland_server/wayland_server.dart';

/// Just enough of a compositor for weston-simple-shm: surfaces whose
/// committed buffers are read, frame callbacks, and xdg toplevels.
class _Compositor {
  _Compositor(this.server) {
    shm = Shm(server);
    server
      ..addGlobal(WlCompositor.iface, 6, (r) {
        (r as WlCompositor).handler = _CompositorHandler(this);
      })
      ..addGlobal(XdgWmBase.iface, 6, (r) {
        (r as XdgWmBase).handler = _WmBaseHandler();
      })
      ..addGlobal(WlOutput.iface, 4, (r) {
        (r as WlOutput)
          ..sendGeometry(
            0,
            0,
            300,
            200,
            WlOutputSubpixel.unknown,
            'Otter',
            'Test',
            WlOutputTransform.normal,
          )
          ..sendMode(WlOutputMode.current, 1280, 800, 60000)
          ..sendScale(1)
          ..sendName('TEST-1')
          ..sendDone();
      });
  }

  final WaylandServer server;
  late final Shm shm;

  /// Each committed buffer, with its pixels copied before its release.
  final frames = StreamController<(ShmBuffer, Uint8List)>.broadcast(sync: true);
}

class _SurfaceState {
  WlBuffer? pending;
  final callbacks = <WlCallback>[];
  void Function()? onCommit;
}

class _CompositorHandler extends WlCompositorHandler {
  _CompositorHandler(this.compositor);
  final _Compositor compositor;

  @override
  void createSurface(WlCompositor resource, WlSurface id) {
    id.handler = _SurfaceHandler(compositor, _SurfaceState());
  }

  @override
  void createRegion(WlCompositor resource, WlRegion id) {
    id.handler = _RegionHandler();
  }
}

class _RegionHandler extends WlRegionHandler {}

class _SurfaceHandler extends WlSurfaceHandler {
  _SurfaceHandler(this.compositor, this.state);
  final _Compositor compositor;
  final _SurfaceState state;

  @override
  void attach(WlSurface resource, WlBuffer? buffer, int x, int y) {
    state.pending = buffer;
  }

  @override
  void frame(WlSurface resource, WlCallback callback) {
    state.callbacks.add(callback);
  }

  @override
  void commit(WlSurface resource) {
    state.onCommit?.call();
    final buffer = state.pending;
    state.pending = null;
    if (buffer != null) {
      final shm = Shm.of(buffer);
      if (shm != null) {
        compositor.frames.add((shm, shm.read()));
      }
      buffer.sendRelease();
    }
    final time = DateTime.now().millisecondsSinceEpoch & 0xffffffff;
    for (final callback in state.callbacks) {
      callback
        ..sendDone(time)
        ..destroy();
    }
    state.callbacks.clear();
  }
}

class _WmBaseHandler extends XdgWmBaseHandler {
  @override
  void getXdgSurface(XdgWmBase resource, XdgSurface id, WlSurface surface) {
    id.handler = _XdgSurfaceHandler(surface);
  }
}

class _XdgSurfaceHandler extends XdgSurfaceHandler {
  _XdgSurfaceHandler(this.surface);
  final WlSurface surface;

  @override
  void getToplevel(XdgSurface resource, XdgToplevel id) {
    id.handler = _ToplevelHandler();
    var configured = false;
    // The first commit, without a buffer, asks for the first configure.
    final state = (surface.handler! as _SurfaceHandler).state;
    state.onCommit = () {
      if (configured) {
        return;
      }
      configured = true;
      id.sendConfigure(0, 0, Uint8List(0));
      resource.sendConfigure(surface.client.server.nextSerial());
    };
  }
}

class _ToplevelHandler extends XdgToplevelHandler {}

bool _has(String program) => Process.runSync('which', [program]).exitCode == 0;

void main() {
  late Directory runtime;
  late WaylandServer server;
  late _Compositor compositor;
  late WaylandSocket socket;

  setUp(() async {
    runtime = Directory.systemTemp.createTempSync('wayland_runtime');
    server = WaylandServer();
    compositor = _Compositor(server);
    socket = await WaylandSocket.bind(server, '${runtime.path}/wayland-test');
  });

  tearDown(() async {
    await socket.close();
    server.close();
    runtime.deleteSync(recursive: true);
  });

  Map<String, String> environment() => {
    'XDG_RUNTIME_DIR': runtime.path,
    'WAYLAND_DISPLAY': 'wayland-test',
  };

  test(
    'wayland-info lists every global, with shm formats and the output',
    () async {
      final result = await Process.run(
        'wayland-info',
        [],
        environment: environment(),
      ).timeout(const Duration(seconds: 20));
      final output = '${result.stdout}';
      expect(result.exitCode, 0, reason: '${result.stderr}');
      for (final interface in ['wl_compositor', 'wl_shm', 'xdg_wm_base']) {
        expect(output, contains(interface));
      }
      expect(output, contains("'XR24'"));
      expect(output, contains("'AR24'"));
      expect(output, contains('TEST-1'));
    },
    skip: _has('wayland-info') ? false : 'wayland-info is not installed',
  );

  test(
    'weston-simple-shm passes its pool and draws frames we can read',
    () async {
      final frames = <(ShmBuffer, Uint8List)>[];
      final enough = Completer<void>();
      final subscription = compositor.frames.stream.listen((frame) {
        frames.add(frame);
        if (frames.length == 3 && !enough.isCompleted) {
          enough.complete();
        }
      });
      final process = await Process.start(
        'weston-simple-shm',
        [],
        environment: environment(),
      );
      final errors = StringBuffer();
      process.stderr.transform(utf8.decoder).listen(errors.write);
      try {
        await Future.any([
          enough.future,
          process.exitCode.then(
            (code) => throw StateError('exited with $code: $errors'),
          ),
        ]).timeout(const Duration(seconds: 20));
      } finally {
        process.kill();
        await subscription.cancel();
      }
      final (first, pixels) = frames.first;
      expect((first.width, first.height), (250, 250));
      expect(pixels, hasLength(250 * 250 * 4));
      expect(
        pixels.any((byte) => byte != 0),
        isTrue,
        reason: 'the client drew something',
      );
      // It animates, so later frames differ.
      expect(frames.last.$2, isNot(equals(pixels)));
    },
    skip: _has('weston-simple-shm')
        ? false
        : 'weston-simple-shm is not installed',
  );
}
