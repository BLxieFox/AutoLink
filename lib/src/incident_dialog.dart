import 'package:flutter/material.dart';

import 'activity.dart';
import 'outages.dart';
import 'profile.dart';
import 'website.dart';

class IncidentDialog extends StatelessWidget {
  const IncidentDialog({
    super.key,
    required this.incident,
    required this.activity,
    required this.canReplay,
  });
  final NetworkOutage incident;
  final List<Activity> activity;
  final bool canReplay;

  String get _guide {
    final failures = incident.failures;
    if (failures.isEmpty) return '此记录未保存判定时的网站状态。';
    if (failures.contains(WebsiteOutcome.externalRedirect)) {
      return '检测到站外跳转，可打开学校官方门户核对认证状态。';
    }
    if (failures.contains(WebsiteOutcome.tlsError)) {
      return '检测到 TLS 连接失败，可检查系统时间及证书状态。';
    }
    if (failures.every((o) => o == WebsiteOutcome.timeout)) {
      return '本轮所有网站均超时。可对照当时的下载速率，检查是否出现网络拥塞。';
    }
    if (failures.contains(WebsiteOutcome.networkError)) {
      return '检测到 DNS 或连接错误，可检查本机网络连接和域名解析。';
    }
    return '请结合下方时间线查看当时的网络状态。';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final event = incident;
    final length = event.duration;
    final end = event.recoveredAt;
    final counts = <WebsiteOutcome, int>{};
    for (final outcome in event.failures) {
      counts[outcome] = (counts[outcome] ?? 0) + 1;
    }
    final steps = activity
        .where(
          (a) =>
              !a.time.isBefore(event.detectedAt) &&
              (end == null || !a.time.isAfter(end)) &&
              (a.message.startsWith('自动恢复：') ||
                  a.message.startsWith('检测网站全部不可达') ||
                  a.message.startsWith('账号 #') ||
                  a.message.startsWith('Windows 未提供') ||
                  a.message.contains('Wi-Fi') ||
                  a.message.contains('自动重连已暂停')),
        )
        .toList()
        .reversed
        .toList();
    Widget line(DateTime at, String title, Color color) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            at.toString().substring(11, 23),
            style: TextStyle(
              fontSize: 12,
              color: colors.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Icon(Icons.circle, size: 10, color: color),
          ),
          Expanded(child: Text(title, style: const TextStyle(fontSize: 14))),
        ],
      ),
    );
    return AlertDialog(
      title: const Text('断网复盘'),
      content: SizedBox(
        width: 490,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                [
                  event.detectedAt.toString().substring(0, 10),
                  if (event.mode != null)
                    event.mode == MonitorMode.game ? '游戏模式' : '日常模式',
                  if (event.automatic != null)
                    event.automatic! ? '自动恢复开启' : '仅监测',
                ].join('  ·  '),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              Text(
                end == null
                    ? '尚未检测到恢复'
                    : length == null
                    ? '已恢复 · 时间不可用'
                    : '${(length.inMilliseconds / 1000).toStringAsFixed(2)} 秒后恢复',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: end == null ? colors.error : colors.primary,
                  fontSize: 23,
                ),
              ),
              if (counts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    counts.entries
                        .map(
                          (e) =>
                              '${e.key.label.replaceFirst('不可达 · ', '')} × ${e.value}',
                        )
                        .join('   '),
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                _guide,
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
              ),
              const Divider(height: 28),
              line(event.detectedAt, '判定断网', colors.error),
              for (final step in steps.take(8))
                line(step.time, step.message, colors.onSurfaceVariant),
              if (steps.length > 8)
                Text('另有 ${steps.length - 8} 条记录，可在诊断日志中查看。'),
              if (end != null) line(end, '网站恢复可达', colors.primary),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('关闭'),
        ),
        if (canReplay)
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.timeline_rounded, size: 18),
            label: const Text('回放此刻'),
          ),
      ],
    );
  }
}
