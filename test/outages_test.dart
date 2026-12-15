import 'dart:io';

import 'package:autolink/src/controller.dart';
import 'package:autolink/src/outages.dart';
import 'package:flutter_test/flutter_test.dart';

import 'controller_test.dart' show FakeNetwork, MemoryStore, profile;
import 'website_recovery_test.dart' show FakeWebsite, available, failed;

class MemoryOutages implements OutageStore {
  MemoryOutages([this.records = const []]);
  List<NetworkOutage> records;
  @override
  Future<List<NetworkOutage>> load() async => List.of(records);
  @override
  Future<void> save(List<NetworkOutage> records) async =>
      this.records = List.of(records);
}

void main() {
  test('one event per confirmed outage across probes and restarts', () async {
    var now = DateTime(2026, 12, 11, 20);
    final web = FakeWebsite();
    final store = MemoryOutages();
    Future<LinkController> open() async {
      final controller = LinkController(
        MemoryStore(profile.copyWith(autoConnect: false)),
        FakeNetwork(),
        poll: false,
        websiteProbe: web,
        now: () => now,
        outageStore: store,
      );
      await controller.initialize(checkOnLoad: false);
      return controller;
    }

    final first = await open();
    await first.monitorWebsite();
    expect(first.outageCount, 0);
    now = now.add(const Duration(seconds: 1));
    final firstDetection = now;
    await first.monitorWebsite();
    await first.monitorWebsite();
    await first.monitorWebsite();
    first.clearActivity();
    expect(first.outageCount, 1);
    expect(store.records.single.detectedAt, firstDetection);
    expect(store.records.single.recoveredAt, isNull);
    first.dispose();

    final reopened = await open();
    addTearDown(reopened.dispose);
    now = now.add(const Duration(seconds: 10));
    await reopened.monitorWebsite();
    await reopened.monitorWebsite();
    expect(reopened.outageCount, 1);
    web.respond = (_) => available;
    now = now.add(const Duration(seconds: 2));
    await reopened.monitorWebsite();
    expect(store.records.single.recoveredAt, now);
    expect(reopened.lastRecoveryTime, const Duration(seconds: 12));
    web.respond = (_) => failed;
    now = now.add(const Duration(minutes: 2));
    await reopened.monitorWebsite();
    await reopened.monitorWebsite();
    expect(reopened.outageCount, 2);
    expect(
      reopened
          .outagesIn(OutageRange(start: firstDetection, end: now))
          .single
          .detectedAt,
      firstDetection,
    );
    expect(reopened.outagesIn(OutageRange(start: now)).single.detectedAt, now);
  });

  test('partial website failures never count as an outage', () async {
    final web = FakeWebsite()
      ..respond = (uri) => uri.host == 'www.baidu.com' ? available : failed;
    final c = LinkController(
      MemoryStore(profile),
      FakeNetwork(),
      poll: false,
      websiteProbe: web,
      outageStore: MemoryOutages(),
    );
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    for (var i = 0; i < 5; i++) {
      await c.monitorWebsite();
    }
    expect(c.outageCount, 0);
  });

  test('local history survives reload and atomic updates; corrupt history is not overwritten', () async {
    final folder = await Directory.systemTemp.createTemp('autolink-outages-');
    final file = File('${folder.path}${Platform.pathSeparator}outages.json');
    addTearDown(() async {
      if (await file.exists()) await file.delete();
      await folder.delete();
    });
    final store = LocalOutageStore(folder);
    final start = DateTime(2026, 12, 10, 23, 59, 59);
    final end = start.add(const Duration(seconds: 2));
    expect(await store.load(), isEmpty);
    await store.save([NetworkOutage(start)]);
    await store.save([NetworkOutage(start, recoveredAt: end)]);
    final record = (await LocalOutageStore(folder).load()).single;
    expect(record.detectedAt, start);
    expect(record.recoveredAt, end);

    await file.writeAsString('unreadable history');
    final c = LinkController(
      MemoryStore(profile.copyWith(autoConnect: false)),
      FakeNetwork(),
      outageStore: store,
      websiteProbe: FakeWebsite(),
      poll: false,
    );
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    expect(c.outageStorageFailed, true);
    await c.monitorWebsite();
    await c.monitorWebsite();
    expect(c.outageCount, 1);
    expect(await file.readAsString(), 'unreadable history');
  });
}
