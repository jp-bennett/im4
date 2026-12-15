var raw = globalThis.__im4;
delete globalThis.__im4;

/** Thrown for bad input. `kind` is 'input', 'invalid', 'unsupported' or 'error'. */
class Im4Error extends Error {
  constructor(kind, message) {
    super(message);
    this.name = 'Im4Error';
    this.kind = kind;
  }
}

function unwrap(result) {
  if (result.ok) return result.value;
  throw new Im4Error(result.kind, result.message);
}

function bytesOf(value) {
  if (value instanceof Uint8Array) return value;
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  return Uint8Array.from(value);
}

function layerOf(value) {
  return Array.isArray(value) || value instanceof ArrayBuffer ? bytesOf(value) : value;
}

var Im4 = Object.freeze({
  /** The im4 format version this build reads and writes. */
  version: raw.version,
  /** Palette profiles by name: dynamic, colors (ARGB), white and black entries. */
  profiles: raw.profiles,
  /** Encodes a document object; returns the shortest bytes as a Uint8Array. */
  encode: function (document, options) {
    return unwrap(raw.encode(document, options || {}));
  },
  /** Decodes exactly one document from bytes; returns a document object. */
  decode: function (bytes) {
    return unwrap(raw.decode(bytesOf(bytes)));
  },
  /** Returns the shortest form of valid document bytes, for comparing or hashing. */
  shortestForm: function (bytes) {
    return unwrap(raw.shortestForm(bytesOf(bytes)));
  },
  /**
   * The base ID of document bytes: the first 4 bytes of the SHA-256 of their
   * shortest form, read big-endian. A later document names its base by this
   * value (in Meshtastic, PacketMedia.im4_base).
   */
  baseId: function (bytes) {
    return unwrap(raw.baseId(bytesOf(bytes)));
  },
  /** Reads a TrueType (.ttf) font for drawing text; returns a handle for render. */
  loadFont: function (bytes) {
    return unwrap(raw.loadFont(bytesOf(bytes)));
  },
  /**
   * Draws a document object or document bytes. Options: scale (pixels per
   * cell, default 1), antiAlias (default true), font (the regular sans font,
   * from loadFont), fonts (a list of { family, bold, italic, font } for the
   * other text fonts).
   * Returns { width, height, rgba } with rgba a Uint8Array of RGBA bytes.
   */
  render: function (document, options) {
    if (Array.isArray(document) || document instanceof ArrayBuffer) document = bytesOf(document);
    return unwrap(raw.render(document, options || {}));
  },
  /** As render, but returns a PNG file as a Uint8Array. */
  renderPng: function (document, options) {
    if (Array.isArray(document) || document instanceof ArrayBuffer) document = bytesOf(document);
    return unwrap(raw.renderPng(document, options || {}));
  },
  /**
   * Draws an array of layers (document objects or bytes), each over the
   * ones before: the first sets the size and later layers are scaled to cover
   * it. Options and result as for render.
   */
  renderLayers: function (layers, options) {
    if (Array.isArray(layers)) layers = layers.map(layerOf);
    return unwrap(raw.renderLayers(layers, options || {}));
  },
  /** As renderLayers, but returns a PNG file as a Uint8Array. */
  renderLayersPng: function (layers, options) {
    if (Array.isArray(layers)) layers = layers.map(layerOf);
    return unwrap(raw.renderLayersPng(layers, options || {}));
  },
  /**
   * The edges of an image's map area: { north, west, south, east } in
   * degrees. area is { north, west, east } in degrees or { northI, westI,
   * eastI } in 1e-7 degrees, as PacketMedia.im4_area; the south edge follows
   * from the image's width and height in cells.
   */
  mapAreaEdges: function (area, width, height) {
    return unwrap(raw.mapAreaEdges(area, width, height));
  },
  /**
   * { lat, lon } of position (x, y) in cells on a width x height image in
   * area; (0, 0) is the north-west corner, and an im4 point (x, y) is at
   * (x + 0.5, y + 0.5).
   */
  mapAreaLatLon: function (area, width, height, x, y) {
    return unwrap(raw.mapAreaLatLon(area, width, height, x, y));
  },
  /** { x, y } in cells of a latitude and longitude: the inverse of mapAreaLatLon. */
  mapAreaCell: function (area, width, height, lat, lon) {
    return unwrap(raw.mapAreaCell(area, width, height, lat, lon));
  },
  /** ARGB colour of a document palette entry in the named profile. */
  colorOf: function (profile, entry) {
    return unwrap(raw.colorOf(profile, entry));
  },
  Im4Error: Im4Error,
});

if (typeof module === 'object' && module && module.exports) module.exports = Im4;
globalThis.Im4 = Im4;
})();
