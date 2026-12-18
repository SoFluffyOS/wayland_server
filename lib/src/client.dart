part of 'resource.dart';

/// The first id the compositor gives objects it creates.
const _firstServerId = 0xff000000;

/// One connected program: its objects, and the messages to and from it.
final class Client {
  Client._(this.server, this._transport) {
    display = WlDisplay(this, 1, 1)..handler = _DisplayHandler();
    _objects[1] = display;
    _transport.start(_receive, close);
  }

  /// The compositor the client connected to.
  final WaylandServer server;

  final Transport _transport;
  final _objects = <int, Resource>{};
  final _registries = <WlRegistry>[];
  final _framer = MessageFramer();
  final _fds = <Fd>[];
  final _done = Completer<void>();
  int _nextServerId = _firstServerId;
  bool _closed = false;

  /// The client's `wl_display`, object 1.
  late final WlDisplay display;

  /// Completes when the client disconnects or is disconnected.
  Future<void> get done => _done.future;

  /// Whether the connection has ended.
  bool get closed => _closed;

  /// The object with [id], if the client has it.
  Resource? operator [](int id) => _objects[id];

  /// Every object the client has.
  Iterable<Resource> get resources => _objects.values;

  /// Creates an object of [interface] that the compositor announces, such as
  /// the `wl_data_offer` in a `wl_data_device.data_offer` event.
  Resource create(String interface, int version) {
    final factory = server._factories[interface];
    if (factory == null) {
      throw ArgumentError('no resource for $interface');
    }
    final resource = factory(this, _nextServerId++, version);
    _objects[resource.id] = resource;
    return resource;
  }

  /// Tells the client it broke the protocol on [object], then disconnects
  /// it.
  void postError(Resource object, int code, String message) {
    if (_closed) {
      return;
    }
    display.sendError(object, code, message);
    close();
  }

  /// Disconnects the client and destroys its objects.
  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    for (final resource in _objects.values.toList().reversed) {
      _markDestroyed(resource);
    }
    _objects.clear();
    _registries.clear();
    for (final fd in _fds) {
      fd.close();
    }
    _fds.clear();
    _transport.close();
    server._clients.remove(this);
    _done.complete();
  }

  void _receive(Uint8List bytes, List<Fd> fds) {
    if (_closed) {
      for (final fd in fds) {
        fd.close();
      }
      return;
    }
    _fds.addAll(fds);
    try {
      for (final message in _framer.add(bytes)) {
        _dispatch(message);
        if (_closed) {
          return;
        }
      }
    } on WireError catch (error) {
      postError(display, WlDisplayError.invalidMethod, error.message);
    }
  }

  void _dispatch(RawMessage message) {
    final target = _objects[message.objectId];
    if (target == null) {
      postError(
        display,
        WlDisplayError.invalidObject,
        'invalid object ${message.objectId}',
      );
      return;
    }
    final requests = target.interface.requests;
    if (message.opcode >= requests.length) {
      postError(
        display,
        WlDisplayError.invalidMethod,
        'invalid method ${message.opcode} on $target',
      );
      return;
    }
    final request = requests[message.opcode];
    if (request.since > target.version) {
      postError(
        display,
        WlDisplayError.invalidMethod,
        '${request.name} needs version ${request.since} of $target',
      );
      return;
    }
    final raw = decodeArgs(request.args, message.body, _fds);
    final args = _resolve(request, raw, target);
    if (args == null) {
      return;
    }
    target.dispatch(message.opcode, args);
    if (request.destructor && !target.destroyed) {
      _destroy(target);
    }
  }

  /// Turns object ids into resources, and creates the new objects a request
  /// makes. Returns null after disconnecting a client that named an object
  /// it doesn't have or reused an id.
  List<Object?>? _resolve(Message request, List<Object?> raw, Resource target) {
    final args = <Object?>[];
    for (final (index, arg) in request.args.indexed) {
      final value = raw[index];
      switch (arg.type) {
        case ArgType.object when value is int:
          final object = _objects[value];
          final expected = arg.interface;
          if (object == null ||
              (expected != null && object.interface.name != expected)) {
            postError(
              display,
              WlDisplayError.invalidObject,
              'invalid ${arg.name} $value for ${request.name}',
            );
            return null;
          }
          args.add(object);
        case ArgType.newId when value is int:
          final interface = arg.interface ?? '';
          if (!_claim(value, request.name)) {
            return null;
          }
          final factory = server._factories[interface];
          if (factory == null) {
            postError(
              display,
              WlDisplayError.implementation,
              '$interface is not implemented',
            );
            return null;
          }
          final created = factory(this, value, target.version);
          _objects[value] = created;
          args.add(created);
        case _:
          args.add(value);
      }
    }
    return args;
  }

  /// Whether [id] is free for a new object the client creates in
  /// [request].
  bool _claim(int id, String request) {
    if (id < 1 || id >= _firstServerId || _objects.containsKey(id)) {
      postError(
        display,
        WlDisplayError.invalidObject,
        'invalid new id $id for $request',
      );
      return false;
    }
    return true;
  }

  void _post(Resource resource, int opcode, List<Object?> args) {
    if (_closed || resource.destroyed) {
      return;
    }
    final event = resource.interface.events[opcode];
    final values = [
      for (final value in args) value is Resource ? value.id : value,
    ];
    final fds = <Fd>[];
    final bytes = encodeMessage(resource.id, opcode, event.args, values, fds);
    _transport.send(bytes, fds);
  }

  void _destroy(Resource resource) {
    if (resource.destroyed || _closed) {
      return;
    }
    _objects.remove(resource.id);
    if (resource is WlRegistry) {
      _registries.remove(resource);
    }
    _markDestroyed(resource);
    if (resource.id < _firstServerId) {
      display.sendDeleteId(resource.id);
    }
  }

  void _markDestroyed(Resource resource) {
    if (resource._destroyed) {
      return;
    }
    resource._destroyed = true;
    for (final listener in resource._destroyListeners) {
      listener();
    }
    resource._destroyListeners.clear();
  }
}

class _DisplayHandler extends WlDisplayHandler {
  @override
  void sync(WlDisplay resource, WlCallback callback) {
    callback.sendDone(resource.client.server.nextSerial());
    callback.destroy();
  }

  @override
  void getRegistry(WlDisplay resource, WlRegistry registry) {
    final client = resource.client;
    registry.handler = _RegistryHandler();
    client._registries.add(registry);
    for (final global in client.server._globals.values) {
      registry.sendGlobal(global.name, global.interface.name, global.version);
    }
  }
}

class _RegistryHandler extends WlRegistryHandler {
  @override
  void bind(WlRegistry resource, int name, UntypedNewId id) =>
      resource.client.server._bind(resource.client, name, id);
}
