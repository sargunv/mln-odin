package mln_style

// The expressions `collator` and `number-format`, which use the platform's locale
// services (expression_locale.odin). Without it, both are unknown expressions, and
// so nothing makes the collator that `resolved-locale` reads.
FEATURE_LOCALE :: #config(MLN_STYLE_LOCALE, true)

// The expressions `within` and `distance`, which read a feature's place on the map.
// Without it, both are unknown expressions.
FEATURE_SPATIAL_EXPRESSIONS :: #config(MLN_STYLE_SPATIAL_EXPRESSIONS, true)

// The functions that build expressions (expression_dsl.odin), for the tests of
// this package's dependents. Its own tests have them without it: their code is
// under `when ODIN_TEST || FEATURE_DSL`.
FEATURE_DSL :: #config(MLN_STYLE_DSL, false)

// Gives every hash map the same seed, so that each process hashes alike
// (`SEED_IS_FIXED`). The benchmarks' builds set it.
MLN_BENCH_FIXED_HASH :: #config(MLN_BENCH_FIXED_HASH, false)
