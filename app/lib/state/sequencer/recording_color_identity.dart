import 'dart:convert';

final _editedTake = RegExp(r'^project_mic_edit_[0-9]+_take_([0-9a-f]{16})$');
final _mask = (BigInt.one << 64) - BigInt.one;
final _offset = BigInt.parse('cbf29ce484222325', radix: 16);
final _prime = BigInt.parse('100000001b3', radix: 16);

/// Matches native mic_take_color_identity. Resource IDs remain unique; only
/// replacement versions of a take inherit the same project-specific color.
String recordingColorIdentity(String id) {
  final inherited = _editedTake.firstMatch(id)?.group(1);
  if (inherited != null) return inherited;
  var hash = _offset;
  for (final byte in utf8.encode(id)) {
    hash = ((hash ^ BigInt.from(byte)) * _prime) & _mask;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}
