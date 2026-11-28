import 'dart:io';

import 'package:flutter/material.dart';

/// Layar penuh untuk memperbesar gambar lokal (cubit untuk zoom, geser untuk pan).
class ImageViewerScreen extends StatelessWidget {
  const ImageViewerScreen({super.key, required this.path, required this.title});

  final String path;
  final String title;

  /// Membuka penampil sebagai layar penuh.
  static Future<void> open(BuildContext context, String path, String title) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (BuildContext context) =>
            ImageViewerScreen(path: path, title: title),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(title: Text(title)),
      body: InteractiveViewer(
        key: const Key('image_viewer'),
        minScale: 0.5,
        maxScale: 6,
        child: Center(
          child: Image.file(
            File(path),
            fit: BoxFit.contain,
            errorBuilder: (BuildContext context, Object error, StackTrace? stack) {
              return const Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Gambar tidak dapat dibuka.',
                  style: TextStyle(color: Colors.white),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
