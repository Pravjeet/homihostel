import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

/// Web: hands the bytes to the browser as a download, which lands in the
/// user's Downloads folder (or asks, depending on their browser settings).
Future<bool> saveDownload({
  required String fileName,
  required Uint8List bytes,
  required String extension,
}) async {
  final options = JSObject()..['type'] = _mimeFor(extension).toJS;
  final blob = (globalContext['Blob'] as JSFunction)
      .callAsConstructor<JSObject>(<JSAny>[bytes.toJS].toJS, options);
  final urlApi = globalContext['URL'] as JSObject;
  final url = urlApi.callMethod<JSString>('createObjectURL'.toJS, blob);

  final document = globalContext['document'] as JSObject;
  final body = document['body'] as JSObject;
  final link = document.callMethod<JSObject>('createElement'.toJS, 'a'.toJS)
    ..['href'] = url
    ..['download'] = fileName.toJS;
  body.callMethod<JSAny?>('appendChild'.toJS, link);
  link.callMethod<JSAny?>('click'.toJS);
  body.callMethod<JSAny?>('removeChild'.toJS, link);

  // Revoked a moment later: some browsers start the download asynchronously
  // and fail it if the URL is already gone.
  Future<void>.delayed(const Duration(seconds: 30), () {
    urlApi.callMethod<JSAny?>('revokeObjectURL'.toJS, url);
  });
  return true;
}

String _mimeFor(String extension) => switch (extension.toLowerCase()) {
  'csv' => 'text/csv;charset=utf-8',
  _ => 'application/octet-stream',
};
