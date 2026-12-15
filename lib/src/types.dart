import 'dart:typed_data';

enum PaletteProfile {
  mono,
  master4,
  master8,
  master16,
  master32,
  master64,
  grayscale16,
  grayscale32,
  grayscale8,
  dynamicGlobal8,
  dynamicGlobal16,
  dynamicGlobal32,
  dynamicGlobal64,
  dynamicGlobal128,
  dynamicGlobal256,
  dynamicGlobal512,

  /// Any colour with 4 bits per channel: entry 0xRGB is (R×17, G×17, B×17).
  rgb4096,
}

enum ImageMode {
  rawGlobal,
  rawLocal,
  rleLocal,
  sparseBg,
  regionsBg,
  biColorMask,
  rowDelta,
  rowRepeat,
  extended,
}

enum ExtendedImageMode {
  wrappedBlock,
  solidRects,
  compactRle,
  compactSparse,
  lzPixels,
  quadtree,
  bitplanes,
  compactRowDelta,
}

enum ScanMode { h, v, s, sv }

enum DynamicPaletteReferenceEncoding {
  flat,
  banked8x64,
  sortedDelta,
  rangeRuns,
  profileBitmap,
  bankBitmaps,
}

enum Im4EncodingVersion { v1Legacy, v2, v3, v4 }

enum Im4OutputTarget { text, binary }

const int im4CodecVersionV1 = 1;
const int im4CodecVersionV2 = 2;
const int im4CompressionLevelHigh = 0;
const int im4CompressionLevelNormal = 1;
const int im4CompressionLevelExtreme = 2;
const int im4DefaultCompressionLevel = im4CompressionLevelHigh;

extension PaletteProfileKind on PaletteProfile {
  bool get isDynamic {
    return switch (this) {
      PaletteProfile.dynamicGlobal8 ||
      PaletteProfile.dynamicGlobal16 ||
      PaletteProfile.dynamicGlobal32 ||
      PaletteProfile.dynamicGlobal64 ||
      PaletteProfile.dynamicGlobal128 ||
      PaletteProfile.dynamicGlobal256 ||
      PaletteProfile.dynamicGlobal512 => true,
      _ => false,
    };
  }

  bool get isFixed => !isDynamic;
}

class Im4RasterImage {
  final int width;
  final int height;
  final PaletteProfile paletteProfile;
  final List<int> pixels;
  final int? transparentColor;
  final Im4EncodingVersion encodingVersion;

  Im4RasterImage({
    required this.width,
    required this.height,
    required this.paletteProfile,
    required List<int> pixels,
    this.transparentColor,
    this.encodingVersion = Im4EncodingVersion.v2,
  }) : pixels = List.unmodifiable(pixels);
}

class Im4PayloadInfo {
  final int version;
  final String algorithm;
  final int binaryLength;

  const Im4PayloadInfo({
    required this.version,
    required this.algorithm,
    required this.binaryLength,
  });
}

class Im4BackgroundCandidate {
  final int color;
  final int rank;

  const Im4BackgroundCandidate({required this.color, required this.rank});
}

class EncodedIm4RasterCandidate {
  final Uint8List payload;
  final String text;
  final ImageMode mode;
  final ScanMode scan;
  final int byteLength;
  final int charLength;
  final bool boundsPresent;
  final int? boundsX;
  final int? boundsY;
  final int? boundsWidth;
  final int? boundsHeight;
  final int? backgroundColor;
  final int? transparentColor;
  final int regionCount;
  final int backgroundRank;
  final int codecVersion;
  final DynamicPaletteReferenceEncoding? dynamicReferenceEncoding;
  final int? localPaletteSize;
  final int? usedBankCount;
  final int? bitsPerLocalPixel;
  final Im4EncodingVersion requestedEncodingVersion;
  final Im4EncodingVersion actualEncodingVersion;
  final String paletteKind;
  final String container;

  const EncodedIm4RasterCandidate({
    required this.payload,
    required this.text,
    required this.mode,
    required this.scan,
    required this.byteLength,
    required this.charLength,
    this.boundsPresent = false,
    this.boundsX,
    this.boundsY,
    this.boundsWidth,
    this.boundsHeight,
    this.backgroundColor,
    this.transparentColor,
    this.regionCount = 0,
    this.backgroundRank = 0,
    this.codecVersion = im4CodecVersionV2,
    this.dynamicReferenceEncoding,
    this.localPaletteSize,
    this.usedBankCount,
    this.bitsPerLocalPixel,
    this.requestedEncodingVersion = Im4EncodingVersion.v2,
    this.actualEncodingVersion = Im4EncodingVersion.v2,
    this.paletteKind = 'fixed',
    this.container = 'block',
  });
}

class Im4EncodeDiagnostics {
  final EncodedIm4RasterCandidate result;
  final List<EncodedIm4RasterCandidate> candidates;
  final int compressionLevel;

  const Im4EncodeDiagnostics({
    required this.result,
    required this.candidates,
    this.compressionLevel = im4CompressionLevelHigh,
  });
}

class Im4CodecException implements Exception {
  final String message;

  const Im4CodecException(this.message);

  @override
  String toString() => '$runtimeType: $message';
}

class Im4InvalidInputException extends Im4CodecException {
  const Im4InvalidInputException(super.message);
}

class Im4InvalidPayloadException extends Im4CodecException {
  const Im4InvalidPayloadException(super.message);
}

class Im4UnsupportedFormatException extends Im4CodecException {
  final int receivedVersion;
  final int currentMaxSupportedVersion;

  const Im4UnsupportedFormatException(
    super.message, {
    required this.receivedVersion,
    required this.currentMaxSupportedVersion,
  });
}

class Im4TooLargeException extends Im4CodecException {
  const Im4TooLargeException(super.message);
}
