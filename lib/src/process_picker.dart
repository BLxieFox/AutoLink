import 'package:flutter/material.dart';

class RunningProcessPicker extends StatefulWidget {
  const RunningProcessPicker({
    super.key,
    required this.scan,
    required this.existing,
    required this.limit,
  });
  final Future<List<String>> Function() scan;
  final Set<String> existing;
  final int limit;

  @override
  State<RunningProcessPicker> createState() => _RunningProcessPickerState();
}

class _RunningProcessPickerState extends State<RunningProcessPicker> {
  final _selected = <String>{};
  List<String> _processes = const [];
  bool _loading = true, _failed = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _scan(initial: true);
  }

  Future<void> _scan({bool initial = false}) async {
    if (!initial) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    try {
      final processes = await widget.scan().timeout(const Duration(seconds: 3));
      if (!mounted) return;
      setState(() {
        _processes = processes;
        _selected.retainAll(processes);
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _processes.where((name) => name.contains(_query)).toList();
    return AlertDialog(
      title: const Text('从正在运行的进程添加游戏'),
      content: SizedBox(
        width: 480,
        height: 350,
        child: Column(
          children: [
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('先打开游戏本体，再按 EXE 名称查找。列表只显示当前 Windows 会话的进程。'),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search_rounded),
                      labelText: '搜索进程名',
                    ),
                    onChanged: (value) =>
                        setState(() => _query = value.trim().toLowerCase()),
                  ),
                ),
                IconButton(
                  tooltip: '刷新进程列表',
                  onPressed: _loading ? null : () => _scan(),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _failed
                  ? const Center(child: Text('无法读取进程列表，请刷新后重试。'))
                  : visible.isEmpty
                  ? const Center(child: Text('没有找到匹配的进程。'))
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final name = visible[index];
                        final saved = widget.existing.contains(name);
                        final selected = _selected.contains(name);
                        return CheckboxListTile(
                          key: ValueKey(name),
                          dense: true,
                          title: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: saved ? const Text('已添加') : null,
                          value: saved || selected,
                          onChanged:
                              saved ||
                                  (!selected &&
                                      _selected.length >= widget.limit)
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
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _loading || _failed || _selected.isEmpty
              ? null
              : () => Navigator.pop(context, _selected.toList()),
          child: Text('添加 ${_selected.length} 个进程'),
        ),
      ],
    );
  }
}
