import 'dart:convert';

import 'website.dart';

const defaultPortal = '';

class PortalConfig {
  PortalConfig._(this.uri, this.acId);
  final Uri uri;
  final String acId;
  bool get isHttp => uri.scheme == 'http';

  static PortalConfig? parse(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        uri.hasFragment ||
        !uri.path.startsWith('/srun_portal') ||
        uri.port < 1 ||
        uri.port > 65535) {
      return null;
    }
    final ids = uri.queryParametersAll['ac_id'];
    if (ids == null ||
        ids.length != 1 ||
        !RegExp(r'^[0-9]{1,8}$').hasMatch(ids.single) ||
        int.parse(ids.single) == 0) {
      return null;
    }
    if (uri.scheme == 'http') {
      final parts = uri.host.split('.').map(int.tryParse).toList();
      if (parts.length != 4 ||
          parts.any((n) => n == null || n < 0 || n > 255)) {
        return null;
      }
      final [a, b, _, _] = parts;
      if (!(a == 10 ||
          a == 127 ||
          (a == 172 && b! >= 16 && b <= 31) ||
          (a == 192 && b == 168))) {
        return null;
      }
    }
    return PortalConfig._(uri, ids.single);
  }
}

class CampusAccount {
  const CampusAccount({
    required this.id,
    required this.user,
    required this.password,
    this.label = '',
    this.enabled = true,
  });
  final String id, user, password, label;
  final bool enabled;
  String get masked => user.length <= 2
      ? '••'
      : '${user.substring(0, 2)}•••${user.substring(user.length - 1)}';
  String get name => label.isEmpty ? masked : label;
  CampusAccount withEnabled(bool value) => CampusAccount(
    id: id,
    user: user,
    password: password,
    label: label,
    enabled: value,
  );
  Map<String, Object> toJson() => {
    'id': id,
    'user': user,
    'password': password,
    'label': label,
    'enabled': enabled,
  };
  factory CampusAccount.fromJson(Map<String, dynamic> data) => CampusAccount(
    id: data['id'] as String,
    user: data['user'] as String,
    password: data['password'] as String,
    label: data['label'] as String? ?? '',
    enabled: data['enabled'] as bool? ?? true,
  );
}

enum MonitorMode { daily, game }

const maxGameRules = 64;

String? parseGameExecutable(String input) {
  final name = input.trim().split(RegExp(r'[/\\]')).last.toLowerCase();
  if (name.length > 255 ||
      name.length <= 4 ||
      !name.endsWith('.exe') ||
      RegExp(r'[<>:"|?*\x00-\x1f]').hasMatch(name)) {
    return null;
  }
  return name;
}

enum IslandField {
  text('文本'),
  clock('时间'),
  cpu('CPU 利用率'),
  memory('内存利用率'),
  download('下载'),
  upload('上传');

  const IslandField(this.label);
  final String label;
}

class IslandStyle {
  const IslandStyle({
    this.background = 0x090a0d,
    this.foreground = 0xf6f7fa,
    this.accent = 0x5de4a3,
    this.warning = 0xff8069,
    this.opacity = 100,
    this.width = 100,
    this.height = 100,
    this.font = 13,
    this.radius = 32,
    this.x = 50,
    this.y = 0,
    this.seconds = 3,
    this.bold = false,
    this.shadow = true,
    this.colorful = true,
  });
  final int background, foreground, accent, warning;
  final int opacity, width, height, font, radius, x, y, seconds;
  final bool bold, shadow, colorful;

  IslandStyle copyWith({
    int? background,
    int? foreground,
    int? accent,
    int? warning,
    int? opacity,
    int? width,
    int? height,
    int? font,
    int? radius,
    int? x,
    int? y,
    int? seconds,
    bool? bold,
    bool? shadow,
    bool? colorful,
  }) => IslandStyle(
    background: background ?? this.background,
    foreground: foreground ?? this.foreground,
    accent: accent ?? this.accent,
    warning: warning ?? this.warning,
    opacity: opacity ?? this.opacity,
    width: width ?? this.width,
    height: height ?? this.height,
    font: font ?? this.font,
    radius: radius ?? this.radius,
    x: x ?? this.x,
    y: y ?? this.y,
    seconds: seconds ?? this.seconds,
    bold: bold ?? this.bold,
    shadow: shadow ?? this.shadow,
    colorful: colorful ?? this.colorful,
  );

  Map<String, Object> toJson() => {
    'background': background,
    'foreground': foreground,
    'accent': accent,
    'warning': warning,
    'opacity': opacity,
    'width': width,
    'height': height,
    'font': font,
    'radius': radius,
    'x': x,
    'y': y,
    'seconds': seconds,
    'bold': bold,
    'shadow': shadow,
    'colorful': colorful,
  };

  factory IslandStyle.fromJson(Object? data) {
    const defaults = IslandStyle();
    if (data is! Map) return defaults;
    int read(String key, int fallback, int low, int high) {
      final value = data[key];
      return value is int ? value.clamp(low, high) : fallback;
    }

    return IslandStyle(
      background: read('background', defaults.background, 0, 16777215),
      foreground: read('foreground', defaults.foreground, 0, 16777215),
      accent: read('accent', defaults.accent, 0, 16777215),
      warning: read('warning', defaults.warning, 0, 16777215),
      opacity: read('opacity', defaults.opacity, 0, 100),
      width: read('width', defaults.width, 65, 180),
      height: read('height', defaults.height, 75, 180),
      font: read('font', defaults.font, 10, 22),
      radius: read('radius', defaults.radius, 0, 72),
      x: read('x', defaults.x, 0, 100),
      y: read('y', defaults.y, 0, 100),
      seconds: read('seconds', defaults.seconds, 1, 10),
      bold: data['bold'] == true,
      shadow: data['shadow'] != false,
      colorful: data['colorful'] != false,
    );
  }
}

class IslandSettings {
  const IslandSettings({
    this.alerts = false,
    this.modeAlerts = true,
    this.style = const IslandStyle(),
    this.pinned = false,
    this.text = 'AutoLink',
    this.fields = const {
      IslandField.clock,
      IslandField.download,
      IslandField.upload,
    },
  });

  final bool alerts, pinned, modeAlerts;
  final IslandStyle style;
  final String text;
  final Set<IslandField> fields;
  bool get needsTraffic =>
      pinned &&
      (fields.contains(IslandField.download) ||
          fields.contains(IslandField.upload));

  IslandSettings copyWith({
    bool? alerts,
    bool? modeAlerts,
    IslandStyle? style,
    bool? pinned,
    String? text,
    Set<IslandField>? fields,
  }) => IslandSettings(
    alerts: alerts ?? this.alerts,
    modeAlerts: modeAlerts ?? this.modeAlerts,
    style: style ?? this.style,
    pinned: pinned ?? this.pinned,
    text: text ?? this.text,
    fields: fields == null || fields.isEmpty
        ? this.fields
        : Set.unmodifiable(fields),
  );

  Map<String, Object> toJson() => {
    'alerts': alerts,
    'modeAlerts': modeAlerts,
    'style': style.toJson(),
    'pinned': pinned,
    'text': text,
    'fields': [
      for (final field in IslandField.values)
        if (fields.contains(field)) field.name,
    ],
  };

  factory IslandSettings.fromJson(Object? data) {
    if (data is! Map) return const IslandSettings();
    final names = data['fields'];
    final text = data['text'];
    return const IslandSettings().copyWith(
      alerts: data['alerts'] == true,
      modeAlerts: data['modeAlerts'] != false,
      style: IslandStyle.fromJson(data['style']),
      pinned: data['pinned'] == true,
      text:
          text is String &&
              text.trim().isNotEmpty &&
              text.runes.length <= 24 &&
              !RegExp(r'[\x00-\x1f]').hasMatch(text)
          ? text.trim()
          : null,
      fields: names is List
          ? {
              for (final field in IslandField.values)
                if (names.contains(field.name)) field,
            }
          : null,
    );
  }
}

class ModeSettings {
  const ModeSettings({
    this.manual = MonitorMode.daily,
    this.autoGame = true,
    this.games = const [],
    this.overlay = false,
    this.island = const IslandSettings(),
  });
  final IslandSettings island;
  bool get needsTraffic => overlay || island.needsTraffic;
  final MonitorMode manual;
  final bool autoGame, overlay;
  final List<String> games;

  ModeSettings copyWith({
    MonitorMode? manual,
    bool? autoGame,
    bool? overlay,
    IslandSettings? island,
    List<String>? games,
  }) => ModeSettings(
    manual: manual ?? this.manual,
    autoGame: autoGame ?? this.autoGame,
    overlay: overlay ?? this.overlay,
    island: island ?? this.island,
    games: games == null ? this.games : List.unmodifiable(games),
  );

  Map<String, Object> toJson() => {
    'manual': manual.name,
    'autoGame': autoGame,
    'overlay': overlay,
    'island': island.toJson(),
    'games': games,
  };
  factory ModeSettings.fromJson(Map<String, dynamic> data) => ModeSettings(
    manual: data['manual'] == 'game' ? MonitorMode.game : MonitorMode.daily,
    autoGame: data['autoGame'] != false,
    overlay: data['overlay'] == true,
    island: IslandSettings.fromJson(data['island']),
    games: List.unmodifiable(
      ((data['games'] as List?) ?? [])
          .whereType<String>()
          .map(parseGameExecutable)
          .whereType<String>()
          .toSet()
          .take(maxGameRules),
    ),
  );
}

class Appearance {
  const Appearance({
    this.mode = 'system',
    this.accent = 0xff147d6c,
    this.radius = 22,
    this.compact = false,
    this.wallpaper = '',
    this.wallpaperShade = 0.18,
    this.animations = true,
  });
  final String mode;
  final int accent;
  final double radius;
  final bool compact, animations;
  final String wallpaper;
  final double wallpaperShade;
  Appearance copyWith({
    String? mode,
    int? accent,
    double? radius,
    bool? compact,
    String? wallpaper,
    double? wallpaperShade,
    bool? animations,
  }) => Appearance(
    mode: mode ?? this.mode,
    accent: accent ?? this.accent,
    radius: radius ?? this.radius,
    compact: compact ?? this.compact,
    wallpaper: wallpaper ?? this.wallpaper,
    wallpaperShade: wallpaperShade ?? this.wallpaperShade,
    animations: animations ?? this.animations,
  );
  Map<String, Object> toJson() => {
    'mode': mode,
    'accent': accent,
    'radius': radius,
    'compact': compact,
    'wallpaper': wallpaper,
    'wallpaperShade': wallpaperShade,
    'animations': animations,
  };
  factory Appearance.fromJson(Map<String, dynamic> data) => Appearance(
    mode: data['mode'] as String? ?? 'system',
    accent: (data['accent'] as int? ?? 0xff147d6c) | 0xff000000,
    radius: ((data['radius'] as num?)?.toDouble() ?? 22).clamp(8, 32),
    compact: data['compact'] as bool? ?? false,
    wallpaper: data['wallpaper'] as String? ?? '',
    wallpaperShade: ((data['wallpaperShade'] as num?)?.toDouble() ?? 0.18)
        .clamp(0, 1),
    animations: data['animations'] != false,
  );
}

class Profile {
  const Profile({
    this.portal = defaultPortal,
    this.websites = defaultWebsites,
    this.httpConsent = false,
    this.autoConnect = true,
    this.pauseUntilMs = 0,
    this.fallback = true,
    this.interval = 15,
    this.attempts = 2,
    this.cooldown = 120,
    this.accounts = const [],
    this.appearance = const Appearance(),
    this.modes = const ModeSettings(),
  });
  final String portal;
  final List<String> websites;
  final bool httpConsent, autoConnect, fallback;
  final int interval, attempts, cooldown, pauseUntilMs;
  DateTime? pausedUntil(DateTime now) =>
      autoConnect &&
          pauseUntilMs > now.millisecondsSinceEpoch &&
          pauseUntilMs <= 8640000000000000
      ? DateTime.fromMillisecondsSinceEpoch(pauseUntilMs)
      : null;
  final List<CampusAccount> accounts;
  final Appearance appearance;
  final ModeSettings modes;
  Profile copyWith({
    String? portal,
    List<String>? websites,
    bool? httpConsent,
    bool? autoConnect,
    int? pauseUntilMs,
    bool? fallback,
    int? interval,
    int? attempts,
    int? cooldown,
    List<CampusAccount>? accounts,
    Appearance? appearance,
    ModeSettings? modes,
  }) => Profile(
    portal: portal ?? this.portal,
    websites: websites == null ? this.websites : List.unmodifiable(websites),
    httpConsent: httpConsent ?? this.httpConsent,
    autoConnect: autoConnect ?? this.autoConnect,
    // An explicit switch (including logout) always supersedes a timed pause.
    pauseUntilMs: autoConnect != null ? 0 : pauseUntilMs ?? this.pauseUntilMs,
    fallback: fallback ?? this.fallback,
    interval: interval ?? this.interval,
    attempts: attempts ?? this.attempts,
    cooldown: cooldown ?? this.cooldown,
    accounts: accounts ?? this.accounts,
    appearance: appearance ?? this.appearance,
    modes: modes ?? this.modes,
  );
  String encode() => jsonEncode({
    'v': 1,
    'portal': portal,
    'websites': websites,
    'httpConsent': httpConsent,
    'autoConnect': autoConnect,
    if (pauseUntilMs > 0) 'pauseUntilMs': pauseUntilMs,
    'fallback': fallback,
    'interval': interval,
    'attempts': attempts,
    'cooldown': cooldown,
    'accounts': accounts.map((a) => a.toJson()).toList(),
    'appearance': appearance.toJson(),
    'modes': modes.toJson(),
  });
  static List<String> _loadWebsites(Map<String, dynamic> data) {
    final choices = data['websites'];
    if (choices is List && choices.every((item) => item is String)) {
      final targets = parseWebsiteList(choices.cast<String>());
      if (targets != null) {
        return List.unmodifiable(targets.map((target) => target.toString()));
      }
    }
    final old = data['website'];
    final legacy = old is String ? parseWebsite(old) : null;
    if (legacy == null) return defaultWebsites;
    return List.unmodifiable([
      legacy.toString(),
      ...defaultWebsites.where(
        (url) => websiteHostKey(Uri.parse(url)) != websiteHostKey(legacy),
      ),
    ]);
  }

  factory Profile.decode(String input) {
    final data = jsonDecode(input) as Map<String, dynamic>;
    final portal = data['portal'];
    if (data['v'] != 1 ||
        portal is! String ||
        (portal.isNotEmpty && PortalConfig.parse(portal) == null)) {
      throw const FormatException('Unsupported profile');
    }
    return Profile(
      portal: portal,
      websites: _loadWebsites(data),
      httpConsent: data['httpConsent'] as bool? ?? false,
      autoConnect: data['autoConnect'] as bool? ?? true,
      pauseUntilMs: data['pauseUntilMs'] is int
          ? data['pauseUntilMs'] as int
          : 0,
      fallback: data['fallback'] as bool? ?? true,
      interval: (data['interval'] as int? ?? 15).clamp(5, 120),
      attempts: (data['attempts'] as int? ?? 2).clamp(1, 3),
      cooldown: (data['cooldown'] as int? ?? 120).clamp(30, 600),
      accounts: List.unmodifiable(
        (data['accounts'] as List).map(
          (a) => CampusAccount.fromJson(a as Map<String, dynamic>),
        ),
      ),
      modes: ModeSettings.fromJson(
        data['modes'] as Map<String, dynamic>? ?? {},
      ),
      appearance: Appearance.fromJson(
        data['appearance'] as Map<String, dynamic>,
      ),
    );
  }
}
