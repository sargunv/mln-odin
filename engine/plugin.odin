package mln_engine

// Direct in-process host adapter for `mln_plugin` plugins.
//
// Registers `mln_plugin.Layer_Plugin_Type`, `mln_plugin.Expression_Plugin_Type`,
// and `mln_plugin.Projection_Plugin_Type` plugins directly on
// `Registry_Builder` without crossing the C Plugin ABI, enabling the same
// plugin package to run natively, on Wasm, and over the C ABI (`mln_plugin_c`).
//
// The adapters take a plugin as the SDK's registrar has erased it: an owned
// `support.Erased` and its typed table over `struct{}`, called with
// `plugin.ptr`.
//
// The adapters that the C Plugin ABI host (`ffi/c`) shares are public where
// they are declared.
//
// A plugin's unit tests give it an engine `View` through `engine_view_make`.
