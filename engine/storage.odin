package mln_engine

// Resource loading: `Resource`, `Response`, the `File_Source` interface, the
// `Loader` over the built-in file sources (assets, local files, MBTiles,
// PMTiles, the cache database and the network), `Offline_Database` and the
// offline region definitions. `Offline_Download` is in `offline.odin`.
//
// `sqlite-cache` (on by default) holds everything that needs SQLite:
// `Offline_Database`, the database file source and the MBTiles file source.
// Without it, a `Loader` caches only with `memory-cache`, natively (the web
// build relies on the browser's HTTP cache).
