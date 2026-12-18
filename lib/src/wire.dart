import 'dart:convert';
import 'dart:typed_data';

import 'fd.dart';

/// The kinds of argument a Wayland message carries.
enum ArgType {
  /// A signed 32-bit integer.
  int,

  /// An unsigned 32-bit integer.
  uint,

  /// A signed 24.8 fixed-point number, read and written as a [double].
  fixed,

  /// A UTF-8 string, or null where the protocol allows it.
  string,

  /// The id of an existing object, or null where the protocol allows it.
  object,

  /// The id of an object the message creates.
  newId,

  /// A byte array.
  array,

  /// A file descriptor, passed beside the bytes.
  fd,
}

/// One argument in a message's signature.
class Arg {
  /// An argument named [name] of [type]. [interface] names the interface
  /// of an object or a new object, or is null for a new object of any
  /// interface (as in `wl_registry.bind`).
  const Arg(this.name, this.type, {this.interface, this.nullable = false});

  /// The argument's name in the protocol XML.
  final String name;

  /// What the argument holds.
  final ArgType type;

  /// The interface of an [ArgType.object] or [ArgType.newId] argument.
  final String? interface;

  /// Whether an object or string may be null.
  final bool nullable;
}

/// A request or an event: its name, arguments and the version it came in.
class Message {
  /// A message named [name] with [args], added in version [since].
  const Message(
    this.name,
    this.args, {
    this.since = 1,
    this.destructor = false,
  });

  /// The message's name in the protocol XML.
  final String name;

  /// The arguments, in order.
  final List<Arg> args;

  /// The interface version that added the message.
  final int since;

  /// Whether the request destroys its object.
  final bool destructor;
}

/// An interface's name, version and messages.
class Interface {
  /// The interface [name] at [version], with its [requests] and [events]
  /// indexed by opcode.
  const Interface(
    this.name,
    this.version, {
    this.requests = const [],
    this.events = const [],
  });

  /// The interface's name, such as `wl_surface`.
  final String name;

  /// The newest version this library implements.
  final int version;

  /// Requests, by opcode.
  final List<Message> requests;

  /// Events, by opcode.
  final List<Message> events;
}

/// A new object of an interface the message doesn't fix, as
/// `wl_registry.bind` creates: the interface's name and version, and the id
/// the client chose.
class UntypedNewId {
  /// A new object [id] of [interface] at [version].
  const UntypedNewId(this.interface, this.version, this.id);

  /// The interface the client asked for.
  final String interface;

  /// The version the client asked for.
  final int version;

  /// The id the client chose for the object.
  final int id;
}

/// A message the peer sent that breaks the wire format.
class WireError implements Exception {
  /// An error explaining what broke.
  const WireError(this.message);

  /// What was wrong.
  final String message;

  @override
  String toString() => 'WireError: $message';
}

/// The largest message libwayland sends or accepts, header included.
const maxMessageSize = 4096;

/// The size of a message header: an object id, then the size and opcode.
const headerSize = 8;

/// A message as it arrived: the object it's for, its opcode, and the bytes
/// of its arguments.
class RawMessage {
  /// A message to [objectId] with [opcode] and argument [body].
  const RawMessage(this.objectId, this.opcode, this.body);

  /// The object the message is for.
  final int objectId;

  /// Which request or event it is.
  final int opcode;

  /// The argument bytes, after the header.
  final Uint8List body;
}

/// Cuts a byte stream into messages. Feed it bytes as they arrive; it keeps
/// a message split across reads until the rest comes.
class MessageFramer {
  final _pending = BytesBuilder(copy: false);
  Uint8List _buffer = Uint8List(0);

  /// Adds [bytes] and returns every message now complete.
  ///
  /// Throws a [WireError] for a size smaller than a header, larger than
  /// [maxMessageSize] or not a whole number of 32-bit words.
  List<RawMessage> add(Uint8List bytes) {
    if (bytes.isEmpty) {
      return const [];
    }
    if (_buffer.isEmpty) {
      _buffer = bytes;
    } else {
      _pending
        ..add(_buffer)
        ..add(bytes);
      _buffer = _pending.takeBytes();
    }
    final messages = <RawMessage>[];
    var offset = 0;
    final view = ByteData.sublistView(_buffer);
    while (_buffer.length - offset >= headerSize) {
      final objectId = view.getUint32(offset, Endian.host);
      final word = view.getUint32(offset + 4, Endian.host);
      final size = word >> 16;
      final opcode = word & 0xffff;
      if (size < headerSize || size > maxMessageSize || size % 4 != 0) {
        throw WireError('a message of $size bytes');
      }
      if (_buffer.length - offset < size) {
        break;
      }
      messages.add(
        RawMessage(
          objectId,
          opcode,
          Uint8List.sublistView(_buffer, offset + headerSize, offset + size),
        ),
      );
      offset += size;
    }
    _buffer = offset == _buffer.length
        ? Uint8List(0)
        : Uint8List.fromList(Uint8List.sublistView(_buffer, offset));
    return messages;
  }
}

/// Decodes a message's arguments by its signature.
///
/// [fds] holds the descriptors that arrived with the bytes, oldest first;
/// each [ArgType.fd] argument takes the next one. Objects and new objects
/// come back as ids (an [int], or null for a null object), and a new object
/// of no fixed interface as an [UntypedNewId].
List<Object?> decodeArgs(List<Arg> signature, Uint8List body, List<Fd> fds) {
  final view = ByteData.sublistView(body);
  var offset = 0;
  int word() {
    if (offset + 4 > body.length) {
      throw const WireError('a message shorter than its arguments');
    }
    final value = view.getUint32(offset, Endian.host);
    offset += 4;
    return value;
  }

  Uint8List bytes(int length) {
    final padded = (length + 3) & ~3;
    if (offset + padded > body.length) {
      throw const WireError('an array or string past the message end');
    }
    final value = Uint8List.sublistView(body, offset, offset + length);
    offset += padded;
    return value;
  }

  String? string(Arg arg) {
    final length = word();
    if (length == 0) {
      if (!arg.nullable) {
        throw WireError('a null ${arg.name}');
      }
      return null;
    }
    final raw = bytes(length);
    if (raw.last != 0) {
      throw WireError('${arg.name} without its terminating zero');
    }
    return utf8.decode(Uint8List.sublistView(raw, 0, raw.length - 1));
  }

  final values = <Object?>[];
  for (final arg in signature) {
    switch (arg.type) {
      case ArgType.int:
        values.add(word().toSigned(32));
      case ArgType.uint:
        values.add(word());
      case ArgType.fixed:
        values.add(word().toSigned(32) / 256);
      case ArgType.string:
        values.add(string(arg));
      case ArgType.object:
        final id = word();
        if (id == 0 && !arg.nullable) {
          throw WireError('a null ${arg.name}');
        }
        values.add(id == 0 ? null : id);
      case ArgType.newId:
        if (arg.interface == null) {
          final interface = string(const Arg('interface', ArgType.string));
          final version = word();
          final id = word();
          values.add(UntypedNewId(interface ?? '', version, id));
        } else {
          final id = word();
          if (id == 0) {
            throw WireError('a new ${arg.interface} with id 0');
          }
          values.add(id);
        }
      case ArgType.array:
        values.add(Uint8List.fromList(bytes(word())));
      case ArgType.fd:
        if (fds.isEmpty) {
          throw WireError('${arg.name} with no file descriptor sent');
        }
        values.add(fds.removeAt(0));
    }
  }
  if (offset != body.length) {
    throw const WireError('a message longer than its arguments');
  }
  return values;
}

/// Encodes a message to [objectId] with [opcode].
///
/// [values] follow [signature]: ints for integers and object ids (null for
/// a null object), doubles for fixed-point numbers, strings, [Uint8List]s
/// for arrays and [Fd]s for descriptors, which go to [fds]
/// instead of the bytes.
Uint8List encodeMessage(
  int objectId,
  int opcode,
  List<Arg> signature,
  List<Object?> values,
  List<Fd> fds,
) {
  if (values.length != signature.length) {
    throw ArgumentError(
      '${signature.length} arguments expected, ${values.length} given',
    );
  }
  final body = BytesBuilder(copy: false);
  final word = ByteData(4);
  void add32(int value) {
    word.setUint32(0, value & 0xffffffff, Endian.host);
    body.add(Uint8List.fromList(word.buffer.asUint8List()));
  }

  void addBytes(List<int> bytes) {
    add32(bytes.length);
    body.add(bytes);
    final padding = (4 - bytes.length % 4) % 4;
    if (padding > 0) {
      body.add(Uint8List(padding));
    }
  }

  for (var index = 0; index < signature.length; index++) {
    final arg = signature[index];
    final value = values[index];
    switch (arg.type) {
      case ArgType.int || ArgType.uint:
        add32(value as int);
      case ArgType.fixed:
        add32(((value as num) * 256).round());
      case ArgType.string:
        if (value == null) {
          add32(0);
        } else {
          addBytes([...utf8.encode(value as String), 0]);
        }
      case ArgType.object || ArgType.newId:
        add32(value as int? ?? 0);
      case ArgType.array:
        addBytes(value as Uint8List);
      case ArgType.fd:
        fds.add(value as Fd);
    }
  }
  final size = headerSize + body.length;
  if (size > maxMessageSize) {
    throw ArgumentError('a message of $size bytes is too large');
  }
  final header = ByteData(headerSize)
    ..setUint32(0, objectId, Endian.host)
    ..setUint32(4, size << 16 | opcode, Endian.host);
  return (BytesBuilder(copy: false)
        ..add(header.buffer.asUint8List())
        ..add(body.takeBytes()))
      .takeBytes();
}
