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

/// The episode's play page does not expose the audio the task asked for.
/// Deliberately a subclass so retry policy can tell it apart from a transient
/// Kwik unpack failure: retrying "SUB is not available" can never succeed.
class AudioUnavailableException extends ExtractionException {
  const AudioUnavailableException(super.message, {super.cause});
}

class StorageException extends AppException {
  const StorageException(super.message, {super.cause});
}
