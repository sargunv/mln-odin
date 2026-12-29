#+build !windows
package mln_examples_common

// The stub for platforms without Direct3D 12.
//
// It declares nothing: lab_probes_forecast_gpu.odin names the D3D12 painter,
// whose procs take a `mln_d3d12.Device`, only in a `when HAS_D3D12`.
