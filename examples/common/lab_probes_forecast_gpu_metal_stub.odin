#+build !darwin
package mln_examples_common

// The stub for platforms without Metal.
//
// It declares nothing: lab_probes_forecast_gpu.odin names the Metal painter,
// whose procs take a `mln_mtl.Device`, only in a `when HAS_METAL`.
