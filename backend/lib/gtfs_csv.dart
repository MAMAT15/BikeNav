import 'dart:convert';

import 'package:archive/archive.dart';

Iterable<Map<String, String>> csvRows(ArchiveFile file) sync* {
  final content = file.readBytes();
  if (content == null) return;
  final lines = const LineSplitter().convert(utf8.decode(content));
  if (lines.isEmpty) return;
  final headers = _parseCsvLine(lines.first);
  for (final line in lines.skip(1)) {
    final values = _parseCsvLine(line);
    if (values.length != headers.length) continue;
    yield {
      for (var index = 0; index < headers.length; index++)
        headers[index]: values[index],
    };
  }
}

List<String> _parseCsvLine(String line) {
  final values = <String>[];
  final value = StringBuffer();
  var quoted = false;
  for (var index = 0; index < line.length; index++) {
    final character = line[index];
    if (character == '"') {
      if (quoted && index + 1 < line.length && line[index + 1] == '"') {
        value.write('"');
        index++;
      } else {
        quoted = !quoted;
      }
    } else if (character == ',' && !quoted) {
      values.add(value.toString());
      value.clear();
    } else {
      value.write(character);
    }
  }
  values.add(value.toString());
  return values;
}
