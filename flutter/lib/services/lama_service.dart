import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The AI eraser: LaMa (large-mask inpainting, Apache-2.0), run on the phone
/// with ONNX Runtime. The model (about 37 MB, int4/int8 weights) is downloaded
/// once on first use and kept in the app's files; nothing is sent anywhere.
class LamaService {
  LamaService._();
  static final instance = LamaService._();

  static const _ch = MethodChannel('pdf_studio/lama');
  static const _name = 'lama_int4_int8_r4.onnx';
  static const sizeLabel = '37 MB';
  static const _sha256 = '4e3b78a253eb4abf21896811c928ffa91214b916e5d6ced24cecdd7999b4aaa1';
  static const _urls = [
    'https://huggingface.co/othytenk/lama-int4-int8/resolve/main/lama_int4_int8_r4.onnx',
  ];

  Future<File> _file() async {
    final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'models'));
    await dir.create(recursive: true);
    return File(p.join(dir.path, _name));
  }

  Future<bool> isReady() async {
    final f = await _file();
    return f.existsSync() && f.lengthSync() > 10 * 1024 * 1024;
  }

  /// Downloads the model. [progress] gets 0..1 (null while the size is unknown).
  Future<void> download(void Function(double? fraction, int got, int total) progress) async {
    final f = await _file();
    final part = File('${f.path}.part');
    Object? lastError;
    for (final url in _urls) {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 25);
      try {
        final req = await client.getUrl(Uri.parse(url));
        req.headers.set('User-Agent', 'CamStudio');
        final res = await req.close();
        if (res.statusCode != 200) throw Exception('Download failed (${res.statusCode})');
        final total = res.contentLength;
        final sink = part.openWrite();
        var got = 0;
        try {
          await for (final chunk in res) {
            sink.add(chunk);
            got += chunk.length;
            progress(total > 0 ? got / total : null, got, total);
          }
        } finally {
          await sink.close();
        }
        if (got < 10 * 1024 * 1024 || (total > 0 && got < total)) throw Exception('Download was cut off. Try again.');
        // only the exact model file is used
        final digest = await sha256.bind(part.openRead()).first;
        if (digest.toString() != _sha256) throw Exception('The downloaded model is damaged. Try again.');
        if (f.existsSync()) f.deleteSync();
        await part.rename(f.path);
        return;
      } on SocketException {
        lastError = Exception('No internet connection');
      } catch (e) {
        lastError = e;
      } finally {
        client.close(force: true);
      }
    }
    if (part.existsSync()) part.deleteSync();
    throw lastError ?? Exception('Download failed');
  }

  /// Frees the model's memory (about 200 MB while loaded).
  Future<void> release() async {
    try {
      await _ch.invokeMethod('release');
    } catch (_) {}
  }

  Future<void> delete() async {
    try {
      await _ch.invokeMethod('release');
    } catch (_) {}
    final f = await _file();
    if (f.existsSync()) f.deleteSync();
  }

  /// One 512 x 512 tile: [rgb] (3 bytes a pixel) and [mask] (1 = fill) in,
  /// the filled-in tile out.
  Future<Uint8List> run(Uint8List rgb, Uint8List mask) async {
    final f = await _file();
    try {
      final out = await _ch.invokeMethod<Uint8List>('inpaint', {'model': f.path, 'rgb': rgb, 'mask': mask});
      if (out == null) throw Exception('AI eraser gave no result');
      return out;
    } on PlatformException catch (e) {
      throw Exception(e.message ?? e.code);
    }
  }
}
