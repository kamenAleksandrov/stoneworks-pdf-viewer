import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:url_launcher/url_launcher.dart';

import '../storage.dart';

// Windows: "Open with" registration and single-instance behaviour.

// Local-only port used to hand files to the running window. Test runs
// (STONEWORKS_DATA_DIR) are separate windows unless given their own port.
final _testPort = int.tryParse(Platform.environment['STONEWORKS_PORT'] ?? '');
final _port = devDataDir == null ? 47823 : _testPort ?? 0;

/// Whether later launches hand their files to the running window.
final singleInstance = Platform.isWindows && _port != 0;
const _magic = 'PDFREADER-OPEN';

/// If the app is already running, hands it [files] (and brings it to the
/// front) and returns true: this process should then exit.
Future<bool> forwardToRunningInstance(List<String> files) async {
  if (!Platform.isWindows) return false;
  try {
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      _port,
      timeout: const Duration(milliseconds: 400),
    );
    _allowSetForegroundWindow(-1); // let the running instance take focus
    socket.write('$_magic\n${files.join('\n')}\n');
    await socket.flush();
    await socket.close();
    return true;
  } catch (_) {
    return false;
  }
}

/// Listens for files sent by later launches (double-click / "Open with").
Future<void> listenForOtherInstances(void Function(List<String> files) onFiles) async {
  if (!Platform.isWindows) return;
  try {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, _port);
    server.listen((socket) async {
      try {
        final text = await utf8.decoder.bind(socket).join();
        final lines = const LineSplitter().convert(text);
        if (lines.isEmpty || lines.first != _magic) return;
        _bringToFront();
        onFiles(lines.skip(1).where((l) => l.trim().isNotEmpty).toList());
      } catch (_) {
      } finally {
        socket.destroy();
      }
    });
  } catch (_) {
    // Port taken by something else: just run without single-instance support.
  }
}

const _progId = 'PdfReader.Document';
const _appName = 'Stoneworks PDF Viewer';
const _capabilitiesKey = r'Software\StoneworksPDFViewer\Capabilities';

/// Which icon Explorer shows on .pdf files while this app is their default.
enum PdfFileIcon {
  /// A plain PDF document icon (built into the exe).
  pdf,

  /// The icon another installed PDF app uses (e.g. Microsoft Edge).
  other,

  /// This app's own icon.
  app,
}

/// Registers the app for .pdf files under the current user (no admin
/// needed), so it appears in Explorer's "Open with" list and on its own page
/// in Settings → Default apps. Re-run on each start so the path stays correct
/// if the app is moved.
void registerFileAssociation({PdfFileIcon icon = PdfFileIcon.pdf}) {
  if (!Platform.isWindows) return;
  try {
    final exe = Platform.resolvedExecutable;
    final exeName = exe.split(r'\').last;
    final cmd = '"$exe" "%1"';
    final iconRef = switch (icon) {
      PdfFileIcon.app => '"$exe",0',
      PdfFileIcon.other => otherPdfAppIcon() ?? '"$exe",-102',
      PdfFileIcon.pdf => '"$exe",-102', // IDI_PDF_FILE_ICON in Runner.rc
    };
    _regSet('Software\\Classes\\$_progId', null, 'PDF Document');
    _regSet('Software\\Classes\\$_progId', 'FriendlyTypeName', 'PDF Document');
    _regSet('Software\\Classes\\$_progId\\DefaultIcon', null, iconRef);
    _regSet('Software\\Classes\\$_progId\\shell\\open\\command', null, cmd);
    _regSet('Software\\Classes\\.pdf\\OpenWithProgids', _progId, '');
    _regSet('Software\\Classes\\Applications\\$exeName', 'FriendlyAppName', _appName);
    _regSet('Software\\Classes\\Applications\\$exeName\\DefaultIcon', null, iconRef);
    _regSet('Software\\Classes\\Applications\\$exeName\\shell\\open\\command', null, cmd);
    _regSet('Software\\Classes\\Applications\\$exeName\\SupportedTypes', '.pdf', '');
    // Lets Settings → Default apps list the app and open straight to its page.
    _regSet(_capabilitiesKey, 'ApplicationName', _appName);
    _regSet(_capabilitiesKey, 'ApplicationDescription', 'Read PDFs with dark mode, tabs and a library.');
    _regSet('$_capabilitiesKey\\FileAssociations', '.pdf', _progId);
    _regSet(r'Software\RegisteredApplications', _appName, _capabilitiesKey);
    // Entry left by builds from before the rename.
    if (exeName.toLowerCase() != 'pdf_reader.exe') {
      _regDeleteTree('Software\\Classes\\Applications\\pdf_reader.exe');
    }
    // SHCNE_ASSOCCHANGED: tell Explorer to refresh its associations (and icons).
    _shChangeNotify(0x08000000, 0, nullptr, nullptr);
  } catch (_) {}
}

/// True if Windows opens .pdf files with this app.
bool isDefaultPdfApp() {
  if (!Platform.isWindows) return false;
  try {
    const base = r'Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\.pdf';
    // Newer Windows 11 builds keep the choice in UserChoiceLatest.
    final choice =
        _regGet(_hkeyCurrentUser, '$base\\UserChoiceLatest\\ProgId', 'ProgId') ??
        _regGet(_hkeyCurrentUser, '$base\\UserChoice', 'ProgId');
    if (choice == null) return false;
    final exeName = Platform.resolvedExecutable.split(r'\').last.toLowerCase();
    final c = choice.toLowerCase();
    return c == _progId.toLowerCase() || c == 'applications\\$exeName';
  } catch (_) {
    return false;
  }
}

/// Opens this app's page in Settings → Default apps, where the user can make
/// it the default for PDFs. (Windows does not let apps set this themselves.)
Future<void> openDefaultAppSettings() async {
  final uri = Uri.parse('ms-settings:defaultapps?registeredAppUser=${Uri.encodeComponent(_appName)}');
  if (!await launchUrl(uri)) await launchUrl(Uri.parse('ms-settings:defaultapps'));
}

/// DefaultIcon of another installed PDF app (Microsoft Edge preferred), or
/// null if there is none.
String? otherPdfAppIcon() {
  if (!Platform.isWindows) return null;
  try {
    final ids = <String>{'MSEdgePDF', ..._regValueNames(_hkeyClassesRoot, r'.pdf\OpenWithProgids')};
    for (final id in ids) {
      if (id.isEmpty || id == _progId) continue;
      final icon = _regGet(_hkeyClassesRoot, '$id\\DefaultIcon', null);
      if (icon != null && icon.trim().isNotEmpty) return icon;
    }
  } catch (_) {}
  return null;
}

/// Friendly name of the app [otherPdfAppIcon] borrows from.
String otherPdfAppName() {
  final icon = otherPdfAppIcon()?.toLowerCase() ?? '';
  if (icon.contains('msedge')) return 'Microsoft Edge';
  if (icon.contains('acro')) return 'Adobe Acrobat';
  if (icon.contains('chrome')) return 'Google Chrome';
  if (icon.contains('foxit')) return 'Foxit';
  return 'your other PDF app';
}

// ---- Win32 via FFI ----------------------------------------------------------

final _user32 = DynamicLibrary.open('user32.dll');
final _advapi32 = DynamicLibrary.open('advapi32.dll');
final _shell32 = DynamicLibrary.open('shell32.dll');

final _allowSetForegroundWindow = _user32.lookupFunction<Int32 Function(Uint32), int Function(int)>(
  'AllowSetForegroundWindow',
);
final _findWindowEx = _user32
    .lookupFunction<
      IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
      int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
    >('FindWindowExW');
final _getWindowThreadProcessId = _user32
    .lookupFunction<Uint32 Function(IntPtr, Pointer<Uint32>), int Function(int, Pointer<Uint32>)>(
      'GetWindowThreadProcessId',
    );
final _setWindowPos = _user32
    .lookupFunction<
      Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
      int Function(int, int, int, int, int, int, int)
    >('SetWindowPos');
final _showWindow = _user32.lookupFunction<Int32 Function(IntPtr, Int32), int Function(int, int)>('ShowWindow');
final _isIconic = _user32.lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsIconic');
final _setForegroundWindow = _user32.lookupFunction<Int32 Function(IntPtr), int Function(int)>('SetForegroundWindow');

final _regSetKeyValue = _advapi32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Utf16>, Pointer<Utf16>, Uint32, Pointer<Void>, Uint32),
      int Function(int, Pointer<Utf16>, Pointer<Utf16>, int, Pointer<Void>, int)
    >('RegSetKeyValueW');

final _regDeleteTreeW = _advapi32
    .lookupFunction<Int32 Function(IntPtr, Pointer<Utf16>), int Function(int, Pointer<Utf16>)>('RegDeleteTreeW');

void _regDeleteTree(String subKey) =>
    using((arena) => _regDeleteTreeW(_hkeyCurrentUser, subKey.toNativeUtf16(allocator: arena)));

final _shChangeNotify = _shell32
    .lookupFunction<
      Void Function(Int32, Uint32, Pointer<Void>, Pointer<Void>),
      void Function(int, int, Pointer<Void>, Pointer<Void>)
    >('SHChangeNotify');

const _hkeyCurrentUser = -0x7FFFFFFF; // (HKEY)(LONG)0x80000001, sign-extended
const _hkeyClassesRoot = -0x80000000; // (HKEY)(LONG)0x80000000

final _regGetValue = _advapi32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Utf16>, Pointer<Utf16>, Uint32, Pointer<Uint32>, Pointer<Void>, Pointer<Uint32>),
      int Function(int, Pointer<Utf16>, Pointer<Utf16>, int, Pointer<Uint32>, Pointer<Void>, Pointer<Uint32>)
    >('RegGetValueW');
final _regOpenKeyEx = _advapi32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Utf16>, Uint32, Uint32, Pointer<IntPtr>),
      int Function(int, Pointer<Utf16>, int, int, Pointer<IntPtr>)
    >('RegOpenKeyExW');
final _regEnumValue = _advapi32
    .lookupFunction<
      Int32 Function(IntPtr, Uint32, Pointer<Utf16>, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>, Pointer<Void>, Pointer<Uint32>),
      int Function(int, int, Pointer<Utf16>, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>, Pointer<Void>, Pointer<Uint32>)
    >('RegEnumValueW');
final _regCloseKey = _advapi32.lookupFunction<Int32 Function(IntPtr), int Function(int)>('RegCloseKey');

/// Reads a string value (REG_SZ, or REG_EXPAND_SZ expanded); null if absent.
String? _regGet(int root, String subKey, String? name) => using((arena) {
  const rrfRtRegSz = 0x2;
  final size = arena<Uint32>()..value = 2048;
  final buf = arena<Uint16>(1024);
  final r = _regGetValue(
    root,
    subKey.toNativeUtf16(allocator: arena),
    name == null ? nullptr : name.toNativeUtf16(allocator: arena),
    rrfRtRegSz,
    nullptr,
    buf.cast(),
    size,
  );
  return r == 0 ? buf.cast<Utf16>().toDartString() : null;
});

/// Names of the values in a key (empty if the key is absent).
List<String> _regValueNames(int root, String subKey) => using((arena) {
  const keyRead = 0x20019;
  final hkey = arena<IntPtr>();
  if (_regOpenKeyEx(root, subKey.toNativeUtf16(allocator: arena), 0, keyRead, hkey) != 0) return <String>[];
  final out = <String>[];
  try {
    final name = arena<Uint16>(512);
    final len = arena<Uint32>();
    for (var i = 0; i < 256; i++) {
      len.value = 512;
      if (_regEnumValue(hkey.value, i, name.cast(), len, nullptr, nullptr, nullptr, nullptr) != 0) break;
      out.add(name.cast<Utf16>().toDartString(length: len.value));
    }
  } finally {
    _regCloseKey(hkey.value);
  }
  return out;
});
const _regSz = 1;

void _regSet(String subKey, String? name, String value) {
  using((arena) {
    final data = value.toNativeUtf16(allocator: arena);
    _regSetKeyValue(
      _hkeyCurrentUser,
      subKey.toNativeUtf16(allocator: arena),
      name == null ? nullptr : name.toNativeUtf16(allocator: arena),
      _regSz,
      data.cast(),
      (value.length + 1) * 2,
    );
  });
}

/// This process's window. (Searching by title alone can find the hidden
/// window of the launch that is handing us its files.)
int _ownWindow() => using((arena) {
  final cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16(allocator: arena);
  final owner = arena<Uint32>();
  var hwnd = 0;
  while ((hwnd = _findWindowEx(0, hwnd, cls, nullptr)) != 0) {
    _getWindowThreadProcessId(hwnd, owner);
    if (owner.value == pid) return hwnd;
  }
  return 0;
});

void _bringToFront() {
  final hwnd = _ownWindow();
  if (hwnd == 0) return;
  if (_isIconic(hwnd) != 0) _showWindow(hwnd, 9); // SW_RESTORE
  if (_setForegroundWindow(hwnd) != 0) return;
  // Windows refused to move the focus: at least put the window on top
  // (topmost and back; SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE).
  _setWindowPos(hwnd, -1, 0, 0, 0, 0, 0x13);
  _setWindowPos(hwnd, -2, 0, 0, 0, 0, 0x13);
}
