import 'dart:io';

import 'package:autolink/src/activity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bounded local journal survives reload, overwrite and clear', () async {
    final folder = await Directory.systemTemp.createTemp('autolink-journal-');
    addTearDown(() async {
      for (final name in ['activity.json', 'activity.json.tmp']) {
        final file = File('${folder.path}${Platform.pathSeparator}$name');
        if (await file.exists()) await file.delete();
      }
      await folder.delete();
    });
    final store = LocalActivityStore(folder);
    expect(await store.load(), isEmpty);
    final value = Activity(
      '门户状态未确认',
      ActivityKind.warning,
      DateTime.now(),
      detail: 'HTTP 204 · 42 ms',
    );
    await store.save(List.filled(activityLimit + 20, value));
    final reopened = await LocalActivityStore(folder).load();
    expect(reopened.length, activityLimit);
    expect(reopened.first.message, value.message);
    expect(reopened.first.kind, value.kind);
    expect(reopened.first.detail, value.detail);
    await store.save([]);
    expect(await store.load(), isEmpty);
  });
}
