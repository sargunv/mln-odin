package mln_ffi_plugin_abi

// The types that cross the C ABI, as `maplibre_plugin_abi.h` and
// `maplibre_native_c/base.h` lay them out. The generated mirror of the headers
// (`raw_generated.odin`, `mln_*` names) checks the layouts below.

// `MLN_DIAGNOSTIC_MESSAGE_CAPACITY` from `maplibre_native_c/base.h`.
DIAGNOSTIC_MESSAGE_CAPACITY :: 4096

// `mln_status` from `maplibre_native_c/base.h`. A host or a guest may return a
// code without a name here.
Status :: enum i32 {
	Ok               = 0,
	Invalid_Argument = -1,
	Invalid_State    = -2,
	Wrong_Thread     = -3,
	Unsupported      = -4,
	Native_Error     = -5,
	Cancelled        = -6,
	Busy             = -7,
	Target_Lost      = -8,
	Not_Found        = -10,
	Already_Exists   = -11,
}

// `mln_buffer_view` from `maplibre_native_c/base.h`.
Buffer_View :: struct {
	data: rawptr, // Borrowed: valid until the call that receives the view returns.
	size: uint,
}

BUFFER_VIEW_EMPTY :: Buffer_View{nil, 0}

// A view of `bytes_`, or `BUFFER_VIEW_EMPTY` (a null pointer) when it is
// empty. Borrows `bytes_`.
@(require_results)
buffer_view_from_slice :: proc(bytes_: []u8) -> Buffer_View {
	if len(bytes_) == 0 {
		return BUFFER_VIEW_EMPTY
	}
	return {data = raw_data(bytes_), size = len(bytes_)}
}

// `mln_diagnostic` from `maplibre_native_c/base.h`.
Diagnostic :: struct {
	size:    u32,
	message: [DIAGNOSTIC_MESSAGE_CAPACITY]u8,
}

DIAGNOSTIC_EMPTY :: Diagnostic {
	size = size_of(Diagnostic),
}

// `mln_user_data_release` from `maplibre_native_c/base.h`. nil: none.
User_Data_Release_Fn :: #type proc "c" (user_data: rawptr)

// `mln_plugin_reply_writer::write` callback. nil: none.
Reply_Write_Fn :: #type proc "c" (context_: rawptr, reply: Buffer_View, payload: Buffer_View) -> Status

// `mln_plugin_reply_writer` from `maplibre_plugin_abi.h`.
Reply_Writer :: struct {
	context_: rawptr `debug:"context"`, // Borrowed: valid until `write` returns.
	write:    Reply_Write_Fn,
}

// `mln_plugin_host_call_fn` from `maplibre_plugin_abi.h`. nil: none.
Host_Call_Fn :: #type proc "c" (
	host_context: rawptr,
	opcode: u32,
	handle: u64,
	request: Buffer_View,
	payload: Buffer_View,
	out_reply: ^Reply_Writer,
	out_diagnostic: ^Diagnostic,
) -> Status

// `mln_plugin_host` from `maplibre_plugin_abi.h`.
Plugin_Host :: struct {
	size:        u32,
	abi_version: u32,
	context_:    rawptr `debug:"context"`, // Borrowed: valid while the host's registrations live.
	call:        Host_Call_Fn,
}

// `mln_plugin_invoke_fn` from `maplibre_plugin_abi.h`. nil: none.
Plugin_Invoke_Fn :: #type proc "c" (
	plugin_data: rawptr,
	opcode: u32,
	handle: u64,
	request: Buffer_View,
	payload: Buffer_View,
	out_reply: ^Reply_Writer,
	out_diagnostic: ^Diagnostic,
) -> Status

// `mln_plugin_entry_fn` from `maplibre_plugin_abi.h` and `registry.h`. nil:
// none.
Plugin_Entry_Fn :: #type proc "c" (
	host: ^Plugin_Host,
	user_data: rawptr,
	config: Buffer_View,
	out_diagnostic: ^Diagnostic,
) -> Status

// `mln_plugin_registration_callbacks` from `maplibre_plugin_abi.h`.
Registration_Callbacks :: struct {
	size:              u32,
	flags:             u32,
	invoke:            Plugin_Invoke_Fn,
	user_data:         rawptr, // Borrowed: valid until `release_user_data` runs.
	release_user_data: User_Data_Release_Fn,
}

// `mln_plugin_wasm_output` from `maplibre_plugin_abi.h`.
Wasm_Output :: struct {
	reply_ptr:   u32,
	reply_len:   u32,
	payload_ptr: u32,
	payload_len: u32,
	diag_ptr:    u32,
	diag_len:    u32,
}

#assert(size_of(Wasm_Output) == 24)

#assert(size_of(Buffer_View) == size_of(mln_buffer_view))
#assert(offset_of(Buffer_View, size) == offset_of(mln_buffer_view, size))
#assert(size_of(Diagnostic) == size_of(mln_diagnostic))
#assert(offset_of(Diagnostic, message) == offset_of(mln_diagnostic, message))
#assert(size_of(Reply_Writer) == size_of(mln_plugin_reply_writer))
#assert(offset_of(Reply_Writer, write) == offset_of(mln_plugin_reply_writer, write))
#assert(size_of(Plugin_Host) == size_of(mln_plugin_host))
#assert(offset_of(Plugin_Host, context_) == offset_of(mln_plugin_host, context_))
#assert(offset_of(Plugin_Host, call) == offset_of(mln_plugin_host, call))
#assert(size_of(Registration_Callbacks) == size_of(mln_plugin_registration_callbacks))
#assert(offset_of(Registration_Callbacks, invoke) == offset_of(mln_plugin_registration_callbacks, invoke))
#assert(offset_of(Registration_Callbacks, user_data) == offset_of(mln_plugin_registration_callbacks, user_data))
#assert(
	offset_of(Registration_Callbacks, release_user_data) ==
	offset_of(mln_plugin_registration_callbacks, release_user_data),
)
#assert(size_of(Wasm_Output) == size_of(mln_plugin_wasm_output))
