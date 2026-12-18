import 'dart:typed_data';

import 'package:wayland_server/wayland_server.dart';

/// A client in memory: it sends requests by signature and decodes the
/// events it gets back.
class FakeClient implements Transport {
  FakeClient(WaylandServer server) {
    client = server.addClient(this);
  }

  late final Client client;
  late void Function(Uint8List bytes, List<Fd> fds) _deliver;
  final _framer = MessageFramer();

  /// Every event so far, as (object id, opcode, body).
  final events = <RawMessage>[];

  /// Descriptors the compositor sent.
  final receivedFds = <Fd>[];

  bool closedByServer = false;

  @override
  void start(
    void Function(Uint8List bytes, List<Fd> fds) onData,
    void Function() onClosed,
  ) => _deliver = onData;

  @override
  void send(Uint8List bytes, List<Fd> fds) {
    events.addAll(_framer.add(bytes));
    receivedFds.addAll(fds);
  }

  @override
  void close() => closedByServer = true;

  /// Hands [client] raw bytes, as if the program had sent them.
  static void deliverRaw(FakeClient client, Uint8List bytes) =>
      client._deliver(bytes, []);

  /// Sends request [opcode] of [interface] to object [id].
  void request(
    int id,
    Interface interface,
    int opcode,
    List<Object?> args, {
    List<Fd> fds = const [],
  }) {
    final sent = <Fd>[];
    final bytes = encodeMessage(
      id,
      opcode,
      interface.requests[opcode].args,
      args,
      sent,
    );
    _deliver(bytes, [...sent, ...fds]);
  }

  /// Binds global [name] of [interface] at [version] as [id], through the
  /// registry [registry].
  void bind(int registry, int name, String interface, int version, int id) {
    final bytes = encodeMessage(
      registry,
      0,
      const [
        Arg('name', ArgType.uint),
        Arg('interface', ArgType.string),
        Arg('version', ArgType.uint),
        Arg('id', ArgType.newId, interface: 'any'),
      ],
      [name, interface, version, id],
      [],
    );
    _deliver(bytes, []);
  }

  /// The decoded events sent to [id] with [opcode], using [interface].
  List<List<Object?>> eventsFor(int id, Interface interface, int opcode) => [
    for (final event in events)
      if (event.objectId == id && event.opcode == opcode)
        decodeArgs(interface.events[opcode].args, event.body, receivedFds),
  ];

  /// The globals announced to registry [id], as name → (interface, version).
  Map<int, (String, int)> globals(int id) => {
    for (final [name as int, interface as String, version as int] in eventsFor(
      id,
      WlRegistry.iface,
      0,
    ))
      name: (interface, version),
  };

  /// The protocol error the compositor sent, if any, as (object, code).
  (int, int)? get error {
    final errors = eventsFor(1, WlDisplay.iface, 0);
    if (errors.isEmpty) {
      return null;
    }
    final [object as int, code as int, _] = errors.single;
    return (object, code);
  }
}
