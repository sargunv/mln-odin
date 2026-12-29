// The plugins' shader programs: those that their layer types make when a host
// registers them. The tests of the shading languages and tools/spirv compile them.
package mln_tools_plugin_programs

import "core:slice"
import "core:strings"

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import mln_debug_overlays "mln:plugins/debug_overlays"
import mln_gltf "mln:plugins/gltf"
import mln_image_process "mln:plugins/image_process"
import mln_location_puck "mln:plugins/location_puck"
import mln_ngon "mln:plugins/ngon"
import mln_particles "mln:plugins/particles"
import mln_space "mln:plugins/space"
import "mln:support"

// Gives the program of `desc`, which lives for the process. The error lives in
// temp memory.
Make_Program :: proc(desc: ^mln_plugin.Program_Desc) -> (program: ^mln_gfx.Program, err: mln_plugin.Error)

// The registrar and the host of a registration that keeps the programs which
// the layer types make in `init`, and nothing else.
@(private = "file")
Recorder :: struct {
	registrar: mln_plugin.Plugin_Registrar,
	host:      mln_plugin.Host,
	make:      Make_Program,
	programs:  [dynamic]^mln_gfx.Program,
}

@(private = "file", rodata)
recorder_registrar_vtable := mln_plugin.Plugin_Registrar_VTable {
	add_layer_plugin             = recorder_add_layer_plugin,
	add_expression_plugin        = recorder_add_expression_plugin,
	add_projection_plugin        = recorder_add_projection_plugin,
	add_member_plugin            = recorder_add_member_plugin,
	add_feature_transform_plugin = recorder_add_feature_transform_plugin,
}

@(private = "file", rodata)
recorder_host_vtable := mln_plugin.Host_VTable {
	create_program = recorder_create_program,
}

// The programs of the plugins' layer types, each once and Borrowed: static, as
// `make_program` makes them of their descriptors: by default those that a host
// draws with, with the text that this build keeps (`mln_gfx.Sources`). Returns
// memory from `allocator`. The error lives in temp memory.
@(require_results)
plugin_programs :: proc(
	make_program: Make_Program = mln_engine.create_program_static,
	allocator := context.allocator,
) -> (
	programs: []^mln_gfx.Program,
	err: Maybe(string),
) {
	recorder := Recorder {
		registrar = {vtable = &recorder_registrar_vtable},
		host = {vtable = &recorder_host_vtable},
		make = make_program,
		programs = make([dynamic]^mln_gfx.Program, allocator),
	}
	registers := [?]proc(registrar: ^mln_plugin.Plugin_Registrar) -> mln_plugin.Error {
		mln_debug_overlays.register,
		mln_gltf.register,
		mln_image_process.register,
		mln_location_puck.register,
		mln_ngon.register,
		mln_particles.register,
		mln_space.register,
	}
	for register in registers {
		if failed := register(&recorder.registrar); failed != nil {
			b := strings.builder_make(context.temp_allocator)
			mln_plugin.error_format(&b, failed)
			delete(recorder.programs)
			return nil, strings.to_string(b)
		}
	}
	return recorder.programs[:], nil
}

@(private = "file")
recorder_add_layer_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
) -> mln_plugin.Error {
	recorder := container_of(registrar, Recorder, "registrar")
	plugin := plugin
	defer support.erased_destroy(&plugin)
	if table.init == nil {
		return nil
	}
	return table.init((^struct{})(plugin.ptr), &recorder.host)
}

@(private = "file")
recorder_add_expression_plugin :: proc(
	_: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	_: ^mln_plugin.Expression_Plugin_Type(struct {}),
) -> mln_plugin.Error {
	return drop(plugin)
}

@(private = "file")
recorder_add_projection_plugin :: proc(
	_: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	_: ^mln_plugin.Projection_Plugin_Type(struct {}),
) -> mln_plugin.Error {
	return drop(plugin)
}

@(private = "file")
recorder_add_member_plugin :: proc(
	_: ^mln_plugin.Plugin_Registrar,
	member: support.Erased,
	_: ^mln_plugin.Style_Member_Type(struct {}),
) -> mln_plugin.Error {
	return drop(member)
}

@(private = "file")
recorder_add_feature_transform_plugin :: proc(
	_: ^mln_plugin.Plugin_Registrar,
	transform: support.Erased,
	_: ^mln_plugin.Feature_Transform_Type(struct {}),
) -> mln_plugin.Error {
	return drop(transform)
}

@(private = "file")
drop :: proc(value: support.Erased) -> mln_plugin.Error {
	value := value
	support.erased_destroy(&value)
	return nil
}

@(private = "file")
recorder_create_program :: proc(
	host: ^mln_plugin.Host,
	desc: ^mln_plugin.Program_Desc,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	recorder := container_of(host, Recorder, "host")
	made := recorder.make(desc) or_return
	if !slice.contains(recorder.programs[:], made) {
		append(&recorder.programs, made)
	}
	return mln_engine.create_program(desc)
}
