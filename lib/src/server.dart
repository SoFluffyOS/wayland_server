part of 'resource.dart';

/// Something the compositor offers every client, such as `wl_compositor`.
final class Global {
  Global._(this.name, this.interface, this.version, this._bind);

  /// The number clients bind it by.
  final int name;

  /// What a client gets when it binds it.
  final Interface interface;

  /// The newest version offered.
  final int version;

  final void Function(Resource resource) _bind;
}

/// The protocol side of a Wayland compositor: its clients, and the globals
/// it offers them.
///
/// Connect clients with [addClient], from a socket or from a test. Offer
/// interfaces with [addGlobal], and answer each object's requests by giving
/// its resource a handler.
final class WaylandServer {
  /// A compositor that knows the interfaces in [interfaces], by default
  /// every interface this library generates.
  WaylandServer({Map<String, ResourceFactory> interfaces = knownInterfaces})
    : _factories = interfaces;

  final Map<String, ResourceFactory> _factories;
  final _globals = <int, Global>{};
  final _clients = <Client>{};
  final _connected = StreamController<Client>.broadcast(sync: true);
  int _nextGlobal = 1;
  int _serial = 0;

  /// Every client connected now.
  Iterable<Client> get clients => _clients;

  /// Each client as it connects.
  Stream<Client> get onClient => _connected.stream;

  /// Connects a client that talks through [transport].
  Client addClient(Transport transport) {
    final client = Client._(this, transport);
    _clients.add(client);
    _connected.add(client);
    return client;
  }

  /// Offers [interface] up to [version]. [bind] gets each resource a client
  /// binds, at the version the client asked for, to give it a handler.
  Global addGlobal(
    Interface interface,
    int version,
    void Function(Resource resource) bind,
  ) {
    if (version < 1 || version > interface.version) {
      throw ArgumentError.value(version, 'version');
    }
    final global = Global._(_nextGlobal++, interface, version, bind);
    _globals[global.name] = global;
    for (final client in _clients) {
      for (final registry in client._registries) {
        registry.sendGlobal(global.name, interface.name, version);
      }
    }
    return global;
  }

  /// Stops offering [global]. Objects clients already bound stay.
  void removeGlobal(Global global) {
    if (_globals.remove(global.name) == null) {
      return;
    }
    for (final client in _clients) {
      for (final registry in client._registries) {
        registry.sendGlobalRemove(global.name);
      }
    }
  }

  /// A new serial number, for events a client may answer, such as a key
  /// press it starts a drag from.
  int nextSerial() => _serial = (_serial + 1) & 0xffffffff;

  /// Disconnects every client.
  void close() {
    for (final client in _clients.toList()) {
      client.close();
    }
    unawaited(_connected.close());
  }

  void _bind(WlRegistry registry, int name, UntypedNewId id) {
    final client = registry.client;
    final global = _globals[name];
    if (global == null || global.interface.name != id.interface) {
      client.postError(
        client.display,
        WlDisplayError.invalidObject,
        'invalid global ${id.interface} ($name)',
      );
      return;
    }
    if (id.version < 1 || id.version > global.version) {
      client.postError(
        client.display,
        WlDisplayError.invalidObject,
        'invalid version ${id.version} of ${id.interface}',
      );
      return;
    }
    if (!client._claim(id.id, 'bind')) {
      return;
    }
    final factory = _factories[id.interface];
    if (factory == null) {
      client.postError(
        client.display,
        WlDisplayError.implementation,
        '${id.interface} is not implemented',
      );
      return;
    }
    final resource = factory(client, id.id, id.version).._registry = registry;
    client._objects[id.id] = resource;
    global._bind(resource);
  }
}
