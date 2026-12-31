import 'dart:typed_data';

import 'fd.dart';
import 'protocol/wayland.g.dart';
import 'resource.dart';

/// Shared-memory buffers: offers `wl_shm`, keeps each client's pools, and
/// checks every buffer fits inside its pool before anyone reads it.
final class Shm {
  /// Offers `wl_shm` on [server] with [formats], which must include the two
  /// every compositor supports, `argb8888` and `xrgb8888`.
  Shm(
    WaylandServer server, {
    this.formats = const [WlShmFormat.argb8888, WlShmFormat.xrgb8888],
  }) {
    _global = server.addGlobal(WlShm.iface, 2, (resource) {
      final shm = resource as WlShm..handler = _ShmHandler(this);
      formats.forEach(shm.sendFormat);
    });
  }

  /// The pixel formats offered, as `wl_shm.format` values.
  final List<int> formats;

  late final Global _global;

  /// The `wl_shm` global.
  Global get global => _global;

  /// The buffer behind [buffer], if it's a shared-memory buffer.
  static ShmBuffer? of(WlBuffer buffer) => _buffers[buffer];

  static final _buffers = Expando<ShmBuffer>('ShmBuffer');
}

/// A client's shared-memory pool: one file, mapped by the client, that its
/// buffers are cut from.
final class ShmPool {
  ShmPool._(this._fd, this._size);

  final Fd _fd;
  int _size;
  int _users = 1;

  final _onClose = <void Function()>[];

  /// The pool's size in bytes.
  int get size => _size;

  /// The pool's shared memory, for native code that reads it without a copy
  /// through Dart: see [Fd.number]. The pool owns it and closes it.
  ///
  /// The client can make the file shorter at any time, whatever [size] says,
  /// so read it as a file: touching a mapping past its end is a `SIGBUS`.
  Fd get fd => _fd;

  /// Runs [callback] once the pool and all its buffers are gone, just before
  /// [fd] is closed.
  void onClose(void Function() callback) => _onClose.add(callback);

  void _release() {
    _users--;
    if (_users == 0) {
      for (final callback in _onClose) {
        callback();
      }
      _fd.close();
    }
  }

  /// Reads [length] bytes at [offset] into [into] at [start].
  void _read(int offset, Uint8List into, int start, int length) {
    _fd.file.setPositionSync(offset);
    var done = 0;
    while (done < length) {
      final read = _fd.file.readIntoSync(into, start + done, start + length);
      if (read == 0) {
        // The file is shorter than the pool claimed; the rest stays blank.
        return;
      }
      done += read;
    }
  }
}

/// One shared-memory buffer: where it sits in its pool, and its pixels.
final class ShmBuffer {
  ShmBuffer._(
    this._pool,
    this.offset,
    this.width,
    this.height,
    this.stride,
    this.format,
  );

  final ShmPool _pool;

  /// The pool the buffer is cut from.
  ShmPool get pool => _pool;

  /// Where the buffer starts in its pool.
  final int offset;

  /// The buffer's width in pixels.
  final int width;

  /// The buffer's height in pixels.
  final int height;

  /// Bytes from one row to the next.
  final int stride;

  /// The pixel format, a `wl_shm.format` value.
  final int format;

  /// Copies the buffer's pixels: rows [top] to [top] + [rows] (all of them
  /// by default), each [width] × 4 bytes, packed without the stride's
  /// padding.
  Uint8List read({int top = 0, int? rows}) {
    final count = rows ?? height - top;
    if (top < 0 || count < 0 || top + count > height) {
      throw RangeError('rows $top to ${top + count} of $height');
    }
    final row = width * 4;
    final pixels = Uint8List(row * count);
    if (stride == row) {
      _pool._read(offset + top * stride, pixels, 0, row * count);
    } else {
      for (var y = 0; y < count; y++) {
        _pool._read(offset + (top + y) * stride, pixels, y * row, row);
      }
    }
    return pixels;
  }
}

class _ShmHandler extends WlShmHandler {
  _ShmHandler(this.shm);
  final Shm shm;

  @override
  void createPool(WlShm resource, WlShmPool id, Fd fd, int size) {
    if (size <= 0) {
      fd.close();
      resource.postError(WlShmError.invalidStride, 'a pool of $size bytes');
      return;
    }
    final pool = ShmPool._(fd, size);
    id
      ..handler = _PoolHandler(shm, pool)
      ..onDestroy(pool._release);
  }
}

class _PoolHandler extends WlShmPoolHandler {
  _PoolHandler(this.shm, this.pool);
  final Shm shm;
  final ShmPool pool;

  @override
  void createBuffer(
    WlShmPool resource,
    WlBuffer id,
    int offset,
    int width,
    int height,
    int stride,
    int format,
  ) {
    if (!shm.formats.contains(format)) {
      resource.postError(WlShmError.invalidFormat, 'format $format');
      return;
    }
    if (offset < 0 ||
        width <= 0 ||
        height <= 0 ||
        stride < width * 4 ||
        offset + stride * (height - 1) + width * 4 > pool.size) {
      resource.postError(
        WlShmError.invalidStride,
        'a ${width}x$height buffer, stride $stride at $offset, '
        'in a pool of ${pool.size} bytes',
      );
      return;
    }
    pool._users++;
    Shm._buffers[id] = ShmBuffer._(pool, offset, width, height, stride, format);
    id
      ..handler = _BufferHandler()
      ..onDestroy(pool._release);
  }

  @override
  void resize(WlShmPool resource, int size) {
    if (size < pool.size) {
      resource.postError(
        WlShmError.invalidStride,
        'a pool can only grow, not shrink to $size bytes',
      );
      return;
    }
    pool._size = size;
  }
}

class _BufferHandler extends WlBufferHandler {}
