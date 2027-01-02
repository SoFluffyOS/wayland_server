## 0.1.0-dev

- The wire format, clients, objects and globals.
- Unix sockets with file descriptors.
- Generated interfaces for the core protocol, xdg-shell, viewporter, xdg-decoration, fractional-scale, cursor-shape, xdg-dialog, xwayland-shell, xdg-output, tablet, text-input v3 and v2, idle-inhibit, pointer-constraints, relative-pointer and xdg-activation.
- Shared-memory pools and buffers.
- A descriptor sent in an event is closed once it has gone out, as libwayland does; `Fd.socket` sends one end of a socket pair in place of a pipe.
- `Fd.number`: the number of a received descriptor, for native code.
- `ShmBuffer.pool`, `ShmPool.fd` and `ShmPool.onClose`: a buffer's memory, for native code that shows it without a copy through Dart.
- `Resource.registry`: the registry an object was bound through, which tells a library's objects from its program's.
