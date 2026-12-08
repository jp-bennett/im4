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
  return value instanceof Uint8Array ? value : Uint8Array.from(value);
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
  /** ARGB colour of a document palette entry in the named profile. */
  colorOf: function (profile, entry) {
    return unwrap(raw.colorOf(profile, entry));
  },
  Im4Error: Im4Error,
});

if (typeof module === 'object' && module && module.exports) module.exports = Im4;
globalThis.Im4 = Im4;
})();
