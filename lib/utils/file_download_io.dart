import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// Desktop and mobile: a native "Save as" dialog.
///
/// On Windows, macOS and Linux file_picker only hands back the chosen path,
/// so the bytes are written here. On Android and iOS it writes them itself.
Future<bool> saveDownload({
  required String fileName,
  required Uint8List bytes,
  required String extension,
}) async {
  final mobile = Platform.isAndroid || Platform.isIOS;
  final path = await FilePicker.platform.saveFile(
    dialogTitle: 'Save $fileName',
    fileName: fileName,
    type: FileType.custom,
    allowedExtensions: [extension],
    bytes: mobile ? bytes : null,
  );
  if (path == null) return false;
  if (!mobile) {
    final target = path.toLowerCase().endsWith('.$extension')
        ? path
        : '$path.$extension';
    await File(target).writeAsBytes(bytes, flush: true);
  }
  return true;
}
