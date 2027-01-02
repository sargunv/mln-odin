// The views that the check loads: render tests of the suites whose operations the page
// can follow. The real-world styles (vector tiles with fills, lines, icons and labels),
// raster tiles, raster-dem tiles (hillshade and color relief, whose borders the map
// fills from the neighboring tiles), raster with GeoJSON, labels in font faces (complex
// scripts, right-to-left text and color fonts), and 3D terrain.

import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";

// The share of a view's pixels that may differ, by the render tests' own comparison,
// unless the view says otherwise. Leaving out one layer of labels changes 0.1% to 2% of
// the pixels.
const ALLOWED = 0.001;

// What a view's test, `id`, doesn't say: its `name`, where that isn't the test's
// without its first directory, the camera and size, the share `allowed`, that of WebGL2's
// frame where it is another, `allowedOnWebgl2`, an `edit` of the style, and the
// `interaction` (interactions.js) before its frame.
const VIEWS = [
  { id: "runtime/real-world/nepal" },
  { id: "runtime/real-world/norway" },
  { id: "runtime/real-world/uruguay" },
  { id: "runtime/real-world/chicago" },
  { id: "runtime/real-world/sanfrancisco" },
  // A pass of depth alone, and a comparison sampler for the buildings' shadows.
  { id: "static/light-shadow-intensity/ground-and-roof" },
  { id: "static/light-shadow-intensity/offscreen-roof" },
  { id: "static/light-shadow-intensity/terrain-ridge" },
  { id: "static/raster-rotation/45" },
  // Two edges of the fill run through the centers of a row of pixels, which SwiftShader's
  // WebGL2 gives to the fill's other side than Metal, as OpenGL's rows go up. They are
  // 0.27% of the pixels.
  { id: "static/raster-masking/overlapping-vector", allowedOnWebgl2: 0.003 },
  { id: "static/hillshade-accent-color/default" },
  // SwiftShader antialiases the edges of the coastlines at zoom 1 in its own way, some
  // tenths of a percent of the pixels.
  { id: "static/combinations/color-relief--hillshade--vector-fill--color-relief--hillshade", allowed: 0.01 },
  { id: "placement/text-font/devanagari" },
  { id: "placement/text-font/khmer" },
  { id: "placement/text-font/font-faces-bidi" },
  { id: "placement/is-supported-script/font-faces-layout" },
  // Color fonts: gradients, clips and blending, and shields that take the text color.
  { id: "placement/color-font/gradients-and-clips" },
  { id: "placement/color-font/route-shields" },
  // 3D terrain: the test's hillshade draped over its DEM, which the assets have only four
  // tiles of, at zoom 12, looking up a slope to the sky, with fog over the far ground. It
  // tilts past a map's usual limit of 60 degrees.
  {
    id: "static/fill-layer-blend/overlap",
    name: "terrain/draped",
    width: 512,
    height: 512,
    edit: (style) => ({
      ...style,
      pitch: 75,
      bearing: 30,
      terrain: { source: "terrain", exaggeration: 3 },
      sky: { "fog-ground-blend": 0.2 },
    }),
  },
  // A drag that turns the map back and forth, and a pinch that pans and zooms it back and
  // forth. Each starts where some tiles come into view only for moments of each swing,
  // shorter than a tile takes to load.
  {
    id: "runtime/real-world/chicago",
    name: "interaction/rotate",
    interaction: "rotate",
    width: 1024,
    height: 768,
    center: [-87.704736328125, 41.86203372809279], // Tile 13/2100.23/3045.23.
  },
  {
    id: "runtime/real-world/sanfrancisco",
    name: "interaction/pan-zoom",
    interaction: "pan-zoom",
    width: 1024,
    height: 768,
    center: [-122.4591064453125, 37.77071473849609], // Tile 15/5237.5/12666.
    zoom: 15.9,
  },
];

const nameOf = ({ id, name = id.slice(id.indexOf("/") + 1) }) => name;

// The views whose names match the pattern `filter`, each with its render test's style
// from the first of `suites` that has the test, after the test's operations, so that the
// camera is in the style, then the view's `edit`. A test must have no operation or
// option that the page can't follow. `fixtures` gives the styles that a `setStyle` names.
export function selectViews(filter, { suites, fixtures }) {
  const pattern = new RegExp(filter);
  const views = VIEWS.filter((entry) => pattern.test(nameOf(entry))).map((entry) => load(entry, suites, fixtures));
  if (views.length === 0) throw new Error(`no view matches ${filter}`);
  return views;
}

const FOLLOWED = ["width", "height", "pixelRatio", "operations", "allowed", "description"];

function load(entry, suites, fixtures) {
  const { id, interaction, edit = (style) => style, allowed = ALLOWED, allowedOnWebgl2 = allowed } = entry;
  const file = suites.map((suite) => join(suite, "tests", id, "style.json")).find((file) => existsSync(file));
  if (!file) throw new Error(`no suite has the test ${id}`);
  let style = JSON.parse(readFileSync(file, "utf8"));
  const test = style.metadata?.test ?? {};
  const unknown = Object.keys(test).find((key) => !FOLLOWED.includes(key));
  if (unknown) throw new Error(`${id}: the page can't follow the test's "${unknown}"`);
  for (const [operation, argument] of test.operations ?? []) {
    if (operation === "setStyle") style = fixtures.fixtureJson(argument);
    else if (operation === "setZoom") style.zoom = argument;
    else if (operation === "setCenter") style.center = argument;
    else if (operation !== "wait") throw new Error(`${id}: the page can't follow the operation ${operation}`);
  }
  const width = entry.width ?? test.width ?? 512;
  const height = entry.height ?? test.height ?? 512;
  const ratio = test.pixelRatio ?? 1;
  style = edit(style);
  style = {
    ...style,
    center: entry.center ?? style.center ?? [0, 0],
    zoom: entry.zoom ?? style.zoom ?? 0,
    bearing: style.bearing ?? 0,
    pitch: style.pitch ?? 0,
    // The runner's map tilts as far as the page's (main_js.odin's `MAX_PITCH`).
    metadata: { test: { width, height, pixelRatio: ratio, maxPitch: 85 } },
  };
  const shares = { webgpu: allowed, webgl2: allowedOnWebgl2 };
  return { name: nameOf(entry), interaction, style, width, height, ratio, allowed: shares };
}
