enum AudioVariant {
  sub('sub'),
  dub('dub'),
  hardsub('hardsub');

  const AudioVariant(this.label);

  final String label;

  static AudioVariant? fromLabel(Object? value) {
    if (value is! String) return null;
    for (final variant in AudioVariant.values) {
      if (variant.label == value) return variant;
    }
    return null;
  }
}
