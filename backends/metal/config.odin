package mln_backends_metal

// `bench`, how long the GPU took, which the benchmarks (tools/bench) measure
// (bench_darwin.odin). Not API: hidden from the documentation.
FEATURE_BENCH :: #config(MLN_BENCH, false)

// The test hooks, and the exports through which the test package (`tests/unit`)
// reaches the package's private procs (testing_exports.odin).
FEATURE_TESTING :: #config(MLN_TESTING, ODIN_TEST)
