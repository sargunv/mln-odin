// The files of the render suites' asset directories, which the native runner's file
// source reads too (tools/render_test/file_source.odin).

import { existsSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";

// The relative path of the file of a fixture's URL: the path of a `local://` or
// `http://localhost:2900/` URL, or the host, without its port, and path of any other URL,
// without its query or fragment.
function filePath(url) {
  let rest;
  for (const prefix of ["local://", "http://localhost:2900/"]) {
    if (url.startsWith(prefix)) rest = url.slice(prefix.length);
  }
  const remote = /^[a-z]+:\/\/([^/:]*)(?::\d+)?\/(.*)$/.exec(url);
  rest ??= remote && `${remote[1]}/${remote[2]}`;
  if (!rest) return undefined;
  return decodeURIComponent(rest.split(/[?#]/)[0].replace(/^(\.\/)+/, ""));
}

// The fixtures of the asset directories, in order:
//
// - `fixture(url)` is the file at a URL, as `{ tilejson, data }`, if a directory has it;
//   `tilejson` says whether it is a TileJSON, whose URLs the page loads too;
// - `fixtureJson(url)` is a fixture's JSON document, such as a style.
export function openFixtures(directories) {
  function fixture(url) {
    const relative = filePath(url);
    if (!relative) return undefined;
    for (const directory of directories) {
      const file = join(directory, relative);
      if (!existsSync(file) || !statSync(file).isFile()) continue;
      const data = readFileSync(file);
      return { tilejson: file.endsWith(".json") && isTileJson(data), data };
    }
    return undefined;
  }

  function fixtureJson(url) {
    const entry = fixture(url);
    if (!entry) throw new Error(`no fixture has ${url}`);
    return JSON.parse(entry.data.toString("utf8"));
  }

  return { fixture, fixtureJson };
}

function isTileJson(data) {
  try {
    return Array.isArray(JSON.parse(data.toString("utf8")).tiles);
  } catch {
    return false;
  }
}
