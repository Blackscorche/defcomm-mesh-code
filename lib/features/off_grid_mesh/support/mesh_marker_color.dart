import 'package:flutter/material.dart';

/// The SDK's radio protocol supports 16 distinct marker colors per node
/// (`MarkerColor` proto enum, decoded to these same strings by
/// `EdgezMeshSession._markerId()`). The map/sidebar rendering only ever
/// distinguished 5 of them, collapsing everything else — including the
/// default `'blue'` — into the same color, so two teammates who both leave
/// their marker on the default would render identically.
const List<String> meshMarkerColorNames = [
  'red',
  'blue',
  'purple',
  'yellow',
  'pink',
  'brown',
  'green',
  'orange',
  'deep_purple',
  'light_blue',
  'cyan',
  'teal',
  'lime',
  'deep_orange',
  'gray',
  'blue_gray',
];

const Map<String, Color> _meshMarkerColors = {
  'red': Colors.redAccent,
  'blue': Colors.lightBlueAccent,
  'purple': Colors.purpleAccent,
  'yellow': Colors.yellowAccent,
  'pink': Colors.pinkAccent,
  'brown': Colors.brown,
  'green': Colors.greenAccent,
  'orange': Colors.orangeAccent,
  'deep_purple': Colors.deepPurpleAccent,
  'light_blue': Colors.lightBlue,
  'cyan': Colors.cyanAccent,
  'teal': Colors.tealAccent,
  'lime': Colors.limeAccent,
  'deep_orange': Colors.deepOrangeAccent,
  'gray': Colors.grey,
  'blue_gray': Colors.blueGrey,
};

/// Color for a node's marker. If the node is still on the SDK default
/// (`'blue'`, i.e. never manually changed in Device Settings), falls back to
/// a color deterministically derived from [fallbackKey] (typically the
/// node's `nodeNum`) so teammates who haven't picked a color still render
/// distinctly on the map and in team lists, instead of all collapsing onto
/// the same default blue.
Color meshMarkerColor(String marker, {int? fallbackKey}) {
  if (marker == 'blue' && fallbackKey != null) {
    final name = meshMarkerColorNames[fallbackKey.hashCode.abs() % meshMarkerColorNames.length];
    return _meshMarkerColors[name] ?? Colors.lightBlueAccent;
  }
  return _meshMarkerColors[marker] ?? Colors.lightBlueAccent;
}
