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

class Appearance {
  const Appearance({
    this.mode = 'system',
    this.accent = 0xff147d6c,
    this.radius = 22,
    this.compact = false,
  });
  final String mode;
  final int accent;
  final double radius;
  final bool compact;
  Appearance copyWith({
    String? mode,
    int? accent,
    double? radius,
    bool? compact,
  }) => Appearance(
    mode: mode ?? this.mode,
    accent: accent ?? this.accent,
    radius: radius ?? this.radius,
    compact: compact ?? this.compact,
  );
  Map<String, Object> toJson() => {
    'mode': mode,
    'accent': accent,
    'radius': radius,
    'compact': compact,
  };
  factory Appearance.fromJson(Map<String, dynamic> data) => Appearance(
    mode: data['mode'] as String? ?? 'system',
    accent: (data['accent'] as int? ?? 0xff147d6c) | 0xff000000,
    radius: ((data['radius'] as num?)?.toDouble() ?? 22).clamp(8, 32),
    compact: data['compact'] as bool? ?? false,
  );
}

class Profile {
  const Profile({
    this.portal = defaultPortal,
    this.websites = defaultWebsites,
    this.httpConsent = false,
    this.autoConnect = true,
    this.fallback = true,
    this.interval = 15,
    this.attempts = 2,
    this.cooldown = 120,
    this.accounts = const [],
    this.appearance = const Appearance(),
  });
  final String portal;
  final List<String> websites;
  final bool httpConsent, autoConnect, fallback;
  final int interval, attempts, cooldown;
  final List<CampusAccount> accounts;
  final Appearance appearance;
  Profile copyWith({
    String? portal,
    List<String>? websites,
    bool? httpConsent,
    bool? autoConnect,
    bool? fallback,
    int? interval,
    int? attempts,
    int? cooldown,
    List<CampusAccount>? accounts,
    Appearance? appearance,
  }) => Profile(
    portal: portal ?? this.portal,
    websites: websites == null ? this.websites : List.unmodifiable(websites),
    httpConsent: httpConsent ?? this.httpConsent,
    autoConnect: autoConnect ?? this.autoConnect,
    fallback: fallback ?? this.fallback,
    interval: interval ?? this.interval,
    attempts: attempts ?? this.attempts,
    cooldown: cooldown ?? this.cooldown,
    accounts: accounts ?? this.accounts,
    appearance: appearance ?? this.appearance,
  );
  String encode() => jsonEncode({
    'v': 1,
    'portal': portal,
    'websites': websites,
    'httpConsent': httpConsent,
    'autoConnect': autoConnect,
    'fallback': fallback,
    'interval': interval,
    'attempts': attempts,
    'cooldown': cooldown,
    'accounts': accounts.map((a) => a.toJson()).toList(),
    'appearance': appearance.toJson(),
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
      fallback: data['fallback'] as bool? ?? true,
      interval: (data['interval'] as int? ?? 15).clamp(5, 120),
      attempts: (data['attempts'] as int? ?? 2).clamp(1, 3),
      cooldown: (data['cooldown'] as int? ?? 120).clamp(30, 600),
      accounts: List.unmodifiable(
        (data['accounts'] as List).map(
          (a) => CampusAccount.fromJson(a as Map<String, dynamic>),
        ),
      ),
      appearance: Appearance.fromJson(
        data['appearance'] as Map<String, dynamic>,
      ),
    );
  }
}
