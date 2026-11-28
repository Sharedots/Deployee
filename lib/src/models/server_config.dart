// Derived from HttpServe (Apache-2.0). Modified for DePloyee.
import 'dart:convert';

/// How the IP access list is interpreted.
enum IpFilterMode { allow, deny }

/// How the server treats write access from the network.
enum UploadAccess {
  /// Read-only: every upload is refused. Clients may browse and download.
  viewOnly('View only', 'Clients can browse and download, never write'),

  /// Uploads require a signed-in account with upload permission.
  authenticated('Sign-in required', 'Only accounts you create may upload'),

  /// Anyone who can reach the server may upload.
  anonymous('Anyone', 'No sign-in. Use only on networks you trust');

  const UploadAccess(this.label, this.description);
  final String label;
  final String description;
}

/// A server account. Passwords are stored only as a PBKDF2 hash.
class AuthUser {
  final String username;

  /// `pbkdf2$rounds$salt$hash`, or empty while a legacy entry awaits upgrade.
  final String passwordHash;

  /// Plaintext carried over from a pre-hash config, upgraded on next launch.
  final String legacyPassword;

  /// Whether this account may write files, as opposed to only reading them.
  final bool canUpload;

  /// Whether this account may rename and delete what is already published.
  ///
  /// Off by default, and deliberately separate from [canUpload]: adding files
  /// is recoverable, removing someone else's is not.
  final bool canManage;

  const AuthUser({
    required this.username,
    this.passwordHash = '',
    this.legacyPassword = '',
    this.canUpload = true,
    this.canManage = false,
  });

  bool get needsUpgrade => passwordHash.isEmpty && legacyPassword.isNotEmpty;

  AuthUser copyWith({String? passwordHash, bool? canUpload, bool? canManage}) =>
      AuthUser(
        username: username,
        passwordHash: passwordHash ?? this.passwordHash,
        legacyPassword: passwordHash != null ? '' : legacyPassword,
        canUpload: canUpload ?? this.canUpload,
        canManage: canManage ?? this.canManage,
      );

  Map<String, dynamic> toJson() => {
    'u': username,
    'h': passwordHash,
    'up': canUpload,
    'mg': canManage,
    if (legacyPassword.isNotEmpty) 'p': legacyPassword,
  };

  // A config written before management existed must not silently grant it, so
  // the absent key reads as false rather than defaulting on like canUpload.
  factory AuthUser.fromJson(Map<String, dynamic> json) => AuthUser(
    username: '${json['u'] ?? ''}',
    passwordHash: '${json['h'] ?? ''}',
    legacyPassword: '${json['p'] ?? ''}',
    canUpload: json['up'] != false,
    canManage: json['mg'] == true,
  );
}

/// A redirect / rewrite rule, the mod_alias + mod_rewrite equivalent.
class RedirectRule {
  /// Matched against the request path. Treated as a regular expression when
  /// [isRegex] is set, otherwise as an exact path match.
  final String pattern;
  final String target;
  final int statusCode;
  final bool isRegex;
  final bool enabled;

  const RedirectRule({
    required this.pattern,
    required this.target,
    this.statusCode = 302,
    this.isRegex = false,
    this.enabled = true,
  });

  RedirectRule copyWith({
    String? pattern,
    String? target,
    int? statusCode,
    bool? isRegex,
    bool? enabled,
  }) => RedirectRule(
    pattern: pattern ?? this.pattern,
    target: target ?? this.target,
    statusCode: statusCode ?? this.statusCode,
    isRegex: isRegex ?? this.isRegex,
    enabled: enabled ?? this.enabled,
  );

  Map<String, dynamic> toJson() => {
    'pattern': pattern,
    'target': target,
    'status': statusCode,
    'regex': isRegex,
    'enabled': enabled,
  };

  factory RedirectRule.fromJson(Map<String, dynamic> json) => RedirectRule(
    pattern: '${json['pattern'] ?? ''}',
    target: '${json['target'] ?? ''}',
    statusCode: (json['status'] as num?)?.toInt() ?? 302,
    isRegex: json['regex'] == true,
    enabled: json['enabled'] != false,
  );
}

/// The complete server configuration. Every field here maps to an observable
/// behaviour of [DePloyeerEngine]; the settings UI is a direct editor for it.
class ServerConfig {
  // ---- Network -----------------------------------------------------------
  final int port;

  /// When true the socket binds 0.0.0.0 and is reachable from the LAN.
  /// When false it binds 127.0.0.1 and is device-local only.
  final bool exposeToLan;
  final String documentRoot;
  final int idleTimeoutSeconds;
  final String serverHeader;

  /// Accent colours used by the pages the server renders, so the browser
  /// experience matches the app's theme.
  final String accentHex;
  final String accent2Hex;

  // ---- Static file serving ----------------------------------------------
  final bool directoryListing;
  final List<String> indexFiles;
  final bool showHiddenFiles;
  final bool rangeRequests;

  /// Names hidden from generated indexes, Apache's IndexIgnore. Supports `*`.
  final List<String> indexIgnore;

  /// File whose contents are appended below a generated index, Apache's
  /// ReadmeName. Empty disables it.
  final String indexReadme;

  /// Show the "Parent directory" link on generated indexes.
  final bool indexShowParent;
  final Map<String, String> customMimeTypes;
  final String defaultCharset;

  // ---- Caching -----------------------------------------------------------
  final bool etagEnabled;
  final bool cacheHeadersEnabled;
  final int cacheMaxAgeSeconds;

  // ---- Compression -------------------------------------------------------
  final bool gzipEnabled;
  final int gzipMinBytes;

  // ---- Authentication ----------------------------------------------------
  final bool basicAuthEnabled;
  final String authRealm;
  final List<AuthUser> users;

  // ---- CORS --------------------------------------------------------------
  final bool corsEnabled;
  final String corsOrigin;
  final String corsMethods;
  final String corsHeaders;
  final bool corsCredentials;

  // ---- Arbitrary response headers ---------------------------------------
  final Map<String, String> customHeaders;

  // ---- Uploads -----------------------------------------------------------
  /// Who may write to the server. This is the single switch that decides
  /// whether the upload endpoint exists at all.
  final UploadAccess uploadAccess;
  final int maxUploadMb;
  final bool uploadOverwrite;

  /// Whether anyone at all may rename and delete on an *open* server.
  ///
  /// Only [UploadAccess.anonymous] consults this. A read-only server grants
  /// management to nobody, and a sign-in server takes the grant from the
  /// account itself ([AuthUser.canManage]); a second switch there was only ever
  /// a way to give somebody a right that silently did nothing.
  final bool allowManage;

  /// How long a signed-in upload session stays valid.
  final int sessionHours;

  // ---- Access control ----------------------------------------------------
  final bool ipFilterEnabled;
  final IpFilterMode ipFilterMode;
  final List<String> ipList;

  /// Requests per minute per client IP. 0 disables throttling.
  final int rateLimitPerMinute;

  // ---- Developer features ------------------------------------------------
  final bool spaFallback;
  final bool liveReload;
  final bool adminApiEnabled;
  final String adminToken;
  final bool logRequests;
  final int maxLogEntries;
  final bool simulateLatency;
  final int simulatedLatencyMs;

  // ---- Rewrites / redirects ---------------------------------------------
  final List<RedirectRule> redirects;

  // ---- Custom error pages ------------------------------------------------
  final String custom404;
  final String custom403;

  // ---- TLS ---------------------------------------------------------------
  final bool tlsEnabled;
  final String tlsCertPath;
  final String tlsKeyPath;
  final String tlsKeyPassword;

  const ServerConfig({
    this.port = 8080,
    this.exposeToLan = true,
    this.documentRoot = '',
    this.idleTimeoutSeconds = 120,
    this.serverHeader = 'DePloyee',
    this.accentHex = '#10b981',
    this.accent2Hex = '#38bdf8',
    this.directoryListing = true,
    this.indexFiles = const ['index.html', 'index.htm'],
    this.showHiddenFiles = false,
    this.rangeRequests = true,
    this.indexIgnore = const [],
    this.indexReadme = 'README.md',
    this.indexShowParent = true,
    this.customMimeTypes = const {},
    this.defaultCharset = 'utf-8',
    this.etagEnabled = true,
    this.cacheHeadersEnabled = true,
    this.cacheMaxAgeSeconds = 0,
    this.gzipEnabled = true,
    this.gzipMinBytes = 1024,
    this.basicAuthEnabled = false,
    this.authRealm = 'DePloyee Restricted Area',
    this.users = const [],
    this.corsEnabled = false,
    this.corsOrigin = '*',
    this.corsMethods = 'GET, POST, PUT, DELETE, OPTIONS, HEAD',
    this.corsHeaders = 'Content-Type, Authorization, X-Requested-With',
    this.corsCredentials = false,
    this.customHeaders = const {},
    this.uploadAccess = UploadAccess.viewOnly,
    this.maxUploadMb = 64,
    this.uploadOverwrite = false,
    this.allowManage = false,
    this.sessionHours = 8,
    this.ipFilterEnabled = false,
    this.ipFilterMode = IpFilterMode.deny,
    this.ipList = const [],
    this.rateLimitPerMinute = 0,
    this.spaFallback = false,
    this.liveReload = false,
    this.adminApiEnabled = false,
    this.adminToken = '',
    this.logRequests = true,
    this.maxLogEntries = 500,
    this.simulateLatency = false,
    this.simulatedLatencyMs = 200,
    this.redirects = const [],
    this.custom404 = '',
    this.custom403 = '',
    this.tlsEnabled = false,
    this.tlsCertPath = '',
    this.tlsKeyPath = '',
    this.tlsKeyPassword = '',
  });

  String get scheme => tlsEnabled ? 'https' : 'http';

  /// Whether renaming and deleting is currently possible for anyone at all.
  ///
  /// The single place the rule lives, so the app's summaries, the served pages
  /// and the request pipeline can never describe it differently.
  bool get manageGranted => switch (uploadAccess) {
    UploadAccess.viewOnly => false,
    UploadAccess.anonymous => allowManage,
    UploadAccess.authenticated => users.any((u) => u.canManage),
  };

  /// How many accounts hold the rename-and-delete right.
  int get managerCount => users.where((u) => u.canManage).length;

  /// How many accounts may upload.
  int get uploaderCount => users.where((u) => u.canUpload).length;

  ServerConfig copyWith({
    int? port,
    bool? exposeToLan,
    String? documentRoot,
    int? idleTimeoutSeconds,
    String? serverHeader,
    String? accentHex,
    String? accent2Hex,
    bool? directoryListing,
    List<String>? indexFiles,
    bool? showHiddenFiles,
    bool? rangeRequests,
    List<String>? indexIgnore,
    String? indexReadme,
    bool? indexShowParent,
    Map<String, String>? customMimeTypes,
    String? defaultCharset,
    bool? etagEnabled,
    bool? cacheHeadersEnabled,
    int? cacheMaxAgeSeconds,
    bool? gzipEnabled,
    int? gzipMinBytes,
    bool? basicAuthEnabled,
    String? authRealm,
    List<AuthUser>? users,
    bool? corsEnabled,
    String? corsOrigin,
    String? corsMethods,
    String? corsHeaders,
    bool? corsCredentials,
    Map<String, String>? customHeaders,
    UploadAccess? uploadAccess,
    int? maxUploadMb,
    bool? uploadOverwrite,
    bool? allowManage,
    int? sessionHours,
    bool? ipFilterEnabled,
    IpFilterMode? ipFilterMode,
    List<String>? ipList,
    int? rateLimitPerMinute,
    bool? spaFallback,
    bool? liveReload,
    bool? adminApiEnabled,
    String? adminToken,
    bool? logRequests,
    int? maxLogEntries,
    bool? simulateLatency,
    int? simulatedLatencyMs,
    List<RedirectRule>? redirects,
    String? custom404,
    String? custom403,
    bool? tlsEnabled,
    String? tlsCertPath,
    String? tlsKeyPath,
    String? tlsKeyPassword,
  }) {
    return ServerConfig(
      port: port ?? this.port,
      exposeToLan: exposeToLan ?? this.exposeToLan,
      documentRoot: documentRoot ?? this.documentRoot,
      idleTimeoutSeconds: idleTimeoutSeconds ?? this.idleTimeoutSeconds,
      serverHeader: serverHeader ?? this.serverHeader,
      accentHex: accentHex ?? this.accentHex,
      accent2Hex: accent2Hex ?? this.accent2Hex,
      directoryListing: directoryListing ?? this.directoryListing,
      indexFiles: indexFiles ?? this.indexFiles,
      showHiddenFiles: showHiddenFiles ?? this.showHiddenFiles,
      rangeRequests: rangeRequests ?? this.rangeRequests,
      indexIgnore: indexIgnore ?? this.indexIgnore,
      indexReadme: indexReadme ?? this.indexReadme,
      indexShowParent: indexShowParent ?? this.indexShowParent,
      customMimeTypes: customMimeTypes ?? this.customMimeTypes,
      defaultCharset: defaultCharset ?? this.defaultCharset,
      etagEnabled: etagEnabled ?? this.etagEnabled,
      cacheHeadersEnabled: cacheHeadersEnabled ?? this.cacheHeadersEnabled,
      cacheMaxAgeSeconds: cacheMaxAgeSeconds ?? this.cacheMaxAgeSeconds,
      gzipEnabled: gzipEnabled ?? this.gzipEnabled,
      gzipMinBytes: gzipMinBytes ?? this.gzipMinBytes,
      basicAuthEnabled: basicAuthEnabled ?? this.basicAuthEnabled,
      authRealm: authRealm ?? this.authRealm,
      users: users ?? this.users,
      corsEnabled: corsEnabled ?? this.corsEnabled,
      corsOrigin: corsOrigin ?? this.corsOrigin,
      corsMethods: corsMethods ?? this.corsMethods,
      corsHeaders: corsHeaders ?? this.corsHeaders,
      corsCredentials: corsCredentials ?? this.corsCredentials,
      customHeaders: customHeaders ?? this.customHeaders,
      uploadAccess: uploadAccess ?? this.uploadAccess,
      maxUploadMb: maxUploadMb ?? this.maxUploadMb,
      uploadOverwrite: uploadOverwrite ?? this.uploadOverwrite,
      allowManage: allowManage ?? this.allowManage,
      sessionHours: sessionHours ?? this.sessionHours,
      ipFilterEnabled: ipFilterEnabled ?? this.ipFilterEnabled,
      ipFilterMode: ipFilterMode ?? this.ipFilterMode,
      ipList: ipList ?? this.ipList,
      rateLimitPerMinute: rateLimitPerMinute ?? this.rateLimitPerMinute,
      spaFallback: spaFallback ?? this.spaFallback,
      liveReload: liveReload ?? this.liveReload,
      adminApiEnabled: adminApiEnabled ?? this.adminApiEnabled,
      adminToken: adminToken ?? this.adminToken,
      logRequests: logRequests ?? this.logRequests,
      maxLogEntries: maxLogEntries ?? this.maxLogEntries,
      simulateLatency: simulateLatency ?? this.simulateLatency,
      simulatedLatencyMs: simulatedLatencyMs ?? this.simulatedLatencyMs,
      redirects: redirects ?? this.redirects,
      custom404: custom404 ?? this.custom404,
      custom403: custom403 ?? this.custom403,
      tlsEnabled: tlsEnabled ?? this.tlsEnabled,
      tlsCertPath: tlsCertPath ?? this.tlsCertPath,
      tlsKeyPath: tlsKeyPath ?? this.tlsKeyPath,
      tlsKeyPassword: tlsKeyPassword ?? this.tlsKeyPassword,
    );
  }

  Map<String, dynamic> toJson() => {
    'port': port,
    'exposeToLan': exposeToLan,
    'documentRoot': documentRoot,
    'idleTimeoutSeconds': idleTimeoutSeconds,
    'serverHeader': serverHeader,
    'accentHex': accentHex,
    'accent2Hex': accent2Hex,
    'directoryListing': directoryListing,
    'indexFiles': indexFiles,
    'showHiddenFiles': showHiddenFiles,
    'rangeRequests': rangeRequests,
    'indexIgnore': indexIgnore,
    'indexReadme': indexReadme,
    'indexShowParent': indexShowParent,
    'customMimeTypes': customMimeTypes,
    'defaultCharset': defaultCharset,
    'etagEnabled': etagEnabled,
    'cacheHeadersEnabled': cacheHeadersEnabled,
    'cacheMaxAgeSeconds': cacheMaxAgeSeconds,
    'gzipEnabled': gzipEnabled,
    'gzipMinBytes': gzipMinBytes,
    'basicAuthEnabled': basicAuthEnabled,
    'authRealm': authRealm,
    'users': users.map((u) => u.toJson()).toList(),
    'corsEnabled': corsEnabled,
    'corsOrigin': corsOrigin,
    'corsMethods': corsMethods,
    'corsHeaders': corsHeaders,
    'corsCredentials': corsCredentials,
    'customHeaders': customHeaders,
    'uploadAccess': uploadAccess.name,
    'maxUploadMb': maxUploadMb,
    'uploadOverwrite': uploadOverwrite,
    'allowManage': allowManage,
    'sessionHours': sessionHours,
    'ipFilterEnabled': ipFilterEnabled,
    'ipFilterMode': ipFilterMode.name,
    'ipList': ipList,
    'rateLimitPerMinute': rateLimitPerMinute,
    'spaFallback': spaFallback,
    'liveReload': liveReload,
    'adminApiEnabled': adminApiEnabled,
    'adminToken': adminToken,
    'logRequests': logRequests,
    'maxLogEntries': maxLogEntries,
    'simulateLatency': simulateLatency,
    'simulatedLatencyMs': simulatedLatencyMs,
    'redirects': redirects.map((r) => r.toJson()).toList(),
    'custom404': custom404,
    'custom403': custom403,
    'tlsEnabled': tlsEnabled,
    'tlsCertPath': tlsCertPath,
    'tlsKeyPath': tlsKeyPath,
    'tlsKeyPassword': tlsKeyPassword,
  };

  static List<String> _stringList(dynamic value, List<String> fallback) {
    if (value is List) {
      return value.map((e) => '$e').where((e) => e.isNotEmpty).toList();
    }
    return fallback;
  }

  static Map<String, String> _stringMap(dynamic value) {
    if (value is Map) {
      return value.map((k, v) => MapEntry('$k', '$v'));
    }
    return const {};
  }

  factory ServerConfig.fromJson(Map<String, dynamic> json) {
    const d = ServerConfig();
    return ServerConfig(
      port: (json['port'] as num?)?.toInt() ?? d.port,
      exposeToLan: json['exposeToLan'] as bool? ?? d.exposeToLan,
      documentRoot: '${json['documentRoot'] ?? d.documentRoot}',
      idleTimeoutSeconds:
          (json['idleTimeoutSeconds'] as num?)?.toInt() ?? d.idleTimeoutSeconds,
      serverHeader: '${json['serverHeader'] ?? d.serverHeader}',
      accentHex: '${json['accentHex'] ?? d.accentHex}',
      accent2Hex: '${json['accent2Hex'] ?? d.accent2Hex}',
      directoryListing: json['directoryListing'] as bool? ?? d.directoryListing,
      indexFiles: _stringList(json['indexFiles'], d.indexFiles),
      showHiddenFiles: json['showHiddenFiles'] as bool? ?? d.showHiddenFiles,
      rangeRequests: json['rangeRequests'] as bool? ?? d.rangeRequests,
      indexIgnore: _stringList(json['indexIgnore'], d.indexIgnore),
      indexReadme: '${json['indexReadme'] ?? d.indexReadme}',
      indexShowParent: json['indexShowParent'] as bool? ?? d.indexShowParent,
      customMimeTypes: _stringMap(json['customMimeTypes']),
      defaultCharset: '${json['defaultCharset'] ?? d.defaultCharset}',
      etagEnabled: json['etagEnabled'] as bool? ?? d.etagEnabled,
      cacheHeadersEnabled:
          json['cacheHeadersEnabled'] as bool? ?? d.cacheHeadersEnabled,
      cacheMaxAgeSeconds:
          (json['cacheMaxAgeSeconds'] as num?)?.toInt() ?? d.cacheMaxAgeSeconds,
      gzipEnabled: json['gzipEnabled'] as bool? ?? d.gzipEnabled,
      gzipMinBytes: (json['gzipMinBytes'] as num?)?.toInt() ?? d.gzipMinBytes,
      basicAuthEnabled: json['basicAuthEnabled'] as bool? ?? d.basicAuthEnabled,
      authRealm: '${json['authRealm'] ?? d.authRealm}',
      users:
          (json['users'] as List?)
              ?.whereType<Map>()
              .map((e) => AuthUser.fromJson(e.cast<String, dynamic>()))
              .toList() ??
          d.users,
      corsEnabled: json['corsEnabled'] as bool? ?? d.corsEnabled,
      corsOrigin: '${json['corsOrigin'] ?? d.corsOrigin}',
      corsMethods: '${json['corsMethods'] ?? d.corsMethods}',
      corsHeaders: '${json['corsHeaders'] ?? d.corsHeaders}',
      corsCredentials: json['corsCredentials'] as bool? ?? d.corsCredentials,
      customHeaders: _stringMap(json['customHeaders']),
      // Configs written before upload modes existed carried a plain bool;
      // an enabled server maps to anonymous, which is what it behaved as.
      uploadAccess: UploadAccess.values.firstWhere(
        (m) => m.name == json['uploadAccess'],
        orElse: () => json['uploadsEnabled'] == true
            ? UploadAccess.anonymous
            : d.uploadAccess,
      ),
      sessionHours: (json['sessionHours'] as num?)?.toInt() ?? d.sessionHours,
      maxUploadMb: (json['maxUploadMb'] as num?)?.toInt() ?? d.maxUploadMb,
      uploadOverwrite: json['uploadOverwrite'] as bool? ?? d.uploadOverwrite,
      allowManage: json['allowManage'] as bool? ?? d.allowManage,
      ipFilterEnabled: json['ipFilterEnabled'] as bool? ?? d.ipFilterEnabled,
      ipFilterMode: IpFilterMode.values.firstWhere(
        (m) => m.name == json['ipFilterMode'],
        orElse: () => d.ipFilterMode,
      ),
      ipList: _stringList(json['ipList'], d.ipList),
      rateLimitPerMinute:
          (json['rateLimitPerMinute'] as num?)?.toInt() ?? d.rateLimitPerMinute,
      spaFallback: json['spaFallback'] as bool? ?? d.spaFallback,
      liveReload: json['liveReload'] as bool? ?? d.liveReload,
      adminApiEnabled: json['adminApiEnabled'] as bool? ?? d.adminApiEnabled,
      adminToken: '${json['adminToken'] ?? d.adminToken}',
      logRequests: json['logRequests'] as bool? ?? d.logRequests,
      maxLogEntries:
          (json['maxLogEntries'] as num?)?.toInt() ?? d.maxLogEntries,
      simulateLatency: json['simulateLatency'] as bool? ?? d.simulateLatency,
      simulatedLatencyMs:
          (json['simulatedLatencyMs'] as num?)?.toInt() ?? d.simulatedLatencyMs,
      redirects:
          (json['redirects'] as List?)
              ?.whereType<Map>()
              .map((e) => RedirectRule.fromJson(e.cast<String, dynamic>()))
              .toList() ??
          d.redirects,
      custom404: '${json['custom404'] ?? d.custom404}',
      custom403: '${json['custom403'] ?? d.custom403}',
      tlsEnabled: json['tlsEnabled'] as bool? ?? d.tlsEnabled,
      tlsCertPath: '${json['tlsCertPath'] ?? d.tlsCertPath}',
      tlsKeyPath: '${json['tlsKeyPath'] ?? d.tlsKeyPath}',
      tlsKeyPassword: '${json['tlsKeyPassword'] ?? d.tlsKeyPassword}',
    );
  }

  String encode() => jsonEncode(toJson());

  static ServerConfig decode(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) {
        return ServerConfig.fromJson(decoded);
      }
    } catch (_) {
      // Fall through to defaults on any corrupt persisted state.
    }
    return const ServerConfig();
  }
}
