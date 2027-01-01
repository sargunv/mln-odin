// An optional module with the `svg` sprite type of `plugins/vector_sprites`, for hosts
// that load it as a library.
package mln_ffi_plugin_c_examples_vector_sprites

import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import mln_vector_sprites "mln:plugins/vector_sprites"
import "mln:support"

// The library's entry point.
@(export, link_name = "mln_plugin_entry")
mln_plugin_entry :: proc "c" (
	host: ^mln_plugin_abi.Plugin_Host,
	user_data: rawptr,
	config: mln_plugin_abi.Buffer_View,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status {
	context = support.thread_context(support.process_allocator())
	return mln_plugin_c.run_native_entry(
		host,
		user_data,
		config,
		out_diagnostic,
		proc(registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error {
			return mln_vector_sprites.register(&registrar.plugin_registrar)
		},
	)
}
