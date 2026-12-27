import 'package:flutter/material.dart';

import 'profile.dart';

class IslandStyleDialog extends StatefulWidget {
  const IslandStyleDialog({
    super.key,
    required this.options,
    required this.preview,
  });

  final IslandSettings options;
  final Future<void> Function(IslandStyle, String) preview;

  @override
  State<IslandStyleDialog> createState() => _IslandStyleDialogState();
}

class _IslandStyleDialogState extends State<IslandStyleDialog> {
  late IslandStyle style = widget.options.style;
  String sample = 'pinned';
  bool geometry = false;
  bool previewFailed = false;

  void update(IslandStyle value) => setState(() => style = value);
  Color rgb(int value) => Color(0xff000000 | value);

  Widget slider(
    String name,
    int current,
    int min,
    int max,
    ValueChanged<int> change, [
    String unit = '%',
  ]) => SizedBox(
    height: 39,
    child: Row(
      children: [
        SizedBox(width: 88, child: Text(name)),
        Expanded(
          child: Slider(
            semanticFormatterCallback: (value) => '$name ${value.round()}$unit',
            value: current.toDouble(),
            min: min.toDouble(),
            max: max.toDouble(),
            divisions: max - min,
            onChanged: (value) => change(value.round()),
          ),
        ),
        SizedBox(
          width: 60,
          child: Text('$current$unit', textAlign: TextAlign.right),
        ),
      ],
    ),
  );

  Widget toggle(String name, bool value, ValueChanged<bool> change) =>
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(name),
        value: value,
        onChanged: change,
      );

  Widget swatch(String label, int current, ValueChanged<int> change) =>
      OutlinedButton(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
        onPressed: () async {
          final result = await showDialog<int>(
            context: context,
            builder: (_) => _ColorPicker(label, current),
          );
          if (mounted && result != null) change(result);
        },
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: rgb(current),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
              child: const SizedBox.square(dimension: 18),
            ),
            const SizedBox(width: 7),
            Text(label),
          ],
        ),
      );

  Widget colors() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          swatch(
            '背景色',
            style.background,
            (v) => update(style.copyWith(background: v)),
          ),
          swatch(
            '字体色',
            style.foreground,
            (v) => update(style.copyWith(foreground: v, colorful: false)),
          ),
          swatch('强调色', style.accent, (v) => update(style.copyWith(accent: v))),
          swatch(
            '预警色',
            style.warning,
            (v) => update(style.copyWith(warning: v)),
          ),
        ],
      ),
      const SizedBox(height: 10),
      slider(
        '背景不透明度',
        style.opacity,
        0,
        100,
        (v) => update(style.copyWith(opacity: v)),
      ),
      slider(
        '字号',
        style.font,
        10,
        22,
        (v) => update(style.copyWith(font: v)),
        ' px',
      ),
      toggle('加粗文字', style.bold, (v) => update(style.copyWith(bold: v))),
      toggle(
        '彩色指标',
        style.colorful,
        (v) => update(style.copyWith(colorful: v)),
      ),
      toggle('阴影', style.shadow, (v) => update(style.copyWith(shadow: v))),
    ],
  );

  Widget layout() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      slider(
        '长度',
        style.width,
        65,
        180,
        (v) => update(style.copyWith(width: v)),
      ),
      slider(
        '高度',
        style.height,
        75,
        180,
        (v) => update(style.copyWith(height: v)),
      ),
      slider(
        '圆角',
        style.radius,
        0,
        72,
        (v) => update(style.copyWith(radius: v)),
        ' px',
      ),
      slider(
        '提示时长',
        style.seconds,
        1,
        10,
        (v) => update(style.copyWith(seconds: v)),
        ' 秒',
      ),
      const Divider(),
      const SizedBox(height: 6),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final (name, x, y) in const [
            ('顶部居中', 50, 0),
            ('左上', 0, 0),
            ('右上', 100, 0),
            ('底部居中', 50, 100),
          ])
            ChoiceChip(
              label: Text(name),
              selected: style.x == x && style.y == y,
              showCheckmark: false,
              onSelected: (_) => update(style.copyWith(x: x, y: y)),
            ),
        ],
      ),
      slider('水平位置', style.x, 0, 100, (v) => update(style.copyWith(x: v))),
      slider('垂直位置', style.y, 0, 100, (v) => update(style.copyWith(y: v))),
    ],
  );

  Widget example() {
    final fg = rgb(style.foreground);
    final accent = rgb(style.accent);
    final warning = rgb(style.warning);
    final items = <Widget>[];
    if (sample == 'pinned') {
      for (final field in IslandField.values.where(
        widget.options.fields.contains,
      )) {
        final (value, color) = switch (field) {
          IslandField.text => (widget.options.text, fg),
          IslandField.clock => ('12:30:08', fg),
          IslandField.cpu => ('CPU 18%', const Color(0xffffcd77)),
          IslandField.memory => ('内存 42%', const Color(0xffb9a5ff)),
          IslandField.download => ('↓ 2.4 MiB/s', const Color(0xff6de8bb)),
          IslandField.upload => ('↑ 80 KiB/s', const Color(0xff85c5ff)),
        };
        if (items.isNotEmpty) {
          items.add(
            Text('   │   ', style: TextStyle(color: fg.withValues(alpha: .35))),
          );
        }
        items.add(
          Text(value, style: TextStyle(color: style.colorful ? color : fg)),
        );
      }
    } else if (sample == 'game') {
      items.addAll([
        Icon(Icons.sports_esports_outlined, color: accent),
        const SizedBox(width: 10),
        const Text('已切换至   游戏模式'),
      ]);
    } else {
      items.addAll([
        Icon(Icons.wifi_off_rounded, color: warning),
        const SizedBox(width: 10),
        const Text('网络已断开   '),
        Text('00:08', style: TextStyle(color: warning)),
      ]);
    }
    return Container(
      height: 96,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        gradient: LinearGradient(
          colors: Theme.of(context).brightness == Brightness.light
              ? const [Color(0xffbee5e1), Color(0xffcbd9ef)]
              : const [Color(0xff245053), Color(0xff394765)],
        ),
      ),
      padding: const EdgeInsets.all(7),
      child: Align(
        alignment: Alignment(style.x / 50 - 1, style.y / 50 - 1),
        child: FractionallySizedBox(
          widthFactor: (style.width / 155).clamp(.22, .98),
          child: Container(
            height: (sample == 'pinned' ? 37 : 52) * style.height / 100,
            decoration: BoxDecoration(
              color: rgb(style.background)
                  .withValues(alpha: style.opacity / 100),
              borderRadius: BorderRadius.circular(style.radius.toDouble()),
              boxShadow: style.shadow
                  ? [
                      BoxShadow(
                        blurRadius: 7,
                        offset: const Offset(0, 2),
                        color: Colors.black.withValues(
                          alpha: style.opacity / 600,
                        ),
                      ),
                    ]
                  : null,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: DefaultTextStyle(
                style: TextStyle(
                  fontFamily: 'Microsoft YaHei UI',
                  fontSize: style.font.toDouble(),
                  fontWeight: style.bold ? FontWeight.bold : FontWeight.normal,
                  color: fg,
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: items),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final small = MediaQuery.sizeOf(context).height < 560;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: SizedBox(
        width: 542,
        height: 650,
        child: Padding(
          padding: EdgeInsets.fromLTRB(22, small ? 8 : 16, 22, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '灵动岛外观',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        await widget.preview(style, sample);
                        if (mounted) setState(() => previewFailed = false);
                      } catch (_) {
                        if (mounted) setState(() => previewFailed = true);
                      }
                    },
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: Text(previewFailed ? '暂时无法预览' : '屏幕预览'),
                  ),
                ],
              ),
              if (!small) example(),
              Row(
                children: [
                  for (final (label, value) in const [
                    ('常驻', 'pinned'),
                    ('模式', 'game'),
                    ('预警', 'alert'),
                  ])
                    TextButton(
                      onPressed: () => setState(() => sample = value),
                      style: TextButton.styleFrom(
                        foregroundColor: sample == value
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                        backgroundColor: sample == value
                            ? Theme.of(context).colorScheme.primaryContainer
                            : null,
                      ),
                      child: Text(label),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => update(const IslandStyle()),
                    child: const Text('恢复默认'),
                  ),
                ],
              ),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, label: Text('颜色与字体')),
                  ButtonSegment(value: true, label: Text('尺寸与位置')),
                ],
                selected: {geometry},
                onSelectionChanged: (v) => setState(() => geometry = v.single),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: SingleChildScrollView(
                  key: ValueKey(geometry),
                  child: geometry ? layout() : colors(),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, style),
                    child: const Text('保存'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ColorPicker extends StatefulWidget {
  const _ColorPicker(this.label, this.color);
  final String label;
  final int color;
  @override
  State<_ColorPicker> createState() => _ColorPickerState();
}

class _ColorPickerState extends State<_ColorPicker> {
  String hex(int color) =>
      color.toRadixString(16).padLeft(6, '0').toUpperCase();
  late final input = TextEditingController(text: hex(widget.color));
  int? get value {
    final s = input.text.trim();
    return RegExp(r'^#?[a-fA-F0-9]{6}$').hasMatch(s)
        ? int.parse(s.replaceFirst('#', ''), radix: 16)
        : null;
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.label),
    content: SizedBox(
      width: 330,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final color in const [
                  0x090a0d,
                  0x24344c,
                  0x164d44,
                  0x7844ae,
                  0x1264c5,
                  0x147d6c,
                  0xf6f7fa,
                  0xfff4dc,
                  0x5de4a3,
                  0x85c5ff,
                  0xffcd77,
                  0xff8069,
                ])
                  IconButton.filled(
                    tooltip: '#${hex(color)}',
                    style: IconButton.styleFrom(
                      backgroundColor: Color(0xff000000 | color),
                      side: BorderSide(color: Theme.of(context).dividerColor),
                    ),
                    icon: value == color
                        ? Icon(
                            Icons.check,
                            color:
                                ThemeData.estimateBrightnessForColor(
                                      Color(0xff000000 | color),
                                    ) ==
                                    Brightness.dark
                                ? Colors.white
                                : Colors.black,
                          )
                        : const SizedBox.shrink(),
                    onPressed: () => setState(() => input.text = hex(color)),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            TextField(
              controller: input,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'HEX 色值',
                hintText: '#147D6C',
                errorText: value == null ? '输入 6 位十六进制色值' : null,
                suffixIcon: Icon(
                  Icons.circle,
                  color: Color(0xff000000 | (value ?? widget.color)),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: value == null ? null : () => Navigator.pop(context, value),
        child: const Text('确定'),
      ),
    ],
  );
}
