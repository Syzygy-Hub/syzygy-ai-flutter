/// One piece of a message.
sealed class ContentPart {
  const ContentPart();
}

final class TextPart extends ContentPart {
  const TextPart(this.text);
  final String text;
}

/// An image given either as a [url] or as base64 [data] with its [mimeType].
final class ImagePart extends ContentPart {
  const ImagePart.url(String this.url)
      : data = null,
        mimeType = null;

  const ImagePart.base64(String this.data, {required String this.mimeType})
      : url = null;

  final String? url;
  final String? data;
  final String? mimeType;
}

/// A file as base64 [data].
final class FilePart extends ContentPart {
  const FilePart(this.data, {required this.mimeType, this.filename});
  final String data;
  final String mimeType;
  final String? filename;
}

/// Model reasoning. It is never sent back to the model.
final class ThinkingPart extends ContentPart {
  const ThinkingPart(this.text, {this.signature});
  final String text;
  final String? signature;
}
