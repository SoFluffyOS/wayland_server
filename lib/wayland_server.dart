/// The protocol side of a Wayland compositor in pure Dart: the wire format,
/// clients and their objects, and the interfaces generated from the protocol
/// XML.
library;

export 'src/fd.dart';
export 'src/protocol/protocols.g.dart';
export 'src/resource.dart';
export 'src/shm.dart';
export 'src/transport.dart';
export 'src/unix_socket.dart';
export 'src/wire.dart';
