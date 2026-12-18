import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:wayland_server/wayland_server.dart';

void main() {
  const signature = [
    Arg('i', ArgType.int),
    Arg('u', ArgType.uint),
    Arg('f', ArgType.fixed),
    Arg('s', ArgType.string),
    Arg('n', ArgType.string, nullable: true),
    Arg('o', ArgType.object, nullable: true),
    Arg('id', ArgType.newId, interface: 'wl_surface'),
    Arg('a', ArgType.array),
  ];

  test('arguments survive a round trip', () {
    final bytes = encodeMessage(7, 3, signature, [
      -5,
      0xfffffffe,
      -1.5,
      'héllo',
      null,
      null,
      12,
      Uint8List.fromList([1, 2, 3]),
    ], []);
    final [message] = MessageFramer().add(bytes);
    expect(message.objectId, 7);
    expect(message.opcode, 3);
    expect(decodeArgs(signature, message.body, []), [
      -5,
      0xfffffffe,
      -1.5,
      'héllo',
      null,
      null,
      12,
      [1, 2, 3],
    ]);
  });

  test('strings and arrays are padded to whole words', () {
    final bytes = encodeMessage(
      1,
      0,
      const [Arg('s', ArgType.string)],
      ['abc'],
      [],
    );
    // Header, length, then "abc\0" in exactly one word.
    expect(bytes.length, 8 + 4 + 4);
    final longer = encodeMessage(
      1,
      0,
      const [Arg('s', ArgType.string)],
      ['abcd'],
      [],
    );
    expect(longer.length, 8 + 4 + 8);
  });

  test('a bind carries its interface, version and id', () {
    const bind = [Arg('name', ArgType.uint), Arg('id', ArgType.newId)];
    final body = encodeMessage(
      2,
      0,
      const [
        Arg('name', ArgType.uint),
        Arg('interface', ArgType.string),
        Arg('version', ArgType.uint),
        Arg('id', ArgType.newId, interface: 'x'),
      ],
      [4, 'wl_compositor', 6, 3],
      [],
    );
    final [message] = MessageFramer().add(body);
    final [name, id as UntypedNewId] = decodeArgs(bind, message.body, []);
    expect(name, 4);
    expect((id.interface, id.version, id.id), ('wl_compositor', 6, 3));
  });

  test('messages split across reads are held until whole', () {
    final first = encodeMessage(
      1,
      0,
      const [Arg('s', ArgType.string)],
      ['one'],
      [],
    );
    final second = encodeMessage(2, 1, const [Arg('i', ArgType.int)], [9], []);
    final stream = Uint8List.fromList([...first, ...second]);
    final framer = MessageFramer();
    final got = <int>[];
    for (var i = 0; i < stream.length; i += 3) {
      final end = i + 3 > stream.length ? stream.length : i + 3;
      got.addAll(
        framer
            .add(Uint8List.sublistView(stream, i, end))
            .map((m) => m.objectId),
      );
    }
    expect(got, [1, 2]);
  });

  test('descriptors are taken in order, beside the bytes', () {
    final dir = Directory.systemTemp.createTempSync('wayland_wire');
    addTearDown(() => dir.deleteSync(recursive: true));
    Fd open(String name) =>
        Fd((File('${dir.path}/$name')..writeAsStringSync(name)).openSync());
    final a = open('a');
    final b = open('b');
    addTearDown(a.close);
    addTearDown(b.close);
    const fds = [
      Arg('x', ArgType.fd),
      Arg('n', ArgType.int),
      Arg('y', ArgType.fd),
    ];
    final sent = <Fd>[];
    final bytes = encodeMessage(1, 0, fds, [a, 5, b], sent);
    expect(sent, [a, b]);
    expect(bytes.length, 8 + 4);
    final [message] = MessageFramer().add(bytes);
    final queue = [...sent];
    expect(decodeArgs(fds, message.body, queue), [a, 5, b]);
    expect(queue, isEmpty);
  });

  group('malformed input is refused', () {
    Uint8List header(int size) =>
        (ByteData(8)
              ..setUint32(0, 1, Endian.host)
              ..setUint32(4, size << 16, Endian.host))
            .buffer
            .asUint8List();

    test('a size smaller than a header', () {
      expect(() => MessageFramer().add(header(4)), throwsA(isA<WireError>()));
    });

    test('a size that is not whole words', () {
      expect(() => MessageFramer().add(header(10)), throwsA(isA<WireError>()));
    });

    test('a size over the limit', () {
      expect(
        () => MessageFramer().add(header(maxMessageSize + 4)),
        throwsA(isA<WireError>()),
      );
    });

    test('a string running past the message', () {
      final body = (ByteData(
        4,
      )..setUint32(0, 100, Endian.host)).buffer.asUint8List();
      expect(
        () => decodeArgs(const [Arg('s', ArgType.string)], body, []),
        throwsA(isA<WireError>()),
      );
    });

    test('a string without its zero', () {
      final body = Uint8List.fromList([
        ...(ByteData(4)..setUint32(0, 4, Endian.host)).buffer.asUint8List(),
        ...'abcd'.codeUnits,
      ]);
      expect(
        () => decodeArgs(const [Arg('s', ArgType.string)], body, []),
        throwsA(isA<WireError>()),
      );
    });

    test('a null where none is allowed', () {
      expect(
        () => decodeArgs(const [Arg('o', ArgType.object)], Uint8List(4), []),
        throwsA(isA<WireError>()),
      );
    });

    test('a descriptor that never came', () {
      expect(
        () => decodeArgs(const [Arg('fd', ArgType.fd)], Uint8List(0), []),
        throwsA(isA<WireError>()),
      );
    });

    test('bytes left over after the arguments', () {
      expect(
        () => decodeArgs(const [Arg('i', ArgType.int)], Uint8List(8), []),
        throwsA(isA<WireError>()),
      );
    });
  });
}
