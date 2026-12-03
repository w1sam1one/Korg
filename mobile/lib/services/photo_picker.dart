import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';

/// En bild som personalen tagit med kameran.
typedef PickedPhoto = ({Uint8List bytes, String contentType});

/// Tar en bild med kameran. Bilden förminskas redan i telefonen (snabbare uppladdning
/// med dålig täckning). Servern förminskar och tar bort metadata igen.
///
/// [pick] kan bytas ut i testerna.
class PhotoPicker {
  static Future<PickedPhoto?> Function() pick = _camera;

  static Future<PickedPhoto?> _camera() async {
    final file = await ImagePicker().pickImage(
      source: ImageSource.camera,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 75,
      requestFullMetadata: false,
    );
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    return (bytes: bytes, contentType: contentTypeOf(bytes));
  }

  /// JPEG eller PNG, utifrån filens första byte (inte filnamnet).
  static String contentTypeOf(Uint8List b) =>
      b.length > 3 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 ? 'image/png' : 'image/jpeg';
}
