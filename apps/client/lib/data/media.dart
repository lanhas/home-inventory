part of 'store.dart';

const _maxMediaSize = 20 * 1024 * 1024;
final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

void _checkSize(int length) {
  if (length == 0) throw const FormatException('照片文件为空');
  if (length > _maxMediaSize) throw const FormatException('照片不能超过 20 MiB');
}

/// Inspect the actual bytes. Managed files have no extension and the picker
/// may provide one that differs from the original camera format.
String imageContentType(List<int> bytes) {
  final n = bytes.length;
  _checkSize(n);
  final data = ByteData.sublistView(
    bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
  );
  bool at(int offset, String text) {
    if (offset < 0 || offset + text.length > n) return false;
    for (var i = 0; i < text.length; i++) {
      if (bytes[offset + i] != text.codeUnitAt(i)) return false;
    }
    return true;
  }

  if (n >= 20 &&
      at(0, '\xff\xd8\xff') &&
      at(n - 2, '\xff\xd9') &&
      _hasJpegFrame(data)) {
    return 'image/jpeg';
  }
  if (n >= 45 &&
      at(0, '\x89PNG\r\n\x1a\n') &&
      data.getUint32(8) == 13 &&
      at(12, 'IHDR') &&
      data.getUint32(16) > 0 &&
      data.getUint32(20) > 0 &&
      data.getUint32(n - 12) == 0 &&
      at(n - 8, 'IEND\xae\x42\x60\x82')) {
    return 'image/png';
  }
  if (n >= 20 &&
      at(0, 'RIFF') &&
      at(8, 'WEBP') &&
      data.getUint32(4, Endian.little) == n - 8) {
    final chunk = data.getUint32(16, Endian.little);
    if (chunk + chunk % 2 <= n - 20 &&
        ((at(12, 'VP8 ') && chunk >= 10 && at(23, '\x9d\x01\x2a')) ||
            (at(12, 'VP8L') && chunk >= 5 && at(20, '\x2f')) ||
            (at(12, 'VP8X') && chunk == 10 && n > 30))) {
      return 'image/webp';
    }
  }
  if (at(4, 'ftyp') && _isHeic(data)) return 'image/heic';
  throw const FormatException('无法辨认照片，请选择完整的 JPEG、PNG 或 WebP 文件');
}

// An ISO BMFF file can also contain a video or AVIF. Check the HEIC brands
// and top-level boxes before handing an iPhone photo to the native decoder.
bool _isHeic(ByteData data) {
  final bytes = Uint8List.sublistView(data);
  final n = bytes.length;
  String code(int at) => String.fromCharCodes(bytes, at, at + 4);
  const brands = {
    'heic',
    'heix',
    'hevc',
    'hevx',
    'heim',
    'heis',
    'hevm',
    'hevs',
  };
  var meta = false;
  var media = false;
  var offset = 0;
  for (var count = 0; offset < n; count++) {
    if (count >= 4096 || n - offset < 8) return false;
    final kind = code(offset + 4);
    var size = data.getUint32(offset);
    final header = size == 1 ? 16 : 8;
    if (n - offset < header) return false;
    if (size == 0) {
      size = n - offset;
    } else if (size == 1) {
      size = data.getUint64(offset + 8);
    }
    if (size < header || size > n - offset) return false;
    final body = size - header;
    if (offset == 0) {
      if (body < 8 || body > 4096 || body % 4 != 0) return false;
      var heic = false;
      for (var i = header; i < size; i += 4) {
        if (i != header + 4 && brands.contains(code(i))) heic = true;
      }
      if (!heic) return false;
    }
    if (kind == 'meta') meta = body > 4;
    if (kind == 'mdat') media = body > 0;
    offset += size;
  }
  return meta && media;
}

// Skip APP/EXIF and table segments until the first baseline or progressive
// frame header. No decompression is needed to reject a truncated header.
bool _hasJpegFrame(ByteData data) {
  var offset = 2;
  final n = data.lengthInBytes;
  while (offset + 4 < n && data.getUint8(offset) == 0xff) {
    while (offset < n && data.getUint8(offset) == 0xff) {
      offset++;
    }
    if (offset + 3 >= n) return false;
    final marker = data.getUint8(offset++);
    final size = data.getUint16(offset);
    if (size < 2 || offset + size > n - 2) return false;
    if (marker >= 0xc0 && marker <= 0xc2) {
      return size >= 11 &&
          data.getUint16(offset + 3) > 0 &&
          data.getUint16(offset + 5) > 0;
    }
    offset += size;
  }
  return false;
}

class _Media {
  const _Media(this.directory);

  final Directory directory;

  String path(String hash) {
    if (!_sha256Hex.hasMatch(hash)) throw const FormatException('照片摘要格式不正确');
    return p.join(directory.path, hash);
  }

  Future<String> importFile(String source) async {
    final file = File(source);
    _checkSize(await file.length());
    final bytes = await file.readAsBytes();
    if (imageContentType(bytes) == 'image/heic') {
      throw const FormatException('请先将 HEIC 照片转为 JPEG，方便在电脑上查看');
    }
    return _store(bytes);
  }

  Future<void> save(String hash, List<int> bytes) async {
    path(hash);
    imageContentType(bytes);
    await _store(Uint8List.fromList(bytes), expected: hash);
  }

  // Always finish the file before committing an item that references it.
  // A crash may leave an unreferenced file, never a half-written cover.
  Future<String> _store(Uint8List bytes, {String? expected}) async {
    final hash = await _digest(bytes);
    if (expected != null && expected != hash) {
      throw const FormatException('照片校验失败，请重新同步');
    }
    final target = File(path(hash));
    if (await target.exists() &&
        await target.length() == bytes.length &&
        await _digest(await target.readAsBytes()) == hash) {
      return hash;
    }
    final temporaryId = const Uuid().v4();
    final part = File(p.join(directory.path, '$temporaryId.tmp'));
    try {
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(target.path);
    } finally {
      if (await part.exists()) await part.delete();
    }
    return hash;
  }
}

// A camera photo can take significant time to hash on the UI isolate.
Future<String> _digest(Uint8List bytes) async {
  if (bytes.length < 256 * 1024) return sha256.convert(bytes).toString();
  return Isolate.run(() => sha256.convert(bytes).toString());
}
