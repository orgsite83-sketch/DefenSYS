/// Only normalize established BSIT formatting. Custom official names stay intact.
String normalizeSectionLabel(String value) {
  final cleaned = value
      .replaceAll(RegExp('[\u2010\u2011\u2012\u2013\u2212]'), '-')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final match = RegExp(
    r'^BSIT\s*[- ]?\s*([1-4])\s*([A-Z]+)$',
    caseSensitive: false,
  ).firstMatch(cleaned);
  return match == null ? cleaned : 'BSIT-${match[1]}${match[2]!.toUpperCase()}';
}
