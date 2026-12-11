import 'dart:async';

import 'package:flutter/material.dart';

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
    websiteProbe: const HttpsWebsiteProbe(),
    journal: LocalActivityStore(dataDirectory),
    outageStore: LocalOutageStore(dataDirectory),
  );
  desktop.onCheck(() => unawaited(controller.refreshStatus()));
  runApp(AutoLinkApp(controller: controller, desktop: desktop));
  unawaited(
    controller.initialize(hiddenLaunch: arguments.contains('--hidden')),
  );
}
