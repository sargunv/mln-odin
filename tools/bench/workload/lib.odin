// Package mln_tools_bench_workload is what the benchmarks run, for every
// program that runs them: `mln-bench` (tools/bench) and the desktop example's
// benchmark mode.
//
// - `Manifest`: the fixture snapshot that `upstream/tools/bench/fixtures.json` names,
//   and where it's installed, once per user.
// - `Snapshot`: the installed snapshot, as a map reads it: the Liberty style
//   over one of its tile sets, whose `asset://` URLs a file source with the
//   snapshot's directory as its asset path resolves.
// - `Path`: the camera paths of the Frame scenarios.
//
// An installed file that isn't as it should be is an error, whose text lives in
// temp memory.
package mln_tools_bench_workload
