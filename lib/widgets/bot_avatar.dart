import 'dart:typed_data';

import 'package:flutter/material.dart';

/// A bot's avatar, or a coloured initial when it has none.
///
/// The server ships avatars as inline base64 data URLs in the list response
/// (app.py:1818), 1-5 KB each. Decoding happens once on the model and is cached
/// there, so this widget only ever receives bytes.
///
/// `errorBuilder` matters more than usual: the bytes come straight from a
/// server-side upload with no format guarantee, and an undecodable image must
/// degrade to a letter rather than throwing during a list build.
class BotAvatar extends StatelessWidget {
  const BotAvatar({
    super.key,
    required this.title,
    this.bytes,
    this.size = 44,
  });

  final String title;

  /// Already-decoded image bytes, not a data URL — `Bot.avatarBytes` does the
  /// decoding once and caches it.
  final Uint8List? bytes;

  final double size;

  @override
  Widget build(BuildContext context) {
    final data = bytes;
    if (data != null && data.isNotEmpty) {
      return ClipOval(
        child: Image.memory(
          data,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (context, _, __) => _fallback(context),
        ),
      );
    }
    return _fallback(context);
  }

  Widget _fallback(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Stable per-bot colour: same title always yields the same hue, so the
    // list stays visually recognisable between refreshes.
    final hue = (title.hashCode.abs() % 360).toDouble();
    final background = HSLColor.fromAHSL(
      1,
      hue,
      0.45,
      Theme.of(context).brightness == Brightness.dark ? 0.35 : 0.78,
    ).toColor();

    final letter = title.trim().isEmpty ? '?' : title.trim()[0].toUpperCase();

    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: background, shape: BoxShape.circle),
      child: Text(
        letter,
        style: TextStyle(
          fontSize: size * 0.42,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).brightness == Brightness.dark
              ? Colors.white
              : scheme.onSurface,
        ),
      ),
    );
  }
}
