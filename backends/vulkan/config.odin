package mln_backends_vulkan

// The exports through which the test package (`tests/unit`) reaches the
// package's private procs (testing_exports.odin).
FEATURE_TESTING :: #config(MLN_TESTING, ODIN_TEST)

// The timer of the render passes that the benchmarks read (bench.odin).
FEATURE_BENCH :: #config(MLN_BENCH, false)
