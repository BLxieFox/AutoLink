import 'package:flutter/material.dart';

import 'steam.dart';

class RunningProcessPicker extends StatefulWidget {
  const RunningProcessPicker({
    super.key,
    required this.scan,
    required this.steamGames,
    required this.existing,
    required this.limit,
    this.startOnSteam = false,
  });
  final Future<List<String>> Function() scan;
  final Future<List<SteamGame>> Function() steamGames;
  final Set<String> existing;
  final int limit;
  final bool startOnSteam;

  @override
  State<RunningProcessPicker> createState() => _RunningProcessPickerState();
}

class _RunningProcessPickerState extends State<RunningProcessPicker> {
  final _selected = <String>{};
  final _search = TextEditingController();
  List<String> _processes = const [];
  List<SteamGame> _games = const [];
  SteamGame? _game;
  String _libraryQuery = '';
  late bool _steam = widget.startOnSteam;
  bool _loading = true, _failed = false;
  int _generation = 0;
  bool get _library => _steam && _game == null;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final generation = ++_generation;
    final game = _game;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      if (_library) {
        final games = await widget.steamGames().timeout(
          const Duration(seconds: 15),
        );
        if (!mounted || generation != _generation) return;
        _games = games;
      } else {
        final names = await (game?.executables() ?? widget.scan()).timeout(
          Duration(seconds: game == null ? 4 : 15),
        );
        if (!mounted || generation != _generation) return;
        _processes = names;
      }
    } catch (_) {
      if (mounted && generation == _generation) _failed = true;
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  void _changeSource(bool steam) {
    if (_steam == steam) return;
    _steam = steam;
    _game = null;
    _search.clear();
    _scan();
  }

  void _selectGame(SteamGame game) {
    _libraryQuery = _search.text;
    _search.clear();
    _game = game;
    _scan();
  }

  void _back() {
    setState(() {
      ++_generation;
      _loading = false;
      _failed = false;
      _game = null;
      _search.text = _libraryQuery;
    });
  }

  Widget _results() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_failed) {
      return Center(
        child: Text(_steam ? '无法读取 Steam 游戏，请刷新或手动选择 EXE。' : '无法读取进程，请刷新重试。'),
      );
    }
    final query = _search.text.trim().toLowerCase();
    if (_library) {
      final visible = _games
          .where(
            (game) =>
                game.title.toLowerCase().contains(query) ||
                game.id.contains(query),
          )
          .toList();
      if (visible.isEmpty) {
        return Center(
          child: Text(_games.isEmpty ? '未发现已安装的 Steam 游戏。' : '没有匹配的游戏。'),
        );
      }
      return ListView.builder(
        key: const ValueKey('steam-library'),
        itemCount: visible.length,
        itemBuilder: (_, index) {
          final game = visible[index];
          return ListTile(
            key: ValueKey(game.id),
            leading: const Icon(Icons.sports_esports_outlined),
            title: Text(
              game.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _selectGame(game),
          );
        },
      );
    }
    final visible = _processes.where((name) => name.contains(query)).toList();
    if (visible.isEmpty) {
      return Center(
        child: Text(
          _game != null && _processes.isEmpty ? '未找到 EXE，请手动选择文件。' : '没有匹配的进程。',
        ),
      );
    }
    return ListView.builder(
      key: ValueKey(_game?.id ?? 'running'),
      itemCount: visible.length,
      itemBuilder: (_, index) {
        final name = visible[index];
        final saved = widget.existing.contains(name);
        final selected = _selected.contains(name);
        return CheckboxListTile(
          key: ValueKey(name),
          dense: true,
          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: saved ? const Text('已添加') : null,
          value: saved || selected,
          onChanged: saved || (!selected && _selected.length >= widget.limit)
              ? null
              : (checked) => setState(() {
                  if (checked == true) {
                    _selected.add(name);
                  } else {
                    _selected.remove(name);
                  }
                }),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      title: const Text('添加游戏进程'),
      content: SizedBox(
        width: 490,
        height: 386,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_game case final game?)
              Row(
                children: [
                  IconButton(
                    tooltip: '返回游戏库',
                    onPressed: _back,
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                  Expanded(
                    child: Text(
                      game.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              )
            else
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(
                    value: false,
                    label: Text('运行中进程'),
                    icon: Icon(Icons.monitor_rounded),
                  ),
                  ButtonSegment(
                    value: true,
                    label: Text('Steam 游戏'),
                    icon: Icon(Icons.sports_esports_outlined),
                  ),
                ],
                selected: {_steam},
                showSelectedIcon: false,
                onSelectionChanged: (v) => _changeSource(v.single),
              ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _search,
                    autofocus: true,
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search_rounded),
                      labelText: _library ? '搜索游戏名或 App ID' : '搜索进程名',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                IconButton(
                  tooltip: _library ? '刷新游戏库' : '刷新进程列表',
                  onPressed: _loading ? null : _scan,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(child: _results()),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.pop(context, _selected.toList()),
          child: Text('添加 ${_selected.length} 个进程'),
        ),
      ],
    );
  }
}
