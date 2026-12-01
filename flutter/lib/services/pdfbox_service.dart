import 'dart:ui' as ui;
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../convert/layout_model.dart';

class CompressResult {
  const CompressResult(this.bytes, this.images, this.replaced);
  final Uint8List bytes;
  final int images;
  final int replaced;
}

/// Compression presets: JPEG quality and the longest image side in pixels.
enum CompressLevel {
  light('Light', 'Best quality, small savings', 0.8, 2400),
  recommended('Recommended', 'Good quality, good savings', 0.6, 1600),
  strong('Strong', 'Smallest file, lower image quality', 0.4, 1000);

  const CompressLevel(this.label, this.description, this.quality, this.maxSide);
  final String label;
  final String description;
  final double quality;
  final int maxSide;
}

/// Calls PdfBox-Android (see PdfBoxChannel.kt) for encryption and image recompression.
class PdfBoxService {
  PdfBoxService._();

  static const _channel = MethodChannel('pdf_studio/pdfbox');

  static Future<String> _tempOut(String suffix) async {
    final dir = await getTemporaryDirectory();
    return p.join(dir.path, 'out_${DateTime.now().microsecondsSinceEpoch}_$suffix.pdf');
  }

  static Future<Uint8List> _readAndDelete(String path) async {
    final f = File(path);
    final bytes = await f.readAsBytes();
    try {
      await f.delete();
    } catch (_) {}
    return bytes;
  }

  static String _message(PlatformException e) => e.message ?? e.code;

  /// Encrypts with AES-256. [password] opens the input if it is already protected.
  static Future<Uint8List> protect({
    required String input,
    required String userPassword,
    String? ownerPassword,
    String? password,
    bool allowPrint = true,
    bool allowCopy = true,
    bool allowModify = true,
  }) async {
    final out = await _tempOut('protected');
    try {
      await _channel.invokeMethod<Map>('protect', {
        'input': input,
        'output': out,
        'userPassword': userPassword,
        'ownerPassword': ownerPassword,
        'password': password,
        'allowPrint': allowPrint,
        'allowCopy': allowCopy,
        'allowModify': allowModify,
      });
    } on PlatformException catch (e) {
      throw Exception(_message(e));
    }
    return _readAndDelete(out);
  }

  /// Draws transparent PNG overlays onto pages (vector content stays untouched).
  /// [stamps] maps 0-based page index -> PNG file path.
  static Future<Uint8List> stamp({required String input, required Map<int, String> stamps, String? password}) async {
    final out = await _tempOut('stamped');
    try {
      await _channel.invokeMethod<Map>('stamp', {
        'input': input,
        'output': out,
        'password': password,
        'stamps': [
          for (final e in stamps.entries) {'page': e.key, 'path': e.value},
        ],
      });
    } on PlatformException catch (e) {
      throw Exception(_message(e));
    }
    return _readAndDelete(out);
  }

  /// Crops pages. [boxes] maps 0-based page index -> rect as 0..1 of the page
  /// as displayed (left, top, right, bottom).
  static Future<Uint8List> crop({required String input, required Map<int, ui.Rect> boxes, String? password}) async {
    final out = await _tempOut('cropped');
    try {
      await _channel.invokeMethod<Map>('crop', {
        'input': input,
        'output': out,
        'password': password,
        'boxes': [
          for (final e in boxes.entries)
            {'page': e.key, 'l': e.value.left, 't': e.value.top, 'r': e.value.right, 'b': e.value.bottom},
        ],
      });
    } on PlatformException catch (e) {
      throw Exception(_message(e));
    }
    return _readAndDelete(out);
  }

  static Future<CompressResult> compress({
    required String input,
    required CompressLevel level,
    String? password,
  }) async {
    final out = await _tempOut('compressed');
    Map? r;
    try {
      r = await _channel.invokeMethod<Map>('compress', {
        'input': input,
        'output': out,
        'quality': level.quality,
        'maxSide': level.maxSide,
        'password': password,
      });
    } on PlatformException catch (e) {
      throw Exception(_message(e));
    }
    final bytes = await _readAndDelete(out);
    return CompressResult(bytes, (r?['images'] as int?) ?? 0, (r?['replaced'] as int?) ?? 0);
  }

  /// Text with positions/fonts, ruling lines and images of pages
  /// [from]..[to] (1-based), for the exact-layout Word/Excel converter.
  static Future<List<PPage>> layout({required String input, String? password, int? from, int? to}) async {
    Map? r;
    try {
      r = await _channel.invokeMethod<Map>('layout', {
        'input': input,
        'password': password,
        'from': from,
        'to': to,
      });
    } on PlatformException catch (e) {
      throw Exception(_message(e));
    }
    final pages = [for (final m in (r?['pages'] as List? ?? const [])) PPage.fromMap(m as Map)];
    final dir = r?['dir'] as String?;
    if (dir != null) {
      try {
        await Directory(dir).delete(recursive: true);
      } catch (_) {}
    }
    return pages;
  }

  /// Fields of a fillable (AcroForm) PDF; empty when it has none.
  static Future<List<FormFieldInfo>> formFields({required String input, String? password}) async {
    try {
      final r = await _channel.invokeMethod<List>('formFields', {'input': input, 'password': password});
      return [for (final m in r ?? const []) FormFieldInfo.fromMap(m as Map)];
    } on PlatformException catch (e) {
      throw Exception(_message(e));
    }
  }

  /// Writes [values] (field name -> value; "true"/"false" for check boxes).
  /// [flatten] turns the fields into normal page content.
  static Future<FillResult> fillForm({
    required String input,
    required Map<String, String> values,
    bool flatten = false,
    String? password,
  }) async {
    final out = await _tempOut('filled');
    Map? r;
    try {
      r = await _channel.invokeMethod<Map>('fillForm', {
        'input': input,
        'output': out,
        'values': values,
        'flatten': flatten,
        'password': password,
      });
    } on PlatformException catch (e) {
      throw Exception(_message(e));
    }
    final bytes = await _readAndDelete(out);
    return FillResult(bytes, [for (final n in (r?['failed'] as List? ?? const [])) '$n']);
  }
}

enum FormFieldType { text, check, radio, choice }

class FormFieldInfo {
  FormFieldInfo({
    required this.name,
    required this.label,
    required this.type,
    required this.value,
    this.options = const [],
    this.multiline = false,
    this.readOnly = false,
    this.page = 0,
    this.maxLen = -1,
  });

  final String name;
  final String label;
  final FormFieldType type;
  final String value;
  final List<String> options;
  final bool multiline;
  final bool readOnly;
  final int page; // 0-based
  final int maxLen;

  static FormFieldInfo fromMap(Map m) => FormFieldInfo(
        name: '${m['name']}',
        label: '${m['label'] ?? m['name']}',
        type: FormFieldType.values.firstWhere((t) => t.name == m['type'], orElse: () => FormFieldType.text),
        value: '${m['value'] ?? ''}',
        options: [for (final o in (m['options'] as List? ?? const [])) '$o'],
        multiline: m['multiline'] == true,
        readOnly: m['readOnly'] == true,
        page: (m['page'] as num?)?.toInt() ?? 0,
        maxLen: (m['maxLen'] as num?)?.toInt() ?? -1,
      );
}

class FillResult {
  const FillResult(this.bytes, this.failed);
  final Uint8List bytes;
  final List<String> failed;
}
