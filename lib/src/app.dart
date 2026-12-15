import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'activity.dart';
import 'connectivity_strip.dart';
import 'controller.dart';
import 'desktop.dart';
import 'glass.dart';
import 'process_picker.dart';
import 'updater.dart';
import 'outages.dart';
import 'profile.dart';
import 'website.dart';
import 'srun.dart';
import 'traffic.dart';

class AutoLinkApp extends StatefulWidget {
  const AutoLinkApp({
    super.key,
    required this.controller,
    required this.desktop,
  });
  final LinkController controller;
  final Desktop desktop;

  @override
  State<AutoLinkApp> createState() => _AutoLinkAppState();
}

class _AutoLinkAppState extends State<AutoLinkApp> {
  late Appearance look;

  @override
  void initState() {
    super.initState();
    look = widget.controller.profile.appearance;
    widget.controller.addListener(_appearanceChanged);
  }

  @override
  void didUpdateWidget(AutoLinkApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_appearanceChanged);
      look = widget.controller.profile.appearance;
      widget.controller.addListener(_appearanceChanged);
    }
  }

  // A website sample should never regenerate the two Material color schemes.
  void _appearanceChanged() {
    final next = widget.controller.profile.appearance;
    if (next != look) setState(() => look = next);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_appearanceChanged);
    super.dispose();
  }

  static ThemeData _theme(Appearance appearance, Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final color = Color(appearance.accent);
    final palette =
        ColorScheme.fromSeed(seedColor: color, brightness: brightness).copyWith(
          surface: dark ? const Color(0xff172426) : Colors.white,
          onSurface: dark ? const Color(0xffedf5f3) : const Color(0xff13282c),
          onSurfaceVariant: dark
              ? const Color(0xffa7bcb9)
              : const Color(0xff4f686c),
          outlineVariant: dark
              ? const Color(0xff344749)
              : const Color(0xffdce8e8),
        );
    final r = BorderRadius.circular(appearance.radius * .58);
    final glass = appearance.liquidGlass;
    final tint = palette.primary.withValues(alpha: dark ? .76 : .84);
    final controlFill = palette.surface.withValues(alpha: dark ? .56 : .60);
    final controlRim = Color.alphaBlend(
      Colors.white.withValues(alpha: dark ? .19 : .65),
      palette.outlineVariant,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: palette,
      fontFamily: 'Segoe UI',
      fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
      scaffoldBackgroundColor: dark
          ? const Color(0xff101a1c)
          : const Color(0xfff2f7f7),
      visualDensity: appearance.compact
          ? VisualDensity.compact
          : VisualDensity.standard,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: glass ? tint : null,
          foregroundColor: glass ? palette.onPrimary : null,
          side: glass ? BorderSide(color: controlRim) : null,
          padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 15),
          shape: RoundedRectangleBorder(borderRadius: r),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
          backgroundColor: glass ? controlFill : null,
          side: BorderSide(color: glass ? controlRim : palette.outlineVariant),
          shape: RoundedRectangleBorder(borderRadius: r),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(borderRadius: r),
        enabledBorder: OutlineInputBorder(
          borderRadius: r,
          borderSide: BorderSide(color: palette.outlineVariant),
        ),
        filled: true,
        fillColor: glass ? controlFill : palette.surface,
      ),
      chipTheme: glass
          ? ChipThemeData(
              backgroundColor: controlFill,
              selectedColor: palette.primaryContainer.withValues(alpha: .78),
              side: BorderSide(color: controlRim),
            )
          : null,
      segmentedButtonTheme: glass
          ? SegmentedButtonThemeData(
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.selected)
                      ? palette.primaryContainer.withValues(alpha: .83)
                      : controlFill,
                ),
                side: WidgetStatePropertyAll(BorderSide(color: controlRim)),
              ),
            )
          : null,
      dialogTheme: glass
          ? DialogThemeData(
              backgroundColor: palette.surface.withValues(alpha: .96),
              shape: RoundedRectangleBorder(
                borderRadius: r,
                side: BorderSide(color: controlRim),
              ),
            )
          : null,
      popupMenuTheme: glass
          ? PopupMenuThemeData(
              color: palette.surface.withValues(alpha: .96),
              shape: RoundedRectangleBorder(
                borderRadius: r,
                side: BorderSide(color: controlRim),
              ),
            )
          : null,
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'AutoLink',
    debugShowCheckedModeBanner: false,
    theme: _theme(look, Brightness.light),
    darkTheme: _theme(look, Brightness.dark),
    themeMode: switch (look.mode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    },
    home: Workspace(controller: widget.controller, desktop: widget.desktop),
  );
}

extension _Skin on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
}

class Workspace extends StatefulWidget {
  const Workspace({super.key, required this.controller, required this.desktop});
  final LinkController controller;
  final Desktop desktop;
  @override
  State<Workspace> createState() => _WorkspaceState();
}

enum _OutagePeriod {
  today('今天'),
  recent('最近 24 小时'),
  all('全部'),
  custom('自定义时间段');

  const _OutagePeriod(this.label);
  final String label;
}

class _WorkspaceState extends State<Workspace> {
  final _scroll = ScrollController();
  Timer? wifiTimer;
  WifiConnection? wifi;
  String? wifiUnavailable;
  bool wifiKnown = false, wifiLoading = false;
  int page = 0;
  ActivityKind? logFilter;
  final _logSearch = TextEditingController();
  static const _logPageSize = 40;
  int _logRows = _logPageSize;
  _OutagePeriod outagePeriod = _OutagePeriod.today;
  OutageRange customOutageRange = const OutageRange();
  int outageRows = 25;
  bool startup = false, startupBusy = false, startupSupported = true;
  LinkController get c => widget.controller;
  Desktop get desktop => widget.desktop;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAppInfo());
    unawaited(_loadStartup());
    unawaited(refreshWifi());
    if (c.poll) {
      wifiTimer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => unawaited(refreshWifi()),
      );
    }
  }

  @override
  void dispose() {
    wifiTimer?.cancel();
    _scroll.dispose();
    _logSearch.dispose();
    super.dispose();
  }

  Future<void> refreshWifi() async {
    if (wifiLoading) return;
    wifiLoading = true;
    try {
      final current = await desktop.currentWifi();
      if (!mounted) return;
      if (!wifiKnown ||
          wifiUnavailable != null ||
          (wifi == null && current != null) ||
          (wifi != null &&
              (!wifi!.sameAs(current) || wifi!.signal != current?.signal))) {
        setState(() {
          wifi = current;
          wifiKnown = true;
          wifiUnavailable = null;
        });
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      final info = error.code == 'wifi_access'
          ? 'Windows 拒绝读取，检查「设置 → 隐私和安全性 → 位置」'
          : 'Windows WLAN 状态暂不可用';
      if (!wifiKnown || wifiUnavailable != info || wifi != null) {
        setState(() {
          wifi = null;
          wifiKnown = true;
          wifiUnavailable = info;
        });
      }
    } catch (_) {
      if (mounted && !wifiKnown) {
        setState(() {
          wifiKnown = true;
          wifiUnavailable = 'Windows WLAN 状态暂不可用';
        });
      }
    } finally {
      wifiLoading = false;
    }
  }

  Future<void> changeWifi(
    WifiConnection target, {
    required bool reconnect,
  }) async {
    final result = await c.changeLocalWifi(
      desktop,
      target,
      reconnect: reconnect,
    );
    if (!mounted) return;
    await refreshWifi();
    if (!mounted) return;
    message(result.message);
    if (result.ok && !c.busy) unawaited(c.refreshStatus());
  }

  Future<void> confirmWifiReconnect(WifiConnection target) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重连本机 Wi-Fi？'),
        content: Text('会短暂断开并尝试连回 ${target.name}。这不等于注销校园网账号。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('重连'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await changeWifi(target, reconnect: true);
  }

  Future<void> _loadStartup() async {
    try {
      final value = await desktop.startupEnabled();
      if (mounted) setState(() => startup = value);
    } catch (_) {
      if (mounted) setState(() => startupSupported = false);
    }
  }

  void go(int next) {
    if (next == page) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => page = next);
  }

  void message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> save(Profile value, {bool appearanceOnly = false}) async {
    final result = await c.save(value, affectsConnection: !appearanceOnly);
    if (!result) message('无法保存设置，请检查本机配置文件。');
    return result;
  }

  Future<void> setStartup(bool value) async {
    setState(() => startupBusy = true);
    try {
      await desktop.setStartup(value);
      final registered = await desktop.startupEnabled();
      if (!mounted) return;
      setState(() => startup = registered);
      c.recordStartupSetting(value, verified: registered == value);
      if (registered != value) message('未能验证 Windows 自启动，建议检查系统的启动应用设置。');
    } catch (_) {
      c.recordStartupSetting(value, verified: false);
      message('无法更新 Windows 自启动。请确认程序位于固定且较短的路径。');
    } finally {
      if (mounted) setState(() => startupBusy = false);
    }
  }

  Future<void> hide() async {
    try {
      await desktop.hide();
    } catch (_) {
      message('Windows 托盘暂不可用。');
    }
  }

  Future<void> portal() async {
    final config = PortalConfig.parse(c.profile.portal);
    if (config == null) {
      message('请先在「连接设置」填写学校登录入口。');
      return;
    }
    try {
      await desktop.openPortal(config.uri);
    } catch (_) {
      message('无法打开浏览器，请复制设置中的门户地址。');
    }
  }

  static const names = ['连接总览', '校园账号', '连接设置', '外观主题', '诊断日志', '异常统计'];
  static const icons = [
    Icons.space_dashboard_outlined,
    Icons.manage_accounts_outlined,
    Icons.tune_rounded,
    Icons.palette_outlined,
    Icons.receipt_long_outlined,
    Icons.query_stats_rounded,
  ];
  static const subtitles = [
    '一眼掌握校园网连接、自动重连与活动记录。',
    '管理你的校园网凭据与备用连接顺序。',
    '配置校园门户、后台监测与 Windows 自启动。',
    '选择适合你的配色、布局和显示模式。',
    '查看验证、认证、重连和退出记录。',
    '按时间查询断网次数、判定时间和检测到恢复的时间。',
  ];

  DesktopAppInfo? _appInfo;
  ReleaseUpdate? _availableUpdate;
  bool _checkingUpdate = false, _installingUpdate = false;
  double? _updateProgress;
  String? _updateStatus;
  final _updates = const ReleaseUpdateService();

  SurfaceArea _editedArea = SurfaceArea.sidebar;
  SurfaceStyle? _glassDraft;
  double? _shadeDraft;
  bool _choosingFile = false;

  Duration get motion =>
      c.profile.appearance.animations &&
          !MediaQuery.disableAnimationsOf(context)
      ? const Duration(milliseconds: 190)
      : Duration.zero;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) => Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_hasGlassScene)
            GlassScene(
              appearance: c.profile.appearance,
              shade: _shadeDraft ?? c.profile.appearance.wallpaperShade,
              duration: _shadeDraft == null ? motion : Duration.zero,
            ),
          workspaceLayout(),
        ],
      ),
    ),
  );

  Widget workspaceLayout() => LayoutBuilder(
    builder: (context, size) {
      final narrow = size.maxWidth < 930;
      final gap = c.profile.appearance.compact ? 13.0 : 20.0;
      return Row(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(narrow ? 7 : 12, 10, 0, 10),
            child: sidebar(narrow),
          ),
          Expanded(
            child: Column(
              children: [
                header(narrow),
                Expanded(
                  child: Scrollbar(
                    controller: _scroll,
                    child: SingleChildScrollView(
                      controller: _scroll,
                      padding: EdgeInsets.fromLTRB(
                        narrow ? 16 : 35,
                        gap + 5,
                        narrow ? 16 : 35,
                        28,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1200),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 12,
                                runSpacing: 14,
                                children: [
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        names[page],
                                        style: TextStyle(
                                          fontSize: narrow ? 28 : 32,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -.6,
                                        ),
                                      ),
                                      const SizedBox(height: 5),
                                      Text(
                                        subtitles[page],
                                        style: TextStyle(
                                          color:
                                              context.colors.onSurfaceVariant,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (page == 0) dashboardActions(),
                                  if (page == 1)
                                    FilledButton.icon(
                                      onPressed:
                                          editable &&
                                              c.profile.accounts.length < 12
                                          ? () => editAccount()
                                          : null,
                                      icon: const Icon(Icons.add_rounded),
                                      label: const Text('添加账号'),
                                    ),
                                ],
                              ),
                              SizedBox(height: gap),
                              if (c.storageFailed) ...[
                                card(
                                  area: SurfaceArea.storageNotice,
                                  child: Text(
                                    '无法解密或读取现有配置。为避免覆盖数据，已停用保存和自动登录。',
                                    style: TextStyle(
                                      color: context.colors.error,
                                    ),
                                  ),
                                ),
                                SizedBox(height: gap),
                              ],
                              AnimatedSwitcher(
                                duration: motion,
                                layoutBuilder: (current, previous) =>
                                    current ?? const SizedBox.shrink(),
                                transitionBuilder: (child, curve) =>
                                    FadeTransition(
                                      opacity: curve,
                                      child: SlideTransition(
                                        position: Tween(
                                          begin: const Offset(0, .008),
                                          end: Offset.zero,
                                        ).animate(curve),
                                        child: child,
                                      ),
                                    ),
                                child: Column(
                                  key: ValueKey(page),
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: switch (page) {
                                    1 => accounts(gap),
                                    2 => settings(gap),
                                    3 => appearance(gap),
                                    4 => diagnostics(gap),
                                    5 => outageStatistics(gap),
                                    _ => overview(gap),
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );

  bool get _hasGlassScene =>
      c.profile.appearance.hasGlassScene || (_glassDraft?.opacity ?? 1) < 1;

  SurfaceStyle _surfaceStyle(SurfaceArea area) =>
      area == _editedArea && _glassDraft != null
      ? _glassDraft!
      : c.profile.appearance.styleOf(area);

  Color _surfaceColor(Color color, SurfaceArea area) =>
      color.withValues(alpha: _surfaceStyle(area).opacity);

  // Backdrop filtering is intentionally reserved for major, clipped panes.
  // Applying it to every table row and small metric multiplies the desktop
  // compositor's off-screen passes while network status is refreshing.
  static const _blurSurfaces = {
    SurfaceArea.sidebar,
    SurfaceArea.header,
    SurfaceArea.overview,
    SurfaceArea.dashboardMode,
    SurfaceArea.wifi,
    SurfaceArea.websites,
    SurfaceArea.accountList,
    SurfaceArea.accountHelp,
    SurfaceArea.monitorSettings,
    SurfaceArea.portalSettings,
    SurfaceArea.recoverySettings,
    SurfaceArea.windowsSettings,
    SurfaceArea.appUpdates,
    SurfaceArea.wallpaperSettings,
    SurfaceArea.surfaceSettings,
    SurfaceArea.themeMode,
    SurfaceArea.themeColor,
    SurfaceArea.themeLayout,
    SurfaceArea.logEntries,
    SurfaceArea.outageEntries,
  };

  Widget _frost(SurfaceArea area, Widget child, {double corners = 0}) {
    // Always keep the same widget shape while tweaking sliders, so the
    // pointer gesture survives crossing the fully opaque or zero-blur edge.
    return GlassFrame(
      style: _hasGlassScene
          ? SurfaceStyle(
              blur: _blurSurfaces.contains(area) ? _surfaceStyle(area).blur : 0,
              opacity: _surfaceStyle(area).opacity,
            )
          : const SurfaceStyle(blur: 0, opacity: 1),
      radius: corners,
      liquid: c.profile.appearance.liquidGlass,
      child: child,
    );
  }

  bool get editable => c.ready && !c.saving && !c.storageFailed;
  double get radius => c.profile.appearance.radius;
  Widget card({
    required Widget child,
    EdgeInsetsGeometry? padding,
    required SurfaceArea area,
  }) => _frost(
    area,
    AnimatedContainer(
      duration: _glassDraft == null ? motion : Duration.zero,
      padding:
          padding ?? EdgeInsets.all(c.profile.appearance.compact ? 15 : 22),
      decoration: BoxDecoration(
        color: _surfaceColor(context.colors.surface, area),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: context.colors.outlineVariant),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    ),
    corners: radius,
  );

  Widget brandMark() => Container(
    width: 45,
    height: 45,
    decoration: BoxDecoration(
      color: context.colors.primary,
      borderRadius: BorderRadius.circular(13),
    ),
    child: Icon(Icons.wifi_rounded, color: context.colors.onPrimary, size: 26),
  );

  Widget sidebar(bool narrow) {
    final palette = context.colors;
    return _frost(
      SurfaceArea.sidebar,
      Container(
        width: narrow ? 68 : 232,
        decoration: BoxDecoration(
          color: _surfaceColor(palette.surface, SurfaceArea.sidebar),
          border: Border(right: BorderSide(color: palette.outlineVariant)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                narrow ? 9 : 20,
                21,
                narrow ? 9 : 17,
                24,
              ),
              child: Row(
                children: [
                  brandMark(),
                  if (!narrow) ...[
                    const SizedBox(width: 11),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'AutoLink',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -.55,
                            ),
                          ),
                          Text(
                            '校园网连接助手',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (!narrow)
              Padding(
                padding: const EdgeInsets.only(left: 22, bottom: 8),
                child: Text(
                  '工作台',
                  style: TextStyle(
                    color: palette.onSurfaceVariant,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1,
                  ),
                ),
              ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                children: [
                  for (var i = 0; i < names.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Tooltip(
                        message: narrow ? names[i] : '',
                        child: Semantics(
                          button: true,
                          selected: page == i,
                          child: Material(
                            color: page == i
                                ? palette.primaryContainer.withValues(
                                    alpha: .76,
                                  )
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(14),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () => go(i),
                              child: SizedBox(
                                height: 45,
                                child: Row(
                                  mainAxisAlignment: narrow
                                      ? MainAxisAlignment.center
                                      : MainAxisAlignment.start,
                                  children: [
                                    if (!narrow) const SizedBox(width: 13),
                                    Icon(
                                      icons[i],
                                      size: 20,
                                      color: page == i
                                          ? palette.onPrimaryContainer
                                          : palette.onSurfaceVariant,
                                    ),
                                    if (!narrow) ...[
                                      const SizedBox(width: 12),
                                      Text(
                                        names[i],
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: page == i
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: page == i
                                              ? palette.onPrimaryContainer
                                              : palette.onSurface,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 7, 10, 14),
              child: narrow
                  ? IconButton(
                      tooltip: '隐藏到托盘',
                      onPressed: hide,
                      icon: const Icon(Icons.unfold_less_rounded),
                    )
                  : OutlinedButton.icon(
                      onPressed: hide,
                      icon: const Icon(Icons.unfold_less_rounded, size: 18),
                      label: const Text('隐藏到托盘'),
                    ),
            ),
            if (!narrow)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 19),
                child: Text(
                  _appInfo == null
                      ? 'WINDOWS 桌面版'
                      : 'WINDOWS 桌面版  /  v${_appInfo!.version}',
                  style: TextStyle(
                    fontSize: 10,
                    color: palette.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    letterSpacing: .8,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget header(bool narrow) => _frost(
    SurfaceArea.header,
    Container(
      height: 60,
      padding: EdgeInsets.symmetric(horizontal: narrow ? 19 : 35),
      decoration: BoxDecoration(
        color: _surfaceColor(context.colors.surface, SurfaceArea.header),
        border: Border(
          bottom: BorderSide(color: context.colors.outlineVariant),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.radar_rounded, size: 17, color: context.colors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '实时连接监测',
              style: TextStyle(
                fontSize: 12,
                color: context.colors.onSurfaceVariant,
                fontWeight: FontWeight.w600,
                letterSpacing: .15,
              ),
            ),
          ),
          if (!narrow && startup) ...[
            pill('开机启动已登记', Icons.power_settings_new_rounded),
            const SizedBox(width: 8),
          ],
          pill(
            c.profile.autoConnect && !c.storageFailed ? '自动重连已开启' : '自动重连已暂停',
            c.profile.autoConnect && !c.storageFailed
                ? Icons.bolt_rounded
                : Icons.pause_circle_outline,
          ),
        ],
      ),
    ),
  );

  Widget pill(String label, IconData icon) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(
      color: context.colors.secondaryContainer,
      borderRadius: BorderRadius.circular(99),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: context.colors.onSecondaryContainer),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            color: context.colors.onSecondaryContainer,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    ),
  );

  static String time(DateTime? time) => time == null
      ? '—'
      : '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:${time.second.toString().padLeft(2, '0')}';

  Widget dashboardActions() {
    final available = c.ready && !c.busy && !c.saving;
    final session = c.lastPortal;
    final online = session?.state == PortalState.online;
    final knownSession = session?.isIdentifiedSession == true ? session : null;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: available ? () => confirmLogout(knownSession) : null,
          icon: const Icon(Icons.logout, size: 17),
          label: const Text('退出当前登录'),
        ),
        if (c.state == LinkState.unconfirmed ||
            session?.state == PortalState.unavailable ||
            (online && knownSession == null))
          OutlinedButton.icon(
            onPressed: portal,
            icon: const Icon(Icons.open_in_new, size: 17),
            label: const Text('浏览器打开门户'),
          ),
        if (!online &&
            session?.state == PortalState.offline &&
            c.profile.accounts.any((a) => a.enabled))
          OutlinedButton.icon(
            onPressed: available
                ? () => unawaited(c.check(manual: true))
                : null,
            icon: const Icon(Icons.login, size: 17),
            label: const Text('尝试登录'),
          ),
        FilledButton.icon(
          onPressed: available
              ? () {
                  unawaited(refreshWifi());
                  unawaited(c.refreshStatus());
                }
              : null,
          icon: c.busy
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded, size: 19),
          label: Text(c.busy ? '正在处理…' : '立即检查'),
        ),
      ],
    );
  }

  Future<void> confirmLogout(PortalStatus? session) async {
    final targetPortal = c.profile.portal;
    final localWifi = wifi;
    final confirmed = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出当前校园网登录？'),
        content: Text(
          '${session == null ? '目前未识别到登录账号，将重新查询本机会话。' : '当前账号：${session.user}'}\n\n'
          '「退出校园网」尝试门户注销。${localWifi == null ? '' : '「断开本机 Wi-Fi」会断开 ${localWifi.name}，不注销服务器会话。'}两种操作都会暂停 AutoLink 自动认证。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          if (localWifi != null)
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, 'wifi'),
              child: const Text('断开本机 Wi-Fi'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'portal'),
            child: const Text('退出校园网'),
          ),
        ],
      ),
    );
    if (confirmed == null || !mounted) return;
    if (confirmed == 'wifi' && localWifi != null) {
      await changeWifi(localWifi, reconnect: false);
      return;
    }
    if (c.profile.portal != targetPortal) {
      message('校园门户已变更，请重新确认要退出的会话。');
      return;
    }
    final outcome = await c.logoutCurrent(session);
    if (!mounted) return;
    if (outcome.ok) {
      message(outcome.message);
      return;
    }
    final fallbackWifi = wifi;
    final open = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('未确认已退出'),
        content: Text('${outcome.message}\n\n如果学校网页仍显示在线，可打开官方门户退出。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          if (fallbackWifi != null)
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, 'wifi'),
              child: const Text('仅断开本机 Wi-Fi'),
            ),
          FilledButton.tonalIcon(
            onPressed: () => Navigator.pop(ctx, 'portal'),
            icon: const Icon(Icons.open_in_new),
            label: const Text('打开官方门户'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (open == 'wifi' && fallbackWifi != null) {
      await changeWifi(fallbackWifi, reconnect: false);
    } else if (open == 'portal') {
      await portal();
    }
  }

  static String logDate(DateTime value) =>
      '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')} ${time(value)}';
  static String level(ActivityKind value) => switch (value) {
    ActivityKind.info => '信息',
    ActivityKind.success => '成功',
    ActivityKind.warning => '警告',
  };

  List<Widget> outageStatistics(double gap) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final range = switch (outagePeriod) {
      _OutagePeriod.today => OutageRange(start: today, end: tomorrow),
      _OutagePeriod.recent => OutageRange(
        start: now.subtract(const Duration(hours: 24)),
        end: now,
      ),
      _OutagePeriod.all => const OutageRange(),
      _OutagePeriod.custom => customOutageRange,
    };
    final matching = c.outagesIn(range).toList();
    final durations = matching
        .map((item) => item.duration)
        .whereType<Duration>()
        .toList();
    final onTarget = durations
        .where((duration) => duration <= recoveryTarget)
        .length;
    final totalMs = durations.fold<int>(
      0,
      (sum, duration) => sum + duration.inMilliseconds,
    );
    final description = range.start == null
        ? '全部已记录时间'
        : '${logDate(range.start!)} 至 ${logDate(range.end!)}（不含结束时间）';
    return [
      card(
        area: SurfaceArea.outageFilters,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('本时段异常 ${matching.length} 次', '按判定断网的时间计数。持续断网只记一次。'),
            if (durations.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  pill(
                    '平均恢复 ${(totalMs / durations.length / 1000).toStringAsFixed(2)} 秒',
                    Icons.timer_outlined,
                  ),
                  pill(
                    '${recoveryTarget.inSeconds} 秒内恢复 $onTarget / ${durations.length} 次',
                    Icons.bolt_rounded,
                  ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final period in _OutagePeriod.values)
                  ChoiceChip(
                    label: Text(period.label),
                    selected: outagePeriod == period,
                    onSelected: (_) async {
                      if (period == _OutagePeriod.custom) {
                        final selected = await showDialog<OutageRange>(
                          context: context,
                          builder: (_) =>
                              _OutageRangeDialog(initial: customOutageRange),
                        );
                        if (!mounted || selected == null) return;
                        customOutageRange = selected;
                      }
                      setState(() {
                        outagePeriod = period;
                        outageRows = 25;
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              description,
              style: TextStyle(
                fontSize: 12,
                color: context.colors.onSurfaceVariant,
              ),
            ),
            if (c.outageStorageFailed) ...[
              const SizedBox(height: 8),
              Text(
                '异常记录暂时无法读取或保存，当前统计可能不完整。',
                style: TextStyle(color: context.colors.error),
              ),
            ],
          ],
        ),
      ),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.outageEntries,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('异常明细', '显示本机时间；恢复时间为首次重新检测到网站可达的时间。'),
            const SizedBox(height: 8),
            if (matching.isEmpty) Text(c.ready ? '此时段没有异常记录。' : '正在读取异常记录…'),
            for (final event in matching.take(outageRows)) ...[
              Divider(height: 1, color: context.colors.outlineVariant),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  event.recoveredAt == null
                      ? Icons.wifi_off_rounded
                      : Icons.history_rounded,
                  color: event.recoveredAt == null
                      ? context.colors.error
                      : context.colors.primary,
                ),
                title: Text('判定断网 · ${logDate(event.detectedAt)}'),
                trailing: event.duration == null
                    ? null
                    : Text(
                        '${(event.duration!.inMilliseconds / 1000).toStringAsFixed(2)} 秒',
                        style: TextStyle(
                          color: context.colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                subtitle: Text(
                  event.recoveredAt == null
                      ? '尚未检测到恢复'
                      : '检测到恢复 · ${logDate(event.recoveredAt!)}',
                ),
              ),
            ],
            if (matching.length > outageRows)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => outageRows += 25),
                  child: Text('加载更多（已显示 $outageRows / ${matching.length}）'),
                ),
              ),
          ],
        ),
      ),
    ];
  }

  List<Widget> diagnostics(double gap) {
    final events = c.activity;
    final query = _logSearch.text.trim().toLowerCase();
    final rows = events.where((event) {
      if (logFilter != null && event.kind != logFilter) return false;
      return query.isEmpty ||
          event.message.toLowerCase().contains(query) ||
          (event.detail?.toLowerCase().contains(query) ?? false) ||
          logDate(event.time).contains(query);
    }).toList();
    return [
      card(
        area: SurfaceArea.logFilters,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section(
              '本机日志',
              '包含请求步骤、响应码和耗时。保留最近 $activityLimit 条，不记录账号、密码、客户端 IP 或认证查询参数。',
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _logSearch,
              onChanged: (_) => setState(() => _logRows = _logPageSize),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: '搜索消息、详情或时间',
                suffixIcon: _logSearch.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除搜索',
                        onPressed: () => setState(() {
                          _logSearch.clear();
                          _logRows = _logPageSize;
                        }),
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
            ),
            const SizedBox(height: 10),
            if (c.journalFailed)
              Text(
                '日志文件暂时无法读写，以下为当前可用记录。',
                style: TextStyle(color: context.colors.error),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final filter in <ActivityKind?>[
                  null,
                  ...ActivityKind.values,
                ])
                  ChoiceChip(
                    label: Text(filter == null ? '全部' : level(filter)),
                    selected: logFilter == filter,
                    onSelected: (_) => setState(() {
                      logFilter = filter;
                      _logRows = _logPageSize;
                    }),
                  ),
                TextButton.icon(
                  onPressed: rows.isEmpty
                      ? null
                      : () async {
                          try {
                            await Clipboard.setData(
                              ClipboardData(
                                text: rows
                                    .map(
                                      (event) =>
                                          '${logDate(event.time)} [${level(event.kind)}] ${event.message}${event.detail == null ? '' : '\n    ${event.detail}'}',
                                    )
                                    .join('\n'),
                              ),
                            );
                            message('已复制当前筛选结果');
                          } catch (_) {
                            message('无法写入剪贴板');
                          }
                        },
                  icon: const Icon(Icons.copy_outlined, size: 16),
                  label: const Text('复制日志'),
                ),
                TextButton(
                  onPressed: events.isEmpty ? null : clearLogs,
                  child: const Text('清空日志'),
                ),
                Text(
                  '匹配 ${rows.length} / ${events.length} 条',
                  style: TextStyle(
                    fontSize: 12,
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.logEntries,
        child: rows.isEmpty
            ? const Text('没有符合筛选条件的日志。')
            : Column(
                children: [
                  for (final event in rows.take(_logRows)) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            event.kind == ActivityKind.warning
                                ? Icons.info_outline
                                : event.kind == ActivityKind.success
                                ? Icons.check_circle_outline
                                : Icons.circle_outlined,
                            size: 16,
                            color: event.kind == ActivityKind.warning
                                ? context.colors.error
                                : context.colors.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(event.message),
                                if (event.detail case final info?) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    info,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: context.colors.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            logDate(event.time),
                            style: TextStyle(
                              fontSize: 11,
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (event != rows.last)
                      Divider(height: 1, color: context.colors.outlineVariant),
                  ],
                  if (rows.length > _logRows)
                    TextButton(
                      onPressed: () => setState(() => _logRows += _logPageSize),
                      child: Text('加载更多（已显示 $_logRows / ${rows.length}）'),
                    ),
                ],
              ),
      ),
    ];
  }

  Future<void> clearLogs() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空本机日志？'),
        content: const Text('只会删除诊断日志，不会删除异常统计、账号或连接设置。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空日志'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) c.clearActivity();
  }

  Widget wifiCard() {
    final current = wifi;
    final enabled =
        current != null &&
        current.profile.isNotEmpty &&
        c.ready &&
        !c.busy &&
        !c.saving;
    return card(
      area: SurfaceArea.wifi,
      child: Row(
        children: [
          Icon(
            current != null ? Icons.wifi_rounded : Icons.wifi_off_rounded,
            color: context.colors.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: section(
              '当前 Wi-Fi',
              current == null
                  ? (wifiUnavailable ??
                        (wifiKnown
                            ? 'Windows 未连接 Wi-Fi'
                            : '正在读取 Windows Wi-Fi'))
                  : '${current.name} · 信号 ${current.signal}% · Windows 本机连接',
            ),
          ),
          if (current != null)
            OutlinedButton(
              onPressed: enabled ? () => confirmWifiReconnect(current) : null,
              child: const Text('重连 Wi-Fi'),
            ),
        ],
      ),
    );
  }

  Widget websiteCard() {
    final targets = c.websiteTargets;
    final results = c.websiteResults;
    final up = results.values.where((result) => result.reachable).length;
    final colors = context.colors;
    final tint = c.websiteOutageConfirmed ? colors.error : colors.primary;
    final status = results.isEmpty
        ? '等待首次检测'
        : c.websiteOutageConfirmed
        ? '全部不可达 · 已判定断网'
        : c.downloadRechecking
        ? '下载流量较高 · 正在延长复核'
        : up == 0
        ? '本轮全部不可达 · 正在复核'
        : '$up / ${targets.length} 个网站可达';
    return card(
      area: SurfaceArea.websites,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.public_rounded, color: tint),
              const SizedBox(width: 12),
              Expanded(child: section('网站连通性', status)),
              IconButton(
                tooltip: '立即检测网站',
                onPressed: c.ready ? () => unawaited(c.refreshWebsite()) : null,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          if (c.downloadMonitor != null &&
              (c.monitorMode == MonitorMode.daily ||
                  c.profile.modes.overlay)) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                Text(
                  '实时下载 ${c.downloadTraffic == null ? '—' : formatDownload(c.downloadTraffic!.bytesPerSecond, rate: true)}',
                  style: TextStyle(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '实时上传 ${c.downloadTraffic == null ? '—' : formatDownload(c.downloadTraffic!.uploadBytesPerSecond, rate: true)}',
                  style: TextStyle(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '本次已采样接收 ${formatDownload(c.downloadedThisSession)}',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          for (final target in targets) ...[
            Divider(height: 1, color: colors.outlineVariant),
            _websiteRow(target, results[target]),
          ],
          const SizedBox(height: 4),
          Text(
            [
              '上次检测 ${time(c.websiteCheckedAt)}',
              '${websiteInterval.inSeconds} 秒一轮',
              '最近 $websiteHistoryLimit 轮 · 右侧最新',
              if (c.lastRecoveryTime case final elapsed?)
                '上次恢复 ${(elapsed.inMilliseconds / 1000).toStringAsFixed(2)} 秒',
            ].join('  ·  '),
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _websiteRow(Uri target, WebsiteResult? result) {
    final colors = context.colors;
    final color = switch (result?.reachable) {
      true => colors.primary,
      false => colors.error,
      null => colors.onSurfaceVariant,
    };
    final site = Row(
      children: [
        Icon(
          switch (result?.reachable) {
            true => Icons.check_circle_rounded,
            false => Icons.error_outline_rounded,
            null => Icons.schedule_rounded,
          },
          color: color,
          size: 17,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Tooltip(
            message: target.authority,
            child: Text(
              target.authority,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ],
    );
    final details = Wrap(
      spacing: 10,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          result?.outcome.label ?? '待检测',
          style: TextStyle(fontSize: 12, color: color),
        ),
        if (result != null)
          Text(
            result.diagnostics,
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
      ],
    );
    final strip = ConnectivityStrip(rounds: c.historyFor(target));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: LayoutBuilder(
        builder: (_, box) {
          if (box.maxWidth < 630) {
            return Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [site, const SizedBox(height: 4), details],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(flex: 2, child: strip),
              ],
            );
          }
          return Row(
            children: [
              Expanded(flex: 3, child: site),
              const SizedBox(width: 12),
              Expanded(flex: 4, child: strip),
              const SizedBox(width: 18),
              Expanded(
                flex: 4,
                child: Align(alignment: Alignment.centerRight, child: details),
              ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> overview(double gap) {
    final recent = c.activity.take(4).toList();
    final metrics = [
      metric(
        SurfaceArea.portalStatus,
        Icons.router_outlined,
        '校园门户',
        switch (c.lastPortal?.state) {
          PortalState.online => '认证在线',
          PortalState.offline =>
            c.state == LinkState.unconfirmed ? '会话未确认' : '无在线记录',
          PortalState.unavailable =>
            c.lastPortal?.retryAfter != null ? '查询限频' : '会话未确认',
          null => '等待检查',
        },
        PortalConfig.parse(c.profile.portal)?.uri.authority ?? '—',
      ),
      metric(
        SurfaceArea.portalSchedule,
        Icons.schedule_rounded,
        '门户检查周期',
        '${c.profile.interval} 秒',
        '上次检查 ${time(c.lastCheck)}',
      ),
    ];

    return [
      LayoutBuilder(
        builder: (_, box) {
          if (box.maxWidth < 790) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                dashboardMode(),
                SizedBox(height: gap),
                hero(),
                SizedBox(height: gap),
                websiteCard(),
                SizedBox(height: gap),
                wifiCard(),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              dashboardMode(),
              SizedBox(height: gap),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 5, child: hero()),
                  SizedBox(width: gap),
                  Expanded(flex: 6, child: websiteCard()),
                ],
              ),
              SizedBox(height: gap),
              Row(
                children: [
                  Expanded(flex: 5, child: wifiCard()),
                  SizedBox(width: gap),
                  for (var i = 0; i < metrics.length; i++) ...[
                    if (i > 0) SizedBox(width: gap),
                    Expanded(child: metrics[i]),
                  ],
                ],
              ),
            ],
          );
        },
      ),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.summary,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        child: Row(
          children: [
            Icon(Icons.query_stats_rounded, color: context.colors.primary),
            const SizedBox(width: 12),
            Expanded(child: section('网络异常记录', '累计 ${c.outageCount} 次已记录异常')),
            TextButton(onPressed: () => go(5), child: const Text('查看统计')),
          ],
        ),
      ),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.recentActivity,
        padding: const EdgeInsets.fromLTRB(20, 17, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: section('最近活动', '连接监测与恢复操作')),
                TextButton(onPressed: () => go(4), child: const Text('查看日志')),
              ],
            ),
            if (recent.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Text('暂无活动记录。'),
              ),
            for (final event in recent) ...[
              Divider(height: 1, color: context.colors.outlineVariant),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  children: [
                    Icon(
                      switch (event.kind) {
                        ActivityKind.success => Icons.check_circle_outline,
                        ActivityKind.warning => Icons.info_outline_rounded,
                        ActivityKind.info => Icons.circle_outlined,
                      },
                      size: 16,
                      color: event.kind == ActivityKind.warning
                          ? context.colors.error
                          : context.colors.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        event.message,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      time(event.time),
                      style: TextStyle(
                        fontSize: 12,
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    ];
  }

  (String, IconData, String) _headline() {
    // Website rounds run more frequently than portal checks. Keep the portal
    // snapshot for account details, but never let it hide a current outage.
    if (c.websiteResults.isNotEmpty && !c.anyWebsiteReachable) {
      if (c.websiteOutageConfirmed) {
        return (
          '公网连接中断',
          Icons.wifi_off_rounded,
          c.state == LinkState.connecting || c.state == LinkState.cooldown
              ? c.detail
              : c.profile.autoConnect && !c.storageFailed
              ? '所有检测网站均不可达，自动恢复已开启。'
              : '所有检测网站均不可达，自动恢复已暂停。',
        );
      }
      return (
        '正在复核网络',
        Icons.radar_rounded,
        c.downloadRechecking ? '检测到较高下载流量，正在延长复核。' : '本轮网站全部不可达，等待下一轮检测。',
      );
    }
    if (c.anyWebsiteReachable) {
      if (c.state == LinkState.degraded || c.state == LinkState.online) {
        return ('校园网已连接', Icons.wifi_rounded, '校园网认证在线，网站可达');
      }
      if (c.state == LinkState.unavailable || c.state == LinkState.external) {
        return ('公网已连接', Icons.public_rounded, '网站可达，暂时无法连接校园门户。');
      }
    }
    final (title, icon) = switch (c.state) {
      LinkState.initial => ('正在准备连接', Icons.radar_rounded),
      LinkState.online => ('校园网已连接', Icons.wifi_rounded),
      LinkState.degraded => ('校园认证在线', Icons.verified_outlined),
      LinkState.external => ('公网已连接', Icons.public_rounded),
      LinkState.unavailable => ('校园门户不可达', Icons.cloud_off_outlined),
      LinkState.offline => (
        c.profile.autoConnect ? '等待校园网认证' : '未查到校园网会话',
        Icons.wifi_off_rounded,
      ),
      LinkState.unconfirmed => (
        c.internetReachable == true ? '公网可用 · 校园会话未确认' : '校园会话未确认',
        Icons.info_outline_rounded,
      ),
      LinkState.connecting => ('正在恢复连接', Icons.sync_rounded),
      LinkState.cooldown => ('等待下一次重连', Icons.hourglass_bottom_rounded),
    };
    return (title, icon, c.detail);
  }

  Widget hero() {
    final (title, icon, detail) = _headline();
    final accent = HSLColor.fromColor(
      c.websiteOutageConfirmed
          ? context.colors.error
          : Color(c.profile.appearance.accent),
    );
    final end = accent.withSaturation(.57).withLightness(.25).toColor();
    final start = accent.withSaturation(.40).withLightness(.13).toColor();
    final mint = accent.withSaturation(.68).withLightness(.86).toColor();
    return LayoutBuilder(
      builder: (_, box) => _frost(
        SurfaceArea.overview,
        AnimatedContainer(
          duration: _glassDraft == null ? motion : Duration.zero,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius + 3),
            gradient: LinearGradient(
              colors: [
                _surfaceColor(start, SurfaceArea.overview),
                _surfaceColor(end, SurfaceArea.overview),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Stack(
            children: [
              if (box.maxWidth >= 545)
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: box.maxWidth * .43,
                  child: IgnorePointer(
                    child: CustomPaint(painter: _Signal(mint, icon)),
                  ),
                ),
              Padding(
                padding: EdgeInsets.all(box.maxWidth < 545 ? 20 : 27),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: box.maxWidth * (box.maxWidth < 545 ? 1 : .64),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: mint,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              '连接状态  /  NETWORK',
                              style: TextStyle(
                                color: mint,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.15,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 13),
                      AnimatedSwitcher(
                        duration: motion,
                        layoutBuilder: (current, previous) => Stack(
                          alignment: Alignment.centerLeft,
                          children: [...previous, ?current],
                        ),
                        child: Text(
                          title,
                          key: ValueKey(title),
                          style: const TextStyle(
                            fontSize: 32,
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -.4,
                          ),
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(detail, style: TextStyle(fontSize: 13, color: mint)),
                      const SizedBox(height: 17),
                      if (c.currentIdentity case final identity?) ...[
                        Text(
                          '当前登录账号',
                          style: TextStyle(
                            color: mint,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        SelectableText(
                          identity,
                          maxLines: 2,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      Wrap(
                        spacing: 18,
                        runSpacing: 10,
                        children: [
                          heroLabel(
                            Icons.badge_outlined,
                            c.currentIdentity != null
                                ? (c.currentAccount == null
                                      ? '未保存在 AutoLink'
                                      : '已保存在 AutoLink')
                                : (c.lastPortal?.state == PortalState.online
                                      ? '门户未提供账号'
                                      : '未确认在线账号'),
                            mint,
                          ),
                          if (c.nextCheck != null)
                            heroLabel(
                              Icons.schedule,
                              '下次检查 ${time(c.nextCheck)}',
                              mint,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        corners: radius + 3,
      ),
    );
  }

  Widget heroLabel(IconData icon, String text, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 15, color: color),
      const SizedBox(width: 5),
      Flexible(
        child: Text(
          text,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 12),
        ),
      ),
    ],
  );

  Widget metric(
    SurfaceArea area,
    IconData icon,
    String label,
    String value,
    String caption,
  ) => card(
    area: area,
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 13),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 17, color: context.colors.primary),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: context.colors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 7),
        Text(
          value,
          style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          caption,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: context.colors.onSurfaceVariant,
            fontSize: 11,
          ),
        ),
      ],
    ),
  );

  Widget section(String title, String subtitle) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 4),
      Text(
        subtitle,
        style: TextStyle(fontSize: 12, color: context.colors.onSurfaceVariant),
      ),
    ],
  );

  List<Widget> accounts(double gap) => [
    card(
      area: SurfaceArea.accountList,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: section('连接顺序', '通常从上往下尝试；上次可用账号会在本次运行中优先使用。')),
              pill(
                '${c.profile.accounts.where((a) => a.enabled).length} 个已启用',
                Icons.key_outlined,
              ),
            ],
          ),
          const SizedBox(height: 15),
          if (c.profile.accounts.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 27),
              child: Column(
                children: [
                  Container(
                    width: 63,
                    height: 63,
                    decoration: BoxDecoration(
                      color: context.colors.primaryContainer,
                      borderRadius: BorderRadius.circular(19),
                    ),
                    child: Icon(
                      Icons.person_add_alt_1_outlined,
                      color: context.colors.onPrimaryContainer,
                      size: 29,
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    '还没有校园网账号',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '添加常用账号，也可以为它配置备用账号。',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 15),
                  OutlinedButton.icon(
                    onPressed: editable ? () => editAccount() : null,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('添加第一个账号'),
                  ),
                ],
              ),
            ),
          for (var i = 0; i < c.profile.accounts.length; i++) ...[
            Divider(height: 1, color: context.colors.outlineVariant),
            accountRow(i),
          ],
        ],
      ),
    ),
    SizedBox(height: gap),
    card(
      area: SurfaceArea.accountHelp,
      child: Row(
        children: [
          Icon(Icons.lock_outline, color: context.colors.primary),
          const SizedBox(width: 12),
          Expanded(
            child: section(
              '凭据保存在本机',
              '账号和密码由当前 Windows 用户的 DPAPI 保护，不会写入活动记录。',
            ),
          ),
        ],
      ),
    ),
  ];

  Widget accountRow(int index) {
    final account = c.profile.accounts[index];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          CircleAvatar(
            radius: 17,
            backgroundColor: context.colors.primaryContainer,
            foregroundColor: context.colors.onPrimaryContainer,
            child: Text('${index + 1}', style: const TextStyle(fontSize: 12)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  account.name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  c.currentAccount?.id == account.id
                      ? '${account.masked} · 在线'
                      : '${account.masked} · ${account.enabled ? '已启用' : '已暂停'}',
                  style: TextStyle(
                    fontSize: 12,
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Tooltip(
            message: account.enabled ? '停用账号' : '启用账号',
            child: Switch(
              value: account.enabled,
              onChanged: !editable
                  ? null
                  : (value) => save(
                      c.profile.copyWith(
                        accounts: [...c.profile.accounts]
                          ..[index] = account.withEnabled(value),
                      ),
                    ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: '账号操作',
            enabled: editable,
            onSelected: (action) async {
              if (action == 'edit') {
                await editAccount(account);
                return;
              }
              if (action == 'delete') {
                await deleteAccount(account);
                return;
              }
              final accounts = [...c.profile.accounts];
              final i = accounts.indexWhere((a) => a.id == account.id);
              if (i < 0) return;
              final destination = i + (action == 'up' ? -1 : 1);
              if (destination >= 0 && destination < accounts.length) {
                accounts.insert(destination, accounts.removeAt(i));
                await save(c.profile.copyWith(accounts: accounts));
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('编辑账号')),
              PopupMenuItem(
                value: 'up',
                enabled: index > 0,
                child: const Text('提高优先级'),
              ),
              PopupMenuItem(
                value: 'down',
                enabled: index + 1 < c.profile.accounts.length,
                child: const Text('降低优先级'),
              ),
              const PopupMenuItem(value: 'delete', child: Text('删除账号')),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> editAccount([CampusAccount? account]) async {
    c.setAccountEditing(true);
    try {
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _AccountDialog(
          account: account,
          existing: c.profile.accounts
              .where((a) => a.id != account?.id)
              .map((a) => a.user)
              .toSet(),
          saveAccount: (candidate) async {
            if (account == null ||
                candidate.user != account.user ||
                candidate.password != account.password) {
              final result = await c.validateAccount(candidate);
              if (!result.ok) return result;
            }
            final list = [...c.profile.accounts];
            final index = list.indexWhere((a) => a.id == candidate.id);
            if (index < 0) {
              list.add(candidate);
            } else {
              list[index] = candidate;
            }
            return await c.save(c.profile.copyWith(accounts: list))
                ? const ActionOutcome(true, '账号已保存')
                : const ActionOutcome(false, '配置保存失败，原账号设置未修改。');
          },
        ),
      );
      if (saved == true && mounted) message('账号已保存');
    } finally {
      c.setAccountEditing(false);
    }
  }

  Future<void> deleteAccount(CampusAccount account) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除账号？'),
        content: Text('“${account.name}”将从此设备移除，不会注销当前校园网会话。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      await save(
        c.profile.copyWith(
          accounts: c.profile.accounts
              .where((a) => a.id != account.id)
              .toList(),
        ),
      );
    }
  }

  String get _modeLabel => c.monitorMode == MonitorMode.game ? '游戏模式' : '日常模式';

  Widget dashboardMode() {
    final modes = c.profile.modes;
    final manualLabel = modes.manual == MonitorMode.daily ? '日常模式' : '游戏模式';
    return card(
      area: SurfaceArea.dashboardMode,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 14,
        runSpacing: 8,
        children: [
          section(
            '监测模式',
            c.gameTriggered
                ? '当前：游戏模式（自动） · 游戏退出后恢复$manualLabel'
                : c.monitorMode == MonitorMode.game
                ? '当前：$_modeLabel · 不等待下载流量复核'
                : '当前：$_modeLabel · 启用下载误报保护',
          ),
          SizedBox(
            width: 242,
            child: SegmentedButton<MonitorMode>(
              segments: const [
                ButtonSegment(
                  value: MonitorMode.daily,
                  icon: Icon(Icons.shield_outlined),
                  label: Text('日常模式'),
                ),
                ButtonSegment(
                  value: MonitorMode.game,
                  icon: Icon(Icons.sports_esports_outlined),
                  label: Text('游戏模式'),
                ),
              ],
              selected: {modes.manual},
              onSelectionChanged: editable
                  ? (v) => saveModes(modes.copyWith(manual: v.single))
                  : null,
            ),
          ),
        ],
      ),
    );
  }

  Future<bool> saveModes(ModeSettings modes) =>
      save(c.profile.copyWith(modes: modes), appearanceOnly: true);

  Widget modeSettings() {
    final modes = c.profile.modes;
    return card(
      area: SurfaceArea.monitorSettings,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section('游戏进程与悬浮窗', '在主页手动切换监测模式，在这里配置自动切换规则。'),
          const SizedBox(height: 8),
          toggle(
            '启动游戏时自动切换',
            '每秒检查一次本机进程；最后一个匹配游戏退出后恢复主页选择的手动模式。',
            modes.autoGame,
            editable ? (v) => saveModes(modes.copyWith(autoGame: v)) : null,
          ),
          Text(
            '按 EXE 文件名匹配，不区分大小写；请添加游戏本体，而不是启动器。',
            style: TextStyle(
              color: context.colors.onSurfaceVariant,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 9),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final name in modes.games)
                InputChip(
                  label: Text(name, overflow: TextOverflow.ellipsis),
                  deleteButtonTooltipMessage: '移除 $name',
                  onDeleted: editable
                      ? () => saveModes(
                          modes.copyWith(
                            games: modes.games
                                .where((game) => game != name)
                                .toList(),
                          ),
                        )
                      : null,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed:
                    editable &&
                        !_choosingFile &&
                        modes.games.length < maxGameRules
                    ? scanGames
                    : null,
                icon: const Icon(Icons.manage_search_rounded),
                label: const Text('扫描运行中进程'),
              ),
              OutlinedButton.icon(
                onPressed:
                    editable &&
                        !_choosingFile &&
                        modes.games.length < maxGameRules
                    ? () => addGame(browse: true)
                    : null,
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('选择游戏 EXE'),
              ),
              TextButton.icon(
                onPressed:
                    editable &&
                        !_choosingFile &&
                        modes.games.length < maxGameRules
                    ? () => addGame(browse: false)
                    : null,
                icon: const Icon(Icons.edit_outlined),
                label: const Text('手动输入进程名'),
              ),
            ],
          ),
          const Divider(),
          toggle(
            '流量悬浮窗',
            '主屏右上角显示实时下载和上传；不抢焦点、不拦截点击。游戏模式下只显示，不用于断网判断。',
            modes.overlay,
            editable ? (v) => saveModes(modes.copyWith(overlay: v)) : null,
          ),
        ],
      ),
    );
  }

  Future<String?> _pickFile(Future<String?> Function() pick) async {
    if (_choosingFile) return null;
    setState(() => _choosingFile = true);
    try {
      return await pick();
    } catch (_) {
      message('无法打开系统文件选择器。');
      return null;
    } finally {
      if (mounted) setState(() => _choosingFile = false);
    }
  }

  Future<void> addGame({required bool browse}) async {
    final input = browse
        ? await _pickFile(desktop.pickGame)
        : await showDialog<String>(
            context: context,
            builder: (ctx) => _InputDialog(
              title: '添加游戏进程',
              initial: '',
              label: 'EXE 文件名',
              hint: '示例：game.exe',
              validate: (value) => parseGameExecutable(value ?? '') == null
                  ? '请输入有效的 .exe 文件名'
                  : null,
            ),
          );
    if (!mounted || !editable || input == null) return;
    final name = parseGameExecutable(input);
    final modes = c.profile.modes;
    if (name == null) {
      message('请选择有效的 .exe 文件。');
    } else if (modes.games.contains(name)) {
      message('该游戏进程已添加。');
    } else if (modes.games.length < maxGameRules) {
      await saveModes(modes.copyWith(games: [...modes.games, name]));
    }
  }

  Future<void> scanGames() async {
    final existing = c.profile.modes.games.toSet();
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (_) => RunningProcessPicker(
        scan: desktop.runningExecutables,
        existing: existing,
        limit: maxGameRules - existing.length,
      ),
    );
    if (!mounted || !editable || picked == null || picked.isEmpty) return;
    final modes = c.profile.modes;
    final games = {...modes.games, ...picked}.take(maxGameRules).toList();
    await saveModes(modes.copyWith(games: games));
  }

  Future<void> _loadAppInfo() async {
    try {
      final info = await desktop.appInfo();
      if (mounted) setState(() => _appInfo = info);
    } catch (_) {
      // The connection monitor can still run when version discovery fails.
    }
  }

  Future<void> _checkUpdates() async {
    if (_checkingUpdate || _installingUpdate) return;
    setState(() {
      _checkingUpdate = true;
      _updateStatus = '正在检查 GitHub 正式版本…';
    });
    try {
      final info = _appInfo ?? await desktop.appInfo();
      final release = await _updates.check(info.version);
      if (!mounted) return;
      setState(() {
        _appInfo = info;
        _availableUpdate = release;
        _updateStatus = release == null
            ? '已是最新正式版。'
            : '可更新到 v${release.version}。';
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _availableUpdate = null;
          _updateStatus = '检查失败。请确认可以访问 GitHub，或打开发布页查看。';
        });
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _installUpdate(ReleaseUpdate update) async {
    if (_checkingUpdate || _installingUpdate || _appInfo?.installed != true) {
      return;
    }
    final agreed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('更新到 v${update.version}？'),
        content: const Text(
          '下载并校验成功后，AutoLink 会退出并打开安装向导。更新期间监测和自动重连会暂停，建议结束游戏后再安装。现有账号和设置会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('稍后'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('下载并安装'),
          ),
        ],
      ),
    );
    if (!mounted || agreed != true || _checkingUpdate || _installingUpdate) {
      return;
    }
    setState(() {
      _installingUpdate = true;
      _updateProgress = 0;
      _updateStatus = '正在下载并校验安装包…';
    });
    File? staged;
    try {
      staged = await _updates.download(
        update,
        onProgress: (v) {
          if (mounted) setState(() => _updateProgress = v);
        },
      );
      await desktop.installUpdate(update, staged);
    } catch (_) {
      if (staged != null) {
        try {
          await staged.delete();
          await staged.parent.delete();
        } catch (_) {
          // The installer may already be open and holding the file.
        }
      }
      if (mounted) {
        setState(() {
          _updateStatus = '下载、校验或启动安装失败。未通过校验的安装包不会运行，可以重试或从发布页手动更新。';
          _installingUpdate = false;
          _updateProgress = null;
        });
      }
    }
  }

  Widget appUpdateSettings() {
    final info = _appInfo;
    final update = _availableUpdate;
    final canAct = !_checkingUpdate && !_installingUpdate;
    return card(
      area: SurfaceArea.appUpdates,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section(
            '应用更新',
            info == null
                ? '从 GitHub 查询稳定版更新。'
                : '当前 v${info.version} · ${info.installed ? '安装版支持应用内更新' : '便携版请从发布页手动更新'}',
          ),
          if (_updateStatus case final status?)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(status),
            ),
          if (_installingUpdate || _checkingUpdate)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: LinearProgressIndicator(
                value: _installingUpdate ? _updateProgress : null,
              ),
            ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: canAct ? _checkUpdates : null,
                icon: const Icon(Icons.system_update_alt_rounded),
                label: const Text('检查更新'),
              ),
              if (info?.installed == true && update != null)
                FilledButton.icon(
                  onPressed: canAct ? () => _installUpdate(update) : null,
                  icon: const Icon(Icons.download_rounded),
                  label: Text('安装 v${update.version}'),
                ),
              TextButton(
                onPressed: () async {
                  try {
                    await desktop.openPortal(updateReleasesPage);
                  } catch (_) {
                    message('无法打开发布页。');
                  }
                },
                child: const Text('打开 GitHub 发布页'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> settings(double gap) {
    final p = c.profile;
    final config = PortalConfig.parse(p.portal);
    return [
      modeSettings(),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.portalSettings,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('深澜校园门户', '认证请求只发往配置的入口，不跟随重定向。'),
            const SizedBox(height: 12),
            SelectableText(
              config == null ? '尚未配置 · 请填写学校提供的深澜入口' : p.portal,
              style: TextStyle(color: context.colors.primary, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: editable ? editPortal : null,
                  icon: const Icon(Icons.edit_outlined, size: 17),
                  label: const Text('编辑入口'),
                ),
                OutlinedButton.icon(
                  onPressed: config == null ? null : portal,
                  icon: const Icon(Icons.open_in_new, size: 17),
                  label: const Text('浏览器打开'),
                ),
              ],
            ),
            if (config != null && config.isHttp) ...[
              const SizedBox(height: 10),
              Divider(color: context.colors.outlineVariant),
              toggle(
                '允许此 HTTP 门户自动登录',
                'HTTP 不加密传输，深澜的协议编码不能代替 HTTPS。仅在信任的校网内启用。',
                p.httpConsent,
                editable
                    ? (value) async {
                        if (!value) {
                          await save(c.profile.copyWith(httpConsent: false));
                          return;
                        }
                        final accepted = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('确认信任此门户？'),
                            content: Text(
                              '即将允许 AutoLink 在 ${config.uri.authority} 使用保存的账号进行认证。HTTP 无法验证对端身份，也无法防止校网内的监听或篡改。若学校提供可信的 HTTPS 入口，请优先使用。',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('取消'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('我信任此门户'),
                              ),
                            ],
                          ),
                        );
                        if (accepted == true &&
                            mounted &&
                            c.profile.portal == p.portal) {
                          await save(c.profile.copyWith(httpConsent: true));
                        }
                      }
                    : null,
              ),
            ],
          ],
        ),
      ),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.recoverySettings,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('网站连通性与恢复', '每秒并行检测；连续两轮全部失败才判定断网。'),
            const SizedBox(height: 8),
            SelectableText(p.websites.join('\n')),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: editable ? editWebsite : null,
                icon: const Icon(Icons.edit_outlined, size: 17),
                label: const Text('编辑检测网站列表'),
              ),
            ),
            Divider(color: context.colors.outlineVariant),
            const SizedBox(height: 8),
            toggle(
              '自动恢复连接',
              '确认断网后马上尝试恢复 Wi-Fi，目标 3 秒；需要校园认证时耗时可能更长。',
              p.autoConnect,
              editable
                  ? (value) => save(c.profile.copyWith(autoConnect: value))
                  : null,
            ),
            toggle(
              '允许切换备用账号',
              '当前账号被拒绝或重试后仍未上线时，再尝试下一账号。',
              p.fallback,
              editable
                  ? (value) => save(c.profile.copyWith(fallback: value))
                  : null,
            ),
            Divider(color: context.colors.outlineVariant),
            choice('门户检查间隔', p.interval, {
              5: '5 秒',
              10: '10 秒',
              15: '15 秒',
              30: '30 秒',
              60: '60 秒',
              120: '120 秒',
            }, (v) => save(c.profile.copyWith(interval: v))),
            choice('每个账号最多尝试', p.attempts, {
              1: '1 次',
              2: '2 次',
              3: '3 次',
            }, (v) => save(c.profile.copyWith(attempts: v))),
            choice('重连失败冷却', p.cooldown, {
              30: '30 秒',
              60: '1 分钟',
              120: '2 分钟',
              300: '5 分钟',
              600: '10 分钟',
            }, (v) => save(c.profile.copyWith(cooldown: v))),
          ],
        ),
      ),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.windowsSettings,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('Windows 集成', '关闭主窗口会隐藏到系统托盘；完全退出请使用托盘菜单。'),
            const SizedBox(height: 8),
            toggle(
              'Windows 登录后启动',
              startup
                  ? '已为当前版本登记。下次登录 Windows 时将静默进入托盘。'
                  : '开启后随当前 Windows 用户登录启动，无需打开主窗口。',
              startup,
              startupSupported && !startupBusy ? setStartup : null,
            ),
          ],
        ),
      ),
      SizedBox(height: gap),
      appUpdateSettings(),
    ];
  }

  Future<void> editWebsite() async {
    List<Uri>? parse(String input) => parseWebsiteList(input.split('\n'));
    final input = await showDialog<String>(
      context: context,
      builder: (_) => _InputDialog(
        title: '编辑检测网站列表',
        initial: c.profile.websites.join('\n'),
        label: '每行一个域名或 HTTPS 地址',
        hint: '请输入 2–$maxWebsites 个不同域名，不带参数或凭据。',
        maxLines: maxWebsites,
        validate: (value) =>
            parse(value ?? '') == null ? '请检查网站数量、格式及是否存在重复域名' : null,
      ),
    );
    if (!mounted || input == null) return;
    final targets = parse(input);
    if (targets != null) {
      await save(
        c.profile.copyWith(websites: targets.map((u) => u.toString()).toList()),
      );
    }
  }

  Future<void> editPortal() async {
    final p = c.profile;
    final input = await showDialog<String>(
      context: context,
      builder: (_) => _InputDialog(
        title: '编辑校园门户',
        initial: p.portal,
        label: '深澜登录入口（包含 ac_id）',
        hint: '支持可信 HTTPS；HTTP 仅支持私有 IPv4 门户。',
        validate: (value) => PortalConfig.parse(value ?? '') == null
            ? '请输入有效的深澜门户地址和 ac_id'
            : null,
      ),
    );
    if (input != null && mounted && input != p.portal) {
      await save(c.profile.copyWith(portal: input, httpConsent: false));
    }
  }

  Widget toggle(
    String title,
    String description,
    bool value,
    ValueChanged<bool>? changed,
  ) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(
      title,
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    ),
    subtitle: Text(
      description,
      style: TextStyle(fontSize: 12, color: context.colors.onSurfaceVariant),
    ),
    value: value,
    onChanged: changed,
  );

  Widget choice(
    String title,
    int value,
    Map<int, String> options,
    ValueChanged<int> changed,
  ) => Row(
    children: [
      Expanded(child: Text(title)),
      DropdownButton<int>(
        value: options.containsKey(value) ? value : null,
        items: options.entries
            .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
            .toList(),
        onChanged: !editable
            ? null
            : (v) {
                if (v != null) changed(v);
              },
      ),
    ],
  );

  Future<bool> saveLook(Appearance value) =>
      save(c.profile.copyWith(appearance: value), appearanceOnly: true);

  static const _surfaceNames = {
    SurfaceArea.sidebar: '导航侧栏',
    SurfaceArea.header: '顶部栏',
    SurfaceArea.overview: '主连接状态卡',
    SurfaceArea.wifi: 'Wi-Fi 卡片',
    SurfaceArea.websites: '网站与速率卡片',
    SurfaceArea.summary: '主页 · 异常统计',
    SurfaceArea.portalStatus: '主页 · 校园门户',
    SurfaceArea.portalSchedule: '主页 · 门户检查周期',
    SurfaceArea.recentActivity: '主页 · 最近活动',
    SurfaceArea.accountList: '账号 · 连接顺序',
    SurfaceArea.accountHelp: '账号 · 使用说明',
    SurfaceArea.dashboardMode: '主页 · 监测模式',
    SurfaceArea.monitorSettings: '设置 · 游戏进程与悬浮窗',
    SurfaceArea.portalSettings: '设置 · 深澜校园门户',
    SurfaceArea.recoverySettings: '设置 · 网站连通性与恢复',
    SurfaceArea.appUpdates: '设置 · 应用更新',
    SurfaceArea.windowsSettings: '设置 · Windows 集成',
    SurfaceArea.wallpaperSettings: '外观 · 背景壁纸',
    SurfaceArea.surfaceSettings: '外观 · 分区域外观',
    SurfaceArea.themeMode: '外观 · 显示模式',
    SurfaceArea.themeColor: '外观 · 主题色',
    SurfaceArea.themeLayout: '外观 · 界面细节',
    SurfaceArea.logFilters: '日志 · 筛选与操作',
    SurfaceArea.logEntries: '日志 · 记录列表',
    SurfaceArea.outageFilters: '统计 · 时间范围',
    SurfaceArea.outageEntries: '统计 · 异常明细',
    SurfaceArea.storageNotice: '配置异常提示',
  };

  Future<void> changeWallpaper() async {
    final path = await _pickFile(desktop.pickWallpaper);
    if (path == null || !mounted || !editable) return;
    try {
      final stat = await File(path).stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size <= 0 ||
          stat.size > 32 * 1024 * 1024) {
        message('请选择小于 32 MiB 的本地图片。');
        return;
      }
      if (mounted && editable) {
        await saveLook(c.profile.appearance.copyWith(wallpaper: path));
      }
    } catch (_) {
      message('无法读取这张图片。');
    }
  }

  Widget wallpaperSettings() {
    final look = c.profile.appearance;
    final path = look.wallpaper;
    final value = _shadeDraft ?? look.wallpaperShade;
    return card(
      area: SurfaceArea.wallpaperSettings,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section('背景壁纸', '使用本地 JPG、PNG、WebP 或 BMP，自动铺满窗口。移动或删除图片后使用纯色背景。'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: editable && !_choosingFile ? changeWallpaper : null,
                icon: const Icon(Icons.wallpaper_outlined),
                label: Text(path.isEmpty ? '选择壁纸' : '更换壁纸'),
              ),
              if (path.isNotEmpty)
                TextButton(
                  onPressed: editable
                      ? () => saveLook(look.copyWith(wallpaper: ''))
                      : null,
                  child: const Text('清除壁纸'),
                ),
            ],
          ),
          if (path.isNotEmpty) ...[
            Text(
              path.split(RegExp(r'[/\\]')).last,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            _styleSlider(
              '壁纸遮罩',
              value,
              enabled: editable,
              onChanged: (v) => setState(() => _shadeDraft = v),
              onEnd: (v) async {
                await saveLook(
                  c.profile.appearance.copyWith(wallpaperShade: v),
                );
                if (mounted) setState(() => _shadeDraft = null);
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _styleSlider(
    String title,
    double value, {
    double max = 1,
    required bool enabled,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onEnd,
  }) {
    final label = max == 1
        ? '${(value * 100).round()}%'
        : '${value.round()} px';
    return Row(
      children: [
        SizedBox(width: 72, child: Text(title)),
        Expanded(
          child: Slider(
            value: value,
            max: max,
            divisions: max == 1 ? 100 : 30,
            label: label,
            semanticFormatterCallback: (_) => '$title $label',
            onChanged: enabled ? onChanged : null,
            onChangeEnd: enabled ? onEnd : null,
          ),
        ),
        SizedBox(width: 52, child: Text(label, textAlign: TextAlign.end)),
      ],
    );
  }

  Widget glassSettings() {
    final current = _surfaceStyle(_editedArea);
    return card(
      area: SurfaceArea.surfaceSettings,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section('分区域外观', '分别调整各区域的背景模糊和不透明度；文字保持清晰。没有壁纸时使用内置渐变。'),
          toggle(
            '液态玻璃',
            '全局启用半透、折光边缘和柔和高光；独立设置过的区域仍保留原值。',
            c.profile.appearance.liquidGlass,
            editable
                ? (v) => saveLook(c.profile.appearance.copyWith(liquidGlass: v))
                : null,
          ),
          const SizedBox(height: 12),
          DropdownButton<SurfaceArea>(
            isExpanded: true,
            menuMaxHeight: 420,
            value: _editedArea,
            items: [
              for (final entry in _surfaceNames.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text(entry.value, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: editable
                ? (area) {
                    if (area != null) {
                      setState(() {
                        _editedArea = area;
                        _glassDraft = null;
                      });
                    }
                  }
                : null,
          ),
          _styleSlider(
            '模糊强度',
            current.blur,
            max: 30,
            enabled: editable,
            onChanged: (v) => setState(
              () =>
                  _glassDraft = SurfaceStyle(blur: v, opacity: current.opacity),
            ),
            onEnd: (v) => _saveGlass(
              SurfaceStyle(
                blur: v,
                opacity: _surfaceStyle(_editedArea).opacity,
              ),
            ),
          ),
          _styleSlider(
            '不透明度',
            current.opacity,
            enabled: editable,
            onChanged: (v) => setState(
              () => _glassDraft = SurfaceStyle(blur: current.blur, opacity: v),
            ),
            onEnd: (v) => _saveGlass(
              SurfaceStyle(blur: _surfaceStyle(_editedArea).blur, opacity: v),
            ),
          ),
          const SizedBox(height: 9),
          if (_hasGlassScene)
            _frost(
              _editedArea,
              Container(
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 14,
                ),
                decoration: BoxDecoration(
                  color: _surfaceColor(
                    _editedArea == SurfaceArea.overview
                        ? context.colors.inverseSurface
                        : context.colors.surface,
                    _editedArea,
                  ),
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: context.colors.outlineVariant),
                ),
                child: Text(
                  '实时预览 · ${_surfaceNames[_editedArea]}',
                  style: TextStyle(
                    color: _editedArea == SurfaceArea.overview
                        ? context.colors.onInverseSurface
                        : context.colors.onSurface,
                  ),
                ),
              ),
              corners: radius,
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed:
                  editable &&
                      c.profile.appearance.surfaces.containsKey(_editedArea)
                  ? () => _saveGlass(null)
                  : null,
              child: const Text('重置此区域'),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _saveGlass(SurfaceStyle? style) async {
    final look = c.profile.appearance;
    final values = {...look.surfaces};
    if (style == null) {
      values.remove(_editedArea);
    } else {
      values[_editedArea] = style;
    }
    await saveLook(look.copyWith(surfaces: values));
    if (mounted) setState(() => _glassDraft = null);
  }

  List<Widget> appearance(double gap) {
    final look = c.profile.appearance;
    final hex =
        '#${(look.accent & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    return [
      wallpaperSettings(),
      SizedBox(height: gap),
      glassSettings(),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.themeMode,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('显示模式', '跟随 Windows 设置，或为 AutoLink 单独选择模式。'),
            const SizedBox(height: 13),
            Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                    value: 'system',
                    icon: Icon(Icons.desktop_windows_outlined),
                    label: Text('跟随系统'),
                  ),
                  ButtonSegment(
                    value: 'light',
                    icon: Icon(Icons.light_mode_outlined),
                    label: Text('浅色'),
                  ),
                  ButtonSegment(
                    value: 'dark',
                    icon: Icon(Icons.dark_mode_outlined),
                    label: Text('深色'),
                  ),
                ],
                selected: {
                  const {'light', 'dark'}.contains(look.mode)
                      ? look.mode
                      : 'system',
                },
                onSelectionChanged: !editable
                    ? null
                    : (s) => save(
                        c.profile.copyWith(
                          appearance: look.copyWith(mode: s.single),
                        ),
                        appearanceOnly: true,
                      ),
              ),
            ),
          ],
        ),
      ),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.themeColor,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('主题色', '从预置配色中挑选，也可输入任意 HEX 色值。'),
            const SizedBox(height: 15),
            Wrap(
              spacing: 12,
              runSpacing: 10,
              children: [
                for (final (value, label) in const [
                  (0xff147d6c, '青黛'),
                  (0xff365fb0, '海蓝'),
                  (0xff7253a5, '暮紫'),
                  (0xffa4456b, '莓红'),
                  (0xff9d581e, '琥珀'),
                  (0xff51666d, '石墨'),
                ])
                  Tooltip(
                    message: label,
                    child: Semantics(
                      label: label,
                      selected: look.accent == value,
                      button: true,
                      child: SizedBox.square(
                        dimension: 46,
                        child: Material(
                          color: Color(value),
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: !editable
                                ? null
                                : () => save(
                                    c.profile.copyWith(
                                      appearance: look.copyWith(accent: value),
                                    ),
                                    appearanceOnly: true,
                                  ),
                            child: look.accent == value
                                ? const Icon(
                                    Icons.check,
                                    color: Colors.white,
                                    size: 19,
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                OutlinedButton.icon(
                  onPressed: editable ? () => customColor(hex) : null,
                  icon: const Icon(Icons.colorize_rounded),
                  label: Text(hex),
                ),
              ],
            ),
          ],
        ),
      ),
      SizedBox(height: gap),
      card(
        area: SurfaceArea.themeLayout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('界面细节', '调整卡片圆角、内容密度和动效。'),
            toggle(
              '界面动效',
              '页面、状态和平滑过渡；始终遵守系统的减少动画设置。',
              look.animations,
              editable ? (v) => saveLook(look.copyWith(animations: v)) : null,
            ),
            Row(
              children: [
                const Text('卡片圆角'),
                Expanded(
                  child: _RadiusSlider(
                    value: look.radius,
                    enabled: editable,
                    onChange: (value) => save(
                      c.profile.copyWith(
                        appearance: look.copyWith(radius: value),
                      ),
                      appearanceOnly: true,
                    ),
                  ),
                ),
                Text('${look.radius.round()} px'),
              ],
            ),
            toggle(
              '紧凑布局',
              '缩小卡片留白与控件间距。',
              look.compact,
              editable
                  ? (v) => save(
                      c.profile.copyWith(appearance: look.copyWith(compact: v)),
                      appearanceOnly: true,
                    )
                  : null,
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: editable
                    ? () => save(
                        c.profile.copyWith(appearance: const Appearance()),
                        appearanceOnly: true,
                      )
                    : null,
                child: const Text('恢复默认外观'),
              ),
            ),
          ],
        ),
      ),
    ];
  }

  Future<void> customColor(String hex) async {
    final input = await showDialog<String>(
      context: context,
      builder: (_) => _InputDialog(
        title: '自定义主题色',
        initial: hex,
        label: 'HEX 色值',
        hint: '例如 #147D6C',
        validate: (value) =>
            RegExp(r'^#?[a-fA-F0-9]{6}$').hasMatch(value?.trim() ?? '')
            ? null
            : '输入 6 位十六进制色值',
      ),
    );
    if (input != null && mounted) {
      await save(
        c.profile.copyWith(
          appearance: c.profile.appearance.copyWith(
            accent:
                0xff000000 | int.parse(input.replaceFirst('#', ''), radix: 16),
          ),
        ),
        appearanceOnly: true,
      );
    }
  }
}

class _AccountDialog extends StatefulWidget {
  const _AccountDialog({
    this.account,
    required this.existing,
    required this.saveAccount,
  });
  final Future<ActionOutcome> Function(CampusAccount) saveAccount;
  final CampusAccount? account;
  final Set<String> existing;
  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  final form = GlobalKey<FormState>();
  late final user = TextEditingController(text: widget.account?.user);
  late final label = TextEditingController(text: widget.account?.label);
  final password = TextEditingController();
  bool reveal = false, working = false;
  String? error;
  @override
  void dispose() {
    user.dispose();
    label.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (working || !form.currentState!.validate()) return;
    setState(() {
      working = true;
      error = null;
    });
    final result = await widget.saveAccount(
      CampusAccount(
        id:
            widget.account?.id ??
            DateTime.now().microsecondsSinceEpoch.toString(),
        user: user.text.trim(),
        password: password.text.isEmpty
            ? widget.account!.password
            : password.text,
        label: label.text.trim(),
        enabled: widget.account?.enabled ?? true,
      ),
    );
    if (!mounted) return;
    if (result.ok) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      working = false;
      error = result.message;
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !working,
    child: AlertDialog(
      title: Text(widget.account == null ? '添加校园账号' : '编辑校园账号'),
      content: SizedBox(
        width: 390,
        child: Form(
          key: form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('新账号或变更的账密会通过校园门户验证。验证成功会将本机登录到该账号；已有会话不会被自动退出。'),
                const SizedBox(height: 12),
                TextFormField(
                  enabled: !working,
                  controller: label,
                  maxLength: 24,
                  decoration: const InputDecoration(
                    labelText: '备注（可选）',
                    hintText: '例如：常用账号',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  enabled: !working,
                  controller: user,
                  autofocus: true,
                  maxLength: 128,
                  decoration: const InputDecoration(
                    labelText: '校园网账号',
                    counterText: '',
                  ),
                  validator: (value) {
                    final text = value?.trim() ?? '';
                    return text.isEmpty
                        ? '请输入账号'
                        : widget.existing.contains(text)
                        ? '该账号已存在'
                        : null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  enabled: !working,
                  controller: password,
                  obscureText: !reveal,
                  enableSuggestions: false,
                  autocorrect: false,
                  maxLength: 256,
                  decoration: InputDecoration(
                    labelText: '校园网密码',
                    counterText: '',
                    hintText: widget.account == null ? null : '留空则保留已保存的密码',
                    suffixIcon: IconButton(
                      tooltip: reveal ? '隐藏密码' : '显示密码',
                      onPressed: () => setState(() => reveal = !reveal),
                      icon: Icon(
                        reveal
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                    ),
                  ),
                  onFieldSubmitted: (_) => submit(),
                  validator: (value) =>
                      (value?.isEmpty ?? true) && widget.account == null
                      ? '请输入密码'
                      : null,
                ),
                if (error case final errorText?) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      errorText,
                      style: TextStyle(color: context.colors.error),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: working ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: working ? null : submit,
          child: Text(working ? '正在验证…' : '验证并保存'),
        ),
      ],
    ),
  );
}

class _OutageRangeDialog extends StatefulWidget {
  const _OutageRangeDialog({required this.initial});
  final OutageRange initial;
  @override
  State<_OutageRangeDialog> createState() => _OutageRangeDialogState();
}

class _OutageRangeDialogState extends State<_OutageRangeDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _start, _end;

  static String _minute(DateTime d) =>
      _WorkspaceState.logDate(d).substring(0, 16);

  static DateTime? _parse(String? text) {
    final value = text?.trim() ?? '';
    if (!RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$').hasMatch(value)) {
      return null;
    }
    final parsed = DateTime.tryParse(value);
    return parsed != null && _minute(parsed) == value ? parsed : null;
  }

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _start = TextEditingController(
      text: _minute(
        widget.initial.start ?? DateTime(now.year, now.month, now.day),
      ),
    );
    _end = TextEditingController(
      text: _minute(
        widget.initial.end ?? DateTime(now.year, now.month, now.day + 1),
      ),
    );
  }

  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(
      context,
      OutageRange(start: _parse(_start.text), end: _parse(_end.text)),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('自定义时间段'),
    content: SizedBox(
      width: 380,
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('输入本机时间，格式为 YYYY-MM-DD HH:mm。查询包含开始时间，不包含结束时间。'),
            const SizedBox(height: 10),
            TextFormField(
              key: const ValueKey('outage-start'),
              controller: _start,
              autofocus: true,
              decoration: const InputDecoration(labelText: '开始时间'),
              validator: (value) => _parse(value) == null ? '请输入有效的开始时间' : null,
            ),
            const SizedBox(height: 10),
            TextFormField(
              key: const ValueKey('outage-end'),
              controller: _end,
              decoration: const InputDecoration(labelText: '结束时间'),
              validator: (value) {
                final end = _parse(value);
                final start = _parse(_start.text);
                if (end == null) return '请输入有效的结束时间';
                return start != null && !end.isAfter(start)
                    ? '结束时间必须晚于开始时间'
                    : null;
              },
              onFieldSubmitted: (_) => _submit(),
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
      FilledButton(onPressed: _submit, child: const Text('查询')),
    ],
  );
}

class _InputDialog extends StatefulWidget {
  const _InputDialog({
    required this.title,
    required this.initial,
    required this.label,
    required this.hint,
    required this.validate,
    this.maxLines = 1,
  });
  final String title, initial, label, hint;
  final int maxLines;
  final String? Function(String?) validate;
  @override
  State<_InputDialog> createState() => _InputDialogState();
}

class _InputDialogState extends State<_InputDialog> {
  late final input = TextEditingController(text: widget.initial);
  final form = GlobalKey<FormState>();
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void submit() {
    if (form.currentState!.validate()) {
      Navigator.pop(context, input.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 425,
      child: Form(
        key: form,
        child: TextFormField(
          controller: input,
          autofocus: true,
          maxLength: 1024,
          maxLines: widget.maxLines,
          decoration: InputDecoration(
            labelText: widget.label,
            helperText: widget.hint,
            counterText: '',
          ),
          validator: widget.validate,
          onFieldSubmitted: widget.maxLines == 1 ? (_) => submit() : null,
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: submit, child: const Text('保存')),
    ],
  );
}

class _RadiusSlider extends StatefulWidget {
  const _RadiusSlider({
    required this.value,
    required this.enabled,
    required this.onChange,
  });
  final double value;
  final bool enabled;
  final ValueChanged<double> onChange;
  @override
  State<_RadiusSlider> createState() => _RadiusSliderState();
}

class _RadiusSliderState extends State<_RadiusSlider> {
  double? draft;
  @override
  Widget build(BuildContext context) => Slider(
    value: draft ?? widget.value,
    min: 8,
    max: 32,
    divisions: 24,
    label: '${(draft ?? widget.value).round()} px',
    onChanged: widget.enabled ? (v) => setState(() => draft = v) : null,
    onChangeEnd: widget.enabled
        ? (v) {
            setState(() => draft = null);
            widget.onChange(v);
          }
        : null,
  );
}

class _Signal extends CustomPainter {
  const _Signal(this.tint, this.icon);
  final Color tint;
  final IconData icon;
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * .57, size.height * .51);
    final grid = Paint()
      ..color = tint.withValues(alpha: .09)
      ..strokeWidth = 1;
    for (var x = 10.0; x < size.width; x += 18) {
      for (var y = 8.0; y < size.height; y += 18) {
        canvas.drawCircle(Offset(x, y), .75, grid);
      }
    }
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = tint.withValues(alpha: .24);
    for (final radius in [41.0, 65.0, 89.0, 114.0]) {
      canvas.drawCircle(center, radius, ring);
    }
    final ray = Paint()
      ..strokeWidth = 1
      ..color = tint.withValues(alpha: .26);
    canvas.drawLine(
      Offset(center.dx - 115, center.dy),
      Offset(center.dx + 115, center.dy),
      ray,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - 116),
      Offset(center.dx, center.dy + 116),
      ray,
    );
    for (final (r, t) in [
      (89.0, -.75),
      (114.0, 2.8),
      (65.0, 1.13),
      (114.0, -.24),
      (89.0, 2.28),
    ]) {
      final dot = center + Offset(math.cos(t) * r, math.sin(t) * r);
      canvas.drawCircle(dot, 7, Paint()..color = tint.withValues(alpha: .18));
      canvas.drawCircle(dot, 2.5, Paint()..color = tint);
    }
    canvas.drawCircle(center, 35, Paint()..color = tint.withValues(alpha: .19));
    canvas.drawCircle(center, 35, ring);
    final painter = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          fontSize: 32,
          color: tint,
        ),
      ),
    )..layout();
    painter.paint(
      canvas,
      center - Offset(painter.width / 2, painter.height / 2),
    );
    painter.dispose();
  }

  @override
  bool shouldRepaint(covariant _Signal oldDelegate) =>
      oldDelegate.tint != tint || oldDelegate.icon != icon;
}
