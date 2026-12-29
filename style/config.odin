package mln_style

// The functions that build expressions (expression_dsl.odin), for the tests of
// this package's dependents. Its own tests have them without it: their code is
// under `when ODIN_TEST || FEATURE_DSL`.
FEATURE_DSL :: #config(MLN_STYLE_DSL, false)

// Gives every hash map the same seed, so that each process hashes alike
// (`SEED_IS_FIXED`). The benchmarks' builds set it.
MLN_BENCH_FIXED_HASH :: #config(MLN_BENCH_FIXED_HASH, false)
