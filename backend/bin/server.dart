import 'dart:async';
import 'dart:io';

import 'package:bikenav_backend/app.dart';
import 'package:bikenav_backend/auth.dart';
import 'package:bikenav_backend/config.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

Future<void> main() async {
  final Config config;
  try {
    config = Config.load();
  } on StateError catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
    return;
  }

  final pool = openPool(config.databaseUrl);
  final handler = buildHandler(
    db: pool,
    verifier: TokenVerifier.forUrl(
      jwksUrl: config.jwksUrl,
      issuer: config.issuer,
    ),
    verifyThreshold: config.verifyThreshold,
  );

  // Render (and Docker) need the server on all interfaces, not localhost.
  final server = await shelf_io.serve(
    handler,
    InternetAddress.anyIPv4,
    config.port,
  );
  stdout.writeln('BikeNav backend listening on port ${server.port}');

  Future<void> shutDown(ProcessSignal signal) async {
    stdout.writeln('Received $signal, shutting down.');
    await server.close();
    await pool.close();
    exit(0);
  }

  ProcessSignal.sigint.watch().listen(shutDown);
  if (!Platform.isWindows) ProcessSignal.sigterm.watch().listen(shutDown);
}
