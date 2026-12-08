/// A 32-bit ARGB colour from a palette profile.
extension type const Im4Color(int argb) {
  /// Builds a colour from 8-bit alpha, red, green and blue components.
  const Im4Color.fromARGB(int a, int r, int g, int b)
    : argb =
          ((a & 0xff) << 24) |
          ((r & 0xff) << 16) |
          ((g & 0xff) << 8) |
          (b & 0xff);

  /// The colour as a 32-bit ARGB value.
  int toARGB32() => argb;
}
