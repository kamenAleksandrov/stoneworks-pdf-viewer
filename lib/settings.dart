import 'package:flutter/material.dart';

import 'storage.dart';

enum ReadingTheme { light, sepia, dark, amoled, stoneworks, custom, custom2 }

extension ReadingThemeInfo on ReadingTheme {
  String get label => switch (this) {
    ReadingTheme.light => 'Light',
    ReadingTheme.sepia => 'Sepia',
    ReadingTheme.dark => 'Dark',
    ReadingTheme.amoled => 'AMOLED',
    ReadingTheme.stoneworks => 'Stoneworks',
    ReadingTheme.custom => 'Custom',
    ReadingTheme.custom2 => 'Custom 2',
  };
}

class SettingsStore extends ChangeNotifier with WidgetsBindingObserver {
  /// Theme used when not following the device.
  ReadingTheme theme = ReadingTheme.stoneworks;

  /// Follow the device's light/dark mode, using [lightTheme] / [darkTheme].
  bool followSystem = false;
  ReadingTheme lightTheme = ReadingTheme.light;
  ReadingTheme darkTheme = ReadingTheme.stoneworks;

  Color customBg = const Color(0xFF2A2520);
  Color customFg = const Color(0xFFE8DFCF);
  Color custom2Bg = const Color(0xFFFAF6EE);
  Color custom2Fg = const Color(0xFF2B2B2B);
  bool keepImageColors = true;
  bool autoCrop = false;
  bool fitPage = false;
  bool showProgressBar = true;
  bool libraryGrid = true;

  /// Copy added PDFs into the app's own storage instead of only linking to
  /// them (off: the library never copies files).
  bool keepCopies = false;

  /// Read new books' text in the background so searching inside all books
  /// is instant.
  bool prepareSearch = false;

  /// Last version of the first-start setup questions the user has seen.
  int setupVersion = 0;

  /// Books per row in the library grid; 0 = as many as fit.
  int libraryColumns = 0;

  /// Order of the library's filter chips (built-in ids start with ':', the
  /// rest are collection ids). Missing entries are filled in by the library.
  List<String> filterOrder = [];

  /// Library being shown: a library id, or ':all' for all of them.
  String currentLibrary = '';

  /// Windows: icon Explorer shows on .pdf files ('pdf', 'other' or 'app').
  String pdfFileIcon = 'pdf';
  String sort = 'recent';
  List<String> watchedFolders = [];

  /// Book ids of tabs open when the app was last used, and the active one.
  List<String> openTabs = [];
  int activeTab = -1;

  /// Bumped whenever anything that changes how pages are rendered changes.
  int renderVersion = 0;

  late final _saver = DebouncedSaver(_save);

  Future<void> load() async {
    final j = await readJson('settings.json');
    if (j == null) return;
    theme = ReadingTheme.values.asNameMap()[j['theme']] ?? theme;
    followSystem = j['followSystem'] as bool? ?? followSystem;
    lightTheme = ReadingTheme.values.asNameMap()[j['lightTheme']] ?? lightTheme;
    darkTheme = ReadingTheme.values.asNameMap()[j['darkTheme']] ?? darkTheme;
    custom2Bg = Color(j['custom2Bg'] as int? ?? custom2Bg.toARGB32());
    custom2Fg = Color(j['custom2Fg'] as int? ?? custom2Fg.toARGB32());
    customBg = Color(j['customBg'] as int? ?? customBg.toARGB32());
    customFg = Color(j['customFg'] as int? ?? customFg.toARGB32());
    // Before "Stoneworks" existed, its colors were the Custom theme: move a
    // still-unchanged Custom over to the named theme.
    if (j['customBg'] == stoneworksBg.toARGB32() && j['customFg'] == stoneworksFg.toARGB32()) {
      if (theme == ReadingTheme.custom) theme = ReadingTheme.stoneworks;
      if (darkTheme == ReadingTheme.custom) darkTheme = ReadingTheme.stoneworks;
      if (lightTheme == ReadingTheme.custom) lightTheme = ReadingTheme.stoneworks;
      customBg = const Color(0xFF2A2520);
      customFg = const Color(0xFFE8DFCF);
    }
    keepImageColors = j['keepImageColors'] as bool? ?? keepImageColors;
    autoCrop = j['autoCrop'] as bool? ?? autoCrop;
    fitPage = j['fitPage'] as bool? ?? fitPage;
    showProgressBar = j['showProgressBar'] as bool? ?? showProgressBar;
    libraryGrid = j['libraryGrid'] as bool? ?? libraryGrid;
    keepCopies = j['keepCopies'] as bool? ?? keepCopies;
    prepareSearch = j['prepareSearch'] as bool? ?? prepareSearch;
    setupVersion = j['setupVersion'] as int? ?? setupVersion;
    libraryColumns = j['libraryColumns'] as int? ?? libraryColumns;
    filterOrder = ((j['filterOrder'] as List?) ?? []).cast<String>();
    pdfFileIcon = j['pdfFileIcon'] as String? ?? pdfFileIcon;
    currentLibrary = j['currentLibrary'] as String? ?? currentLibrary;
    sort = j['sort'] as String? ?? sort;
    watchedFolders = ((j['watchedFolders'] as List?) ?? []).cast<String>();
    openTabs = ((j['openTabs'] as List?) ?? []).cast<String>();
    activeTab = j['activeTab'] as int? ?? -1;
  }

  Future<void> _save() => writeJson('settings.json', {
    'theme': theme.name,
    'followSystem': followSystem,
    'lightTheme': lightTheme.name,
    'darkTheme': darkTheme.name,
    'custom2Bg': custom2Bg.toARGB32(),
    'custom2Fg': custom2Fg.toARGB32(),
    'fitPage': fitPage,
    'showProgressBar': showProgressBar,
    'customBg': customBg.toARGB32(),
    'customFg': customFg.toARGB32(),
    'keepImageColors': keepImageColors,
    'autoCrop': autoCrop,
    'libraryGrid': libraryGrid,
    'keepCopies': keepCopies,
    'prepareSearch': prepareSearch,
    'setupVersion': setupVersion,
    'libraryColumns': libraryColumns,
    'filterOrder': filterOrder,
    'pdfFileIcon': pdfFileIcon,
    'currentLibrary': currentLibrary,
    'sort': sort,
    'watchedFolders': watchedFolders,
    'openTabs': openTabs,
    'activeTab': activeTab,
  });

  /// Saves without notifying listeners (for state that doesn't affect the UI).
  void persist() => _saver.schedule();

  Future<void> flush() => _saver.flush();

  void update(void Function(SettingsStore s) change, {bool affectsRendering = false}) {
    change(this);
    if (affectsRendering) renderVersion++;
    notifyListeners();
    _saver.schedule();
  }

  /// Starts watching the device's light/dark mode.
  void watchSystemTheme() => WidgetsBinding.instance.addObserver(this);

  bool get systemDark => WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark;

  @override
  void didChangePlatformBrightness() {
    if (!followSystem) return;
    renderVersion++;
    notifyListeners();
  }

  /// The reading theme in effect right now.
  ReadingTheme get active => followSystem ? (systemDark ? darkTheme : lightTheme) : theme;

  /// Page background / text colors for the current reading theme.
  /// Returns null for the light theme (render pages untouched).
  (Color bg, Color fg)? get pageColors => colorsOf(active);

  (Color bg, Color fg)? colorsOf(ReadingTheme t) => switch (t) {
    ReadingTheme.light => null,
    ReadingTheme.sepia => (const Color(0xFFF4ECD8), const Color(0xFF5B4636)),
    ReadingTheme.dark => (const Color(0xFF1E1E1E), const Color(0xFFDADADA)),
    ReadingTheme.amoled => (const Color(0xFF000000), const Color(0xFFC8C8C8)),
    ReadingTheme.stoneworks => (stoneworksBg, stoneworksFg),
    ReadingTheme.custom => (customBg, customFg),
    ReadingTheme.custom2 => (custom2Bg, custom2Fg),
  };

  Color get pageBackground => pageColors?.$1 ?? Colors.white;

  ThemeData get appTheme {
    switch (active) {
      case ReadingTheme.light:
        return _build(Brightness.light, Colors.indigo);
      case ReadingTheme.sepia:
        return _build(Brightness.light, const Color(0xFF8B6B4A), surface: const Color(0xFFF4ECD8));
      case ReadingTheme.dark:
        return _build(Brightness.dark, Colors.indigo);
      case ReadingTheme.amoled:
        return _build(Brightness.dark, Colors.indigo, surface: Colors.black);
      case ReadingTheme.stoneworks:
      case ReadingTheme.custom:
      case ReadingTheme.custom2:
        final (bg, fg) = colorsOf(active)!;
        final dark = bg.computeLuminance() < 0.4;
        return _build(dark ? Brightness.dark : Brightness.light, fg, surface: bg);
    }
  }

  /// Color of the area around the pages.
  Color get canvasColor => switch (active) {
    ReadingTheme.light => const Color(0xFFE6E6E6),
    ReadingTheme.sepia => const Color(0xFFE4D9C0),
    ReadingTheme.dark => const Color(0xFF121212),
    ReadingTheme.amoled => Colors.black,
    ReadingTheme.stoneworks => Color.lerp(stoneworksBg, Colors.black, 0.25)!,
    ReadingTheme.custom => Color.lerp(customBg, Colors.black, 0.25)!,
    ReadingTheme.custom2 => Color.lerp(custom2Bg, Colors.black, 0.12)!,
  };

  static ThemeData _build(Brightness b, Color seed, {Color? surface}) {
    var scheme = ColorScheme.fromSeed(seedColor: seed, brightness: b);
    if (surface != null) {
      scheme = scheme.copyWith(
        surface: surface,
        surfaceContainerLowest: surface,
        surfaceContainerLow: Color.lerp(surface, scheme.onSurface, 0.04),
        surfaceContainer: Color.lerp(surface, scheme.onSurface, 0.07),
        surfaceContainerHigh: Color.lerp(surface, scheme.onSurface, 0.10),
        surfaceContainerHighest: Color.lerp(surface, scheme.onSurface, 0.13),
      );
    }
    return ThemeData(colorScheme: scheme, useMaterial3: true, visualDensity: VisualDensity.standard);
  }
}

/// The app's own navy-and-cream reading colors.
const stoneworksBg = Color(0xFF1B2430);
const stoneworksFg = Color(0xFFE6DCC8);

final settings = SettingsStore();
