// VERIFY: image_picker ^1.1.2 API — ImagePicker(), pickImage(source:,
// maxWidth:, maxHeight:, imageQuality:), XFile.readAsBytes()/name/path.
//
// These four have been stable across the whole 1.x line. If a future major
// moves them, this file is the only place that touches the plugin.


import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';

import '../models/models.dart';

/// Set false to hide image attachment entirely and drop the plugin.
///
/// The escape hatch exists for the same reason as [kUseDeviceAsr] and
/// [kUseStreamingPcm]: this is the only feature in the app that needs a camera,
/// and it must be possible to remove it without unpicking the chat screen.
const bool kUseImageAttachments = true;

/// Captures a photo (or picks one) and packages it for a chat turn.
///
/// ## Why the image is downscaled here rather than server-side
///
/// There is no upload endpoint — an attachment rides inline in the chat body
/// as a base64 data URL (the server's `AttachmentSpec`). Base64 inflates by a
/// third, so a stock 12 MP phone photo would put roughly 6 MB on the wire for
/// every turn, over cellular, before the model sees anything. 1600px at
/// quality 82 lands around 300-600 KB, which is well inside what a vision
/// model consumes anyway — most tile inputs to 1024px or less.
///
/// The resize runs in the platform picker, not in Dart. A pure-Dart resize of
/// a 12 MP image on the UI isolate janks visibly, which is why there is no
/// `image` package in the pubspec.
class ImageCapture {
  ImageCapture({ImagePicker? picker}) : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  /// The long edge, in pixels, after downscaling.
  static const double maxDimension = 1600;

  /// JPEG quality. 82 is the usual knee — visually clean, roughly a third the
  /// bytes of 95.
  static const int quality = 82;

  /// Refuse anything larger. Nothing produced by the settings above comes
  /// close; this catches a picker that ignored them (some OEM gallery
  /// providers return the original when the source is a cloud document).
  static const int maxBytes = 4 * 1024 * 1024;

  Future<CaptureResult> pick(ImageSource source) async {
    if (!kUseImageAttachments) return const CaptureResult.cancelled();
    try {
      final file = await _picker.pickImage(
        source: source,
        maxWidth: maxDimension,
        maxHeight: maxDimension,
        imageQuality: quality,
      );
      // Null means the user backed out of the camera or the picker. That is a
      // normal outcome, not a failure, and must not raise anything.
      if (file == null) return const CaptureResult.cancelled();

      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        return const CaptureResult.failed('That image came back empty.');
      }
      if (bytes.length > maxBytes) {
        return CaptureResult.failed(
          'That image is ${(bytes.length / (1024 * 1024)).toStringAsFixed(1)} MB '
          'even after resizing, which is too large to send inline. '
          'Try photographing it instead of picking the original file.',
        );
      }

      return CaptureResult.picked(OutgoingAttachment(
        name: file.name,
        bytes: bytes,
        mime: mimeFor(file.name),
      ));
    } catch (e) {
      if (kDebugMode) debugPrint('image capture failed: $e');
      return CaptureResult.failed(describeCaptureError(e));
    }
  }

  /// Derived from the filename, because the picker does not report a type.
  ///
  /// Defaults to JPEG: setting `imageQuality` makes the plugin re-encode as
  /// JPEG on both platforms, so an unrecognised extension is far more likely
  /// to be a JPEG with an odd name than an actual exotic format.
  static String mimeFor(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.heic') || lower.endsWith('.heif')) return 'image/heic';
    return 'image/jpeg';
  }
}

/// Why a capture ended. Cancelling is deliberately not an error.
class CaptureResult {
  const CaptureResult.picked(OutgoingAttachment this.attachment) : error = null;
  const CaptureResult.cancelled()
      : attachment = null,
        error = null;
  const CaptureResult.failed(String this.error) : attachment = null;

  final OutgoingAttachment? attachment;
  final String? error;

  bool get isCancelled => attachment == null && error == null;
}

/// Turns a picker exception into something worth showing.
String describeCaptureError(Object error) {
  final text = error.toString();
  if (text.contains('camera_access_denied') ||
      text.contains('photo_access_denied')) {
    return 'Access was denied. Allow the camera or photo permission in the '
        'system settings for this app, then try again.';
  }
  if (text.contains('no_available_camera')) {
    return 'This device reports no camera available.';
  }
  if (text.contains('already_active')) {
    return 'A picker is already open.';
  }
  return 'Could not get the image. $text';
}
