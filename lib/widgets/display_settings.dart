import 'package:flutter/material.dart';

import '../settings.dart';

/// Reading theme, custom colors, image colors and margin cropping.
class DisplaySettingsPanel extends StatelessWidget {
  const DisplaySettingsPanel({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final s = settings;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              title: const Text('Match device light/dark mode'),
              subtitle: const Text('Switch page colors when your phone or PC changes theme'),
              value: s.followSystem,
              onChanged: (v) => settings.update((s) => s.followSystem = v, affectsRendering: true),
            ),
            if (!s.followSystem)
              _ThemeRow(
                title: 'Page colors',
                selected: s.theme,
                onPick: (t) => settings.update((s) => s.theme = t, affectsRendering: true),
              )
            else ...[
              _ThemeRow(
                title: 'In light mode',
                selected: s.lightTheme,
                onPick: (t) => settings.update((s) => s.lightTheme = t, affectsRendering: true),
              ),
              _ThemeRow(
                title: 'In dark mode',
                selected: s.darkTheme,
                onPick: (t) => settings.update((s) => s.darkTheme = t, affectsRendering: true),
              ),
            ],
            if (_uses(s, ReadingTheme.custom)) ...[
              const SizedBox(height: 8),
              _colorTile(context, 'Custom: background', s.customBg, (c) => s.customBg = c),
              _colorTile(context, 'Custom: text', s.customFg, (c) => s.customFg = c),
            ],
            if (_uses(s, ReadingTheme.custom2)) ...[
              const SizedBox(height: 8),
              _colorTile(context, 'Custom 2: background', s.custom2Bg, (c) => s.custom2Bg = c),
              _colorTile(context, 'Custom 2: text', s.custom2Fg, (c) => s.custom2Fg = c),
            ],
            const SizedBox(height: 4),
            SwitchListTile(
              title: const Text('Original image colors'),
              subtitle: const Text('Keep photos and figures untouched in dark and colored modes'),
              value: s.keepImageColors,
              onChanged: s.pageColors == null
                  ? null
                  : (v) => settings.update((s) => s.keepImageColors = v, affectsRendering: true),
            ),
            SwitchListTile(
              title: const Text('Crop margins automatically'),
              subtitle: const Text('Trim white borders so text fills the screen'),
              value: s.autoCrop,
              onChanged: (v) => settings.update((s) => s.autoCrop = v, affectsRendering: true),
            ),
            SwitchListTile(
              title: const Text('Two pages side by side'),
              subtitle: const Text('Best on wide or landscape screens'),
              value: s.twoPages,
              onChanged: (v) => settings.update((s) => s.twoPages = v),
            ),
            if (s.twoPages)
              SwitchListTile(
                title: const Text('First page on its own'),
                subtitle: const Text('Like a book with a cover: 1, then 2–3, 4–5…'),
                value: s.coverAlone,
                onChanged: (v) => settings.update((s) => s.coverAlone = v),
              ),
            SwitchListTile(
              title: const Text('Reading progress bar'),
              subtitle: const Text('Page slider and page number at the bottom of the reader'),
              value: s.showProgressBar,
              onChanged: (v) => settings.update((s) => s.showProgressBar = v),
            ),
          ],
        );
      },
    );
  }
}

bool _uses(SettingsStore s, ReadingTheme t) =>
    s.followSystem ? (s.lightTheme == t || s.darkTheme == t) : s.theme == t;

Widget _colorTile(BuildContext context, String title, Color color, void Function(Color) set) => ListTile(
  dense: true,
  title: Text(title),
  trailing: _ColorDot(color),
  onTap: () async {
    final c = await pickColor(context, color, title);
    if (c != null) settings.update((_) => set(c), affectsRendering: true);
  },
);

class _ThemeRow extends StatelessWidget {
  const _ThemeRow({required this.title, required this.selected, required this.onPick});
  final String title;
  final ReadingTheme selected;
  final void Function(ReadingTheme) onPick;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
        child: Text(title, style: Theme.of(context).textTheme.titleSmall),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: ThemeSwatches(selected: selected, onPick: onPick),
      ),
    ],
  );
}

/// The reading themes to choose from.
class ThemeSwatches extends StatelessWidget {
  const ThemeSwatches({super.key, required this.selected, required this.onPick});
  final ReadingTheme? selected;
  final void Function(ReadingTheme) onPick;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final t in ReadingTheme.values) _ThemeSwatch(theme: t, selected: selected == t, onTap: () => onPick(t)),
    ],
  );
}

Future<void> showDisplaySettings(BuildContext context) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  constraints: const BoxConstraints(maxWidth: 520),
  builder: (_) => const SafeArea(
    child: SingleChildScrollView(padding: EdgeInsets.only(bottom: 16), child: DisplaySettingsPanel()),
  ),
);

class _ThemeSwatch extends StatelessWidget {
  const _ThemeSwatch({required this.theme, required this.selected, required this.onTap});
  final ReadingTheme theme;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = settings.colorsOf(theme) ?? (Colors.white, Colors.black);
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        width: 76,
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: colors.$1,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 3 : 1),
        ),
        child: Column(
          children: [
            Text(
              'Aa',
              style: TextStyle(color: colors.$2, fontSize: 20, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(theme.label, style: TextStyle(color: colors.$2, fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: 28,
    height: 28,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: Theme.of(context).colorScheme.outline),
    ),
  );
}

const _presets = [
  Color(0xFF000000),
  Color(0xFF121212),
  Color(0xFF1E1E1E),
  Color(0xFF2B2B2B),
  Color(0xFF1B2430),
  Color(0xFF0F2027),
  Color(0xFF1C2A1E),
  Color(0xFF2E1F27),
  Color(0xFF3B3024),
  Color(0xFF5B4636),
  Color(0xFF7A6A53),
  Color(0xFF9E9E9E),
  Color(0xFFC8C8C8),
  Color(0xFFDADADA),
  Color(0xFFE6DCC8),
  Color(0xFFF4ECD8),
  Color(0xFFFFF8E1),
  Color(0xFFE8F5E9),
  Color(0xFFE3F2FD),
  Color(0xFFFFFFFF),
  Color(0xFF9FE6A0),
  Color(0xFFFFB74D),
  Color(0xFF80CBC4),
  Color(0xFFB39DDB),
];

/// Small color picker: preset swatches, RGB sliders and a hex field.
Future<Color?> pickColor(BuildContext context, Color initial, String title) {
  var color = initial;
  final hex = TextEditingController(text: _hex(initial));
  return showDialog<Color>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        void set(Color c, {bool updateHex = true}) {
          setState(() => color = c);
          if (updateHex) hex.text = _hex(c);
        }

        Widget slider(String label, int value, Color Function(int) make) => Row(
          children: [
            SizedBox(width: 16, child: Text(label)),
            Expanded(
              child: Slider(value: value.toDouble(), max: 255, onChanged: (v) => set(make(v.round()))),
            ),
            SizedBox(width: 32, child: Text('$value', textAlign: TextAlign.end)),
          ],
        );

        final r = (color.r * 255).round(), g = (color.g * 255).round(), b = (color.b * 255).round();
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 320,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    height: 48,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Theme.of(context).colorScheme.outline),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final p in _presets)
                        InkWell(
                          onTap: () => set(p),
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: p,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  slider('R', r, (v) => Color.fromARGB(255, v, g, b)),
                  slider('G', g, (v) => Color.fromARGB(255, r, v, b)),
                  slider('B', b, (v) => Color.fromARGB(255, r, g, v)),
                  TextField(
                    controller: hex,
                    decoration: const InputDecoration(labelText: 'Hex', prefixText: '#'),
                    onChanged: (t) {
                      final v = int.tryParse(t.replaceAll('#', ''), radix: 16);
                      if (v != null && t.replaceAll('#', '').length == 6) {
                        set(Color(0xFF000000 | v), updateHex: false);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, color), child: const Text('Use color')),
          ],
        );
      },
    ),
  );
}

String _hex(Color c) => (c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
