package mln_ffi_plugin_c

// The memory-isolated Plugin ABI's `mln_plugin.Program`.

import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// A host shader program, released when its last strong reference is. Crosses
// threads.
@(private)
Abi_Program :: struct {
	using arc:      support.Arc,
	program_handle: mln_plugin.Program,
	host:           Host_Client,
	handle:         u64,
}

@(private = "file", rodata)
abi_program_vtable := mln_plugin.Program_VTable {
	buffer_id    = abi_program_buffer_id,
	texture_slot = abi_program_texture_slot,
}

// The `Abi_Program` that `handle` is the interface of; `ok` is false for
// another implementation's.
@(private, require_results)
as_abi_program :: proc(handle: ^mln_plugin.Program) -> (program: ^Abi_Program, ok: bool) {
	if handle == nil || handle.vtable != &abi_program_vtable {
		return nil, false
	}
	return container_of(handle, Abi_Program, "program_handle"), true
}

// Runs with the last strong reference: releases the host's program.
@(private = "file")
abi_program_destroy :: proc(self: ^Abi_Program) {
	host_client_release_handle(self.host, .Program_Release, self.handle)
}

// The host's number for the buffer or texture `name`, which `op` looks up.
@(private = "file")
abi_program_lookup :: proc(
	handle: ^mln_plugin.Program,
	op: mln_plugin_abi.Host_Op,
	name: string,
) -> (
	number: u32,
	err: mln_plugin.Error,
) {
	self := container_of(handle, Abi_Program, "program_handle")
	req := mln_plugin_abi.Name_Req {
		name = name, // Borrowed for the call.
	}
	reply := host_call_value(self.host, mln_plugin_abi.U32_Reply, op, self.handle, &req, nil) or_return
	return reply.value, nil
}

@(private = "file")
abi_program_buffer_id :: proc(handle: ^mln_plugin.Program, name: string) -> (id: u32, err: mln_plugin.Error) {
	return abi_program_lookup(handle, .Program_Buffer_Id, name)
}

@(private = "file")
abi_program_texture_slot :: proc(handle: ^mln_plugin.Program, name: string) -> (slot: u32, err: mln_plugin.Error) {
	return abi_program_lookup(handle, .Program_Texture_Slot, name)
}

// Creates `desc`'s program on the host. The handle is from `allocator`, which
// must be thread-safe.
@(private)
create_program :: proc(
	host: Host_Client,
	desc: ^mln_plugin.Program_Desc,
	allocator := context.allocator,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	desc_tree := program_desc_to_json(desc)
	defer mln_plugin_abi.program_desc_json_destroy(&desc_tree)
	desc_json, abi_error := mln_plugin_abi.encode_json(&desc_tree)
	defer delete(desc_json)
	abi_err(abi_error) or_return
	handle := host_client_call_u64(host, .Program_Create, 0, desc_json[:], nil) or_return
	self := support.arc_create(Abi_Program{host = host, handle = handle}, abi_program_destroy, allocator)
	self.program_handle = {
		owner  = &self.arc,
		vtable = &abi_program_vtable,
	}
	return &self.program_handle, nil
}
