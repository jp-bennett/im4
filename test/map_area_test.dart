import 'package:im4/im4.dart';
import 'package:test/test.dart';

// Reference values come from an independent Python implementation of Web
// Mercator (math.asinh and math.sinh), not from this library.

final _lawtonArea = Im4MapArea(north: 34.95, west: -98.85, east: -97.95);
const _tight = 1e-8;

Matcher get _badInput => throwsA(isA<Im4InvalidInputException>());

void main() {
  group('Im4MapArea', () {
    test('the bottom edge follows from the aspect ratio in Web Mercator', () {
      expect(_lawtonArea.southFor(48, 48), closeTo(34.2090045547, _tight));
      expect(_lawtonArea.southFor(64, 32), closeTo(34.5803280354, _tight));
      expect(_lawtonArea.southFor(32, 64), closeTo(33.4614365086, _tight));
    });

    test('the corners are the edges', () {
      final nw = _lawtonArea.latLonAt(0, 0, 48, 48);
      final se = _lawtonArea.latLonAt(48, 48, 48, 48);
      expect(nw.lat, closeTo(34.95, _tight));
      expect(nw.lon, closeTo(-98.85, _tight));
      expect(se.lat, closeTo(34.2090045547, _tight));
      expect(se.lon, closeTo(-97.95, _tight));
    });

    test('rows are spaced in Web Mercator, not in latitude', () {
      // Halfway down a 48 x 48 image is 34.5803280354; averaging the edge
      // latitudes would give 34.5795022774, about 90 m away.
      final centre = _lawtonArea.latLonAt(24, 24, 48, 48);
      expect(centre.lat, closeTo(34.5803280354, _tight));
      expect(centre.lon, closeTo(-98.4, _tight));
    });

    test('cellAt finds a place on the image', () {
      final lawton = _lawtonArea.cellAt(34.6036, -98.3959, 48, 48);
      expect(lawton.x, closeTo(24.21866667, 1e-6));
      expect(lawton.y, closeTo(22.49228944, 1e-6));
      expect(
        _lawtonArea.pointAt(34.6036, -98.3959, 48, 48),
        const Im4Point(24, 22),
      );
    });

    test('cellAt and latLonAt are inverses', () {
      for (final (x, y) in [(0.0, 0.0), (7.25, 40.5), (47.9, 3.1)]) {
        final p = _lawtonArea.latLonAt(x, y, 48, 32);
        final c = _lawtonArea.cellAt(p.lat, p.lon, 48, 32);
        expect(c.x, closeTo(x, 1e-9), reason: '($x, $y)');
        expect(c.y, closeTo(y, 1e-9), reason: '($x, $y)');
      }
    });

    test('an im4 point is the centre of its cell', () {
      final point = _lawtonArea.latLonOfPoint(const Im4Point(3, 5), 48, 48);
      final centre = _lawtonArea.latLonAt(3.5, 5.5, 48, 48);
      expect(point.lat, centre.lat);
      expect(point.lon, centre.lon);
    });

    test('an area can cross the 180th meridian', () {
      // 179 E to 179 W is 2 degrees wide; a 40 x 20 image reaches down to
      // 9.0137470649.
      final area = Im4MapArea(north: 10, west: 179, east: -179);
      expect(area.southFor(40, 20), closeTo(9.0137470649, _tight));
      expect(area.latLonAt(30, 0, 40, 20).lon, closeTo(-179.5, _tight));
      expect(area.latLonAt(10, 0, 40, 20).lon, closeTo(179.5, _tight));
      // Both sides of the meridian land on the image.
      expect(area.cellAt(10, -179.5, 40, 20).x, closeTo(30, 1e-9));
      expect(area.cellAt(10, 179.5, 40, 20).x, closeTo(10, 1e-9));
    });

    test('converts to and from 1e-7 degrees', () {
      final area = Im4MapArea.fromE7(349500000, -988500000, -979500000);
      expect(area.north, closeTo(34.95, 1e-12));
      expect(area.west, closeTo(-98.85, 1e-12));
      expect(area.east, closeTo(-97.95, 1e-12));
      expect(
        (area.northE7, area.westE7, area.eastE7),
        (349500000, -988500000, -979500000),
      );
    });

    test('rejects edges that are not a Web Mercator area', () {
      expect(() => Im4MapArea(north: 85.1, west: 0, east: 1), _badInput);
      expect(() => Im4MapArea(north: -90, west: 0, east: 1), _badInput);
      expect(() => Im4MapArea(north: 0, west: -181, east: 1), _badInput);
      expect(() => Im4MapArea(north: 0, west: 5, east: 5), _badInput);
      expect(() => Im4MapArea(north: double.nan, west: 0, east: 1), _badInput);
    });

    test('rejects an image that would reach past Web Mercator', () {
      // A narrow, very tall image from 80 N runs off the bottom of the world.
      final area = Im4MapArea(north: 80, west: 0, east: 1);
      expect(() => area.southFor(1, 1000), _badInput);
      expect(() => area.southFor(0, 10), _badInput);
    });
  });
}
