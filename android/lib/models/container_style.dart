// Container look. Colour tags, icons and quick presets for the five container slots.
import 'dart:ui' show Color;

/// One colour tag. [key] is what settings store. [label] is shown in the picker.
class ContainerColorTag {
  const ContainerColorTag(this.key, this.label, this.color);
  final String key;
  final String label;
  final Color color;
}

const List<ContainerColorTag> kContainerColorTags = [
  ContainerColorTag('blue', 'Blue', Color(0xFF3B82F6)),
  ContainerColorTag('emerald', 'Emerald', Color(0xFF10B981)),
  ContainerColorTag('amber', 'Amber', Color(0xFFF59E0B)),
  ContainerColorTag('violet', 'Violet', Color(0xFF8B5CF6)),
  ContainerColorTag('rose', 'Rose', Color(0xFFF43F5E)),
];

/// Icon keys for the picker. Each one must exist in OxideIcon.
const List<String> kContainerIconKeys = [
  'briefcase', 'user', 'shopping_bag', 'landmark', 'users',
  'house', 'star', 'gamepad_2', 'plane', 'heart',
];

/// A one-tap starting point: name, colour and icon together.
class ContainerPreset {
  const ContainerPreset(this.name, this.colorKey, this.iconKey);
  final String name;
  final String colorKey;
  final String iconKey;
}

const List<ContainerPreset> kContainerPresets = [
  ContainerPreset('Work', 'blue', 'briefcase'),
  ContainerPreset('Personal', 'emerald', 'user'),
  ContainerPreset('Shopping', 'amber', 'shopping_bag'),
  ContainerPreset('Banking', 'violet', 'landmark'),
  ContainerPreset('Social', 'rose', 'users'),
];

/// Colour for a stored key. An unknown key falls back to the first tag.
Color containerColorFor(String key) {
  for (final tag in kContainerColorTags) {
    if (tag.key == key) return tag.color;
  }
  return kContainerColorTags.first.color;
}
