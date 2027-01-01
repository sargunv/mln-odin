// Package mln_plugin_sdk is what a MapLibre plugin is written against: custom
// layers, tile sources, sprites, expressions, projections, style members and
// feature transforms.
//
// A plugin fills in a table of procs over a type of its own, such as
// `Layer_Plugin_Type` or `Expression_Plugin_Type`, or implements the
// `Source_Plugin` interface, and registers it with a host through a
// `Plugin_Registrar`: `mln_engine`'s in the same process, `mln_plugin_c`'s over
// the C plugin ABI. The same plugin runs in both, as the hosts implement the
// contexts and handles that it is given (`Prepare_Cx`, `Resources`, `Mesh`).
//
// The package imports none of `mln_engine`, `mln_style`, `mln_gfx` and `mln_c`.
package mln_plugin_sdk
