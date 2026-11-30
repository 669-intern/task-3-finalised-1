// Single-file Flutter Web extractor (Dart JS interop).
// Replaces the conditional export, Web implementation and unsupported-native stub.
// Requires the existing web/smart_import assets; native Flutter builds are not supported.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'smart_import_service.dart';

@JS('document')
external _Document get _document;
@JS('smartImportAssetVersion')
external JSString? get _assetVersion;
@JS('smartImportScan')
external JSPromise<JSString> _scan(JSUint8Array bytes, JSString name,
    JSString mime, JSString registry, JSString mode, JSString recordType);

@JS('smartImportVisualPage')
external JSPromise<JSString> _visualPage(JSUint8Array bytes, JSString mime, JSNumber page, JSString hash);
@JS('smartImportVisualCrop')
external JSPromise<JSString> _visualCrop(JSString page, JSString boxes);

extension type _Document(JSObject _) implements JSObject {
  external _Script createElement(String name);
  external _Head get head;
  external String get baseURI;
}
extension type _Head(JSObject _) implements JSObject {
  external JSObject appendChild(JSObject child);
}
extension type _Script(JSObject _) implements JSObject {
  external set type(String value);
  external set src(String value);
  external set onload(JSFunction? value);
  external set onerror(JSFunction? value);
  external void remove();
}

class SmartImportExtractor {
  static const bool supported = true;
  static Future<void>? _loading;
  static bool _forceReload = false;

  static const _expectedVersion = '3f6-excel-1';
  static String get engineVersion => _expectedVersion;

  static Future<void> _load() async {
    final complete = Completer<void>();
    final script = _document.createElement('script');
    final source = Uri.parse(_document.baseURI)
        .resolve('smart_import/extractor.js?v=$_expectedVersion');
    // A single classic script avoids strict ES-module MIME checks for the
    // local entry modules in development servers. PDF.js remains a module.
    script.type = 'text/javascript';
    script.src = source.toString();
    script.onload = ((JSAny? _) {
      if (complete.isCompleted) return;
      if (_assetVersion?.toDart == _expectedVersion) {
        complete.complete();
      } else {
        complete.completeError(const SmartImportException(
          'Smart Import scanner is missing or outdated. '
          'Run node tools/build_smart_import.mjs and node tools/repair_smart_import_assets.mjs, '
          'then restart Flutter and refresh Chrome.'));
      }
    }).toJS;
    script.onerror = ((JSAny? _) {
      if (!complete.isCompleted) {
        complete.completeError(SmartImportException(
          'Could not load ${source.path}. Check Chrome Network for its HTTP '
          'status and Content-Type. Install the new web/smart_import/extractor.js '
          'and restart Flutter.'));
      }
    }).toJS;
    _document.head.appendChild(script);
    try {
      await complete.future.timeout(const Duration(seconds: 30), onTimeout: () {
        throw const SmartImportException('Smart Import browser loader timed out. '
            'Check Chrome Network and retry.');
      });
    } catch (_) {
      script.remove();
      rethrow;
    } finally {
      script.onload = null;
      script.onerror = null;
    }
  }

  static Future<void> _ready() async {
    // Share one in-flight load; do not insert duplicate script elements while
    // the first load is still pending. Release the shared future after completion.
    if (!_forceReload && _assetVersion?.toDart == _expectedVersion) return;
    final pending = _loading ??= _load();
    try {
      await pending;
      if (_assetVersion?.toDart != _expectedVersion) {
        throw const SmartImportException('Wrong scanner version. Close the Chrome window and fully restart Flutter.');
      }
      _forceReload = false;
    } finally {
      if (identical(_loading, pending)) _loading = null;
    }
  }

  static ImportJson _decodeVisual(JSString response) {
    final envelope = SmartImportService.object(jsonDecode(response.toDart));
    if (envelope['ok'] != true) throw SmartImportException(envelope['error']?.toString() ?? 'Visual preparation failed.');
    return SmartImportService.object(envelope['result']);
  }
  static Future<ImportJson> renderVisualPage({required Uint8List bytes, required String mimeType,
    required int page, required String sha256}) async {
    await _ready();
    return _decodeVisual(await _visualPage(bytes.toJS, mimeType.toJS, page.toJS, sha256.toJS).toDart);
  }
  static Future<ImportJson> cropVisualPage(ImportJson page, List<List<double>> boxes) async {
    await _ready();
    return _decodeVisual(await _visualCrop(jsonEncode(page).toJS, jsonEncode(boxes).toJS).toDart);
  }

  static Future<ImportJson> scan({required Uint8List bytes, required String fileName,
    required String mimeType, required ImportJson registry, required String mode,
    String? recordType}) async {
    await _ready();
    final response = await _scan(bytes.toJS, fileName.toJS, mimeType.toJS,
      jsonEncode(registry).toJS, mode.toJS, (recordType ?? '').toJS).toDart;
    final envelope = SmartImportService.object(jsonDecode(response.toDart));
    if (envelope['ok'] != true) {
      throw SmartImportException(envelope['error']?.toString() ?? 'Document scanning failed.');
    }
    final result = SmartImportService.object(envelope['result']);
    if (result['engine_version'] != _expectedVersion) {
      _forceReload = true;
      throw const SmartImportException('The browser returned an outdated scan result. Replace extractor.js and fully restart Flutter.');
    }
    return result;
  }
}
