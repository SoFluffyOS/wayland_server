# wayland_server

The protocol side of a Wayland compositor, in pure Dart. It speaks the wire format, keeps each client's objects, passes file descriptors over the Unix socket, and generates a typed class for every interface from the upstream protocol XML. Rendering, windows and input are up to you, so it fits inside a Flutter app as well as on a bare Linux machine.

It was written for Otter, where Linux programs running in a Debian container on Android open as Otter windows.

## ✨ What it does

- **Every message checked.** Sizes, strings, object ids and interfaces are checked before a handler sees them. A client that breaks the protocol gets the right `wl_display.error` and is disconnected, the same way libwayland handles it.
- **Generated interfaces.** Each interface becomes a resource class with a `send…` method per event and a handler class with one method per request, typed and documented from the XML.
- **File descriptors.** Shared-memory pools, keymaps and clipboard pipes travel beside the bytes through `SCM_RIGHTS`.
- **Shared-memory buffers.** `Shm` offers `wl_shm`, checks every buffer fits its pool, and copies out the pixels.
- **Tested against real clients.** `wayland-info` and `weston-simple-shm` run against it in the test suite.

Protocols generated now: the core protocol (`wayland.xml` 1.26), xdg-shell, viewporter, xdg-decoration, fractional-scale, cursor-shape, xdg-dialog, xwayland-shell, xdg-output, tablet, text-input v3, idle-inhibit, pointer-constraints, relative-pointer and xdg-activation (wayland-protocols 1.50), and KDE's text-input v2, which Qt 5 uses (plasma-wayland-protocols 1.23.0).

## 🚀 Use

```dart
import 'package:wayland_server/wayland_server.dart';

class Compositor extends WlCompositorHandler {
  @override
  void createSurface(WlCompositor resource, WlSurface id) {
    id.handler = MySurface(); // answers attach, damage, frame, commit…
  }
}

Future<void> main() async {
  final server = WaylandServer();
  Shm(server);
  server.addGlobal(WlCompositor.iface, 6, (resource) {
    (resource as WlCompositor).handler = Compositor();
  });
  await WaylandSocket.bind(server, '/run/user/1000/wayland-1');
}
```

Programs started with `WAYLAND_DISPLAY=wayland-1` connect to it. `test/linux_test.dart` has a complete small compositor that `weston-simple-shm` draws into.

## 💻 Platforms

Linux and Android, where Dart passes descriptors on a Unix socket (`RawSocket.readMessage` and `sendMessage`; the SDK's docs call Android unsupported, but its source builds the same `recvmsg` code for both). Any other way to carry bytes and descriptors plugs in as a `Transport`. The wire format, the objects and the tests run anywhere, Windows included.

## 🛠️ Develop

```sh
dart pub get
git submodule update --init         # the protocol XML
dart run tool/generate.dart         # rewrite lib/src/protocol
dart analyze && dart test
```

The generated files are committed, so using the package needs neither the submodules nor the generator. To add a protocol, add its XML path to `tool/generate.dart` and regenerate.

The Linux tests need `wayland-utils` and `weston` installed (`sudo apt install wayland-utils weston`); they're skipped elsewhere.

## 📜 License

MIT, like Wayland. The generated files carry the copyright notices of the protocols they come from; text-input v2 is under MIT-CMU, whose text is in [LICENSE](LICENSE) too.
