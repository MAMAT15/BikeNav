import 'dart:io';

/// Settings read from the environment. On Render they come from the
/// service's environment settings; locally they come from `backend/.env`.
class Config {
  final String databaseUrl;
  final Uri jwksUrl;
  final String issuer;
  final int verifyThreshold;
  final int port;

  const Config({
    required this.databaseUrl,
    required this.jwksUrl,
    required this.issuer,
    required this.verifyThreshold,
    required this.port,
  });

  /// Reads `.env` (if it exists) and then the real environment, which wins.
  /// Throws a [StateError] naming every missing variable.
  factory Config.load({String envFile = '.env'}) {
    final values = <String, String>{
      ...readEnvFile(envFile),
      ...Platform.environment,
    };
    return Config.fromMap(values);
  }

  factory Config.fromMap(Map<String, String> values) {
    String? value(String name) {
      final v = values[name]?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    const required = ['DATABASE_URL', 'SUPABASE_JWKS_URL', 'SUPABASE_ISSUER'];
    final missing = required.where((name) => value(name) == null).toList();
    if (missing.isNotEmpty) {
      throw StateError('Missing environment variables: ${missing.join(', ')}');
    }

    final threshold = int.tryParse(value('VERIFY_THRESHOLD') ?? '3');
    if (threshold == null || threshold < 1) {
      throw StateError('VERIFY_THRESHOLD must be a whole number of 1 or more.');
    }
    final port = int.tryParse(value('PORT') ?? '8080');
    if (port == null) throw StateError('PORT must be a number.');

    return Config(
      databaseUrl: value('DATABASE_URL')!,
      jwksUrl: Uri.parse(value('SUPABASE_JWKS_URL')!),
      issuer: value('SUPABASE_ISSUER')!,
      verifyThreshold: threshold,
      port: port,
    );
  }
}

/// A minimal `.env` reader: `NAME=value` lines, `#` comments, optional
/// surrounding quotes. Values are taken literally (no `$VAR` expansion), so a
/// password containing `$` stays intact.
Map<String, String> readEnvFile(String path) {
  final file = File(path);
  if (!file.existsSync()) return const {};

  final values = <String, String>{};
  for (final raw in file.readAsLinesSync()) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final name = line.substring(0, eq).trim();
    var value = line.substring(eq + 1).trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1);
    }
    values[name] = value;
  }
  return values;
}
