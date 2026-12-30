#+test
#+private file
package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

empty_program :: proc() -> mln_plugin.Program_Desc {
	return {
		name = "test-program",
		buffers = nil,
		paint_params = nil,
		projection = .None,
		clip_layer_depth = false,
		attributes = nil,
		instance_attributes = nil,
		textures = nil,
		properties = nil,
		wgsl = nil,
		msl = nil,
		hlsl = nil,
		spirv = nil,
		glsl_es = nil,
	}
}

@(test)
plugin__program__tests__create_program_static_rejects_empty_shader_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		desc := empty_program()
		desc.wgsl = mln_plugin.Wgsl_Source {
			vertex   = "",
			fragment = "",
			prelude  = "",
		}
		_, err := create_program_static(&desc)
		testing.expect(t, err != nil)
	}
	{
		desc := empty_program()
		desc.msl = mln_plugin.Msl_Source {
			vertex_main_function   = "",
			fragment_main_function = "frag",
			source                 = "kernel",
			fast_math              = true,
		}
		_, err := create_program_static(&desc)
		testing.expect(t, err != nil)
	}
	{
		desc := empty_program()
		desc.hlsl = mln_plugin.Hlsl_Source {
			shared   = "",
			vertex   = "void main() {}",
			fragment = "",
		}
		_, err := create_program_static(&desc)
		testing.expect(t, err != nil)
	}
	{
		// An empty slice that isn't nil, which would be no slice.
		pack: [1]u8
		desc := empty_program()
		desc.spirv = pack[:0]
		_, err := create_program_static(&desc)
		testing.expect(t, err != nil)
	}
	{
		desc := empty_program()
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex               = "",
			fragment             = "void main() {}",
			member_precisions    = nil,
			attribute_precisions = nil,
			highp_samplers       = nil,
		}
		_, err := create_program_static(&desc)
		testing.expect(t, err != nil)
	}
}

@(test)
plugin__program__tests__create_program_static_rejects_unknown_glsl_es_precision_references :: proc(t: ^testing.T) {
	testkit.begin(t)
	block := mln_plugin.Block_Desc {
		name      = "Params",
		byte_size = 16,
		members   = {{name = "u_alpha", ty = mln_plugin.Block_Member_Type_Float{}, offset = 0}},
	}
	buffers := [?]mln_plugin.Buffer_Desc {
		{
			name = "params",
			kind = .Uniform,
			slot = 0,
			stages = .Both,
			variants = mln_plugin.Variants_All{},
			block = block,
			storage_stride = 0,
		},
	}

	desc := empty_program()
	desc.buffers = buffers[:]
	{
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex               = "void main() {}",
			fragment             = "void main() {}",
			member_precisions    = {{block_name = "MissingBlock", precision = .High, member_names = {"u_alpha"}}},
			attribute_precisions = nil,
			highp_samplers       = nil,
		}
		_, err := create_program_static(&desc)
		testing.expect(t, err != nil)
	}
	{
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex               = "void main() {}",
			fragment             = "void main() {}",
			member_precisions    = {{block_name = "Params", precision = .High, member_names = {"u_missing"}}},
			attribute_precisions = nil,
			highp_samplers       = nil,
		}
		_, err := create_program_static(&desc)
		testing.expect(t, err != nil)
	}
	{
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex               = "void main() {}",
			fragment             = "void main() {}",
			member_precisions    = nil,
			attribute_precisions = {{precision = .High, attribute_names = {"a_missing"}}},
			highp_samplers       = nil,
		}
		_, err := create_program_static(&desc)
		testing.expect(t, err != nil)
	}
	{
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex               = "void main() {}",
			fragment             = "void main() {}",
			member_precisions    = nil,
			attribute_precisions = nil,
			highp_samplers       = {"u_missing_tex"},
		}
		_, err := create_program_static(&desc)
		testing.expect(t, err != nil)
	}
}

@(test)
plugin__program__tests__identical_programs_and_strings_are_interned :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := empty_program()
	first.name = "intern_test_program"
	first.wgsl = mln_plugin.Wgsl_Source {
		vertex   = "fn vs() {}",
		fragment = "fn fs() {}",
		prelude  = "",
	}

	a, a_err := create_program_static(&first)
	if !testing.expect(t, a_err == nil, "valid program") {
		return
	}
	b, b_err := create_program_static(&first)
	if !testing.expect(t, b_err == nil, "interned program") {
		return
	}
	testing.expect(t, a == b)

	different := first
	different.name = "intern_test_program_other"
	c_, c_err := create_program_static(&different)
	if !testing.expect(t, c_err == nil, "distinct program") {
		return
	}
	testing.expect(t, a != c_)

	s1 := intern_str("intern_test_attr")
	s2 := intern_str("intern_test_attr")
	testing.expect(t, raw_data(s1) == raw_data(s2))
}

@(test)
plugin__program__tests__clip_layer_depth_requires_projection_and_distinguishes_interned_programs :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	invalid := empty_program()
	invalid.name = "clip_layer_depth_without_projection"
	invalid.clip_layer_depth = true
	_, invalid_err := create_program_static(&invalid)
	testing.expect(t, invalid_err != nil)

	base := empty_program()
	base.name = "clip_layer_depth_projected"
	base.projection = .Per_Draw
	base.wgsl = mln_plugin.Wgsl_Source {
		vertex   = "fn vs() {}",
		fragment = "fn fs() {}",
		prelude  = "",
	}

	unclipped, unclipped_err := create_program_static(&base)
	if !testing.expect(t, unclipped_err == nil, "unclipped program") {
		return
	}
	testing.expect(t, !unclipped.clip_layer_depth)

	clipped_desc := base
	clipped_desc.clip_layer_depth = true
	clipped, clipped_err := create_program_static(&clipped_desc)
	if !testing.expect(t, clipped_err == nil, "clipped program") {
		return
	}
	testing.expect(t, clipped.clip_layer_depth)
	testing.expect(t, unclipped != clipped)
}

// A descriptor of every kind of item, with an MSL source, which this build
// keeps. Its slices are Borrowed: valid while `items` is.
Full_Items :: struct {
	members:    [2]mln_plugin.Block_Member,
	buffers:    [3]mln_plugin.Buffer_Desc,
	attributes: [2]mln_plugin.Attribute_Desc,
	instances:  [1]mln_plugin.Attribute_Desc,
	textures:   [2]mln_plugin.Texture_Desc,
	properties: [1]string,
}

full_program :: proc(items: ^Full_Items, name: string) -> mln_plugin.Program_Desc {
	items.members = {
		{name = "u_color", ty = mln_plugin.Block_Member_Type_Vec4{}, offset = 0},
		{name = "u_stops", ty = u32(2), offset = 16},
	}
	block := mln_plugin.Block_Desc {
		name      = "Params",
		byte_size = 48,
		members   = items.members[:],
	}
	items.buffers = {
		{name = "params", kind = .Uniform, slot = 1, stages = .Both, block = block},
		{name = "draws", kind = .Storage, stages = .Vertex, block = block, storage_stride = 64},
		{name = "words", kind = .Vertices_Float, slot = 2, stages = .Vertex, variants = "WORDS"},
	}
	items.attributes = {
		mln_plugin.Attribute_Desc{name = "pos", format = .Short2},
		mln_plugin.attribute_desc_standing("height", .Float),
	}
	items.instances = {mln_plugin.Attribute_Desc{name = "shift", format = .Float2}}
	items.textures = {
		mln_plugin.TEXTURE_DESC_UNUSED,
		{name = "image", read = .Texels, stages = .Fragment, variants = mln_plugin.Variants_Per_Vertex{}},
	}
	items.properties = {"color"}
	desc := empty_program()
	desc.name = name
	desc.buffers = items.buffers[:]
	desc.paint_params = .Fragment
	desc.projection = .Per_Draw
	desc.attributes = items.attributes[:]
	desc.instance_attributes = items.instances[:]
	desc.textures = items.textures[:]
	desc.properties = items.properties[:]
	desc.msl = mln_plugin.Msl_Source {
		vertex_main_function   = "vs",
		fragment_main_function = "fs",
		source                 = "kernel",
		fast_math              = true,
	}
	return desc
}

@(test)
port__plugin__program__a_program_keeps_what_its_descriptor_declares :: proc(t: ^testing.T) {
	testkit.begin(t)
	items: Full_Items
	desc := full_program(&items, "port_full_program")
	program, err := create_program(&desc)
	if !testing.expect(t, err == nil, "valid program") {
		return
	}
	defer mln_plugin.program_destroy(program)

	inner, downcast_err := downcast_program(program)
	if !testing.expect(t, downcast_err == nil) {
		return
	}
	testing.expect_value(t, inner.name, "port_full_program")
	testing.expect_value(t, inner.paint_params, mln_gfx.Stages.Fragment)
	testing.expect_value(t, inner.projection, mln_gfx.Projection.Per_Draw)

	ids := [3]u32{6, 2, 9}
	for name, i in ([]string{"params", "draws", "words"}) {
		id, id_err := mln_plugin.program_buffer_id(program, name)
		testing.expect(t, id_err == nil)
		testing.expect_value(t, u32(id), ids[i])
	}
	_, id_err := mln_plugin.program_buffer_id(program, "nope")
	testing.expect_value(t, error_message(id_err), "program 'port_full_program' has no buffer named 'nope'")
	slot, slot_err := mln_plugin.program_texture_slot(program, "image")
	testing.expect(t, slot_err == nil)
	testing.expect_value(t, slot, mln_plugin.Texture_Slot(1))
	_, slot_err = mln_plugin.program_texture_slot(program, "nope")
	testing.expect_value(t, error_message(slot_err), "program 'port_full_program' has no texture named 'nope'")

	// A block declared twice is one block, and names are interned.
	uniform, is_uniform := inner.buffers[0].kind.(mln_gfx.Buffer_Kind_Uniform)
	storage, is_storage := inner.buffers[1].kind.(mln_gfx.Buffer_Kind_Storage)
	if testing.expect(t, is_uniform && is_storage) {
		testing.expect(t, (^mln_gfx.Block)(uniform) == storage.block)
		testing.expect_value(t, storage.stride, 64)
		testing.expect_value(t, storage.block.size, 48)
		testing.expect_value(t, storage.block.members[1].ty, mln_gfx.Member_Type(int(2)))
	}
	testing.expect_value(t, inner.buffers[2].kind, mln_gfx.Buffer_Kind(mln_gfx.Vertex_Word.Float))
	testing.expect_value(t, inner.buffers[2].variants, mln_gfx.Variants("WORDS"))
	testing.expect(t, mln_gfx.program_texture_is_unused(&inner.textures[0]))
	testing.expect_value(t, inner.textures[1].read, mln_gfx.Texture_Read.Texels)
	testing.expect_value(t, inner.properties[0], "color")

	block, block_err := resolve_uniform_block(inner, "params")
	testing.expect(t, block_err == nil && block == storage.block)
	_, block_err = resolve_uniform_block(inner, "draws")
	testing.expect_value(
		t,
		error_message(block_err),
		"buffer 'draws' on program 'port_full_program' is not a shared layer uniform block",
	)
	attribute, attribute_err := resolve_attribute_name(inner, "shift")
	testing.expect(t, attribute_err == nil && raw_data(attribute) == raw_data(inner.instance_attributes[0].name))
	_, attribute_err = resolve_attribute_name(inner, "nope")
	testing.expect_value(t, error_message(attribute_err), "program 'port_full_program' has no attribute named 'nope'")

	// The same descriptor gives the same program; one that differs in a
	// nested item, or in its MSL, another.
	again: Full_Items
	desc = full_program(&again, "port_full_program")
	same, same_err := create_program_static(&desc)
	testing.expect(t, same_err == nil && same == inner)
	again.members[1].name = "u_other"
	other, other_err := create_program_static(&desc)
	testing.expect(t, other_err == nil && other != inner)
	Change :: proc(items: ^Full_Items, desc: ^mln_plugin.Program_Desc)
	changes := [?]Change {
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[0].slot = 0},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[0].name = "others"},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[0].stages = .Fragment},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[0].variants =
				mln_plugin.Variants_Standing{}},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[1].kind = .Draw_Uniform},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[1].storage_stride = 80},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[2].kind = .Vertices_Uint},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[2].variants = "OTHER"},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.members[0].ty = u32(1)},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.attributes[0].name = "position"},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.attributes[0].format = .Float2},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.attributes[1].variants =
				mln_plugin.Variants_All{}},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.instances[0].format = .Float3},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.textures[0] = {
					name = "first",
				}},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.textures[1].read = .Filtered},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.textures[1].stages = .Both},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.textures[1].variants = mln_plugin.Variants_All{}},
		proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.properties[0] = "opacity"},
		proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.paint_params = nil},
		proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.projection = .Own},
		proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.clip_layer_depth = true},
		proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.textures = desc.textures[:0]},
		proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.properties = nil},
		proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.instance_attributes = nil},
		proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.buffers = desc.buffers[:2]},
	}
	// A texture slot that was named and one that is unused, in that order.
	desc = full_program(&again, "port_first_named")
	again.textures[0] = {
			name = "first",
		}
	named, named_err := create_program_static(&desc)
	desc = full_program(&again, "port_first_named")
	unused, unused_err := create_program_static(&desc)
	testing.expect(t, named_err == nil && unused_err == nil && named != unused)

	for change, i in changes {
		desc = full_program(&again, "port_full_program")
		change(&again, &desc)
		other, other_err = create_program_static(&desc)
		testing.expectf(t, other_err == nil && other != inner, "change %d", i)
		repeated, repeated_err := create_program_static(&desc)
		testing.expectf(t, repeated_err == nil && repeated == other, "change %d, repeated", i)
	}
	desc = full_program(&again, "port_full_program")
	msl := desc.msl.?
	msl.fast_math = false
	desc.msl = msl
	other, other_err = create_program_static(&desc)
	testing.expect(t, other_err == nil && other != inner)
}

error_message :: proc(err: mln_plugin.Error) -> string {
	return err.message if err != nil else ""
}

// Each invalid descriptor fails with its message, and leaks nothing.
@(test)
port__plugin__program__invalid_descriptors_are_named_in_the_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		change:  proc(items: ^Full_Items, desc: ^mln_plugin.Program_Desc),
		message: string,
	}
	cases := [?]Case {
		{proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.name = ""}, "program.name must not be empty"},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[1].name = "params"},
			"program 'port_bad' has duplicate buffer name 'params'",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[2].variants = ""},
			"buffer.variants must not be empty for Variants::Defined",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[0].slot = 2},
			"uniform buffer 'params' slot 2 exceeds maximum (2)",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[1].storage_stride = 56},
			"storage buffer 'draws' stride (56) must be >= block byte_size (48) and a multiple of 16",
		},
		{proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {
				items.buffers[2].slot = 1
				items.buffers[1] = items.buffers[2]
				items.buffers[1].name = "more"
			}, "program 'port_bad' buffer 'words' collides on binding id 8"},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.members[1].offset = 32},
			"block 'Params' member 'u_stops' offset 32 does not match expected contiguous offset 16",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.members[1].ty = u32(3)},
			"block 'Params' members end at 64 bytes, expected byte_size 48",
		},
		{proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {
				block := items.buffers[1].block.?
				block.byte_size = 16
				block.members = block.members[:1]
				items.buffers[1].block = block
			}, "program 'port_bad' declares block 'Params' with conflicting layouts"},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.instances[0].name = "pos"},
			"program 'port_bad' has duplicate attribute 'pos'",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.textures[1].variants = ""},
			"texture.variants must not be empty for Variants::Defined",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.properties[0] = ""},
			"program 'port_bad' has an empty property name",
		},
		{
			proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.msl = nil},
			"program 'port_bad' must provide at least one shader source",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[1].name = ""},
			"program 'port_bad' buffer[1] name must not be empty",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[0].block = nil},
			"uniform buffer 'params' requires a block",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[1].block = nil},
			"storage buffer 'draws' requires a block",
		},
		{proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {
				items.buffers[1].kind = .Draw_Uniform
				items.buffers[1].block = nil
			}, "draw uniform buffer 'draws' requires a block"},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[1].storage_stride = 32},
			"storage buffer 'draws' stride (32) must be >= block byte_size (48) and a multiple of 16",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[2].slot = 3},
			"vertex storage buffer 'words' slot 3 exceeds maximum (3)",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[2].stages = .Both},
			"vertex storage buffer 'words' must use ShaderStages::Vertex",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.buffers[2].block = items.buffers[0].block},
			"vertex storage buffer 'words' must not specify a block",
		},
		{proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {
				block := items.buffers[0].block.?
				block.name = ""
				items.buffers[0].block = block
			}, "params: block name must not be empty"},
		{proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {
				block := items.buffers[1].block.?
				block.byte_size = 40
				items.buffers[1].block = block
			}, "block 'Params' byte_size (40) must be non-zero and a multiple of 16"},
		{proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {
				block := items.buffers[1].block.?
				block.byte_size = 0
				items.buffers[1].block = block
			}, "block 'Params' byte_size (0) must be non-zero and a multiple of 16"},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.members[1].name = ""},
			"block 'Params' has a member with an empty name",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.members[1].name = "u_color"},
			"block 'Params' has duplicate member 'u_color'",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.members[1].ty = u32(0)},
			"Vec4Array member must have length > 0",
		},
		{proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {
				items.members[0].ty = mln_plugin.Block_Member_Type_Vec3{}
				items.members[1].offset = 12
			}, "block 'Params' member 'u_stops' offset 12 is not aligned to 16 bytes"},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.attributes[1].name = ""},
			"program 'port_bad' has an attribute with an empty name",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.instances[0].variants = ""},
			"attribute.variants must not be empty for Variants::Defined",
		},
		{
			proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.attributes = make(
					[]mln_plugin.Attribute_Desc,
					15,
					context.temp_allocator,
				)},
			"program 'port_bad' declares 16 attributes, exceeding maximum (15)",
		},
		{
			proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.textures = make(
					[]mln_plugin.Texture_Desc,
					4,
					context.temp_allocator,
				)},
			"program 'port_bad' declares 4 textures, exceeding maximum (3)",
		},
		{
			proc(items: ^Full_Items, _: ^mln_plugin.Program_Desc) {items.textures[0] = items.textures[1]},
			"program 'port_bad' has duplicate texture name 'image'",
		},
		{
			proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.properties = make(
					[]string,
					17,
					context.temp_allocator,
				)},
			"program 'port_bad' has more than 16 properties",
		},
		{
			proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.properties = color_twice[:]},
			"program 'port_bad' has duplicate property 'color'",
		},
		{proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.wgsl = mln_plugin.Wgsl_Source {
					prelude = "fn f() {}",
				}}, "program 'port_bad' wgsl source must provide vertex or fragment text"},
		{proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.msl = mln_plugin.Msl_Source {
					vertex_main_function   = "vs",
					fragment_main_function = "fs",
				}}, "program 'port_bad' msl source must provide non-empty vertex_main_function, fragment_main_function, and source"},
		{proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.hlsl = mln_plugin.Hlsl_Source {
					fragment = "fs",
				}}, "program 'port_bad' hlsl source must provide non-empty vertex and fragment text"},
		{
			proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.spirv = empty_pack[:0]},
			"empty Vulkan shader pack",
		},
		{proc(_: ^Full_Items, desc: ^mln_plugin.Program_Desc) {desc.glsl_es = mln_plugin.Glsl_Es_Source {
					vertex = "vs",
				}}, "program 'port_bad' glsl_es source must provide non-empty vertex and fragment text"},
		{proc(items: ^Full_Items, desc: ^mln_plugin.Program_Desc) {
				items.members[0].name = "u_other"
				desc.glsl_es = mln_plugin.Glsl_Es_Source {
					vertex            = "vs",
					fragment          = "fs",
					member_precisions = low_members[:],
				}
			}, "program 'port_bad' glsl_es references unknown member 'u_color' on block 'Params'"},
		{proc(items: ^Full_Items, desc: ^mln_plugin.Program_Desc) {
				for &buffer in items.buffers[:2] {
					block := buffer.block.?
					block.name = "Others"
					buffer.block = block
				}
				desc.glsl_es = mln_plugin.Glsl_Es_Source {
					vertex            = "vs",
					fragment          = "fs",
					member_precisions = low_members[:],
				}
			}, "program 'port_bad' glsl_es references unknown block 'Params'"},
		{proc(items: ^Full_Items, desc: ^mln_plugin.Program_Desc) {
				items.instances[0].name = "move"
				desc.glsl_es = mln_plugin.Glsl_Es_Source {
					vertex               = "vs",
					fragment             = "fs",
					attribute_precisions = medium_attributes[:],
				}
			}, "program 'port_bad' glsl_es references unknown attribute 'shift'"},
		{proc(items: ^Full_Items, desc: ^mln_plugin.Program_Desc) {
				items.textures[1].name = "other"
				desc.glsl_es = mln_plugin.Glsl_Es_Source {
					vertex         = "vs",
					fragment       = "fs",
					highp_samplers = highp_samplers[:],
				}
			}, "program 'port_bad' glsl_es references unknown texture 'image'"},
	}
	for c_ in cases {
		items: Full_Items
		desc := full_program(&items, "port_bad")
		c_.change(&items, &desc)
		_, err := create_program_static(&desc)
		testing.expect_value(t, error_message(err), c_.message)
	}
}

color_twice := [2]string{"color", "color"}
empty_pack: [1]u8
low_names := [1]string{"u_color"}
low_members := [1]mln_plugin.Glsl_Es_Member_Precision {
	{block_name = "Params", precision = .Low, member_names = low_names[:]},
}
medium_names := [2]string{"pos", "shift"}
medium_attributes := [1]mln_plugin.Glsl_Es_Attribute_Precision {
	{precision = .Medium, attribute_names = medium_names[:]},
}
highp_samplers := [1]string{"image"}

// A program keeps and compares the sources of the dialects that the build
// compiles, which the defines `MLN_GFX_<DIALECT>` turn on, and no others.
@(test)
port__plugin__program__only_the_sources_the_build_compiles_tell_programs_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	pack := [2]u8{1, 2}
	other_pack := [2]u8{1, 3}
	describe :: proc(items: ^Full_Items, pack: []u8) -> mln_plugin.Program_Desc {
		desc := full_program(items, "port_all_dialects")
		desc.wgsl = mln_plugin.Wgsl_Source {
			vertex = "fn vs() {}",
		}
		desc.hlsl = mln_plugin.Hlsl_Source {
			vertex   = "vs",
			fragment = "fs",
		}
		desc.spirv = pack
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex               = "vs",
			fragment             = "fs",
			member_precisions    = low_members[:],
			attribute_precisions = medium_attributes[:],
			highp_samplers       = highp_samplers[:],
		}
		return desc
	}
	items: Full_Items
	desc := describe(&items, pack[:])
	program, err := create_program_static(&desc)
	if !testing.expect(t, err == nil) {
		return
	}
	sources := &program.sources
	testing.expect_value(t, sources.wgsl != nil, mln_gfx.SOURCES_WGSL_ENABLED)
	testing.expect_value(t, sources.msl != nil, mln_gfx.SOURCES_MSL_ENABLED)
	testing.expect_value(t, sources.hlsl != nil, mln_gfx.SOURCES_HLSL_ENABLED)
	testing.expect_value(t, sources.spirv != nil, mln_gfx.SOURCES_SPIRV_ENABLED)
	testing.expect_value(t, sources.glsl_es != nil, mln_gfx.SOURCES_GLSL_ES_ENABLED)
	if sources.wgsl != nil {
		testing.expect_value(t, sources.wgsl.vertex, "fn vs() {}")
		testing.expect_value(t, sources.wgsl.fragment, nil)
	}
	if sources.glsl_es != nil {
		declarations := sources.glsl_es.declarations
		testing.expect_value(t, declarations.members[0].block.name, "Params")
		testing.expect_value(t, declarations.members[0].precision, mln_gfx.Precision.Low)
		testing.expect_value(t, declarations.attributes[0].names[1], "shift")
		testing.expect_value(t, declarations.highp_samplers[0], "image")
	}

	same_items: Full_Items
	desc = describe(&same_items, pack[:])
	same, same_err := create_program_static(&desc)
	testing.expect(t, same_err == nil && same == program)

	differs :: proc(t: ^testing.T, desc: mln_plugin.Program_Desc, program: ^mln_gfx.Program, enabled: bool) {
		desc := desc
		other, err := create_program_static(&desc)
		testing.expect(t, err == nil)
		testing.expect_value(t, other != program, enabled)
	}
	desc.wgsl = nil
	differs(t, desc, program, mln_gfx.SOURCES_WGSL_ENABLED)
	desc = describe(&same_items, other_pack[:])
	differs(t, desc, program, mln_gfx.SOURCES_SPIRV_ENABLED)
	desc = describe(&same_items, pack[:])
	desc.hlsl = mln_plugin.Hlsl_Source {
		vertex   = "vs",
		fragment = "other",
	}
	differs(t, desc, program, mln_gfx.SOURCES_HLSL_ENABLED)
	desc = describe(&same_items, pack[:])
	glsl_es := desc.glsl_es.?
	glsl_es.attribute_precisions = {{precision = .Low, attribute_names = {"pos", "shift"}}}
	desc.glsl_es = glsl_es
	differs(t, desc, program, mln_gfx.SOURCES_GLSL_ES_ENABLED)
}

// Tests of plugin_layer_validate.odin and plugin_layer_convert.odin.

direction_names := [2]string{"up", "down"}
float_default := mln_plugin.Property_Default(mln_plugin.Property_Default_Float(1.0))
text_default := mln_plugin.Property_Default("text")
resource_default := mln_plugin.Property_Default(mln_plugin.Property_Default_Resource{usage = {.Draw}})
map_default := mln_plugin.Property_Default(&float_default)
twice := [2]string{"up", "up"}

@(test)
port__plugin__layer__validate__keeps_what_the_descriptor_declares :: proc(t: ^testing.T) {
	testkit.begin(t)
	inner := mln_plugin.Property_Default(
		mln_plugin.Property_Default_Enum{variants = direction_names[:], default_index = 1},
	)
	properties := [?]mln_plugin.Property_Desc {
		{
			name = "size",
			scope = .Paint,
			data_driven = true,
			attribute_name = "a_size",
			default = mln_plugin.Property_Default_Float(2.5),
			transitions = true,
		},
		{name = "names", scope = .Layout, default = "someone"},
		{name = "directions", scope = .Paint, default = &inner},
		{
			name = "model",
			scope = .Layout,
			default = mln_plugin.Property_Default_Resource {
				default_url = "https://example.invalid/a",
				usage = {.Layout},
				kind = 7,
			},
		},
	}
	desc := mln_plugin.Layer_Desc {
		name  = "test",
		input = .Geometry_Data,
	}
	desc.tile_order = .By_Y
	desc.terrain_mode = .Stands_Hiding_Behind_Ground
	desc.properties = properties[:]
	validated, err := validate_layer_desc(&desc)
	defer validated_layer_desc_destroy(&validated)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, validated.name, "test")
	testing.expect_value(t, validated.source_kind, mln_style.Source_Kind.Geometry)
	testing.expect(t, validated.data_only && !validated.picks_tiles)
	testing.expect_value(t, validated.tile_order, Tile_Order.By_Y)
	testing.expect_value(t, validated.terrain, On_Terrain(Render_Layer_Ground_Depth.Occlusion))
	testing.expect_value(t, len(validated.properties), 4)

	size := &validated.properties[0]
	testing.expect_value(t, size.name, "size")
	testing.expect_value(t, size.attribute, "a_size")
	value, is_float := size.default.(f32)
	testing.expect(t, is_float && value == 2.5)
	text, is_text := validated.properties[1].default.(string)
	testing.expect(t, is_text && text == "someone")
	mapped, is_map := validated.properties[2].default.(^Validated_Default)
	if testing.expect(t, is_map) {
		directions, is_enum := mapped.(Validated_Default_Enum)
		testing.expect(t, is_enum && directions.default == 1 && len(directions.variants) == 2)
	}
	spec, is_resource := validated.properties[3].resource.?
	testing.expect(t, is_resource && spec.usage == {.Layout} && spec.kind == 7)
}

// Each invalid property fails with its message, and leaks nothing.
@(test)
port__plugin__layer__validate__invalid_properties_are_named_in_the_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		property: mln_plugin.Property_Desc,
		message:  string,
		input:    mln_plugin.Layer_Input,
	}
	cases := [?]Case {
		{{name = "", default = true}, "layer 'test' has a property with an empty name", .Frame},
		{{name = "first", default = true}, "layer 'test' has duplicate property 'first'", .Frame},
		{
			{name = "p", default = mln_plugin.Color{0.0, 0.0, 0.0, 1.5}},
			"property 'p' default color alpha 1.5 must be in 0.0..=1.0",
			.Frame,
		},
		{
			{name = "p", default = mln_plugin.Property_Default_Enum{variants = direction_names[:], default_index = 2}},
			"enum property 'p' default index 2 is out of range for 2 variants",
			.Frame,
		},
		{
			{name = "p", default = mln_plugin.Property_Default_Enum{variants = twice[:]}},
			"enum property 'p' has duplicate variant 'up'",
			.Frame,
		},
		{
			{
				name = "p",
				default = mln_plugin.Property_Default_Resource{usage = transmute(mln_plugin.Resource_Use)u32(0x14)},
			},
			"property 'p': unknown resource usage bits 0x14",
			.Frame,
		},
		{
			{name = "p", data_driven = true, attribute_name = "a", default = "text"},
			"property 'p': attribute_name is only supported on Float, Color, Vec2, RotationDegrees, Enum, and Bool paint properties",
			.Frame,
		},
		{
			{name = "p", data_driven = true, attribute_name = "a_first", default = true},
			"layer 'test' has duplicate attribute 'a_first'",
			.Frame,
		},
		{
			{name = "first-transition", scope = .Layout, default = "text"},
			"property 'first-transition' collides with paint transition property for 'first'",
			.Frame,
		},
		{
			{name = "p", default = mln_plugin.Property_Default_Float(math.inf_f32(1))},
			"property 'p' default float must be finite",
			.Frame,
		},
		{
			{name = "p", default = mln_plugin.Color{0.0, math.nan_f32(), 0.0, 1.0}},
			"property 'p' default color components must be finite",
			.Frame,
		},
		{{name = "p", default = [2]f32{0.0, math.inf_f32(-1)}}, "property 'p' default vec2 must be finite", .Frame},
		{
			{name = "p", default = mln_plugin.Lat_Lng{0.0, math.nan_f64()}},
			"latitude and longitude must be finite",
			.Frame,
		},
		{
			{name = "p", default = mln_plugin.Property_Default_Rotation_Degrees(math.nan_f32())},
			"property 'p' default rotation_degrees must be finite",
			.Frame,
		},
		{
			{name = "p", default = mln_plugin.Property_Default_Enum{}},
			"enum property 'p' must declare at least one variant",
			.Frame,
		},
		{
			{name = "p", default = &float_default, scope = .Layout},
			"property 'p': map properties are only supported in paint",
			.Frame,
		},
		{
			{name = "p", default = &float_default, paint_lays_out = true},
			"property 'p': map properties cannot set paint_lays_out",
			.Frame,
		},
		{
			{name = "p", default = &resource_default},
			"property 'p': resource values are not supported inside map properties",
			.Frame,
		},
		{{name = "p", default = &map_default}, "property 'p': nested map properties are not supported", .Frame},
		{
			{name = "p", default = mln_plugin.Property_Default_Resource{}},
			"property 'p': resource usage must not be empty",
			.Frame,
		},
		{
			{name = "p", scope = .Layout, data_driven = true, attribute_name = "a", default = true},
			"property 'p': attribute_name is only supported on paint properties",
			.Frame,
		},
		{
			{name = "p", attribute_name = "a", default = true},
			"property 'p': attribute_name requires data_driven",
			.Frame,
		},
		{
			{name = "p", data_driven = true, attribute_name = "a", default = &text_default},
			"property 'p': attribute_name is only supported on Float, Color, Vec2, RotationDegrees, Enum, and Bool paint properties",
			.Frame,
		},
		{
			{name = "p", default = mln_plugin.Property_Default_Resource{usage = mln_plugin.RESOURCE_USE_ALL}},
			"property 'p': only drawing reads a paint resource property",
			.Frame,
		},
		{
			{name = "p", data_driven = true, default = mln_plugin.Property_Default_Resource{usage = {.Draw}}},
			"property 'p': paint resource properties name one file for the layer",
			.Frame,
		},
		{
			{
				name = "p",
				scope = .Layout,
				default = mln_plugin.Property_Default_Resource{usage = mln_plugin.RESOURCE_USE_ALL},
			},
			"property 'p': layout resource properties need a geometry layer",
			.Frame,
		},
		{
			{
				name = "p",
				scope = .Layout,
				paint_lays_out = true,
				default = mln_plugin.Property_Default_Resource{usage = mln_plugin.RESOURCE_USE_ALL},
			},
			"property 'p': layout properties cannot set paint_lays_out",
			.Geometry_Tiles,
		},
		{
			{name = "p", paint_lays_out = true, default = mln_plugin.Property_Default_Resource{usage = {.Draw}}},
			"property 'p': resource properties take no attribute and don't lay out paint",
			.Geometry_Tiles,
		},
		{
			{
				name = "p",
				scope = .Layout,
				transitions = true,
				default = mln_plugin.Property_Default_Resource{usage = mln_plugin.RESOURCE_USE_ALL},
			},
			"property 'p': layout properties do not support transitions",
			.Geometry_Data,
		},
		{
			{name = "p", transitions = true, default = mln_plugin.Property_Default_Resource{usage = {.Draw}}},
			"property 'p': resource properties do not support transitions",
			.Geometry_Data,
		},
	}
	for c_ in cases {
		properties := [2]mln_plugin.Property_Desc {
			{name = "first", data_driven = true, attribute_name = "a_first", default = true},
			c_.property,
		}
		desc := mln_plugin.Layer_Desc {
			name  = "test",
			input = c_.input,
		}
		desc.properties = properties[:]
		validated, err := validate_layer_desc(&desc)
		defer validated_layer_desc_destroy(&validated)
		testing.expect_value(t, error_message(err), c_.message)
	}

	unnamed := mln_plugin.Layer_Desc {
		name  = "",
		input = .Frame,
	}
	_, unnamed_err := validate_layer_desc(&unnamed)
	testing.expect_value(t, error_message(unnamed_err), "layer.name must not be empty")

	many: [mln_style.MAX_DYNAMIC_PROPERTIES + 1]mln_plugin.Property_Desc
	for &property, i in many {
		property = {
			name        = fmt.tprintf("p%d", i),
			data_driven = i <= mln_style.MAX_DYNAMIC_DATA_DRIVEN_PAINT,
			default     = true,
		}
	}
	desc := mln_plugin.Layer_Desc {
		name  = "test",
		input = .Frame,
	}
	desc.properties = many[:]
	_, err := validate_layer_desc(&desc)
	testing.expect_value(t, error_message(err), "layer 'test' declares 257 properties, exceeding maximum (256)")
	desc.properties = many[:mln_style.MAX_DYNAMIC_PROPERTIES]
	_, err = validate_layer_desc(&desc)
	testing.expect_value(
		t,
		error_message(err),
		"layer 'test' has 65 data-driven paint properties, exceeding maximum (64)",
	)
	many[0].data_driven = false
	validated, valid_err := validate_layer_desc(&desc)
	defer validated_layer_desc_destroy(&validated)
	testing.expect(t, valid_err == nil && len(validated.properties) == mln_style.MAX_DYNAMIC_PROPERTIES)
}

@(test)
port__plugin__layer__validate__reads_the_modes_of_a_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	Kind :: struct {
		source_kind:            mln_style.Source_Kind,
		picks_tiles, data_only: bool,
	}
	kinds := [mln_plugin.Layer_Input]Kind {
		.Frame            = {.None, false, false},
		.Viewport_Tiles   = {.None, true, false},
		.Geometry_Tiles   = {.Geometry, false, false},
		.Geometry_Data    = {.Geometry, false, true},
		.Raster_Tiles     = {.Raster, false, false},
		.Raster_Dem_Tiles = {.Raster_Dem, false, false},
		.Source_Tiles     = {.Any, false, false},
	}
	for kind, input in kinds {
		desc := mln_plugin.Layer_Desc {
			name  = "test",
			input = input,
		}
		validated, err := validate_layer_desc(&desc)
		defer validated_layer_desc_destroy(&validated)
		found := Kind{validated.source_kind, validated.picks_tiles, validated.data_only}
		testing.expectf(t, err == nil && found == kind, "%v: %v, not %v", input, found, kind)
	}
	terrains := [mln_plugin.Terrain_Mode]On_Terrain {
		.Flat                        = On_Terrain_Flat{},
		.Stands                      = Render_Layer_Ground_Depth.None,
		.Stands_Hiding_Behind_Ground = Render_Layer_Ground_Depth.Occlusion,
		.Drapes                      = On_Terrain_Drapes{},
	}
	for terrain, mode in terrains {
		desc := mln_plugin.Layer_Desc {
			name  = "test",
			input = .Frame,
		}
		desc.terrain_mode = mode
		validated, err := validate_layer_desc(&desc)
		defer validated_layer_desc_destroy(&validated)
		testing.expect(t, err == nil)
		testing.expect_value(t, validated.terrain, terrain)
	}
	for flag in 0 ..< 4 {
		desc := mln_plugin.Layer_Desc {
			name  = "test",
			input = .Frame,
		}
		desc.is_volume = flag == 0
		desc.reports_content_elevation = flag == 1
		desc.reads_style_images = flag == 2
		desc.participates_in_placement = flag == 3
		validated, err := validate_layer_desc(&desc)
		defer validated_layer_desc_destroy(&validated)
		testing.expect(t, err == nil)
		testing.expect_value(t, validated.is_volume, flag == 0)
		testing.expect_value(t, validated.reports_content_elevation, flag == 1)
		testing.expect_value(t, validated.reads_style_images, flag == 2)
		testing.expect_value(t, validated.participates_in_placement, flag == 3)
	}
}

Build_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
}

build_handler_vtable: Dynamic_Layer_Handler_VTable

Make_Handler :: struct {
	calls: int,
	named: bool,
}

// A handler with one reference, which counts in `made`.
make_build_handler :: proc(name: string, made: ^Make_Handler) -> ^Dynamic_Layer_Handler {
	made.calls += 1
	made.named = name == "test"
	self := support.arc_create(Build_Handler{})
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &build_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

// A descriptor with a property of each kind of default.
validated_layer :: proc(t: ^testing.T, allocator := context.allocator) -> Validated_Layer_Desc {
	inner := mln_plugin.Property_Default(
		mln_plugin.Property_Default_Enum{variants = direction_names[:], default_index = 1},
	)
	properties := [?]mln_plugin.Property_Desc {
		{
			name = "size",
			data_driven = true,
			attribute_name = "port_a_size",
			default = mln_plugin.Property_Default_Float(2.5),
			transitions = true,
		},
		{name = "on", paint_lays_out = true, default = true},
		{name = "color", default = mln_plugin.Color{0.25, 0.5, 0.75, 1.0}},
		{name = "offset", default = [2]f32{1.0, 2.0}},
		{name = "place", default = mln_plugin.Lat_Lng{10.0, 20.0}},
		{name = "angle", default = mln_plugin.Property_Default_Rotation_Degrees(45.0)},
		{name = "names", scope = .Layout, default = "someone"},
		// Not a transition of a paint property.
		{name = "names-transition", scope = .Layout, default = true},
		{
			name = "direction",
			default = mln_plugin.Property_Default_Enum{variants = direction_names[:], default_index = 1},
		},
		{name = "directions", default = &inner},
		{
			name = "model",
			scope = .Layout,
			default = mln_plugin.Property_Default_Resource{default_url = "url", usage = {.Layout}, kind = 7},
		},
	}
	desc := mln_plugin.Layer_Desc {
		name  = "test",
		input = .Geometry_Data,
	}
	desc.tile_order = .By_Y
	desc.terrain_mode = .Drapes
	desc.is_volume = true
	desc.reports_content_elevation = true
	desc.properties = properties[:]
	validated, err := validate_layer_desc(&desc, allocator)
	testing.expect(t, err == nil)
	return validated
}

// A build that the style's layer type refuses makes no handler, and frees the
// descriptor, whichever allocator it is from.
@(test)
port__plugin__layer__validate__a_failed_build_makes_no_handler :: proc(t: ^testing.T) {
	testkit.begin(t)
	for allocator in ([]runtime.Allocator{context.allocator, support.process_allocator()}) {
		made: Make_Handler
		validated := validated_layer(t, allocator)
		// `validate_layer_desc` lets no such descriptor through.
		validated.properties[1].paint_lays_out = false
		validated.properties[0].data_driven = false
		_, err := validated_layer_desc_build(validated, make_build_handler, &made)
		testing.expect_value(
			t,
			error_message(err),
			"invalid attribute on property 'size': attributes require a data-driven paint property",
		)
		testing.expect_value(t, made.calls, 0)
	}
}

@(test)
port__plugin__layer__validate__a_build_keeps_what_was_validated :: proc(t: ^testing.T) {
	testkit.begin(t)
	for allocator in ([]runtime.Allocator{context.allocator, support.process_allocator()}) {
		made: Make_Handler
		layer_type, err := validated_layer_desc_build(validated_layer(t, allocator), make_build_handler, &made)
		if !testing.expect(t, err == nil) {
			return
		}
		defer support.arc_release(layer_type)
		testing.expect(t, made.calls == 1 && made.named)
		config := &layer_type.config
		testing.expect(t, config.volume && config.data_only && !config.picks_tiles)
		testing.expect(t, !config.reads_style_images && !config.participates_in_placement)
		testing.expect_value(t, config.tile_order, Tile_Order.By_Y)
		testing.expect_value(t, config.terrain, On_Terrain(On_Terrain_Drapes{}))

		style := layer_type.config.style
		names := [8]string{"size", "on", "color", "offset", "place", "angle", "direction", "directions"}
		for name, slot in names {
			desc := mln_style.dynamic_style_layer_type_paint_property(style, slot)
			testing.expect(t, desc != nil && desc.name == name && desc.scope == .Paint)
			testing.expect_value(t, desc.data_driven, slot == 0)
			testing.expect_value(t, desc.transitions, slot == 0)
			testing.expect_value(t, desc.paint_lays_out, slot == 1)
			attribute, ok := desc.attribute.?
			testing.expect_value(t, ok, slot == 0)
			testing.expect(t, !ok || raw_data(attribute) == raw_data(intern_str("port_a_size")))
			#partial switch v in desc.default {
			case f32:
				testing.expect(t, slot == 0 && v == 2.5)
			case bool:
				testing.expect(t, slot == 1 && v)
			case mln_style.Color:
				testing.expect(t, slot == 2 && v == mln_style.color_rgba(0.25, 0.5, 0.75, 1.0))
			case [2]f32:
				testing.expect(t, slot == 3 && v == {1.0, 2.0})
			case mln_style.Lat_Lng:
				testing.expect(t, slot == 4 && from_lat_lng(v) == {10.0, 20.0})
			case mln_style.Rotation:
				testing.expect(t, slot == 5 && v.angle == 45.0)
			case mln_style.Dynamic_Default_Enum:
				testing.expect(t, slot == 6 && v.default == 1 && slice.equal(v.variants[:], direction_names[:]))
			case ^mln_style.Dynamic_Default:
				inner, is_enum := v.(mln_style.Dynamic_Default_Enum)
				testing.expect(t, slot == 7 && is_enum && inner.default == 1)
				testing.expect(t, slice.equal(inner.variants[:], direction_names[:]))
			case:
				testing.expect(t, false)
			}
		}
	}
}

@(test)
port__plugin__layer__convert__identifiers_become_feature_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		id:       mln_style.Identifier,
		expected: Maybe(mln_plugin.Feature_Id),
	}
	cases := [?]Case {
		{mln_style.Identifier_Null{}, nil},
		{u64(7), mln_plugin.Feature_Id(u64(7))},
		{i64(-7), mln_plugin.Feature_Id(i64(-7))},
		{f64(12.0), mln_plugin.Feature_Id(u64(12))},
		{f64(-12.0), mln_plugin.Feature_Id(i64(-12))},
		{f64(0h8000_0000_0000_0000), mln_plugin.Feature_Id(u64(0))},
		{f64(1.5), mln_plugin.Feature_Id("1.5")},
		{f64(1e16), mln_plugin.Feature_Id("10000000000000000")},
		{math.nan_f64(), mln_plugin.Feature_Id("NaN")},
	}
	for c_ in cases {
		id := from_identifier(c_.id)
		testing.expect_value(t, id, c_.expected)
		if value, ok := &id.?; ok {
			mln_plugin.feature_id_destroy(value)
		}
	}
	// A string moves.
	text := strings.clone("way/1")
	id := from_identifier(text)
	value, ok := &id.?
	if testing.expect(t, ok) {
		moved, is_string := value.(string)
		testing.expect(t, is_string && raw_data(moved) == raw_data(text))
		mln_plugin.feature_id_destroy(value)
	}
}

@(test)
port__plugin__layer__convert__colors_keep_none_and_clamp_alpha :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, to_color(mln_plugin.COLOR_NONE), mln_style.COLOR_NONE)
	testing.expect_value(t, from_color(mln_style.COLOR_NONE), mln_plugin.COLOR_NONE)
	testing.expect_value(t, to_color({0.25, 2.0, 0.5, 3.0}), mln_style.color_rgba(0.25, 2.0, 0.5, 1.0))
	testing.expect_value(
		t,
		from_color(mln_style.color_rgba(0.25, 2.0, 0.5, 0.5)),
		mln_plugin.Color{0.25, 2.0, 0.5, 0.5},
	)
	// A NaN alpha stays.
	testing.expect(t, math.is_nan(to_color({0.25, 0.5, 0.5, math.nan_f32()}).a))
}

@(test)
port__plugin__layer__convert__evaluations_convert_their_repaint_and_placement :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin_evaluation := mln_plugin.Evaluation {
		passes = {.Translucent},
	}
	plugin_evaluation.repaint_after_ns = 500
	plugin_evaluation.solid_color = mln_plugin.COLOR_BLACK
	placement := mln_plugin.PLACEMENT_PARAMS_DEFAULT
	placement.overlap = .Cooperative
	placement.translate_px = {1.0, 2.0}
	plugin_evaluation.placement = placement
	evaluation := to_evaluation(plugin_evaluation, time.Tick{1_000})
	testing.expect(t, evaluation.draws && !evaluation.opaque)
	testing.expect_value(t, evaluation.repaint, Repaint(Repaint_At(time.Tick{1_500})))
	testing.expect_value(t, evaluation.solid, mln_style.color_rgba(0.0, 0.0, 0.0, 1.0))
	params, ok := evaluation.placement.?
	testing.expect(t, ok && params.overlap == .Cooperative && params.translate_px == {1.0, 2.0})

	testing.expect_value(t, to_evaluation(plugin_evaluation, nil).repaint, Repaint(Repaint_Idle{}))
	plugin_evaluation.repaint_after_ns = max(u64)
	// A deadline that never comes is still one: the map isn't idle.
	never := Repaint(Repaint_At(time.Tick{max(i64)}))
	testing.expect_value(t, to_evaluation(plugin_evaluation, time.Tick{1_000}).repaint, never)
	plugin_evaluation.repaint_after_ns = u64(max(i64))
	testing.expect_value(t, to_evaluation(plugin_evaluation, time.Tick{1_000}).repaint, never)
	plugin_evaluation.needs_repaint = true
	testing.expect_value(t, to_evaluation(plugin_evaluation, nil).repaint, Repaint(Repaint_Now{}))
}

@(test)
port__plugin__layer__convert__draw_modes_and_slots_reject_what_no_backend_takes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		to_draw_mode(mln_plugin.Draw_Mode_Lines(3.0)),
		mln_gfx.Draw_Mode{kind = .Lines, size = 3.0},
	)
	testing.expect_value(
		t,
		to_draw_mode(mln_plugin.Draw_Mode_Lines(-3.0)),
		mln_gfx.Draw_Mode{kind = .Lines, size = 1.0},
	)
	points := to_draw_mode(mln_plugin.Draw_Mode_Points(math.nan_f32()))
	testing.expect_value(t, points, mln_gfx.Draw_Mode{kind = .Points, size = 1.0})
	slot, slot_err := to_texture_slot(mln_plugin.Texture_Slot(2))
	testing.expect(t, slot_err == nil && slot == mln_gfx.Texture_Slot(2))
	_, slot_err = to_texture_slot(mln_plugin.Texture_Slot(3))
	testing.expect_value(t, error_message(slot_err), "texture slot 3 exceeds maximum (3)")
	testing.expect(t, validate_vertex_bytes(make([]u8, 12, context.temp_allocator), 3, 4) == nil)
	testing.expect_value(
		t,
		error_message(validate_vertex_bytes(nil, 3, 4)),
		"vertex bytes length 0 does not match vertex_count (3) * stride (4)",
	)
	testing.expect_value(t, error_message(validate_vertex_bytes(nil, max(int), 4)), "vertex_count * stride overflow")
}

// `convert` gives each value of `A` the value of `B` that has its name.
expect_same_names :: proc(t: ^testing.T, convert: proc(value: $A) -> $B, loc := #caller_location) {
	for value in A {
		found := convert(value)
		testing.expectf(t, fmt.tprint(value) == fmt.tprint(found), "%v becomes %v", value, found, loc = loc)
	}
}

@(test)
port__plugin__layer__convert__enums_keep_their_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_same_names(t, to_attribute_format)
	expect_same_names(t, to_translate_anchor)
	expect_same_names(t, to_alignment_type)
	expect_same_names(t, to_pitch_scale_type)
	expect_same_names(t, from_feature_type)
	expect_same_names(t, from_map_mode)
	expect_same_names(t, to_pass)
	expect_same_names(t, to_layer_blend)
	expect_same_names(t, to_texture_format)
	expect_same_names(t, from_channel_type)
	expect_same_names(t, to_channel_type)
	expect_same_names(t, proc(overlap: mln_plugin.Overlap_Mode) -> Overlap {
		return to_placement_params({overlap = overlap}).overlap
	})
	variants := [mln_plugin.Projection_Variant]mln_gfx.Projection_Variant {
		.Mercator          = .Mercator,
		.Globe             = .Globe,
		.Mercator_Standing = .Terrain,
		.Globe_Standing    = .Globe_Terrain,
	}
	for gfx_variant, variant in variants {
		testing.expect_value(t, to_projection_variant(variant), gfx_variant)
		testing.expect_value(t, from_projection_variant(gfx_variant), variant)
	}
	testing.expect_value(t, from_passes({}), mln_plugin.Render_Passes{})
	testing.expect_value(t, from_passes({.Opaque}), mln_plugin.Render_Passes{.Opaque})
	testing.expect_value(t, from_passes({.Translucent}), mln_plugin.Render_Passes{.Translucent})
	testing.expect_value(t, from_passes(PASSES_ALL), mln_plugin.RENDER_PASSES_ALL)
}

@(test)
port__plugin__layer__convert__draw_state_keeps_each_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	color_modes := [mln_plugin.Color_Mode]mln_gfx.Color_Mode {
		.Alpha_Blended    = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
		.Destination_Over = mln_gfx.COLOR_MODE_DESTINATION_OVER,
		.Unblended        = mln_gfx.COLOR_MODE_UNBLENDED,
		.Additive         = mln_gfx.COLOR_MODE_ADDITIVE,
		.Disabled         = mln_gfx.Color_Mode{},
	}
	for color_mode, mode in color_modes {
		testing.expect_value(t, to_color_mode(mode), color_mode)
	}

	testing.expect_value(
		t,
		to_cull_face_mode({enabled = true, side = .Back, winding = .Ccw}),
		mln_gfx.Cull_Face_Mode{enabled = true, side = .Back, winding = .Counter_Clockwise},
	)
	testing.expect_value(
		t,
		to_cull_face_mode({enabled = false, side = .Front, winding = .Cw}),
		mln_gfx.Cull_Face_Mode{enabled = false, side = .Front, winding = .Clockwise},
	)
	testing.expect_value(
		t,
		to_cull_face_mode({side = .Front_And_Back}).side,
		mln_gfx.Cull_Face_Side_Type.Front_And_Back,
	)

	draw_modes := [?]struct {
		mode:     mln_plugin.Draw_Mode,
		expected: mln_gfx.Draw_Mode,
	} {
		{mln_plugin.Draw_Mode_Triangles{}, mln_gfx.DRAW_MODE_TRIANGLES},
		{mln_plugin.Draw_Mode_Triangle_Strip{}, mln_gfx.DRAW_MODE_TRIANGLE_STRIP},
		{mln_plugin.Draw_Mode_Triangle_Fan{}, {kind = .Triangle_Fan, size = 0.0}},
		{mln_plugin.Draw_Mode_Line_Loop(2.0), {kind = .Line_Loop, size = 2.0}},
		{mln_plugin.Draw_Mode_Line_Loop(0.0), {kind = .Line_Loop, size = 1.0}},
		{mln_plugin.Draw_Mode_Line_Strip(3.0), {kind = .Line_Strip, size = 3.0}},
		{mln_plugin.Draw_Mode_Line_Strip(-1.0), {kind = .Line_Strip, size = 1.0}},
		{mln_plugin.Draw_Mode_Points(4.0), {kind = .Points, size = 4.0}},
	}
	for c_ in draw_modes {
		testing.expect_value(t, to_draw_mode(c_.mode), c_.expected)
	}

	depths := [?]struct {
		depth:    mln_plugin.Depth_Mode,
		expected: Depth,
	} {
		{mln_plugin.Depth_Mode_Layer{sub_layer = .L0, write = true}, Depth_Layer{sub_layer = .L0, mask = .Read_Write}},
		{mln_plugin.Depth_Mode_Layer{sub_layer = .L1, write = false}, Depth_Layer{sub_layer = .L1, mask = .Read_Only}},
		{mln_plugin.Depth_Mode_Layer{sub_layer = .L2, write = false}, Depth_Layer{sub_layer = .L2, mask = .Read_Only}},
		{mln_plugin.Depth_Mode_Off{}, Depth_Off{}},
		{mln_plugin.Depth_Mode_Volume{write = true}, Depth_Volume{mask = .Read_Write}},
		{mln_plugin.Depth_Mode_Volume{write = false}, Depth_Volume{mask = .Read_Only}},
	}
	for c_, i in depths {
		found := to_draw_options({order = -7, opaque = i % 2 == 0, depth = c_.depth, clip = i % 2 != 0})
		testing.expect_value(t, found, Draw{order = -7, opaque = i % 2 == 0, depth = c_.expected, clip = i % 2 != 0})
	}

	testing.expect_value(
		t,
		to_sampler({filter = .Nearest, wrap_u = .Repeat, wrap_v = .Clamp, max_anisotropy = 0, mipmapped = true}),
		mln_gfx.Sampler_State {
			filter = .Nearest,
			wrap_u = .Repeat,
			wrap_v = .Clamp,
			max_anisotropy = 1,
			mipmapped = true,
		},
	)
	testing.expect_value(
		t,
		to_sampler({filter = .Linear, wrap_u = .Clamp, wrap_v = .Repeat, max_anisotropy = 8, mipmapped = false}),
		mln_gfx.Sampler_State{filter = .Linear, wrap_u = .Clamp, wrap_v = .Repeat, max_anisotropy = 8},
	)

	range := mln_plugin.Draw_Range{1, 2, -3, 4, 5}
	testing.expect_value(t, to_draw_range(range), Draw_Range{1, 2, -3, 4, 5})
	testing.expect_value(t, from_draw_range(to_draw_range(range)), range)

	// Each float of the block is another number.
	ubo: mln_plugin.Projection_Ubo
	floats := slice.from_ptr((^f32)(&ubo), size_of(ubo) / size_of(f32))
	for &x, i in floats {
		x = f32(i)
	}
	gfx_ubo := to_projection_ubo(&ubo)
	testing.expect_value(t, gfx_ubo.fallback_matrix[0], 16.0)
	testing.expect_value(t, gfx_ubo.clipping_plane[3], 39.0)
	testing.expect_value(t, gfx_ubo.anchor_angles[3], 51.0)
	testing.expect_value(t, from_projection_ubo(gfx_ubo), ubo)

	placement := to_placement_params(
		{
			ignore_placement = true,
			pitch_with_map = false,
			rotate_with_map = true,
			translate_px = {3.0, 4.0},
			translate_anchor = .Viewport,
			box_scale = 2.0,
		},
	)
	testing.expect_value(
		t,
		placement,
		Dynamic_Placement_Params {
			overlap = .Never,
			ignore_placement = true,
			pitch_with_map = false,
			rotate_with_map = true,
			translate_px = {3.0, 4.0},
			translate_anchor = .Viewport,
			box_scale = 2.0,
		},
	)
	for flag in 0 ..< 5 {
		evaluation := to_evaluation(
			{
				drapes_by_bearing = flag == 0,
				drapes_by_zoom = flag == 1,
				reads_collision_shapes = flag == 2,
				blend = .Screen if flag == 3 else .Normal,
				casts_shadow = flag == 4,
			},
			nil,
		)
		testing.expect_value(t, evaluation.drapes_by_bearing, flag == 0)
		testing.expect_value(t, evaluation.drapes_by_zoom, flag == 1)
		testing.expect_value(t, evaluation.reads_collision_shapes, flag == 2)
		testing.expect_value(t, evaluation.blend, mln_style.Layer_Blend_Type.Screen if flag == 3 else .Normal)
		testing.expect_value(t, evaluation.casts_shadow, flag == 4)
		testing.expect(t, !evaluation.draws && !evaluation.opaque && !evaluation.draws_on_ground)
	}
	opaque := to_evaluation({passes = {.Opaque}}, nil)
	testing.expect(t, opaque.draws && opaque.opaque)
}

@(test)
port__plugin__layer__convert__places_keep_their_numbers :: proc(t: ^testing.T) {
	testkit.begin(t)
	canonical := mln_style.canonical_tile_id_make(4, 3, 9)
	overscaled := Overscaled_Tile_ID {
		overscaled_z = 6,
		wrap         = -2,
		canonical    = canonical,
	}
	id := from_overscaled_tile_id(overscaled)
	testing.expect_value(
		t,
		id,
		mln_plugin.Tile_Id{overscaled_z = 6, wrap = -2, canonical_z = 4, canonical_x = 3, canonical_y = 9},
	)
	back, back_err := overscaled_tile_id(id)
	testing.expect(t, back_err == nil && back == overscaled)
	unwrapped := Unwrapped_Tile_ID{-2, canonical}
	id = from_unwrapped_tile_id(unwrapped)
	testing.expect_value(
		t,
		id,
		mln_plugin.Tile_Id{overscaled_z = 4, wrap = -2, canonical_z = 4, canonical_x = 3, canonical_y = 9},
	)
	unwrapped_back, unwrapped_err := unwrapped_tile_id(id)
	testing.expect(t, unwrapped_err == nil && unwrapped_back == unwrapped)

	messages := [?]struct {
		id:      mln_plugin.Tile_Id,
		message: string,
	} {
		{{overscaled_z = 256}, "overscaled_z out of range"},
		{{wrap = 32768}, "tile wrap out of range"},
		{{canonical_z = 256}, "canonical_z out of range"},
	}
	for c_, i in messages {
		_, err := overscaled_tile_id(c_.id)
		testing.expect_value(t, error_message(err), c_.message)
		_, err = unwrapped_tile_id(c_.id)
		testing.expect_value(t, error_message(err), c_.message if i != 0 else "")
	}

	frame, ok := to_ground_frame({east = {1.0, 2.0}, north = {3.0, 4.0}}).?
	testing.expect(t, ok && frame == {east = {1.0, 2.0}, north = {3.0, 4.0}})
	// Finite as f64s, but not as f32s.
	testing.expect(t, to_ground_frame({east = {1e39, 0.0}, north = {0.0, 1.0}}) == nil)
	testing.expect(t, to_ground_frame({east = {1.0, 1e39}, north = {0.0, 1.0}}) == nil)
	testing.expect(t, to_ground_frame({east = {1.0, 0.0}, north = {-1e39, 1.0}}) == nil)
	testing.expect(t, to_ground_frame({east = {1.0, 0.0}, north = {0.0, math.nan_f64()}}) == nil)
}

@(test)
port__plugin__layer__convert__a_vertex_binding_names_the_programs_attributes :: proc(t: ^testing.T) {
	testkit.begin(t)
	items: Full_Items
	desc := full_program(&items, "port_binding_program")
	program, program_err := create_program_static(&desc)
	if !testing.expect(t, program_err == nil) {
		return
	}
	buffer := engine_vertex_buffer_create(Vertex_Buffer{count = 5})
	defer mln_plugin.vertex_buffer_destroy(buffer)
	attributes := [2]mln_plugin.Vertex_Attribute {
		{name = "shift", format = .Float2, offset = 4},
		{name = "pos", format = .Short2, offset = 0},
	}
	plugin_binding := mln_plugin.Vertex_Binding {
		buffer       = buffer,
		stride       = 12,
		first_vertex = 3,
		attributes   = attributes[:],
	}
	binding_, err := convert_vertex_binding(program, &plugin_binding)
	defer vertex_binding_destroy(&binding_)
	testing.expect(t, err == nil)
	testing.expect(t, binding_.stride == 12 && binding_.first_vertex == 3 && binding_.buffer.count == 5)
	found := vertex_binding_attributes(&binding_)
	if testing.expect_value(t, len(found), 2) {
		testing.expect_value(t, found[0], Vertex_Attribute{name = "shift", format = .Float2, offset = 4})
		testing.expect(t, raw_data(found[1].name) == raw_data(program.attributes[0].name))
	}

	attributes[1].name = "nope"
	_, err = convert_vertex_binding(program, &plugin_binding)
	testing.expect_value(t, error_message(err), "program 'port_binding_program' has no attribute named 'nope'")
	plugin_binding.stride = 0
	_, err = convert_vertex_binding(program, &plugin_binding)
	testing.expect_value(t, error_message(err), "vertex_binding.stride must not be zero")
}

// A handle of another host.
other_host_vtable := mln_plugin.Index_Buffer_VTable{}

@(test)
port__plugin__layer__convert__handles_give_back_only_what_the_engine_wrapped :: proc(t: ^testing.T) {
	testkit.begin(t)
	indexes := engine_index_buffer_create(Index_Buffer{})
	defer mln_plugin.index_buffer_destroy(indexes)
	buffer, err := downcast_index_buffer(indexes)
	testing.expect(t, err == nil && buffer != nil)

	stranger := mln_plugin.Index_Buffer {
		vtable = &other_host_vtable,
	}
	other := &stranger
	_, err = downcast_index_buffer(other)
	testing.expect_value(t, error_message(err), "index buffer was not created by the mln_engine host")

	texture := engine_texture_create(Texture{})
	clone := mln_plugin.texture_clone(texture)
	mln_plugin.texture_destroy(texture)
	inner, texture_err := downcast_texture(clone)
	testing.expect(t, texture_err == nil && inner != nil)
	mln_plugin.texture_destroy(clone)

	vertices := engine_vertex_buffer_create(Vertex_Buffer{count = 7})
	defer mln_plugin.vertex_buffer_destroy(vertices)
	vertex_buffer, vertex_err := downcast_vertex_buffer(vertices)
	testing.expect(t, vertex_err == nil && vertex_buffer.count == 7)

	target := engine_target_create(Target{})
	defer mln_plugin.target_destroy(target)
	inner_target, target_err := downcast_target(target)
	testing.expect(t, target_err == nil && inner_target != nil)
	target_texture_ := mln_plugin.target_texture(target)
	testing.expect(t, target_texture_ != nil)
	_, texture_err = downcast_texture(target_texture_)
	testing.expect(t, texture_err == nil)
	mln_plugin.texture_destroy(target_texture_)

	paint := engine_paint_attributes_create(Paint_Attributes{})
	defer mln_plugin.paint_attributes_destroy(paint)
	inner_paint, paint_err := downcast_paint_attributes(paint)
	testing.expect(t, paint_err == nil && inner_paint != nil)

	mesh := engine_mesh_create(Objects_Mesh{})
	defer mln_plugin.mesh_destroy(mesh)
	inner_mesh, mesh_err := downcast_mesh(mesh)
	testing.expect(t, mesh_err == nil && inner_mesh != nil)
	testing.expect_value(t, mln_plugin.mesh_seq(mesh), objects_mesh_seq(inner_mesh))

	heights := engine_ground_heights_create(Ground_Heights{})
	defer mln_plugin.ground_heights_destroy(heights)
	inner_heights, heights_err := downcast_ground_heights(heights)
	testing.expect(t, heights_err == nil && inner_heights != nil)
}

variant_names := [2]string{"up", "down"}

// The evaluated values of a layer with one paint property of each type, then
// a float map and an enum map. `make_layer` gives a block of its own; end it
// with `end_layer`.
make_layer :: proc(t: ^testing.T) -> ^Dynamic_Evaluated_Layer {
	add :: proc(
		properties: ^[dynamic]mln_style.Dynamic_Property_Desc,
		name: string,
		default: mln_style.Dynamic_Default,
	) {
		append(
			properties,
			mln_style.Dynamic_Property_Desc{name = strings.clone(name), scope = .Paint, default = default},
		)
	}
	enum_default :: proc() -> mln_style.Dynamic_Default {
		variants := make([dynamic]string)
		for variant in variant_names {
			append(&variants, strings.clone(variant))
		}
		return mln_style.Dynamic_Default_Enum{variants = variants, default = 1}
	}
	properties := make([dynamic]mln_style.Dynamic_Property_Desc)
	add(&properties, "float", f32(2.5))
	add(&properties, "bool", true)
	add(&properties, "color", mln_style.color_rgba(0.25, 0.5, 0.75, 0.5))
	add(&properties, "vec2", [2]f32{1.0, 2.0})
	add(&properties, "lat-lng", mln_style.lat_lng_saturating(10.0, 200.0, .Unwrapped))
	add(&properties, "rotation", mln_style.rotation_make(90.0))
	add(&properties, "text", strings.clone("someone"))
	add(&properties, "enum", enum_default())
	add(&properties, "floats", new_clone(mln_style.Dynamic_Default(f32(0.0))))
	add(&properties, "enums", new_clone(enum_default()))
	add(&properties, "faded-float", f32(0.0))
	add(&properties, "faded-color", mln_style.color_rgba(0.0, 0.0, 0.0, 1.0))
	add(&properties, "bools", new_clone(mln_style.Dynamic_Default(false)))
	add(&properties, "colors", new_clone(mln_style.Dynamic_Default(mln_style.color_rgba(0.0, 0.0, 0.0, 1.0))))
	add(&properties, "vecs", new_clone(mln_style.Dynamic_Default([2]f32{})))
	add(
		&properties,
		"places",
		new_clone(mln_style.Dynamic_Default(mln_style.lat_lng_saturating(0.0, 0.0, .Unwrapped))),
	)
	add(&properties, "rotations", new_clone(mln_style.Dynamic_Default(mln_style.rotation_make(0.0))))
	add(&properties, "texts", new_clone(mln_style.Dynamic_Default(strings.clone(""))))
	add(&properties, "each-float", f32(0.0))
	add(&properties, "each-floats", new_clone(mln_style.Dynamic_Default(f32(0.0))))
	style_type, err := mln_style.dynamic_style_layer_type_create(
		{info = {name = "test", source = .None, from_json = true}, properties = properties},
	)
	testing.expect(t, err == nil)
	paint := mln_style.dynamic_style_layer_type_default_evaluated_paint(style_type)

	floats := mln_style.evaluated_map_default(f32)
	mln_style.sorted_map_insert(&floats.entries, strings.clone("b"), mln_style.Evaluated(f32)(f32(4.0)))
	mln_style.sorted_map_insert(&floats.entries, strings.clone("a"), mln_style.Evaluated(f32)(f32(3.0)))
	set_map(&paint.values[8], mln_style.Dynamic_Map_Value_Float(.Possibly_Evaluated){floats})
	enums := mln_style.evaluated_map_default(string)
	mln_style.sorted_map_insert(&enums.entries, strings.clone("a"), mln_style.Evaluated(string)(strings.clone("up")))
	mln_style.sorted_map_insert(&enums.entries, strings.clone("b"), mln_style.Evaluated(string)(strings.clone("left")))
	set_map(&paint.values[9], mln_style.Dynamic_Map_Value_Enum(.Possibly_Evaluated){enums})

	paint.values[10] = mln_style.Dynamic_Value_Float(.Possibly_Evaluated){mln_style.Faded(f32){1.0, 3.0}}
	black, white := mln_style.color_rgba(0.0, 0.0, 0.0, 1.0), mln_style.color_rgba(1.0, 1.0, 1.0, 1.0)
	paint.values[11] = mln_style.Dynamic_Value_Color(.Possibly_Evaluated) {
		mln_style.Faded(mln_style.Color){black, white},
	}
	// The map of the value `a` and one that fades.
	map_of :: proc(value: $T) -> mln_style.Evaluated_Map(T) {
		values := mln_style.evaluated_map_default(T)
		mln_style.sorted_map_insert(&values.entries, strings.clone("a"), mln_style.Evaluated(T)(value))
		when T != string {
			faded := mln_style.Evaluated(T)(mln_style.Faded(T){value, value})
			mln_style.sorted_map_insert(&values.entries, strings.clone("faded"), faded)
		}
		return values
	}
	set_map(&paint.values[12], mln_style.Dynamic_Map_Value_Bool(.Possibly_Evaluated){map_of(true)})
	colors := map_of(mln_style.color_rgba(0.25, 0.5, 0.75, 0.5))
	none := mln_style.Evaluated(mln_style.Color)(mln_style.COLOR_NONE)
	mln_style.sorted_map_insert(&colors.entries, strings.clone("none"), none)
	set_map(&paint.values[13], mln_style.Dynamic_Map_Value_Color(.Possibly_Evaluated){colors})
	set_map(&paint.values[14], mln_style.Dynamic_Map_Value_Vec2(.Possibly_Evaluated){map_of([2]f32{1.0, 2.0})})
	place := mln_style.lat_lng_saturating(10.0, 200.0, .Unwrapped)
	set_map(&paint.values[15], mln_style.Dynamic_Map_Value_Lat_Lng(.Possibly_Evaluated){map_of(place)})
	set_map(
		&paint.values[16],
		mln_style.Dynamic_Map_Value_Rotation(.Possibly_Evaluated){map_of(mln_style.rotation_make(90.0))},
	)
	paint.values[18] = mln_style.Dynamic_Value_Float(.Possibly_Evaluated){per_feature_float(5.0)}
	each := mln_style.evaluated_map_default(f32)
	mln_style.sorted_map_insert(&each.entries, strings.clone("a"), per_feature_float(5.0))
	set_map(&paint.values[19], mln_style.Dynamic_Map_Value_Float(.Possibly_Evaluated){each})
	set_map(
		&paint.values[17],
		mln_style.Dynamic_Map_Value_String(.Possibly_Evaluated){map_of(strings.clone("someone"))},
	)

	// Without a layer type, which no reader here reads.
	return support.arc_create(
		Dynamic_Evaluated_Layer {
			style = mln_style.dynamic_layer_style_create(style_type, strings.clone("layer-1"), strings.clone("")),
			paint = paint,
		},
		proc(layer: ^Dynamic_Evaluated_Layer) {
			support.arc_release(layer.style)
			mln_style.dynamic_evaluated_paint_destroy(&layer.paint)
		},
	)
}

// A float that each feature gives, with `default` where one gives none.
per_feature_float :: proc(default: f32) -> mln_style.Evaluated(f32) {
	json, _ := serde_json.from_str(`["get", "v"]`)
	defer serde_json.value_destroy(&json)
	ctx := mln_style.parsing_context_make(mln_style.functions_with_builtins())
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(&json)
	expr, ok := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	fmt.assertf(ok, "%s", mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator))
	return mln_style.Evaluated_Per_Feature(f32) {
		expression = mln_style.property_expression_make(f32, expr),
		default = default,
	}
}

set_map :: proc(value: ^mln_style.Dynamic_Evaluated, entries: mln_style.Dynamic_Map_Value(.Possibly_Evaluated)) {
	mln_style.dynamic_value_destroy(value)
	value^ = mln_style.Dynamic_Value_Map(.Possibly_Evaluated){entries}
}

@(test)
port__plugin__layer__convert__evaluated_layers_read_each_paint_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := make_layer(t)
	defer support.arc_release(layer)
	wrapper := engine_ref_evaluated_layer_make(layer)
	evaluated := &wrapper.evaluated_layer_backend

	testing.expect_value(t, mln_plugin.evaluated_layer_id(evaluated), "layer-1")
	testing.expect(t, mln_plugin.evaluated_layer_paint_is_constant(evaluated, 0))
	testing.expect(t, !mln_plugin.evaluated_layer_paint_is_constant(evaluated, 99))
	number, number_err := eval_paint_f32(layer, 0)
	testing.expect(t, number_err == nil && number == 2.5)
	_, number_err = eval_paint_f32(layer, 1)
	testing.expect_value(t, error_message(number_err), "paint slot 1 is not a float property")
	number, number_err = eval_paint_f32_constant_or(layer, 0, 9.0)
	testing.expect(t, number_err == nil && number == 2.5)
	_, number_err = eval_paint_f32_constant_or(layer, 99, 9.0)
	testing.expect_value(t, error_message(number_err), "paint slot 99 out of range")
	flag, flag_err := eval_paint_bool(layer, 1)
	testing.expect(t, flag_err == nil && flag)
	color, color_err := eval_paint_color(layer, 2)
	testing.expect(t, color_err == nil && color == {0.25, 0.5, 0.75, 0.5})
	color, color_err = eval_paint_color_constant_or(layer, 2, mln_plugin.COLOR_BLACK)
	testing.expect(t, color_err == nil && color == {0.25, 0.5, 0.75, 0.5})
	vec, vec_err := eval_paint_vec2(layer, 3)
	testing.expect(t, vec_err == nil && vec == {1.0, 2.0})
	place, place_err := eval_paint_lat_lng(layer, 4)
	testing.expect(t, place_err == nil && place == {10.0, 200.0})
	degrees, degrees_err := eval_paint_rotation_degrees(layer, 5)
	testing.expect(t, degrees_err == nil && degrees == 90.0)
	text, text_err := eval_paint_str(layer, 6)
	testing.expect(t, text_err == nil && text == "someone")
	text, text_err = eval_paint_str(layer, 7)
	testing.expect(t, text_err == nil && text == "down")
	index, index_err := eval_paint_enum(layer, 7)
	testing.expect(t, index_err == nil && index == 1)
	_, index_err = eval_paint_enum(layer, 6)
	testing.expect_value(t, error_message(index_err), "paint slot 6 is not an enum property")

	// A value that fades is the same for every feature, but no constant one.
	testing.expect(t, eval_paint_is_constant(layer, 10))
	number, number_err = eval_paint_f32(layer, 10)
	testing.expect(t, number_err == nil && number == 3.0)
	number, number_err = eval_paint_f32_constant_or(layer, 10, 9.0)
	testing.expect(t, number_err == nil && number == 9.0)
	_, number_err = eval_paint_f32_constant_or(layer, 11, 9.0)
	testing.expect_value(t, error_message(number_err), "paint slot 11 is not a float property")
	color, color_err = eval_paint_color(layer, 11)
	testing.expect(t, color_err == nil && color == {1.0, 1.0, 1.0, 1.0})
	color, color_err = eval_paint_color_constant_or(layer, 11, {0.5, 0.25, 0.75, 2.0})
	testing.expect(t, color_err == nil && color == {0.5, 0.25, 0.75, 1.0})
	color, color_err = eval_paint_color_constant_or(layer, 11, mln_plugin.COLOR_NONE)
	testing.expect(t, color_err == nil && color == mln_plugin.COLOR_NONE)
	_, color_err = eval_paint_color_constant_or(layer, 10, mln_plugin.COLOR_BLACK)
	testing.expect_value(t, error_message(color_err), "paint slot 10 is not a color property")
	_, color_err = eval_paint_color_constant_or(layer, 99, mln_plugin.COLOR_BLACK)
	testing.expect_value(t, error_message(color_err), "paint slot 99 out of range")

	// One that differs by feature is neither, and reads as its default.
	testing.expect(t, !eval_paint_is_constant(layer, 18))
	number, number_err = eval_paint_f32(layer, 18)
	testing.expect(t, number_err == nil && number == 5.0)
	number, number_err = eval_paint_f32_constant_or(layer, 18, 9.0)
	testing.expect(t, number_err == nil && number == 9.0)

	// Each reader names the type it wants.
	_, flag_err = eval_paint_bool(layer, 0)
	testing.expect_value(t, error_message(flag_err), "paint slot 0 is not a bool property")
	_, color_err = eval_paint_color(layer, 0)
	testing.expect_value(t, error_message(color_err), "paint slot 0 is not a color property")
	_, vec_err = eval_paint_vec2(layer, 0)
	testing.expect_value(t, error_message(vec_err), "paint slot 0 is not a vec2 property")
	_, place_err = eval_paint_lat_lng(layer, 0)
	testing.expect_value(t, error_message(place_err), "paint slot 0 is not a lat_lng property")
	_, degrees_err = eval_paint_rotation_degrees(layer, 0)
	testing.expect_value(t, error_message(degrees_err), "paint slot 0 is not a rotation property")
	_, text_err = eval_paint_str(layer, 0)
	testing.expect_value(t, error_message(text_err), "paint slot 0 is not a string/enum property")
	_, index_err = eval_paint_enum(layer, 99)
	testing.expect_value(t, error_message(index_err), "paint slot 99 out of range")
}

@(test)
port__plugin__layer__convert__evaluated_layers_read_each_map_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := make_layer(t)
	defer support.arc_release(layer)
	keys, keys_err := eval_paint_map_keys(layer, 8)
	defer {
		for key in keys {
			delete(key)
		}
		delete(keys)
	}
	testing.expect(t, keys_err == nil && len(keys) == 2 && keys[0] == "a" && keys[1] == "b")
	_, map_err := eval_paint_map_keys(layer, 0)
	testing.expect_value(t, error_message(map_err), "paint slot 0 is not a map property")
	testing.expect(t, eval_paint_map_is_constant(layer, 8, "a"))
	testing.expect(t, eval_paint_map_is_constant(layer, 99, "a"))
	number, number_err := eval_paint_map_f32(layer, 8, "b")
	testing.expect_value(t, number, 4.0)
	number, number_err = eval_paint_map_f32(layer, 8, "c")
	testing.expect(t, number_err == nil && number == nil)
	_, number_err = eval_paint_map_f32(layer, 9, "a")
	testing.expect_value(t, error_message(number_err), "paint slot 9 is not a float map property")
	_, bool_err := eval_paint_map_bool(layer, 8, "a")
	testing.expect_value(t, error_message(bool_err), "paint slot 8 is not a bool map property")
	_, color_err := eval_paint_map_color(layer, 8, "a")
	testing.expect_value(t, error_message(color_err), "paint slot 8 is not a color map property")
	_, vec_err := eval_paint_map_vec2(layer, 8, "a")
	testing.expect_value(t, error_message(vec_err), "paint slot 8 is not a vec2 map property")
	_, place_err := eval_paint_map_lat_lng(layer, 8, "a")
	testing.expect_value(t, error_message(place_err), "paint slot 8 is not a lat_lng map property")
	_, degrees_err := eval_paint_map_rotation_degrees(layer, 8, "a")
	testing.expect_value(t, error_message(degrees_err), "paint slot 8 is not a rotation map property")
	text, text_err := eval_paint_map_string(layer, 9, "a")
	testing.expect_value(t, text, "up")
	testing.expect(t, text_err == nil)
	delete(text.? or_else "")
	_, text_err = eval_paint_map_string(layer, 8, "a")
	testing.expect_value(t, error_message(text_err), "paint slot 8 is not a string/enum map property")
	// A variant the enum doesn't have is the default's.
	for key, i in ([]string{"a", "b"}) {
		index, index_err := eval_paint_map_enum(layer, 9, key)
		testing.expect(t, index_err == nil)
		testing.expect_value(t, index, u32(i))
	}
	none, none_err := eval_paint_map_enum(layer, 9, "c")
	testing.expect(t, none_err == nil && none == nil)
	_, none_err = eval_paint_map_enum(layer, 8, "a")
	testing.expect_value(t, error_message(none_err), "paint slot 8 is not an enum map property")
	_, none_err = eval_paint_map_enum(layer, 7, "a")
	testing.expect_value(t, error_message(none_err), "paint slot 7 is not an enum map property")
	_, none_err = eval_paint_map_enum(layer, 99, "a")
	testing.expect_value(t, error_message(none_err), "paint slot 99 out of range")
	_, number_err = eval_paint_map_f32(layer, 0, "a")
	testing.expect_value(t, error_message(number_err), "paint slot 0 is not a map property")

	flag: Maybe(bool)
	flag, bool_err = eval_paint_map_bool(layer, 12, "a")
	testing.expect(t, bool_err == nil && flag == true)
	color: Maybe(mln_plugin.Color)
	color, color_err = eval_paint_map_color(layer, 13, "a")
	testing.expect(t, color_err == nil && color == mln_plugin.Color{0.25, 0.5, 0.75, 0.5})
	color, color_err = eval_paint_map_color(layer, 13, "none")
	testing.expect(t, color_err == nil && color == nil)
	vec: Maybe([2]f32)
	vec, vec_err = eval_paint_map_vec2(layer, 14, "a")
	testing.expect(t, vec_err == nil && vec == [2]f32{1.0, 2.0})
	place: Maybe(mln_plugin.Lat_Lng)
	place, place_err = eval_paint_map_lat_lng(layer, 15, "a")
	testing.expect(t, place_err == nil && place == mln_plugin.Lat_Lng{10.0, 200.0})
	degrees: Maybe(f32)
	degrees, degrees_err = eval_paint_map_rotation_degrees(layer, 16, "a")
	testing.expect(t, degrees_err == nil && degrees == 90.0)
	text, text_err = eval_paint_map_string(layer, 17, "a")
	testing.expect_value(t, text, "someone")
	delete(text.? or_else "")
	// An entry that fades has no constant value.
	testing.expect(t, eval_paint_map_is_constant(layer, 13, "faded"))
	testing.expect(t, !eval_paint_map_is_constant(layer, 19, "a"))
	testing.expect(t, eval_paint_map_is_constant(layer, 19, "b"))
	number, number_err = eval_paint_map_f32(layer, 19, "a")
	testing.expect(t, number_err == nil && number == nil)
	flag, bool_err = eval_paint_map_bool(layer, 12, "faded")
	testing.expect(t, bool_err == nil && flag == nil)
	color, color_err = eval_paint_map_color(layer, 13, "faded")
	testing.expect(t, color_err == nil && color == nil)
	vec, vec_err = eval_paint_map_vec2(layer, 14, "faded")
	testing.expect(t, vec_err == nil && vec == nil)
	place, place_err = eval_paint_map_lat_lng(layer, 15, "faded")
	testing.expect(t, place_err == nil && place == nil)
	degrees, degrees_err = eval_paint_map_rotation_degrees(layer, 16, "faded")
	testing.expect(t, degrees_err == nil && degrees == nil)
}

@(test)
port__plugin__layer__convert__only_the_owned_evaluated_layer_downcasts :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := make_layer(t)
	defer support.arc_release(layer)
	borrowed := engine_ref_evaluated_layer_make(layer)
	testing.expect(t, mln_plugin.evaluated_layer_as_any(&borrowed.evaluated_layer_backend) == nil)
	owned := engine_arc_evaluated_layer_make(support.arc_clone(layer))
	any_ := mln_plugin.evaluated_layer_as_any(&owned.evaluated_layer_backend)
	wrapper, ok := &any_.(Engine_Arc_Evaluated_Layer)
	testing.expect(t, ok && wrapper.inner == layer)
	testing.expect(t, owned.evaluated_layer_backend->member_any("x") == nil)
	// A member as `members_set`, private to mln_style, adds it.
	members := &mln_style.erased_layer_style_base(&layer.style.erased_layer_style).members
	Entry :: intrinsics.type_elem_type(intrinsics.type_field_type(mln_style.Members, "entries"))
	if members.entries == nil {
		members.entries = make([dynamic]Entry)
	}
	parsed := support.arc_erased_create(support.erased_make(i32(4), nil))
	append(&members.entries, Entry{name = strings.clone("x"), json = f64(4.0), parsed = parsed})
	any_ = owned.evaluated_layer_backend->member_any("x")
	number, is_number := &any_.(i32)
	testing.expect(t, is_number && number^ == 4)
	testing.expect_value(t, support.arc_strong_count(layer), 2)
	engine_evaluated_layer_destroy(&owned)
	engine_evaluated_layer_destroy(&owned)
	engine_evaluated_layer_destroy(&borrowed)
	testing.expect_value(t, support.arc_strong_count(layer), 1)
}
