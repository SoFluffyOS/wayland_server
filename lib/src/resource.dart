import 'dart:async';
import 'dart:typed_data';

import 'fd.dart';
import 'protocol/protocols.g.dart';
import 'transport.dart';
import 'wire.dart';

part 'client.dart';
part 'server.dart';

/// Makes the resource for a new object of one interface.
typedef ResourceFactory = Resource Function(Client client, int id, int version);

/// One object a client has, such as a surface or a buffer.
///
/// Each interface's generated subclass decodes requests into calls on its
/// `handler` and has a `send…` method for each event.
abstract class Resource {
  /// The object [id] of [client], at [version] of its interface.
  Resource(this.client, this.id, this.version);

  /// The client that has the object.
  final Client client;

  /// The object's id on the client's connection.
  final int id;

  /// The version of the interface the client and the compositor agreed on.
  final int version;

  /// The object's interface.
  Interface get interface;

  /// Calls the handler for request [opcode] with decoded [args]. Generated
  /// for each interface.
  void dispatch(int opcode, List<Object?> args);

  /// The registry the client bound it through, or null when another object
  /// created it.
  ///
  /// A library inside a program, such as a toolkit's input method, often
  /// has a registry of its own, apart from the toolkit's.
  WlRegistry? get registry => _registry;
  WlRegistry? _registry;

  bool _destroyed = false;
  final _destroyListeners = <void Function()>[];

  /// Whether the object is gone, by the client's request, by [destroy] or
  /// because the client disconnected.
  bool get destroyed => _destroyed;

  /// Calls [listener] once when the object is destroyed.
  void onDestroy(void Function() listener) => _destroyListeners.add(listener);

  /// Sends event [opcode] with [args]; resources in [args] go as their ids.
  void post(int opcode, List<Object?> args) => client._post(this, opcode, args);

  /// Tells the client it broke the protocol on this object, then
  /// disconnects it.
  void postError(int code, String message) =>
      client.postError(this, code, message);

  /// Destroys the object, as when the client destroys it.
  void destroy() => client._destroy(this);

  @override
  String toString() => '${interface.name}@$id';
}
