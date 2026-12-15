import 'package:autolink/src/controller.dart';
import 'package:autolink/src/traffic.dart';
import 'package:autolink/src/website.dart';
import 'package:flutter_test/flutter_test.dart';

import 'controller_test.dart' show FakeNetwork, MemoryStore, profile, healthy;
import 'website_recovery_test.dart'
    show FakeWebsite, FakeWifi, available, failed;

class FakeDownloadMonitor implements DownloadMonitor {
  DownloadTraffic? reading = const DownloadTraffic(
    busyDownloadBytesPerSecond + 1.0,
    12345678,
  );
  @override
  Future<DownloadTraffic?> sample() async => reading;
}

void main() {
  Future<(LinkController, FakeWebsite, FakeDownloadMonitor, FakeWifi)>
  start() async {
    final site = FakeWebsite();
    final traffic = FakeDownloadMonitor();
    final wifi = FakeWifi();
    final controller = LinkController(
      MemoryStore(profile),
      FakeNetwork()..view = healthy,
      websiteProbe: site,
      desktop: wifi,
      downloadMonitor: traffic,
      poll: false,
      delay: (_) async {},
    );
    addTearDown(controller.dispose);
    await controller.initialize(checkOnLoad: false);
    return (controller, site, traffic, wifi);
  }

  test(
    'download meter measures deltas, ignores adapter changes and resets',
    () {
      final meter = DownloadMeter();
      expect(
        meter.measure([const AdapterCounter('wired', 10000)], Duration.zero),
        isNull,
      );
      final first = meter.measure([
        const AdapterCounter('wired', 12048),
        const AdapterCounter('wifi', 500000),
      ], const Duration(seconds: 1));
      expect(first?.bytesPerSecond, 2048);
      expect(first?.sessionBytes, 2048);
      final second = meter.measure([
        const AdapterCounter('wired', 1),
        const AdapterCounter('wifi', 502048),
      ], const Duration(seconds: 3));
      expect(second?.bytesPerSecond, 1024);
      expect(second?.sessionBytes, 4096);
      expect(
        meter.measure([
          const AdapterCounter('wifi', 600000),
        ], const Duration(seconds: 9)),
        isNull,
      );
      expect(
        meter.measure([], const Duration(seconds: 10))?.sessionBytes,
        4096,
      );
    },
  );

  test(
    'a slow but reachable site during a download does not count or reconnect',
    () async {
      final (c, site, _, wifi) = await start();
      await c.monitorWebsite();
      await c.monitorWebsite();
      expect(c.downloadRechecking, true);
      expect(c.outageCount, 0);
      expect(c.downloadedThisSession, 12345678);
      expect(wifi.disconnects, 0);
      site.respond = (uri) {
        expect(site.timeouts.last, downloadRecheckTimeout);
        return uri.host == 'www.baidu.com' ? available : failed;
      };
      await c.monitorWebsite();
      expect(c.anyWebsiteReachable, true);
      expect(c.downloadRechecking, false);
      expect(c.outageCount, 0);
      expect(wifi.disconnects, 0);
    },
  );

  test(
    'a failed longer confirmation still triggers recovery with high traffic',
    () async {
      final (c, _, _, wifi) = await start();
      await c.monitorWebsite();
      await c.monitorWebsite();
      expect(c.outageCount, 0);
      await c.monitorWebsite();
      expect(c.downloadRechecking, false);
      expect(c.outageCount, 1);
      expect(wifi.disconnects, 1);
      await c.monitorWebsite();
      expect(wifi.disconnects, 1);
      expect(c.outageCount, 1);
    },
  );

  test(
    'a stale or missing traffic reading does not defer reconnection',
    () async {
      final (c, _, traffic, wifi) = await start();
      await c.monitorWebsite();
      traffic.reading = null;
      await c.monitorWebsite();
      expect(c.outageCount, 1);
      expect(wifi.disconnects, 1);
    },
  );

  test('a hard failure before a timeout round rules out congestion', () async {
    final (c, site, _, wifi) = await start();
    site.respond = (uri) => uri.host == 'www.163.com'
        ? const WebsiteResult(WebsiteOutcome.networkError, Duration.zero)
        : failed;
    await c.monitorWebsite();
    site.respond = (_) => failed;
    await c.monitorWebsite();
    expect(c.downloadRechecking, isFalse);
    expect(c.outageCount, 1);
    expect(wifi.disconnects, 1);
  });

  test('network errors are not treated as congestion', () async {
    final (c, site, _, wifi) = await start();
    site.respond = (_) =>
        const WebsiteResult(WebsiteOutcome.networkError, Duration.zero);
    await c.monitorWebsite();
    await c.monitorWebsite();
    expect(c.outageCount, 1);
    expect(wifi.disconnects, 1);
  });
}
