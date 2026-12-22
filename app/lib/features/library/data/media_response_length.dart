import 'dart:io';

// Some direct file servers return 206 even without a Range header.
// Only accept that response when it demonstrably contains the whole file.
int? completeRangeLength(HttpClientResponse response) {
  final span = RegExp(
    r'^bytes 0-([0-9]+)/([0-9]+)$',
  ).firstMatch(response.headers.value(HttpHeaders.contentRangeHeader) ?? '');
  if (span == null) return null;
  final end = int.tryParse(span.group(1)!),
      total = int.tryParse(span.group(2)!);
  if (end == null ||
      total == null ||
      total <= 0 ||
      end != total - 1 ||
      response.contentLength >= 0 && response.contentLength != total) {
    return null;
  }
  return total;
}

int? expectedCompleteResponseLength(HttpClientResponse response) =>
    response.statusCode == 206
    ? completeRangeLength(response)
    : response.contentLength >= 0
    ? response.contentLength
    : null;
