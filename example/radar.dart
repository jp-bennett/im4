// A storm radar image pinned to the map, as a client could draw over its own
// map tiles. The storm and the warning are made up.
//
//   dart run example/radar.dart [radar.png]
//
// The sender draws radar reflectivity on a 48 x 48 canvas over an area around
// Lawton, OK, in the usual radar colours, and places a tornado warning
// polygon given in latitude and longitude. The client decodes the image and
// uses Im4MapArea to find where it goes: the edges for a ground overlay, and
// the polygon's points as latitudes and longitudes for a native map line.
// In Meshtastic, PacketMedia.im4 carries the image and PacketMedia.im4_area
// the area, 17 bytes more; the whole message must fit in 233 bytes.

import 'dart:io';
import 'dart:math' as math;

import 'package:im4/im4.dart';

const int _cells = 48;

// Radar reflectivity colours (dBZ, 0xRGB) in the rgb4096 profile.
const List<(double, int)> _levels = [
  (20, 0x0d0),
  (30, 0x080),
  (40, 0xfe0),
  (45, 0xf80),
  (50, 0xd00),
  (60, 0xd0d),
];
const int _noEcho = 0x000; // transparent cells

/// The area the image covers. The bottom edge follows from the canvas.
final _area = Im4MapArea(north: 34.95, west: -98.85, east: -97.95);

/// A tornado warning polygon, as published: latitude, longitude pairs.
const List<(double, double)> _warning = [
  (34.43, -98.66),
  (34.33, -98.51),
  (34.60, -98.18),
  (34.76, -98.34),
];

void main(List<String> args) {
  const codec = Im4Codec();

  // Sender: radar and warning on the canvas.
  final document = Im4Document(
    mode: Im4Mode.mixed,
    width: _cells,
    height: _cells,
    paletteProfile: PaletteProfile.rgb4096,
    palette: const [0xf33],
    backgroundColor: null, // only the storm is drawn; the map shows through
    initialStyle: const Im4Style(strokeColor: 0),
    figures: [
      Im4RasterLayer(
        x: 0,
        y: 0,
        width: _cells,
        height: _cells,
        pixels: _radar(),
        transparentColor: _noEcho,
      ),
      Im4Path(
        points: [
          for (final (lat, lon) in _warning)
            _area.pointAt(lat, lon, _cells, _cells),
        ],
        closed: true,
        style: const Im4Style(strokeColor: 0),
      ),
    ],
  );
  // The normal level finds the same 180 bytes here as the default, much
  // faster: the default searches hard when a raster has many colours.
  final bytes = codec.encode(
    document,
    compressionLevel: im4CompressionLevelNormal,
  );
  // PacketMedia: the im4 field (tag, length, bytes), then im4_area's 17.
  final media = 1 + (bytes.length < 128 ? 1 : 2) + bytes.length + 17;
  print('im4: ${bytes.length} bytes; PacketMedia with im4_area: $media bytes');
  print(
    'im4_area: north_i ${_area.northE7}, west_i ${_area.westE7}, '
    'east_i ${_area.eastE7}',
  );

  // Client: where the image goes on the map.
  final received = codec.decode(bytes);
  final area = Im4MapArea.fromE7(_area.northE7, _area.westE7, _area.eastE7);
  final w = received.width, h = received.height;
  print(
    'Ground overlay: north ${area.north}, west ${area.west}, '
    'south ${area.southFor(w, h).toStringAsFixed(6)}, east ${area.east}',
  );
  final warning = received.figures.whereType<Im4Path>().single;
  print('Warning outline as a map line:');
  for (final point in warning.points) {
    final p = area.latLonOfPoint(point, w, h);
    print(
      '  cell (${point.x}, ${point.y}) -> '
      '${p.lat.toStringAsFixed(4)}, ${p.lon.toStringAsFixed(4)}',
    );
  }

  // Without a map, the image is drawn on its own.
  final path = args.isEmpty ? 'radar.png' : args[0];
  File(
    path,
  ).writeAsBytesSync(const Im4Renderer().render(received, scale: 8).toPng());
  print('Wrote the image alone to $path');
}

/// Reflectivity of a supercell south-west of Lawton heading north-east, with
/// a hook echo, and a smaller cell to the south-east, as profile colours.
List<int> _radar() {
  const ne = -math.pi / 4; // storm motion: towards the north-east
  // Storm shapes are laid out on a 64-cell grid and scaled to the canvas.
  const s = _cells / 64;
  double blob(
    double x,
    double y,
    double cx,
    double cy,
    double peak,
    double along,
    double across,
    double angle,
  ) {
    final c = math.cos(angle), sn = math.sin(angle);
    final u = (x - cx) * c + (y - cy) * sn;
    final v = -(x - cx) * sn + (y - cy) * c;
    return peak *
        math.exp(
          -(u * u / (2 * along * along) + v * v / (2 * across * across)),
        );
  }

  return [
    for (var row = 0; row < _cells; row++)
      for (var col = 0; col < _cells; col++)
        _colour(() {
          final x = col / s, y = row / s;
          var z = [
            blob(x, y, 24, 38, 64, 5, 3, ne), // core
            blob(x, y, 33, 28, 44, 13, 6, ne), // forward flank
            blob(x, y, 13, 49, 38, 9, 2.2, ne + 0.25), // rear-flank tail
            blob(x, y, 47, 50, 52, 3, 2.5, ne), // second cell
            blob(x, y, 52, 44, 36, 7, 3, ne),
          ].reduce(math.max);
          // Hook echo: an arc around the mesocyclone, a notch inside it.
          final r = math.sqrt((x - 21) * (x - 21) + (y - 41) * (y - 41));
          final a = math.atan2(y - 41, x - 21);
          if ((r - 3.4).abs() < 1.3 && a > -0.9 && a < 3.0) z = math.max(z, 47);
          if (r < 2.3) z = math.min(z, 18);
          return z;
        }()),
  ];
}

int _colour(double dbz) {
  var colour = _noEcho;
  for (final (threshold, c) in _levels) {
    if (dbz >= threshold) colour = c;
  }
  return colour;
}
