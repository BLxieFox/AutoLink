import 'dart:async';
import 'dart:ui' show DartPerformanceMode, PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'src/app.dart';
import 'src/activity.dart';
import 'src/controller.dart';
import 'src/desktop.dart';
import 'src/outages.dart';
import 'src/srun.dart';
import 'src/website.dart';

void main(List<String> arguments) {
  WidgetsFlutterBinding.ensureInitialized();
  final desktop = Desktop();
  final dataDirectory = windowsDataDirectory();
  late final LinkController controller;
  final network = SrunService(
    onTrace: (event) => controller.recordTrace(event),
  );
  controller = LinkController(
    WindowsProfileStore(),
    network,
    desktop: desktop,
    downloadMonitor: WindowsDownloadMonitor(),
    websiteProbe: HttpsWebsiteProbe(),
    journal: LocalActivityStore(dataDirectory),
    outageStore: LocalOutageStore(dataDirectory),
  );
  PaintingBinding.instance.imageCache
    ..maximumSize = 2
    ..maximumSizeBytes = 8 * 1024 * 1024;
  final hidden = arguments.contains('--hidden');
  desktop.listen(() => unawaited(controller.refreshStatus()), hidden: hidden);
  void updateMemoryPolicy() {
    final visible = desktop.visible.value;
    PlatformDispatcher.instance.requestDartPerformanceMode(
      visible ? DartPerformanceMode.balanced : DartPerformanceMode.memory,
    );
    unawaited(_limitGraphicsCache(visible));
  }

  desktop.visible.addListener(updateMemoryPolicy);
  updateMemoryPolicy();

  void open() {
    if (!desktop.visible.value) return;
    desktop.visible.removeListener(open);
    runApp(AutoLinkApp(controller: controller, desktop: desktop));
  }

  if (hidden && !desktop.visible.value) {
    // Keep the monitoring service live without constructing the desktop UI.
    desktop.visible.addListener(open);
    runApp(const SizedBox.shrink());
  } else {
    open();
  }
  unawaited(controller.initialize(hiddenLaunch: hidden));
}

// Drop reusable drawing resources in the tray, keeping the network service live.
Future<void> _limitGraphicsCache(bool visible) async {
  try {
    await SystemChannels.skia.invokeMethod<bool>(
      'Skia.setResourceCacheMaxBytes',
      visible ? 12 * 1024 * 1024 : 0,
    );
  } on MissingPluginException {
    // Software rendering may not expose a GPU cache.
  } on PlatformException {
    // Fall back to the engine's cache budget.
  }
}
