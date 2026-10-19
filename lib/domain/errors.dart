sealed class AppException implements Exception {
  const AppException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => '$runtimeType: $message';
}

class NetworkException extends AppException {
  const NetworkException(super.message, {super.cause});
}

class ChallengeRequiredException extends AppException {
  const ChallengeRequiredException([
    super.message = 'Cloudflare clearance required',
  ]);
}

class ParseException extends AppException {
  const ParseException(super.message, {super.cause});
}

class ExtractionException extends AppException {
  const ExtractionException(super.message, {super.cause});
}

class StorageException extends AppException {
  const StorageException(super.message, {super.cause});
}

class ClearanceExpiredException extends AppException {
  const ClearanceExpiredException([super.message = 'Clearance expired']);
}
