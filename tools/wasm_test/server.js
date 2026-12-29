// What the checks of checks.js load: the style spec's test assets (tiles, sprites
// and glyphs) under /assets, the engine's test images under /images, and what
// `answers` makes.

import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import { extname } from "node:path";
import { fileURLToPath } from "node:url";

const root = new URL("../../", import.meta.url);
const DIRECTORIES = {
  "/assets/": new URL("upstream/tools/render-test/testdata/style-spec/assets/", root),
  "/images/": new URL("upstream/crates/core/engine/testdata/test/fixtures/image/", root),
};
const TYPES = {
  ".jpeg": "image/jpeg",
  ".json": "application/json",
  ".mvt": "application/vnd.mapbox-vector-tile",
  ".pbf": "application/x-protobuf",
  ".png": "image/png",
  ".webp": "image/webp",
};

// A function that answers a request, and resolves to whether it did: not when there is
// nothing at its path.
export function answerer() {
  if (!existsSync(DIRECTORIES["/assets/"])) {
    throw new Error("the style spec's test assets aren't there: mise run deps:style-spec downloads them");
  }
  // Every request but those for /log itself: its path, its headers, and whether the
  // client went before it had its answer.
  const log = [];
  const answers = answersOf(log);
  return async (request, response) => {
    const path = decodeURIComponent(new URL(request.url, "http://localhost").pathname);
    if (path !== "/log") {
      const entry = { path, headers: request.headers, dropped: false };
      response.once("close", () => (entry.dropped = !response.writableFinished));
      log.push(entry);
    }
    if (Object.hasOwn(answers, path)) {
      answers[path](request, response);
      return true;
    }
    const directory = Object.keys(DIRECTORIES).find((directory) => path.startsWith(directory));
    if (!directory || path.includes("..")) return false;
    const name = path.slice(directory.length).split("/").map(encodeURIComponent).join("/");
    const file = fileURLToPath(new URL(name, DIRECTORIES[directory]));
    if (!existsSync(file)) return false;
    response.setHeader("content-type", TYPES[extname(path)] ?? "application/octet-stream");
    response.end(await readFile(file));
    return true;
  };
}

// A server of that alone, on a port of 127.0.0.1 that the system picks. Resolves to
// its `origin`, and `close`.
export async function serve() {
  const answer = answerer();
  const server = createServer(async (request, response) => {
    if (!(await answer(request, response))) {
      response.statusCode = 404;
      response.end();
    }
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  return {
    origin: `http://127.0.0.1:${server.address().port}`,
    close() {
      server.close();
      server.closeAllConnections();
    },
  };
}

const BODY = "0123456789";

function answersOf(log) {
  let stored = 0;
  return {
    "/log": (_, response) => response.end(JSON.stringify(log)),
    "/tagged": (request, response) => {
      response.setHeader("etag", '"one"');
      response.setHeader("cache-control", "max-age=60");
      if (request.headers["if-none-match"] === '"one"') {
        response.statusCode = 304;
        response.end();
      } else {
        response.end(BODY);
      }
    },
    "/ranged": (request, response) => {
      const [, first, last] = request.headers.range.match(/^bytes=(\d+)-(\d+)$/);
      response.statusCode = 206;
      response.setHeader("content-range", `bytes ${first}-${last}/${BODY.length}`);
      response.end(BODY.slice(Number(first), Number(last) + 1));
    },
    "/whole": (_, response) => response.end(BODY),
    "/empty": (_, response) => {
      response.statusCode = 204;
      response.end();
    },
    "/broken": (_, response) => {
      response.statusCode = 503;
      response.end("not now");
    },
    "/moved": (_, response) => {
      response.statusCode = 302;
      response.setHeader("location", "/whole");
      response.end();
    },
    // Never answers.
    "/slow": () => {},
    // Sends a part of its body, then nothing.
    "/stuck": (_, response) => {
      response.setHeader("content-length", "10");
      response.write("0123");
    },
    // Breaks off in its body.
    "/cut": (_, response) => {
      response.setHeader("content-length", "10");
      response.write("0123", () => response.destroy());
    },
    "/unreachable": (request) => request.socket.destroy(),
    // Answers once, with what a cache may keep but not use without asking, and can't
    // be reached after that.
    "/stored": (request, response) => {
      stored += 1;
      if (stored > 1) {
        request.socket.destroy();
        return;
      }
      response.setHeader("cache-control", "max-age=0");
      response.setHeader("etag", '"kept"');
      response.end(BODY);
    },
  };
}
