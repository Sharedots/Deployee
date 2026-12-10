import 'dart:io';

import 'package:flutter/services.dart';

/// Turning exceptions into text a person can act on.
///
/// Lives in `core` rather than the widget layer because controllers and
/// services capture failure text long before anything decides to display it.

/// A short, human-readable summary of an exception, for a one-line message.
String summarizeFailure(Object error) {
  if (error is FileSystemException) {
    final os = error.osError?.message;
    return os == null || os.isEmpty ? error.message : '${error.message}: $os';
  }
  if (error is SocketException) {
    final os = error.osError?.message;
    return os == null || os.isEmpty ? error.message : os;
  }
  if (error is PlatformException) {
    return error.message ?? error.code;
  }
  final text = '$error';
  return text.startsWith('Exception: ') ? text.substring(11) : text;
}

/// The full technical picture of a failure: type, platform error codes, the
/// path or address involved, and the leading stack frames.
String describeFailure(Object error, [StackTrace? stack]) {
  final buffer = StringBuffer();

  if (error is PlatformException) {
    buffer.writeln('PlatformException(${error.code})');
    if (error.message != null) buffer.writeln(error.message);
    if (error.details != null) buffer.writeln('details: ${error.details}');
  } else if (error is FileSystemException) {
    buffer.writeln('FileSystemException: ${error.message}');
    if (error.path != null && error.path!.isNotEmpty) {
      buffer.writeln('path: ${error.path}');
    }
    final os = error.osError;
    if (os != null) buffer.writeln('os error ${os.errorCode}: ${os.message}');
  } else if (error is SocketException) {
    buffer.writeln('SocketException: ${error.message}');
    if (error.address != null) buffer.writeln('address: ${error.address}');
    if (error.port != null) buffer.writeln('port: ${error.port}');
    final os = error.osError;
    if (os != null) buffer.writeln('os error ${os.errorCode}: ${os.message}');
  } else {
    buffer.writeln('${error.runtimeType}: $error');
  }

  if (stack != null) {
    final frames = stack
        .toString()
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .take(12)
        .join('\n');
    if (frames.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln(frames);
    }
  }

  return buffer.toString().trimRight();
}

/// One item that could not be processed during a bulk operation.
class BatchFailure {
  const BatchFailure(this.name, this.error);

  /// Display name of the item, normally a file or folder name.
  final String name;
  final Object error;

  String get reason => summarizeFailure(error);
}

/// The result of an operation applied to many items, where some may fail
/// without invalidating the rest.
class BatchOutcome {
  const BatchOutcome({required this.succeeded, this.failures = const []});

  final int succeeded;
  final List<BatchFailure> failures;

  int get attempted => succeeded + failures.length;
  bool get hasFailures => failures.isNotEmpty;
  bool get allFailed => succeeded == 0 && failures.isNotEmpty;

  /// Per-item reasons, one line each, for a notification's details block.
  String get failureDetails =>
      failures.map((f) => '${f.name}: ${f.reason}').join('\n');
}

/// Scrubs GitHub tokens, Bearer headers, and explicit secrets from diagnostic text.
String redactSecrets(String text, [Iterable<String?> secrets = const []]) {
  var result = text;
  for (final secret in secrets) {
    if (secret != null && secret.isNotEmpty) {
      result = result.replaceAll(secret, '[REDACTED]');
    }
  }
  result = result.replaceAll(
    RegExp(r'(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}', caseSensitive: false),
    r'$1[REDACTED]',
  );
  result = result.replaceAll(
    RegExp(r'\b(gh[pousr]_[A-Za-z0-9_]{10,}|github_pat_[A-Za-z0-9_]{10,})'),
    '[REDACTED]',
  );
  result = result.replaceAllMapped(
    RegExp(r'(TUNNEL_TOKEN=|--token[=\s]+)[A-Za-z0-9_=-]{12,}', caseSensitive: false),
    (m) => '${m[1]}[REDACTED]',
  );
  return result;
}
