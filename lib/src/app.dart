import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'activity.dart';
import 'connectivity_strip.dart';
import 'controller.dart';
import 'desktop.dart';
import 'incident_dialog.dart';
import 'island_style_dialog.dart';
import 'landscape.dart';
import 'replay_dialog.dart';
import 'quick_actions.dart';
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
          surface: dark ? const Color(0xff1c232b) : Colors.white,
          onSurface: dark ? const Color(0xffedf5f3) : const Color(0xff172229),
          onSurfaceVariant: dark
              ? const Color(0xffa7bcb9)
              : const Color(0xff62717a),
          outlineVariant: dark
              ? const Color(0xff344749)
              : const Color(0xffe3e8ec),
        );
    final r = BorderRadius.circular(appearance.radius * .58);
    return ThemeData(
      useMaterial3: true,
      // Dropdown routes add their own explicit scrollbar.
      scrollbarTheme: const ScrollbarThemeData(
        thickness: WidgetStatePropertyAll(0),
        thumbColor: WidgetStatePropertyAll(Colors.transparent),
        interactive: false,
      ),
      colorScheme: palette,
      fontFamily: 'Segoe UI',
      fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
      scaffoldBackgroundColor: dark
          ? const Color(0xff11171e)
          : const Color(0xfff3f6f9),
      visualDensity: appearance.compact
          ? VisualDensity.compact
          : VisualDensity.standard,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 15),
          shape: RoundedRectangleBorder(borderRadius: r),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
          side: BorderSide(color: palette.outlineVariant),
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
        fillColor: palette.surface,
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'AutoLink',
    debugShowCheckedModeBanner: false,
    scrollBehavior: const MaterialScrollBehavior().copyWith(scrollbars: false),
    themeAnimationDuration: Duration.zero,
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
  bool _privateOverview = false;
  String _hostLabel(Uri uri) => _privateOverview
      ? '站点 ${c.websiteTargets.indexOf(uri) + 1}'
      : uri.authority;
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
    c.addListener(_onData);
    desktop.visible.addListener(_visibilityChanged);
    unawaited(_loadAppInfo());
    unawaited(_loadStartup());
    _syncWifi();
  }

  void _syncWifi() {
    wifiTimer?.cancel();
    if (!desktop.visible.value || page != 0) return;
    unawaited(refreshWifi());
    if (c.poll) {
      wifiTimer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => unawaited(refreshWifi()),
      );
    }
  }

  void _visibilityChanged() {
    _syncWifi();
    setState(() {});
    if (!desktop.visible.value) {
      PaintingBinding.instance.imageCache.clear();
      // Windows can suspend normal frames before the dashboard is removed.
      // Finish unmounting its cached layers even if the window is hidden.
      WidgetsBinding.instance.scheduleForcedFrame();
    }
  }

  Object? _previous;
  void _onData() {
    if (!desktop.visible.value) return;
    // Only the dashboard depends on every new probe. Keep other pages still
    // while typing, changing preferences or reading historical data.
    final current = (
      page,
      c.profile,
      c.ready,
      c.storageFailed,
      c.saving,
      c.automaticEnabled,
      page == 0
          ? (
              c.busy,
              c.state,
              c.detail,
              c.lastPortal,
              c.internetReachable,
              c.websiteOutageConfirmed,
              c.downloadRechecking,
              c.gameTriggered,
            )
          : null,
      page == 1 ? c.currentIdentity : null,
      page == 4 ? c.latestActivity : null,
      c.journalFailed,
      c.outageCount,
      c.lastRecoveryTime,
      c.outageStorageFailed,
    );
    if (current == _previous) return;
    _previous = current;
    setState(() {});
  }

  @override
  void didUpdateWidget(Workspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != c || oldWidget.desktop != desktop) {
      oldWidget.controller.removeListener(_onData);
      oldWidget.desktop.visible.removeListener(_visibilityChanged);
      c.addListener(_onData);
      desktop.visible.addListener(_visibilityChanged);
      _syncWifi();
    }
  }

  @override
  void dispose() {
    c.removeListener(_onData);
    desktop.visible.removeListener(_visibilityChanged);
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
    _syncWifi();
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
  static const _navigationOrder = [0, 1, 5, 4, 2, 3];

  DesktopAppInfo? _appInfo;
  ReleaseUpdate? _availableUpdate;
  bool _checkingUpdate = false, _installingUpdate = false;
  double? _updateProgress;
  String? _updateStatus;
  final _updates = const ReleaseUpdateService();

  double? _shadeDraft;
  bool _choosingFile = false;

  Duration get motion =>
      c.profile.appearance.animations &&
          !MediaQuery.disableAnimationsOf(context)
      ? const Duration(milliseconds: 135)
      : Duration.zero;

  @override
  Widget build(BuildContext context) {
    if (!desktop.visible.value && ModalRoute.isCurrentOf(context) == true) {
      return const SizedBox.shrink();
    }
    final size = MediaQuery.sizeOf(context);
    final compact = c.profile.appearance.compact || size.height < 730;
    final gap = compact ? 9.0 : 14.0;
    final look = c.profile.appearance;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _quickActions,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Row(
            children: [
              sidebar(),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (look.wallpaper.isNotEmpty) ...[
                      _wallpaper(look),
                      ColoredBox(
                        color: context.colors.surface.withValues(
                          alpha: _shadeDraft ?? look.wallpaperShade,
                        ),
                      ),
                    ],
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1120),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: size.width < 850 ? 14 : 24,
                          ),
                          child: Column(
                            children: [
                              header(),
                              Expanded(
                                child: SingleChildScrollView(
                                  controller: _scroll,
                                  padding: const EdgeInsets.only(bottom: 20),
                                  child: Column(
                                    key: ValueKey(page),
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (c.storageFailed) ...[
                                        card(
                                          child: Text(
                                            '配置读取失败，已停用保存和自动登录。原文件未覆盖。',
                                            style: TextStyle(
                                              color: context.colors.error,
                                            ),
                                          ),
                                        ),
                                        SizedBox(height: gap),
                                      ],
                                      ...switch (page) {
                                        1 => accounts(gap),
                                        2 => settings(gap),
                                        3 => appearance(gap),
                                        4 => diagnostics(gap),
                                        5 => outageStatistics(gap),
                                        _ => overview(gap),
                                      },
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _wallpaper(Appearance look) {
    final size = MediaQuery.sizeOf(context);
    final scale = MediaQuery.devicePixelRatioOf(context);
    final width = ((size.width * scale / 256).ceil() * 256).clamp(256, 2048);
    return RepaintBoundary(
      child: Image(
        image: ResizeImage(
          FileImage(File(look.wallpaper)),
          policy: ResizeImagePolicy.fit,
          width: width,
          height: 1440,
        ),
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
    );
  }

  bool get editable => c.ready && !c.saving && !c.storageFailed;
  double get radius => c.profile.appearance.radius;
  Widget card({required Widget child, EdgeInsetsGeometry? padding}) =>
      Container(
        padding:
            padding ?? EdgeInsets.all(c.profile.appearance.compact ? 12 : 18),
        decoration: BoxDecoration(
          color: context.colors.surface,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: context.colors.outlineVariant.withValues(alpha: .65),
          ),
        ),
        child: Material(type: MaterialType.transparency, child: child),
      );

  Widget sidebar() {
    final palette = context.colors;
    final small = MediaQuery.sizeOf(context).height < 625;
    return RepaintBoundary(
      key: const ValueKey('navigation-sidebar'),
      child: Material(
        color: palette.surface,
        child: SizedBox(
          width: 96,
          child: Column(
            children: [
              SizedBox(height: small ? 10 : 24),
              Container(
                width: small ? 32 : 40,
                height: small ? 32 : 40,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      palette.primary,
                      Color.lerp(palette.primary, palette.tertiary, .7)!,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(
                  Icons.all_inclusive_rounded,
                  color: palette.onPrimary,
                  size: small ? 25 : 32,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'AutoLink',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.4,
                ),
              ),
              SizedBox(height: small ? 8 : 24),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight:
                          (small ? 60.0 : 76.0) * _navigationOrder.length,
                    ),
                    child: Column(
                      children: [
                        for (final i in _navigationOrder)
                          Expanded(child: _sidebarItem(i, small)),
                      ],
                    ),
                  ),
                ),
              ),
              if (!small && _appInfo != null) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: Text(
                    'v${_appInfo!.version}',
                    style: TextStyle(
                      fontSize: 11,
                      color: palette.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _sidebarItem(int index, bool small) {
    final selected = page == index;
    final colors = context.colors;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: () => go(index),
        splashFactory: NoSplash.splashFactory,
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: motion,
                  width: 56,
                  height: small ? 28 : 35,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(13),
                    color: selected
                        ? colors.primary.withValues(alpha: .13)
                        : colors.primary.withValues(alpha: 0),
                  ),
                  child: Icon(
                    icons[index],
                    size: 22,
                    color: selected ? colors.primary : colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  names[index],
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? colors.primary : colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget header() {
    final canCheck = c.ready && !c.busy && !c.saving && !_refreshing;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        decoration: BoxDecoration(
          color: c.profile.appearance.wallpaper.isNotEmpty
              ? context.colors.surface
              : null,
          borderRadius: BorderRadius.circular(radius),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: c.profile.appearance.wallpaper.isNotEmpty ? 14 : 2,
        ),
        height: 50,
        child: Row(
          children: [
            Expanded(
              child: Text(
                page == 0 ? '实时连接监测' : names[page],
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (MediaQuery.sizeOf(context).width >= 840)
              TextButton.icon(
                onPressed: _quickActions,
                style: TextButton.styleFrom(
                  foregroundColor: context.colors.onSurfaceVariant,
                ),
                icon: const Icon(Icons.search_rounded, size: 20),
                label: const Text(
                  '快捷搜索   Ctrl+K',
                  style: TextStyle(fontSize: 13),
                ),
              )
            else
              IconButton(
                tooltip: '快捷搜索  Ctrl+K',
                onPressed: _quickActions,
                icon: const Icon(Icons.search_rounded, size: 21),
              ),
            if (page == 0)
              IconButton(
                tooltip: _privateOverview ? '显示总览敏感信息' : '隐藏总览敏感信息',
                onPressed: () =>
                    setState(() => _privateOverview = !_privateOverview),
                icon: Icon(
                  _privateOverview
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                ),
              ),
            if (page == 0)
              TextButton.icon(
                onPressed: canCheck ? _refresh : null,
                icon: _refreshing
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
                label: const Text('立即检查'),
              ),
            if (page == 1 && c.profile.accounts.isNotEmpty)
              FilledButton.tonalIcon(
                onPressed: editable && c.profile.accounts.length < 12
                    ? () => editAccount()
                    : null,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('添加账号'),
              ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: '隐藏到托盘',
              onPressed: hide,
              icon: const Icon(Icons.system_update_alt_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  final _islandKey = GlobalKey();
  final _gamesKey = GlobalKey();
  final _updatesKey = GlobalKey();
  void _jumpTo(GlobalKey key) {
    go(2);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = key.currentContext;
      if (target != null) Scrollable.ensureVisible(target);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _quickActions() async {
    if (ModalRoute.isCurrentOf(context) != true) return;
    final selected = await showDialog<QuickAction>(
      context: context,
      builder: (_) => QuickActions(
        actions: [
          QuickAction(
            '连接回放',
            Icons.timeline_rounded,
            _replay,
            '延迟 网络质量 速度 流量 P95',
          ),
          QuickAction(
            '灵动岛与断网预警',
            Icons.notifications_none_rounded,
            () => _jumpTo(_islandKey),
            '常驻 通知 模式',
          ),
          if (editable)
            QuickAction(
              '灵动岛外观',
              Icons.color_lens_outlined,
              _styleIsland,
              '自定义 颜色 透明度 位置',
            ),
          QuickAction(
            '游戏进程与悬浮窗',
            Icons.sports_esports_outlined,
            () => _jumpTo(_gamesKey),
            'Steam 游戏模式',
          ),
          if (editable)
            QuickAction(
              '从 Steam 选择游戏',
              Icons.videogame_asset_outlined,
              () => scanGames(steam: true),
              '添加进程',
            ),
          QuickAction(
            '应用更新',
            Icons.system_update_alt,
            () => _jumpTo(_updatesKey),
            '版本 升级 下载 检查更新',
          ),
          if (editable)
            QuickAction('编辑检测网站列表', Icons.public, editWebsite, '站点 域名'),
          if (editable)
            QuickAction(
              '编辑校园门户入口',
              Icons.router_outlined,
              editPortal,
              '认证 地址 深澜',
            ),
          if (c.ready && !c.busy && !c.saving && !_refreshing)
            QuickAction('立即检查', Icons.refresh, _refresh, '刷新网络'),
          for (final i in _navigationOrder)
            QuickAction(
              names[i],
              icons[i],
              () => go(i),
              const [
                '首页',
                '登录',
                '自动恢复 Windows 自启',
                '壁纸 主题 深色 浅色',
                '故障',
                '断网 恢复 复盘',
              ][i],
            ),
        ],
      ),
    );
    if (mounted) selected?.run();
  }

  void _replay([Uri? target]) {
    final history = c.replay();
    if (history.isEmpty) {
      message('等待首次网站检测完成。');
      return;
    }
    final targets = c.websiteTargets;
    showDialog<void>(
      context: context,
      builder: (_) => ReplayDialog(
        private: _privateOverview,
        history: history,
        targets: targets,
        initialSite: target == null ? 0 : targets.indexOf(target),
      ),
    );
  }

  bool _refreshing = false;
  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await (refreshWifi(), c.refreshStatus()).wait;
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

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
    final available = editable && !c.busy;
    final session = c.lastPortal;
    final portalConfig = PortalConfig.parse(c.profile.portal);
    final needsConsent = portalConfig?.isHttp == true && !c.profile.httpConsent;
    final enabled = c.profile.accounts.any((a) => a.enabled);
    final online = session?.state == PortalState.online;
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (portalConfig == null)
          FilledButton.icon(
            onPressed: available ? editPortal : null,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('配置门户'),
          )
        else ...[
          if (!online && needsConsent)
            FilledButton(onPressed: () => go(2), child: const Text('确认门户'))
          else if (!online && !enabled)
            FilledButton(
              onPressed: available
                  ? (c.profile.accounts.isEmpty
                        ? () => editAccount()
                        : () => go(1))
                  : null,
              child: Text(c.profile.accounts.isEmpty ? '添加账号' : '启用账号'),
            )
          else if (session?.state == PortalState.offline)
            FilledButton.icon(
              onPressed: available ? () => c.check(manual: true) : null,
              icon: const Icon(Icons.login, size: 17),
              label: const Text('尝试登录'),
            ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
              side: BorderSide(
                color: context.colors.primary.withValues(alpha: .2),
              ),
              backgroundColor: context.colors.surface.withValues(alpha: .65),
            ),
            onPressed: available
                ? () => confirmLogout(
                    session?.isIdentifiedSession == true ? session : null,
                  )
                : null,
            icon: const Icon(Icons.logout, size: 17),
            label: const Text('退出当前登录'),
          ),
        ],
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

  Future<void> _inspect(NetworkOutage event) async {
    final history = c.replay();
    final targets = c.websiteTargets;
    final available = history.any((r) => r.outage && r.at == event.detectedAt);
    final jump = await showDialog<bool>(
      context: context,
      builder: (_) => IncidentDialog(
        incident: event,
        activity: c.activity,
        canReplay: available,
      ),
    );
    if (!mounted || jump != true) return;
    await showDialog<void>(
      context: context,
      builder: (_) => ReplayDialog(
        history: history,
        targets: targets,
        focusTime: event.detectedAt,
        private: _privateOverview,
      ),
    );
  }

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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('本时段异常 ${matching.length} 次'),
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('异常明细'),
            const SizedBox(height: 8),
            if (matching.isEmpty) Text(c.ready ? '此时段没有异常记录。' : '正在读取异常记录…'),
            for (final event in matching.take(outageRows)) ...[
              Divider(height: 1, color: context.colors.outlineVariant),
              ListTile(
                onTap: () => _inspect(event),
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
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (event.duration != null)
                      Text(
                        '${(event.duration!.inMilliseconds / 1000).toStringAsFixed(2)} 秒',
                        style: TextStyle(
                          color: context.colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    const SizedBox(width: 8),
                    const Icon(Icons.chevron_right_rounded),
                  ],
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('本机日志', '最近 $activityLimit 条'),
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

  Widget _tileIcon(IconData icon) => Container(
    width: 38,
    height: 38,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(12),
      color: context.colors.primary.withValues(alpha: .09),
    ),
    child: Icon(icon, size: 21, color: context.colors.primary),
  );

  Widget _connectionTile(
    IconData icon,
    String title,
    String text,
    Widget? action,
  ) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
    child: Row(
      children: [
        _tileIcon(icon),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  color: context.colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              Tooltip(
                message: text,
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        ?action,
      ],
    ),
  );

  Widget wifiCard() {
    final current = wifi;
    return _connectionTile(
      current == null ? Icons.wifi_off_rounded : Icons.wifi_rounded,
      '当前 Wi-Fi',
      current == null
          ? wifiUnavailable ?? (wifiKnown ? 'Windows 未连接 Wi-Fi' : '正在读取…')
          : _privateOverview
          ? '已隐藏 · 信号 ${current.signal}%'
          : '${current.name} · 信号 ${current.signal}%',
      current == null
          ? null
          : TextButton(
              onPressed:
                  current.profile.isNotEmpty && c.ready && !c.busy && !c.saving
                  ? () => confirmWifiReconnect(current)
                  : null,
              child: const Text('重连 Wi-Fi'),
            ),
    );
  }

  Widget _portalTile() {
    final portalConfig = PortalConfig.parse(c.profile.portal);
    return _connectionTile(
      Icons.router_outlined,
      '校园门户',
      portalConfig == null
          ? '未配置'
          : _privateOverview
          ? '已配置'
          : portalConfig.uri.authority,
      portalConfig == null
          ? IconButton(
              tooltip: '编辑入口',
              onPressed: editable ? editPortal : null,
              icon: const Icon(Icons.edit_outlined, size: 19),
            )
          : IconButton(
              tooltip: '浏览器打开门户',
              onPressed: portal,
              icon: const Icon(Icons.open_in_new_rounded, size: 19),
            ),
    );
  }

  Color get _uploadInk => context.colors.brightness == Brightness.dark
      ? const Color(0xffb8aaff)
      : const Color(0xff7056c7);
  Widget _trafficCard() {
    final traffic = c.downloadTraffic;
    final colors = context.colors;
    Widget reading(String label, IconData icon, double? value, Color color) =>
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 17, color: color),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  value == null ? '—' : formatDownload(value, rate: true),
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    color: color,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        );
    return card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              reading(
                '下载',
                Icons.south_rounded,
                traffic?.bytesPerSecond,
                colors.primary,
              ),
              reading(
                '上传',
                Icons.north_rounded,
                traffic?.uploadBytesPerSecond,
                _uploadInk,
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (c.monitorMode == MonitorMode.game &&
              !c.profile.modes.needsTraffic)
            Text(
              '游戏模式已暂停流量采样',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            )
          else
            Tooltip(
              message:
                  '本次累计下载 ${formatDownload(c.downloadedThisSession)} · 点击查看连接回放',
              child: InkWell(
                onTap: _replay,
                child: CustomPaint(
                  size: const Size(double.infinity, 42),
                  painter: _TrafficChart(
                    c.trafficHistory,
                    colors.primary,
                    _uploadInk,
                    colors.outlineVariant,
                  ),
                ),
              ),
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
      padding: EdgeInsets.fromLTRB(
        18,
        c.profile.appearance.compact ? 6 : 10,
        18,
        8,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.public_rounded, color: tint),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '网站连通性',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  status,
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 13, color: tint),
                ),
              ),
              IconButton(
                tooltip: '编辑检测网站列表',
                onPressed: editable ? editWebsite : null,
                icon: const Icon(Icons.tune_rounded, size: 19),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final target in targets) ...[
            Divider(height: 1, color: colors.outlineVariant),
            _websiteRow(target, results[target]),
          ],
          Row(
            children: [
              Expanded(
                child: Text(
                  [
                    '上次检测 ${time(c.websiteCheckedAt)}',
                    '最近 $websiteHistoryLimit 轮',
                    if (c.lastRecoveryTime case final elapsed?)
                      '上次恢复 ${(elapsed.inMilliseconds / 1000).toStringAsFixed(2)} 秒',
                  ].join('  ·  '),
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _replay,
                icon: const Icon(Icons.timeline_rounded, size: 17),
                label: const Text('连接回放'),
              ),
              TextButton.icon(
                onPressed: () {
                  outagePeriod = _OutagePeriod.all;
                  outageRows = 25;
                  go(5);
                },
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.query_stats_rounded, size: 16),
                label: Text('断网 ${c.outageCount} 次'),
              ),
            ],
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
            message: _hostLabel(target),
            child: Text(
              _hostLabel(target),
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
    return InkWell(
      onTap: () => _replay(target),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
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
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: details,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  List<Widget> overview(double gap) {
    // Keep the last frame while inspecting a snapshot or editing settings.
    final live =
        desktop.visible.value && ModalRoute.isCurrentOf(context) == true;
    Widget monitor(Widget Function() render) => RepaintBoundary(
      child: live
          ? ListenableBuilder(listenable: c, builder: (_, _) => render())
          : render(),
    );
    Widget pair(Widget left, Widget right) => LayoutBuilder(
      builder: (_, box) => box.maxWidth < 730
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                left,
                SizedBox(height: gap),
                right,
              ],
            )
          : IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: left),
                  SizedBox(width: gap),
                  Expanded(child: right),
                ],
              ),
            ),
    );
    return [
      hero(),
      SizedBox(height: gap),
      card(
        padding: EdgeInsets.zero,
        child: LayoutBuilder(
          builder: (_, box) => box.maxWidth < 715
              ? Column(
                  children: [
                    wifiCard(),
                    const Divider(height: 1, indent: 18, endIndent: 18),
                    _portalTile(),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: wifiCard()),
                    const SizedBox(
                      height: 36,
                      child: VerticalDivider(width: 1),
                    ),
                    Expanded(child: _portalTile()),
                  ],
                ),
        ),
      ),
      SizedBox(height: gap),
      pair(monitor(_trafficCard), dashboardMode()),
      SizedBox(height: gap),
      monitor(websiteCard),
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
              : c.automaticEnabled &&
                    !c.storageFailed &&
                    c.profile.portal.isNotEmpty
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
      if (c.profile.portal.isEmpty) return ('公网已连接', Icons.public_rounded, '');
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
        c.automaticEnabled ? '等待校园网认证' : '未查到校园网会话',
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
    final palette = context.colors;
    final alert = c.websiteOutageConfirmed;
    final ink = alert ? palette.error : palette.primary;
    final hasPortal = c.profile.portal.isNotEmpty;
    final compact =
        c.profile.appearance.compact || MediaQuery.sizeOf(context).height < 730;
    final information = Row(
      children: [
        CircleAvatar(
          radius: compact ? 21 : 25,
          backgroundColor: ink,
          foregroundColor: alert ? palette.onError : palette.onPrimary,
          child: Icon(icon, size: 27),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 25,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 5),
              if (!alert && c.currentIdentity != null)
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text('当前登录账号', style: TextStyle(fontSize: 12)),
                    SelectableText(
                      _privateOverview ? '••••••' : c.currentIdentity!,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (!_privateOverview && c.currentAccount == null)
                      const Text(
                        '未保存在 AutoLink',
                        style: TextStyle(fontSize: 12),
                      ),
                  ],
                )
              else
                Text(
                  !c.ready
                      ? '读取配置中…'
                      : alert
                      ? detail
                      : !hasPortal
                      ? '添加校园门户后可自动恢复连接'
                      : c.state == LinkState.unconfirmed &&
                            c.anyWebsiteReachable &&
                            c.lastPortal?.state == PortalState.offline
                      ? '校园门户未确认登录'
                      : detail,
                  style: TextStyle(
                    fontSize: 13,
                    color: palette.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: CustomPaint(
        painter: CampusLandscape(
          ink,
          palette.brightness == Brightness.dark,
          c.anyWebsiteReachable,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: LayoutBuilder(
            builder: (_, box) {
              final illustrated = box.maxWidth >= 470;
              return Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: illustrated
                      ? (box.maxWidth * .6).clamp(342, 600)
                      : box.maxWidth,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 18 : 25,
                      vertical: compact ? 14 : 21,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        information,
                        SizedBox(height: compact ? 9 : 15),
                        dashboardActions(),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget section(String title, [String? subtitle]) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      if (subtitle != null) ...[
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 12,
            color: context.colors.onSurfaceVariant,
          ),
        ),
      ],
    ],
  );

  List<Widget> accounts(double gap) => [
    card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: section('连接顺序', '优先使用最近在线的账号')),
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
                  const Text('验证成功后保存在本机', textAlign: TextAlign.center),
                  const SizedBox(height: 15),
                  OutlinedButton.icon(
                    onPressed: editable ? () => editAccount() : null,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('添加账号'),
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
      child: Row(
        children: [
          Icon(Icons.lock_outline, color: context.colors.primary),
          const SizedBox(width: 12),
          Expanded(child: section('凭据保存在本机', 'Windows 用户加密 · DPAPI')),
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
    if (account == null) {
      final config = PortalConfig.parse(c.profile.portal);
      if (config == null) {
        await editPortal();
        return;
      }
      if (config.isHttp && !c.profile.httpConsent) {
        go(2);
        message('请先确认是否信任此 HTTP 门户。');
        return;
      }
    }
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

  Widget dashboardMode() {
    final modes = c.profile.modes;
    final configured = c.profile.portal.isNotEmpty;
    return card(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 18),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.autorenew_rounded,
                color: context.colors.primary,
                size: 20,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  c.pausedUntil == null
                      ? '自动恢复连接'
                      : '暂停至 ${time(c.pausedUntil)}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (configured && c.profile.autoConnect)
                PopupMenuButton<int>(
                  tooltip: '定时暂停自动恢复',
                  enabled: editable && !c.busy,
                  icon: Icon(
                    Icons.timer_outlined,
                    size: 20,
                    color: context.colors.onSurfaceVariant,
                  ),
                  onSelected: (minutes) async {
                    if (minutes == 0) {
                      await save(c.profile.copyWith(autoConnect: false));
                    } else if (!await c.pauseRecovery(
                      Duration(minutes: minutes),
                    )) {
                      message('暂时无法暂停，请稍后重试。');
                    }
                  },
                  itemBuilder: (_) => [
                    for (final entry in const {
                      15: '暂停 15 分钟',
                      60: '暂停 1 小时',
                      180: '暂停 3 小时',
                    }.entries)
                      PopupMenuItem<int>(
                        value: entry.key,
                        child: Text(entry.value),
                      ),
                    if (c.pausedUntil != null)
                      const PopupMenuItem<int>(value: 0, child: Text('保持关闭')),
                  ],
                ),
              Switch(
                value: configured && c.automaticEnabled && !c.storageFailed,
                onChanged: editable && configured
                    ? (v) => save(c.profile.copyWith(autoConnect: v))
                    : null,
              ),
            ],
          ),
          const Divider(height: 12),
          Row(
            children: [
              Icon(Icons.tune_rounded, color: context.colors.primary, size: 20),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  c.gameTriggered ? '自动游戏模式' : '监测模式',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              SegmentedButton<MonitorMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: MonitorMode.daily,
                    icon: Icon(Icons.shield_outlined, size: 17),
                    label: Text('日常模式'),
                  ),
                  ButtonSegment(
                    value: MonitorMode.game,
                    icon: Icon(Icons.sports_esports_outlined, size: 17),
                    label: Text('游戏模式'),
                  ),
                ],
                selected: {c.monitorMode},
                onSelectionChanged: editable && !c.gameTriggered
                    ? (v) => saveModes(modes.copyWith(manual: v.single))
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<bool> saveModes(ModeSettings modes) =>
      save(c.profile.copyWith(modes: modes), appearanceOnly: true);

  Future<void> _styleIsland() async {
    if (!editable) return;
    final next = await showDialog<IslandStyle>(
      context: context,
      builder: (_) => IslandStyleDialog(
        options: c.profile.modes.island,
        preview: desktop.previewIslandStyle,
      ),
    );
    if (next != null && mounted && editable) {
      final modes = c.profile.modes;
      await saveModes(
        modes.copyWith(island: modes.island.copyWith(style: next)),
      );
    }
  }

  Widget islandSettings() {
    final options = c.profile.modes.island;
    final fields = options.fields;
    Future<bool> change(IslandSettings value) =>
        saveModes(c.profile.modes.copyWith(island: value));
    return card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: section('灵动岛')),
              TextButton.icon(
                onPressed: editable ? _styleIsland : null,
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: const Text('自定义外观'),
              ),
              TextButton.icon(
                onPressed: !editable || c.websiteOutageConfirmed
                    ? null
                    : () async {
                        try {
                          await desktop.previewIsland();
                        } catch (_) {
                          if (mounted) message('无法显示预警预览。');
                        }
                      },
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('预览动效'),
              ),
            ],
          ),
          toggle(
            '断网预警',
            options.alerts,
            editable ? (on) => change(options.copyWith(alerts: on)) : null,
          ),
          toggle(
            '模式切换提示',
            options.modeAlerts,
            editable ? (on) => change(options.copyWith(modeAlerts: on)) : null,
          ),
          toggle(
            '常驻显示',
            options.pinned,
            editable ? (on) => change(options.copyWith(pinned: on)) : null,
          ),
          if (options.pinned) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final field in IslandField.values)
                  FilterChip(
                    label: Text(field.label),
                    selected: fields.contains(field),
                    onSelected:
                        !editable ||
                            (fields.length == 1 && fields.contains(field))
                        ? null
                        : (selected) {
                            final next = {...fields};
                            if (selected) {
                              next.add(field);
                            } else {
                              next.remove(field);
                            }
                            change(options.copyWith(fields: next));
                          },
                  ),
              ],
            ),
            if (fields.contains(IslandField.text))
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  options.text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.edit_outlined, size: 18),
                onTap: !editable
                    ? null
                    : () async {
                        final value = await showDialog<String>(
                          context: context,
                          builder: (_) => _InputDialog(
                            title: '自定义文本',
                            initial: options.text,
                            label: '常驻文本',
                            hint: '最多 24 个字符',
                            maxLength: 24,
                            validate: (v) =>
                                (v ?? '').trim().isEmpty ||
                                    (v ?? '').runes.length > 24
                                ? '请输入 1 至 24 个字符'
                                : null,
                          ),
                        );
                        if (value != null && mounted && editable) {
                          await change(
                            c.profile.modes.island.copyWith(text: value),
                          );
                        }
                      },
              ),
          ],
        ],
      ),
    );
  }

  Widget modeSettings() {
    final modes = c.profile.modes;
    return card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section('游戏进程与悬浮窗'),
          const SizedBox(height: 8),
          toggle(
            '启动游戏时自动切换',
            modes.autoGame,
            editable ? (v) => saveModes(modes.copyWith(autoGame: v)) : null,
          ),
          const SizedBox(height: 6),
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
                    ? () => scanGames()
                    : null,
                icon: const Icon(Icons.manage_search_rounded),
                label: const Text('扫描运行中进程'),
              ),
              OutlinedButton.icon(
                onPressed:
                    editable &&
                        !_choosingFile &&
                        modes.games.length < maxGameRules
                    ? () => scanGames(steam: true)
                    : null,
                icon: const Icon(Icons.sports_esports_rounded),
                label: const Text('从 Steam 选择'),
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

  Future<void> scanGames({bool steam = false}) async {
    final existing = c.profile.modes.games.toSet();
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (_) => RunningProcessPicker(
        scan: desktop.runningExecutables,
        steamGames: desktop.steamGames,
        startOnSteam: steam,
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
      _availableUpdate = null;
      _updateStatus = '正在检查 GitHub 正式版本…';
    });
    try {
      final info = _appInfo ?? await desktop.appInfo();
      final release = await _updates.check(info.version);
      if (!mounted) return;
      setState(() {
        _appInfo = info;
        _availableUpdate = release.update;
        _updateStatus = release.message;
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
      _updateStatus = '正在连接下载服务器…';
    });
    File? staged;
    try {
      staged = await _updates.download(
        update,
        onProgress: (v) {
          if (!mounted) return;
          setState(() {
            _updateProgress = v;
            _updateStatus = v >= 1
                ? '正在校验安装包…'
                : '下载 ${(v * 100).floor()}%  ·  ${formatDownload(update.size * v)} / ${formatDownload(update.size)}';
          });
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
      card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('深澜校园门户'),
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
      KeyedSubtree(key: _gamesKey, child: modeSettings()),
      SizedBox(height: gap),
      KeyedSubtree(key: _islandKey, child: islandSettings()),
      SizedBox(height: gap),
      card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('网站连通性与恢复'),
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
              c.pausedUntil == null
                  ? '自动恢复连接'
                  : '自动恢复已暂停至 ${time(c.pausedUntil)}',
              config != null && c.automaticEnabled && !c.storageFailed,
              editable && config != null
                  ? (value) => save(c.profile.copyWith(autoConnect: value))
                  : null,
            ),
            toggle(
              '允许切换备用账号',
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('Windows 集成'),
            const SizedBox(height: 8),
            toggle(
              'Windows 登录后启动',
              startup,
              startupSupported && !startupBusy ? setStartup : null,
            ),
          ],
        ),
      ),
      SizedBox(height: gap),
      KeyedSubtree(key: _updatesKey, child: appUpdateSettings()),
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
      final next = PortalConfig.parse(input)!;
      final previous = PortalConfig.parse(p.portal);
      if (p.accounts.isNotEmpty && previous?.uri.origin != next.uri.origin) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('更换认证服务器？'),
            content: Text('新门户 ${next.uri.origin} 将使用已保存的校园账号。请确认这是学校提供的地址。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('确认更换'),
              ),
            ],
          ),
        );
        if (!mounted || confirmed != true) return;
      }
      await save(c.profile.copyWith(portal: input, httpConsent: false));
    }
  }

  Widget toggle(String title, bool value, ValueChanged<bool>? changed) =>
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          title,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        dense: true,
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section('背景壁纸'),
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

  List<Widget> appearance(double gap) {
    final look = c.profile.appearance;
    final hex =
        '#${(look.accent & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    return [
      wallpaperSettings(),
      SizedBox(height: gap),
      card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('显示模式'),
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('主题色'),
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section('界面细节'),
            toggle(
              '界面动效',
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
                const Text('验证会登录此账号，请先退出已有会话。'),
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
    this.maxLength = 1024,
  });
  final String title, initial, label, hint;
  final int maxLines, maxLength;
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
          maxLength: widget.maxLength,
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

class _TrafficChart extends CustomPainter {
  const _TrafficChart(this.samples, this.down, this.up, this.line);
  final List<DownloadTraffic> samples;
  final Color down, up, line;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawLine(
      Offset(0, size.height),
      Offset(size.width, size.height),
      Paint()..color = line,
    );
    if (samples.length < 2) return;
    double peak = 1;
    for (final row in samples) {
      if (row.bytesPerSecond > peak) peak = row.bytesPerSecond;
      if (row.uploadBytesPerSecond > peak) peak = row.uploadBytesPerSecond;
    }
    for (final download in [true, false]) {
      final path = Path();
      double lastX = 0, lastY = 0;
      for (var i = 0; i < samples.length; i++) {
        final x =
            size.width *
            (websiteHistoryLimit - samples.length + i) /
            (websiteHistoryLimit - 1);
        final value = download
            ? samples[i].bytesPerSecond
            : samples[i].uploadBytesPerSecond;
        final y = size.height - 1 - value / peak * (size.height - 2);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          final between = (lastX + x) / 2;
          path.cubicTo(between, lastY, between, y, x, y);
        }
        lastX = x;
        lastY = y;
      }
      final color = download ? down : up;
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 1.8
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
      path.lineTo(size.width, size.height);
      path.lineTo(
        size.width *
            (websiteHistoryLimit - samples.length) /
            (websiteHistoryLimit - 1),
        size.height,
      );
      canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: .21),
              color.withValues(alpha: .015),
            ],
          ).createShader(Offset.zero & size),
      );
    }
  }

  @override
  bool shouldRepaint(_TrafficChart oldDelegate) =>
      oldDelegate.samples != samples ||
      oldDelegate.down != down ||
      oldDelegate.up != up ||
      oldDelegate.line != line;
}
