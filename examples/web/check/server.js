// The local server: the page's directory, each view's style, and the fixtures. Every URL
// that the page loads is on this server, at `/fixtures/<scheme>/<rest>` for the fixture
// of `<scheme>://<rest>`.

import { existsSync, readFileSync, statSync } from "node:fs";
import { createServer } from "node:http";
import { extname, join, normalize, sep } from "node:path";

// In a slow view every fixture comes this late, in milliseconds, and fresh for an hour,
// as over a network, so the map fetches each URL once unless it drops what it fetched. A
// tile that it drops while it loads is fetched again on its next swing into view, which
// the browser answers from the first fetch, so it loads then.
const LATENCY = 100;

const types = {
  ".html": "text/html",
  ".js": "text/javascript",
  ".css": "text/css",
  ".svg": "image/svg+xml",
  ".wasm": "application/wasm",
  ".json": "application/json",
};

// Serves the directory `page`, the styles of `views` and `fixtures` on a port of
// 127.0.0.1 that the system picks. Resolves to the server's
//
// - `origin`, and `styleUrl(view)`, the URL of a view's style;
// - `beginView({ slow })`, which starts a view: it returns the list that the server
//   fills with the fixtures the view asks for that no asset directory has, which it
//   answers as the runner's file source does, not found, and `slow` delays the fixtures
//   (`LATENCY`) until `endView()`;
// - `close()`.
export async function startServer({ page, views, fixtures }) {
  let origin;
  let missing = [];
  let slow = false;

  const fixtureUrl = (url) => {
    const match = /^([a-z]+):\/\/(.*)$/.exec(url);
    return match ? `${origin}/fixtures/${match[1]}/${match[2]}` : url;
  };

  // The style or TileJSON with each URL in it on this server.
  function served(json) {
    const copy = structuredClone(json);
    if (Array.isArray(copy.tiles)) copy.tiles = copy.tiles.map(fixtureUrl);
    for (const source of Object.values(copy.sources ?? {})) {
      if (typeof source.url === "string") source.url = fixtureUrl(source.url);
      if (Array.isArray(source.tiles)) source.tiles = source.tiles.map(fixtureUrl);
      if (typeof source.data === "string") source.data = fixtureUrl(source.data);
    }
    if (typeof copy.sprite === "string") copy.sprite = fixtureUrl(copy.sprite);
    if (Array.isArray(copy.sprite)) {
      copy.sprite = copy.sprite.map((sprite) => ({ ...sprite, url: fixtureUrl(sprite.url) }));
    }
    if (typeof copy.glyphs === "string") copy.glyphs = fixtureUrl(copy.glyphs);
    for (const [name, faces] of Object.entries(copy["font-faces"] ?? {})) {
      copy["font-faces"][name] =
        typeof faces === "string"
          ? fixtureUrl(faces)
          : faces.map((face) => ({ ...face, url: fixtureUrl(face.url) }));
    }
    return copy;
  }

  function send(response, type, content) {
    response.writeHead(200, { "content-type": type }).end(content);
  }
  const sendJson = (response, json) => send(response, "application/json", JSON.stringify(served(json)));

  function sendFixture(url, response) {
    const entry = fixtures.fixture(url);
    if (!entry) {
      missing.push(url);
      response.writeHead(404).end();
    } else if (entry.tilejson) {
      sendJson(response, JSON.parse(entry.data.toString("utf8")));
    } else {
      send(response, "application/octet-stream", entry.data);
    }
  }

  const server = createServer((request, response) => {
    const fixture = /^\/fixtures\/([a-z]+)\/(.*)$/.exec(request.url);
    if (fixture) {
      const answer = () => sendFixture(`${fixture[1]}://${fixture[2]}`, response);
      if (slow) {
        response.setHeader("cache-control", "max-age=3600");
        setTimeout(answer, LATENCY);
      } else answer();
      return;
    }
    const path = decodeURIComponent(new URL(request.url, "http://localhost").pathname);
    const style = /^\/style\/(\d+)$/.exec(path);
    if (style && views[style[1]]) {
      sendJson(response, views[style[1]].style);
      return;
    }
    const file = join(page, normalize(path.endsWith("/") ? `${path}index.html` : path));
    if (!file.startsWith(page + sep) || !existsSync(file) || !statSync(file).isFile()) {
      response.writeHead(404).end();
      return;
    }
    send(response, types[extname(file)] ?? "application/octet-stream", readFileSync(file));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  origin = `http://127.0.0.1:${server.address().port}`;

  return {
    origin,
    styleUrl: (view) => `${origin}/style/${views.indexOf(view)}`,
    beginView({ slow: isSlow }) {
      missing = [];
      slow = isSlow;
      return missing;
    },
    endView() {
      slow = false;
    },
    close() {
      server.close();
      server.closeAllConnections();
    },
  };
}
