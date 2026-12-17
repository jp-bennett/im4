// Web Mercator in normalised units: x and y run 0..1 across the world, y down.

const R = 6378137; // metres, the sphere of EPSG:3857

export const mx = (lon) => (lon + 180) / 360;

export function my(lat) {
  const t = Math.tan((lat * Math.PI) / 180);
  return (1 - Math.asinh(t) / Math.PI) / 2;
}

export const lonOf = (x) => x * 360 - 180;

export const latOf = (y) => (Math.atan(Math.sinh(Math.PI * (1 - 2 * y))) * 180) / Math.PI;

/** EPSG:3857 metres of normalised (x, y). */
export const metres = (x, y) => [(x - 0.5) * 2 * Math.PI * R, (0.5 - y) * 2 * Math.PI * R];
