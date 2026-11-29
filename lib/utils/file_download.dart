/// Saves a file the app made (an export) to the user's computer.
///
/// Web downloads it through the browser; desktop asks where to save it.
/// Returns false when the user cancelled.
library;

export 'file_download_io.dart'
    if (dart.library.js_interop) 'file_download_web.dart';
