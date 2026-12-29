package mln_tools_bench

// What more than one scenario uses:
//
// - `Disk_Cache` (support_cache.odin): the map's disk cache, in memory.
// - `Fixtures` (support_fixtures.odin): the installed fixture snapshot.
// - `Frontend`, `Headless_Map`, `Drapes` (support_map.odin): a map that the
//   scenario drives one step at a time.
// - `Network`, `Server` (support_network.odin): the simulated network, and the
//   server of the fixtures on it.
// - `Online_Map`, `Sight` (support_online.odin): a map that loads over the
//   network, and what a user sees of it.
// - `Random` (support_random.odin): generated data.
//
// The build driver turns on the libraries' `bench` and `sqlite-cache` features
// for this package. Code that needs what only they build sits in a `when` that
// names it: the clock that a `Headless_Map` holds, the database's flush and the
// simulated network are in every test build too, so those files are checked and
// tested without the `bench` feature.
