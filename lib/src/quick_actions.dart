import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class QuickAction {
  const QuickAction(this.title, this.icon, this.run, [this.keywords = '']);
  final String title, keywords;
  final IconData icon;
  final VoidCallback run;
}

class QuickActions extends StatefulWidget {
  const QuickActions({super.key, required this.actions});
  final List<QuickAction> actions;
  @override
  State<QuickActions> createState() => _QuickActionsState();
}

class _QuickActionsState extends State<QuickActions> {
  final scroll = ScrollController();
  int selected = 0;
  String query = '';
  static const rowHeight = 49.0;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void move(int delta, int count) {
    if (count == 0) return;
    setState(() => selected = (selected + delta) % count);
    if (!scroll.hasClients) return;
    final top = selected * rowHeight;
    final pos = scroll.position;
    if (top < pos.pixels) scroll.jumpTo(top);
    if (top + rowHeight > pos.pixels + pos.viewportDimension) {
      scroll.jumpTo(top + rowHeight - pos.viewportDimension);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final matches = widget.actions
        .where(
          (action) => '${action.title} ${action.keywords}'
              .toLowerCase()
              .contains(query),
        )
        .toList();
    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 510, maxHeight: 409),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Focus(
              onKeyEvent: (node, event) {
                if (event is KeyUpEvent) return KeyEventResult.ignored;
                final key = event.logicalKey;
                if (key != LogicalKeyboardKey.arrowUp &&
                    key != LogicalKeyboardKey.arrowDown) {
                  return KeyEventResult.ignored;
                }
                move(
                  key == LogicalKeyboardKey.arrowUp ? -1 : 1,
                  matches.length,
                );
                return KeyEventResult.handled;
              },
              child: TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(vertical: 21),
                  prefixIcon: Icon(Icons.search_rounded),
                  hintText: '搜索页面、设置和操作',
                  suffixIcon: Center(widthFactor: 1.6, child: Text('Esc')),
                ),
                onChanged: (v) {
                  if (scroll.hasClients) scroll.jumpTo(0);
                  setState(() {
                    selected = 0;
                    query = v.toLowerCase().trim();
                  });
                },
                onSubmitted: (_) {
                  if (matches.isNotEmpty) {
                    Navigator.pop(context, matches[selected]);
                  }
                },
              ),
            ),
            const Divider(height: 1),
            if (matches.isEmpty)
              const Padding(padding: EdgeInsets.all(30), child: Text('没有匹配的操作'))
            else
              Flexible(
                child: ListView.builder(
                  controller: scroll,
                  itemCount: matches.length,
                  itemExtent: rowHeight,
                  padding: EdgeInsets.zero,
                  itemBuilder: (_, i) {
                    final action = matches[i];
                    final highlight = i == selected;
                    return Material(
                      color: highlight
                          ? colors.primary.withValues(alpha: .10)
                          : Colors.transparent,
                      child: InkWell(
                        onTap: () => Navigator.pop(context, action),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: Row(
                            children: [
                              Icon(
                                action.icon,
                                color: colors.primary,
                                size: 20,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Text(
                                  action.title,
                                  style: TextStyle(
                                    fontWeight: highlight
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                              if (highlight)
                                Icon(
                                  Icons.keyboard_return_rounded,
                                  color: colors.primary,
                                  size: 18,
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
