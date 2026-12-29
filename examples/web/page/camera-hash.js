// The camera in the page's URL, `#zoom/latitude/longitude[/bearing/pitch]`. A camera
// is an array [latitude, longitude, zoom, bearing, pitch].

// The camera that `hash` has, or null.
export function cameraFromHash(hash) {
  const parts = hash.slice(1).split("/");
  if (parts.length < 3 || parts.length > 5 || parts.includes("")) return null;
  const [zoom, latitude, longitude, bearing = 0, pitch = 0] = parts.map(Number);
  const camera = [latitude, longitude, zoom, bearing, pitch];
  return camera.every(Number.isFinite) ? camera : null;
}

// The hash of `camera`, its place to half a pixel.
export function hashFromCamera([latitude, longitude, zoom, bearing, pitch]) {
  const digits = Math.max(0, Math.ceil(Math.log10((2 ** zoom * 512) / 360 / 0.5)));
  const hash = `#${rounded(zoom, 2)}/${rounded(latitude, digits)}/${rounded(longitude, digits)}`;
  const north = Math.abs(bearing) < 0.05 && Math.abs(pitch) < 0.5;
  return north ? hash : `${hash}/${rounded(bearing, 1)}/${rounded(pitch, 0)}`;
}

// Without zeros at the end, and never "-0".
function rounded(value, digits) {
  return String(Number(value.toFixed(digits)) + 0);
}
