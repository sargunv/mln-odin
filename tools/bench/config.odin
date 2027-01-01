package mln_tools_bench

import mln_engine "mln:engine"

// More code in the harness, which no scenario runs, so that the code of the
// rest lies at other addresses: main.odin's `layout_probe`, which the binary
// keeps but never calls. The instructions a scenario retires can change with
// where its code lies, and `mln-bench compare` measures by how much with this
// build of the base.
FEATURE_LAYOUT_PROBE :: #config(MLN_BENCH_LAYOUT_PROBE, false)

// The harness id: a hash of every file of this package, of the libraries'
// `bench` files, whose entry points the scenarios call, and of the compiler's
// version. `mln-bench compare` gives verdicts only between two runs whose
// harness ids match, so that both sides ran the same scenario code built the
// same way. The build driver computes it (build.sh `bench_harness_id`); it
// is empty in a build that isn't the driver's.
MLN_BENCH_HARNESS :: #config(MLN_BENCH_HARNESS, "")

// Whether the `bench` file of a backend, which times the GPU's work
// (`gpu_time`), is built: where the libraries' `bench` feature is on, as the
// build driver turns it on for this package.
MLN_BENCH_MTL :: #config(MLN_BENCH, false) && ODIN_OS == .Darwin
MLN_BENCH_D3D12 :: #config(MLN_BENCH, false) && ODIN_OS == .Windows
MLN_BENCH_VULKAN :: #config(MLN_BENCH, false) && mln_engine.HAS_VULKAN
