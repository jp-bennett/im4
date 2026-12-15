import 'dart:math' as math;

import 'model.dart';
import 'types.dart';

/// Where an image lies on the map: a rectangle in Web Mercator, the
/// projection of map tiles, in which the image's cells stay square.
///
/// The top edge is at [north] and the left and right edges at [west] and
/// [east], in degrees. The bottom edge is not stored: it lies where the
/// image's aspect ratio puts it (see [southFor]). This is
/// `PacketMedia.im4_area` in Meshtastic, whose fields are in 1e-7 degrees
/// ([Im4MapArea.fromE7], [northE7], [westE7], [eastE7]).
///
/// Positions on the image are in cells from its top-left corner, as
/// doubles: the image spans `0..width` across and `0..height` down, and an
/// im4 point `(x, y)` is the centre of its cell, `(x + 0.5, y + 0.5)`.
final class Im4MapArea {
  /// Latitude of the top edge, in degrees.
  final double north;

  /// Longitude of the left edge, in degrees.
  final double west;

  /// Longitude of the right edge, in degrees. When it is less than [west],
  /// the area crosses the 180th meridian.
  final double east;

  /// The highest latitude Web Mercator can show, about 85.05°.
  static final double maxLatitude = _degrees(math.atan(_sinh(math.pi)));

  /// Throws [Im4InvalidInputException] when [north] is beyond
  /// ±[maxLatitude], a longitude is outside −180..180, or [west] equals
  /// [east].
  Im4MapArea({required this.north, required this.west, required this.east}) {
    if (!(north.abs() < maxLatitude)) {
      throw Im4InvalidInputException(
        'Map area north edge $north is outside Web Mercator',
      );
    }
    for (final lon in [west, east]) {
      if (!(lon >= -180 && lon <= 180)) {
        throw Im4InvalidInputException('Map area longitude $lon is invalid');
      }
    }
    if (west == east) {
      throw const Im4InvalidInputException('Map area has no width');
    }
  }

  /// An area from Meshtastic's `north_i`, `west_i` and `east_i`, in 1e-7
  /// degrees.
  factory Im4MapArea.fromE7(int northE7, int westE7, int eastE7) =>
      Im4MapArea(north: northE7 / 1e7, west: westE7 / 1e7, east: eastE7 / 1e7);

  /// [north] in 1e-7 degrees, for `north_i`.
  int get northE7 => (north * 1e7).round();

  /// [west] in 1e-7 degrees, for `west_i`.
  int get westE7 => (west * 1e7).round();

  /// [east] in 1e-7 degrees, for `east_i`.
  int get eastE7 => (east * 1e7).round();

  /// Latitude of the bottom edge for an image of [width] × [height] cells.
  ///
  /// Throws [Im4InvalidInputException] when the image is so tall that the
  /// edge would lie past the bottom of Web Mercator.
  double southFor(int width, int height) =>
      latLonAt(0, height.toDouble(), width, height).lat;

  /// The latitude and longitude of position ([x], [y]) on an image of
  /// [width] × [height] cells. `(0, 0)` is the north-west corner and
  /// `(width, height)` the south-east one.
  ({double lat, double lon}) latLonAt(
    double x,
    double y,
    int width,
    int height,
  ) {
    _checkSize(width, height);
    final left = _x(west), span = _span;
    final mx = left + span * x / width;
    final my = _y(north) + span * y / width;
    if (my <= 0 || my >= 1) {
      throw const Im4InvalidInputException(
        'Map area position is outside Web Mercator',
      );
    }
    return (lat: _latitude(my), lon: _longitude(mx));
  }

  /// The position, in cells, of latitude [lat] and longitude [lon] on an
  /// image of [width] × [height] cells: the inverse of [latLonAt]. The
  /// result can lie outside the image. A longitude is taken on the side of
  /// the 180th meridian that puts it nearest the area.
  ({double x, double y}) cellAt(double lat, double lon, int width, int height) {
    _checkSize(width, height);
    if (!(lat.abs() < maxLatitude)) {
      throw Im4InvalidInputException('Latitude $lat is outside Web Mercator');
    }
    final span = _span;
    final left = _x(west), centre = left + span / 2;
    var mx = _x(lon);
    // Choose the copy of the longitude nearest the area's centre.
    mx += ((centre - mx) + 0.5).floorToDouble();
    return (
      x: (mx - left) / span * width,
      y: (_y(lat) - _y(north)) / span * width,
    );
  }

  /// The latitude and longitude of im4 [point], the centre of its cell.
  ({double lat, double lon}) latLonOfPoint(
    Im4Point point,
    int width,
    int height,
  ) => latLonAt(point.x + 0.5, point.y + 0.5, width, height);

  /// The im4 point whose cell holds latitude [lat] and longitude [lon]. It
  /// can lie outside the image.
  Im4Point pointAt(double lat, double lon, int width, int height) {
    final cell = cellAt(lat, lon, width, height);
    return Im4Point(cell.x.floor(), cell.y.floor());
  }

  /// Width of the area in Web Mercator units, where 1 is the whole world.
  double get _span {
    final s = _x(east) - _x(west);
    return s > 0 ? s : s + 1;
  }

  static void _checkSize(int width, int height) {
    if (width < 1 || height < 1) {
      throw Im4InvalidInputException('Invalid image size ${width}x$height');
    }
  }

  static double _x(double lon) => (lon + 180) / 360;

  static double _y(double lat) {
    final t = math.tan(lat * math.pi / 180);
    // asinh(tan φ), which dart:math lacks.
    return (1 - math.log(t + math.sqrt(t * t + 1)) / math.pi) / 2;
  }

  static double _latitude(double y) =>
      _degrees(math.atan(_sinh(math.pi * (1 - 2 * y))));

  static double _longitude(double x) {
    final lon = x * 360 - 180;
    return lon - 360 * ((lon + 180) / 360).floorToDouble();
  }

  static double _sinh(double v) => (math.exp(v) - math.exp(-v)) / 2;

  static double _degrees(double radians) => radians * 180 / math.pi;
}
