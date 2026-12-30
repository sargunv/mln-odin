#+test
#+private file
package mln_gfx

import "base:runtime"
import "core:testing"
import "mln:support/testkit"

// The infos that a test's `Lookup` finds; nil for a kind it has none of.
Infos :: struct {
	buffers:  ^Slot_Map(Buffer_Id, Buffer_Info),
	textures: ^Slot_Map(Texture_Id, Texture_Info),
	samplers: ^Slot_Map(Sampler_Id, Sampler_Info),
}

// The info of `id`; false where `infos` is nil or has none.
copied :: proc(id: $K, infos: ^Slot_Map(K, $V)) -> (info: V, ok: bool) {
	if infos == nil {
		return {}, false
	}
	found := slot_map_get(infos, id)
	if found == nil {
		return {}, false
	}
	return found^, true
}

copied_buffer :: proc(id: Buffer_Id, buffers: ^Slot_Map(Buffer_Id, Buffer_Info)) -> (info: Buffer_Info, ok: bool) {
	return copied(id, buffers)
}

copied_texture :: proc(
	id: Texture_Id,
	textures: ^Slot_Map(Texture_Id, Texture_Info),
) -> (
	info: Texture_Info,
	ok: bool,
) {
	return copied(id, textures)
}

// `infos` is borrowed: valid while the result is used.
lookup :: proc(infos: ^Infos) -> Lookup {
	return {buffer = proc(id: Buffer_Id, data: rawptr) -> (info: Buffer_Info, ok: bool) {
			return copied(id, (^Infos)(data).buffers)
		}, texture = proc(id: Texture_Id, data: rawptr) -> (info: Texture_Info, ok: bool) {
			return copied(id, (^Infos)(data).textures)
		}, sampler = proc(id: Sampler_Id, data: rawptr) -> (info: Sampler_Info, ok: bool) {
			return copied(id, (^Infos)(data).samplers)
		}, data = infos}
}

is_invalid :: proc(err: Gpu_Error) -> bool {
	_, ok := err.(Gpu_Error_Invalid)
	return ok
}

is_unknown_id :: proc(err: Gpu_Error, kind: string) -> bool {
	unknown, ok := err.(Gpu_Error_Unknown_Id)
	return ok && string(unknown) == kind
}

// A shader id of a map that is gone.
some_shader :: proc() -> Shader_Id {
	shaders := slot_map_make(Shader_Id, struct {}, nil)
	defer slot_map_destroy(&shaders)
	return slot_map_insert(&shaders, {})
}

// `check_bindings` of `entries` over `buffers`.
check_buffers :: proc(
	buffers: ^Slot_Map(Buffer_Id, Buffer_Info),
	shader: Shader_Id,
	entries: []Bind_Group_Entry,
	reads: []Shader_Binding,
	vertex_buffers := false,
) -> (
	u32,
	Gpu_Error,
) {
	resources := lookup(&{buffers = buffers})
	return check_bindings(
		&Bindings_Desc{label = "test", shader = shader, entries = entries},
		reads,
		256,
		vertex_buffers,
		&resources,
	)
}

entry :: proc(buffer: Buffer_Id, offset: u64, size: u64) -> Bind_Group_Entry {
	return Bind_Group_Entry_Buffer{id = Buffer_Binding(VERTEX_DRAW_ID), buffer = buffer, offset = offset, size = size}
}

expect_elements :: proc(
	t: ^testing.T,
	elements: u32,
	err: Gpu_Error,
	want: u32,
	message := "",
	loc := #caller_location,
) {
	testing.expectf(t, err == nil && elements == want, "%v, %v != %v %s", elements, err, want, message, loc = loc)
}

@(test)
gpu__validation__tests__bindings_bind_uniform_ranges_inside_their_buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffers := slot_map_make(Buffer_Id, Buffer_Info, nil)
	defer slot_map_destroy(&buffers)
	uniform := slot_map_insert(&buffers, Buffer_Info{usage = .Uniform, size = 512})
	storage := slot_map_insert(&buffers, Buffer_Info{usage = .Storage, size = 512})
	vertex := slot_map_insert(&buffers, Buffer_Info{usage = .Vertex, size = 512})
	shader := some_shader()
	elements, err := check_buffers(&buffers, shader, {entry(uniform, 256, 256)}, nil)
	expect_elements(t, elements, err, max(u32))
	_, err = check_buffers(&buffers, shader, {entry(uniform, 256, 257)}, nil)
	testing.expect(t, is_invalid(err), "past")
	_, err = check_buffers(&buffers, shader, {entry(uniform, 256, 0)}, nil)
	testing.expect(t, is_invalid(err), "empty")
	_, err = check_buffers(&buffers, shader, {entry(uniform, 16, 16)}, nil)
	testing.expect(t, is_invalid(err), "unaligned")
	_, overflow := check_buffers(&buffers, shader, {entry(uniform, max(u64) - 255, 512)}, nil)
	testing.expect(t, is_invalid(overflow), "overflows")
	_, err = check_buffers(&buffers, shader, {entry(vertex, 0, 16)}, nil)
	testing.expect(t, is_invalid(err), "vertex")
	// A backend that binds vertex buffers: their elements bound no
	// global index.
	words := []Shader_Binding{Shader_Binding_Buffer{id = Buffer_Binding(VERTEX_DRAW_ID), min_size = 4}}
	elements, err = check_buffers(&buffers, shader, {entry(vertex, 0, 16)}, words, vertex_buffers = true)
	expect_elements(t, elements, err, max(u32))
	_, err = check_buffers(&buffers, shader, {entry(vertex, 16, 16)}, words, vertex_buffers = true)
	testing.expect(t, is_invalid(err))
	twice := []Bind_Group_Entry{entry(uniform, 0, 16), entry(uniform, 256, 16)}
	_, err = check_buffers(&buffers, shader, twice, nil)
	testing.expect(t, is_invalid(err), "one id twice")

	reads := []Shader_Binding{Shader_Binding_Buffer{id = Buffer_Binding(VERTEX_DRAW_ID), min_size = 64}}
	_, err = check_buffers(&buffers, shader, nil, reads)
	testing.expect(t, is_invalid(err), "unbound")
	_, err = check_buffers(&buffers, shader, {entry(uniform, 0, 32)}, reads)
	testing.expect(t, is_invalid(err), "short")
	elements, err = check_buffers(&buffers, shader, {entry(storage, 0, 512)}, reads)
	expect_elements(t, elements, err, 8, "elements")
	slot_map_remove(&buffers, uniform)
	_, err = check_buffers(&buffers, shader, {entry(uniform, 0, 16)}, nil)
	testing.expect(t, is_unknown_id(err, "buffer"))
}

layout :: proc(step: Vertex_Step) -> Vertex_Buffer_Layout {
	attributes := make([dynamic]Vertex_Attribute)
	append(&attributes, Vertex_Attribute{location = 0, format = .Short2, offset = 4})
	return Vertex_Buffer_Layout{stride = 8, step = step, attributes = attributes}
}

// `check_geometry` of one vertex buffer slot of `layout` (none for nil) over
// `buffers`.
check_geometry_of :: proc(
	buffers: ^Slot_Map(Buffer_Id, Buffer_Info),
	shader: Shader_Id,
	layout: ^Vertex_Buffer_Layout,
	buffer: Buffer_Id,
	offset: u64,
	index_buffer: Buffer_Id,
) -> (
	Geometry_Ranges,
	Gpu_Error,
) {
	binding: [1]Vertex_Buffer_Binding
	vertex_buffers: []Vertex_Buffer_Binding
	if layout != nil {
		binding[0] = Vertex_Buffer_Binding {
			layout = layout,
			slice = Buffer_Slice{buffer = buffer, offset = offset},
		}
		vertex_buffers = binding[:]
	}
	desc := Geometry_Desc {
		shader         = shader,
		vertex_buffers = vertex_buffers,
		index_buffer   = index_buffer,
	}
	return check_geometry(&desc, copied_buffer, buffers)
}

@(test)
gpu__validation__tests__geometry_holds_its_instances :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffers := slot_map_make(Buffer_Id, Buffer_Info, nil)
	defer slot_map_destroy(&buffers)
	vertices := slot_map_insert(&buffers, Buffer_Info{usage = .Vertex, size = 16})
	indices := slot_map_insert(&buffers, Buffer_Info{usage = .Index, size = 12})
	shader := some_shader()
	per_vertex, per_instance := layout(.Vertex), layout(.Instance)
	defer vertex_buffer_layout_destroy(&per_vertex)
	defer vertex_buffer_layout_destroy(&per_instance)
	ranges, err := check_geometry_of(&buffers, shader, &per_instance, vertices, 0, indices)
	testing.expect(t, err == nil)
	testing.expect_value(t, ranges, Geometry_Ranges{indices = 6, instances = 2})
	ranges, err = check_geometry_of(&buffers, shader, &per_instance, vertices, 8, indices)
	testing.expect(t, err == nil)
	testing.expect_value(t, ranges.instances, 1)
	ranges, err = check_geometry_of(&buffers, shader, &per_vertex, vertices, 0, indices)
	testing.expect(t, err == nil)
	testing.expect_value(t, ranges.instances, max(u32))
	_, err = check_geometry_of(&buffers, shader, &per_vertex, vertices, 16, indices)
	testing.expect(t, err != nil, "from the end")
	_, err = check_geometry_of(&buffers, shader, &per_vertex, indices, 0, indices)
	testing.expect(t, err != nil, "indices as vertices")
	_, err = check_geometry_of(&buffers, shader, nil, vertices, 0, vertices)
	testing.expect(t, err != nil, "vertices as indices")
}

@(test)
gpu__validation__tests__draws_stay_inside_what_they_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	shader := some_shader()
	targets := Target_Formats {
		color         = .Rgba8_Unorm,
		depth_stencil = nil,
		sample_count  = 1,
	}
	pipeline := Pipeline_Tags {
		shader  = shader,
		layout  = 0,
		targets = targets,
	}
	bindings := Bindings_Tags {
		shader   = shader,
		elements = 2,
	}
	geometry := Geometry_Tags {
		layout = 0,
		ranges = Geometry_Ranges{indices = 6, instances = max(u32)},
	}
	draw := Draw {
		pipeline = Pipeline_Id{},
		bindings = Bindings_Id{},
		geometry = Geometry_Id{},
		first_index = 0,
		index_count = 6,
		base_vertex = 0,
		first_instance = 0,
		instance_count = 1,
		global_index = 1,
		dynamic_ = Dynamic_State {
			depth_range = Depth_Range{0.0, 1.0},
			scissor = Scissor{x = 0, y = 0, width = 1, height = 1},
			stencil_reference = 0,
			blend_constant = {0.0, 0.0, 0.0, 1.0},
			line_width = 1.0,
		},
	}
	check :: proc(
		draw: Draw,
		geometry: Geometry_Tags,
		targets: Target_Formats,
		pipeline: ^Pipeline_Tags,
		bindings: ^Bindings_Tags,
	) -> Gpu_Error {
		draw, geometry := draw, geometry
		return check_draw(&draw, targets, pipeline, bindings, &geometry)
	}
	testing.expect(t, check(draw, geometry, targets, &pipeline, &bindings) == nil)
	past_indices := draw
	past_indices.first_index = 1
	testing.expect(t, check(past_indices, geometry, targets, &pipeline, &bindings) != nil, "past the indices")
	past_elements := draw
	past_elements.global_index = 2
	testing.expect(t, check(past_elements, geometry, targets, &pipeline, &bindings) != nil, "past the elements")
	other_layout := geometry
	other_layout.layout = 1
	testing.expect(t, check(draw, other_layout, targets, &pipeline, &bindings) != nil, "another layout")
	srgb := targets
	srgb.color = .Rgba8_Unorm_Srgb
	testing.expect(t, check_draw(&draw, srgb, &pipeline, &bindings, &geometry) != nil, "other targets")
	testing.expect(t, check_draw(&draw, nil, &pipeline, &bindings, &geometry) != nil, "unknown targets")
}

@(test)
gpu__validation__tests__passes_draw_into_render_targets_of_one_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	textures := slot_map_make(Texture_Id, Texture_Info, nil)
	defer slot_map_destroy(&textures)
	usage := Texture_Usage {
		render_target = true,
	}
	size := Size {
		width  = 4,
		height = 4,
	}
	color := slot_map_insert(
		&textures,
		Texture_Info{format = .Rgba8_Unorm, size = size, usage = usage, sample_count = 1},
	)
	small := slot_map_insert(
		&textures,
		Texture_Info{format = .Depth32_Float, size = Size{width = 2, height = 2}, usage = usage, sample_count = 1},
	)

	msaa_color := slot_map_insert(
		&textures,
		Texture_Info{format = .Rgba8_Unorm, size = size, usage = usage, sample_count = 4},
	)
	msaa_depth := slot_map_insert(
		&textures,
		Texture_Info{format = .Depth32_Float, size = size, usage = usage, sample_count = 4},
	)
	single_depth := slot_map_insert(
		&textures,
		Texture_Info{format = .Depth32_Float, size = size, usage = usage, sample_count = 1},
	)

	pass :: proc(color: Maybe(Color_Attachment), depth_stencil: Maybe(Depth_Stencil_Attachment)) -> Pass_Desc {
		return Pass_Desc{label = "test", color = color, depth_stencil = depth_stencil}
	}
	attachment :: proc(texture: Texture_Id) -> Color_Attachment {
		return Color_Attachment{texture = texture, load = Load_Op_Load{}}
	}
	depth := depth_stencil_attachment_loaded
	desc := pass(attachment(color), nil)
	target, err := check_pass(&desc, copied_texture, &textures)
	testing.expect(t, err == nil)
	testing.expect_value(
		t,
		target.targets,
		Maybe(Target_Formats)(Target_Formats{color = .Rgba8_Unorm, depth_stencil = nil, sample_count = 1}),
	)
	desc = pass(nil, nil)
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, err != nil, "no attachments")
	desc = pass(attachment(color), depth(small))
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, err != nil, "sizes")
	desc = pass(attachment(small), nil)
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, err != nil, "depth as color")

	// Multisampled attachments.
	resolved :: proc(texture: Texture_Id, load: Load_Op(Rgba), resolve_target: Texture_Id) -> Color_Attachment {
		return {texture = texture, load = load, store = .Discard, resolve_target = resolve_target}
	}
	desc = pass(resolved(msaa_color, Load_Op_Load{}, color), depth(msaa_depth))
	target, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, err == nil)
	testing.expect_value(
		t,
		target.targets,
		Maybe(Target_Formats)(Target_Formats{color = .Rgba8_Unorm, depth_stencil = .Depth32_Float, sample_count = 4}),
	)
	desc = pass(attachment(msaa_color), depth(single_depth))
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, is_invalid(err), "mismatched sample counts")
	desc = pass(resolved(color, Load_Op_Load{}, color), nil)
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, is_invalid(err), "resolve from single-sampled")
	desc = pass(resolved(msaa_color, Load_Op_Load{}, msaa_color), nil)
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, is_invalid(err), "resolve into multisampled")

	// Transient attachments.
	transient := Texture_Usage {
		render_target = true,
		transient     = true,
	}
	transient_color := slot_map_insert(
		&textures,
		Texture_Info{format = .Rgba8_Unorm, size = size, usage = transient, sample_count = 4},
	)
	transient_depth := slot_map_insert(
		&textures,
		Texture_Info{format = .Depth24_Plus_Stencil8, size = size, usage = transient, sample_count = 4},
	)
	clear_ := Load_Op(Rgba)(Rgba{0.0, 0.0, 0.0, 1.0})
	cleared := depth_stencil_attachment_cleared
	desc = pass(resolved(transient_color, clear_, color), cleared(transient_depth, .Discard))
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, err == nil)
	desc = pass(resolved(transient_color, Load_Op_Load{}, color), nil)
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, is_invalid(err), "transient color load")
	desc = pass(Color_Attachment{texture = transient_color, load = clear_}, nil)
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, is_invalid(err), "transient color store")
	desc = pass(nil, cleared(transient_depth, .Store))
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, is_invalid(err), "transient depth store")
	desc = pass(nil, depth(transient_depth))
	_, err = check_pass(&desc, copied_texture, &textures)
	testing.expect(t, is_invalid(err), "transient depth load")
}

@(test)
gpu__validation__tests__texture_sample_counts_validate_usage_and_caps :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(sample_count: u8, usage: Texture_Usage, mipmapped: bool) -> (count: u8, err: Gpu_Error) {
		desc := Texture_Desc {
			label = "msaa",
			size = {width = 4, height = 4},
			format = .Rgba8_Unorm,
			usage = usage,
			mipmapped = mipmapped,
			sample_count = sample_count,
		}
		return check_samples(&desc, {.One, .Four})
	}
	target := Texture_Usage {
		render_target = true,
	}
	count, err := check(1, target, false)
	testing.expect(t, count == 1 && err == nil)
	count, err = check(4, target, false)
	testing.expect(t, count == 4 && err == nil)
	count, err = check(4, {render_target = true, transient = true}, false)
	testing.expect(t, count == 4 && err == nil)
	_, err = check(1, {sampled = true, render_target = true, transient = true}, false)
	testing.expect(t, is_invalid(err), "transient and sampled")
	_, err = check(0, target, false)
	testing.expect(t, is_invalid(err), "no samples")
	_, err = check(3, target, false)
	testing.expect(t, is_invalid(err), "three samples")
	_, err = check(2, target, false)
	_, unsupported_ := err.(Gpu_Error_Unsupported)
	testing.expect(t, unsupported_, "a count the device lacks")
	_, err = check(4, {sampled = true, render_target = true}, false)
	testing.expect(t, is_invalid(err), "multisampled and sampled")
	_, err = check(4, target, true)
	testing.expect(t, is_invalid(err), "multisampled with mips")
}

@(test)
gpu__validation__tests__writes_reach_whole_words_inside_their_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, check_write(4, 8, 12) == nil)
	testing.expect(t, check_write(12, 0, 12) == nil, "empty, at the end")
	testing.expect(t, is_invalid(check_write(2, 8, 12)), "an unaligned offset")
	testing.expect(t, is_invalid(check_write(0, 6, 12)), "an unaligned length")
	testing.expect(t, is_invalid(check_write(8, 8, 12)), "past the end")
	testing.expect(t, is_invalid(check_write(max(u64) - 3, 4, 12)), "past u64::MAX")
}

@(test)
gpu__validation__tests__readbacks_copy_a_region_of_a_color_texture :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size {
		width  = 4,
		height = 2,
	}
	copy_src := Texture_Usage {
		render_target = true,
		copy_src      = true,
	}
	color := Maybe(Texture_Info)(Texture_Info{format = .Rgba8_Unorm, size = size, usage = copy_src, sample_count = 1})
	depth := Maybe(Texture_Info)(
	Texture_Info{format = .Depth32_Float, size = size, usage = copy_src, sample_count = 1},
	)
	usage := Texture_Usage {
		render_target = true,
	}
	target := Maybe(Texture_Info)(Texture_Info{format = .Rgba8_Unorm, size = size, usage = usage, sample_count = 1})
	region := Texture_Region {
		x = 1,
		y = 1,
		size = Size{width = 3, height = 1},
	}
	readback, err := check_readback(color, region)
	testing.expect(t, err == nil)
	testing.expect_value(t, readback.bytes_per_row, 12)
	testing.expect_value(t, readback_len(&readback), 12)
	past := region
	past.x = 2
	_, err = check_readback(color, past)
	testing.expect(t, is_invalid(err), "past the edge")
	empty := region
	empty.size = Size {
		width  = 0,
		height = 1,
	}
	_, err = check_readback(color, empty)
	testing.expect(t, is_invalid(err), "empty")
	_, err = check_readback(depth, region)
	testing.expect(t, is_invalid(err), "depth")
	_, err = check_readback(target, region)
	testing.expect(t, is_invalid(err), "not copy_src")
	_, err = check_readback(nil, region)
	testing.expect(t, is_unknown_id(err, "texture"))
}

@(test)
gpu__validation__tests__shader_binding_merge_keeps_largest_buffer_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	reads := make([dynamic]Shader_Binding)
	defer delete(reads)
	testing.expect(
		t,
		shader_binding_merge(&reads, Shader_Binding_Buffer{id = Buffer_Binding(VERTEX_DRAW_ID), min_size = 32}),
	)
	testing.expect(
		t,
		!shader_binding_merge(&reads, Shader_Binding_Buffer{id = Buffer_Binding(VERTEX_DRAW_ID), min_size = 64}),
	)
	testing.expect(
		t,
		!shader_binding_merge(&reads, Shader_Binding_Buffer{id = Buffer_Binding(VERTEX_DRAW_ID), min_size = 16}),
	)
	testing.expect(
		t,
		shader_binding_merge(&reads, Shader_Binding_Texture{slot = Texture_Slot(1), depth_compare = false}),
	)
	testing.expect(
		t,
		!shader_binding_merge(&reads, Shader_Binding_Texture{slot = Texture_Slot(1), depth_compare = false}),
	)
	want := []Shader_Binding {
		Shader_Binding_Buffer{id = Buffer_Binding(VERTEX_DRAW_ID), min_size = 64},
		Shader_Binding_Texture{slot = Texture_Slot(1), depth_compare = false},
	}
	if testing.expect_value(t, len(reads), len(want)) {
		for binding, i in want {
			testing.expect_value(t, reads[i], binding)
		}
	}
}

// `check_bindings` of `texture` and `sampler` at `slot`, read as
// `depth_compare` says.
check_texture :: proc(
	resources: ^Lookup,
	shader: Shader_Id,
	slot: Texture_Slot,
	texture: Texture_Id,
	sampler: Sampler_Id,
	depth_compare: bool,
) -> Gpu_Error {
	entries := []Bind_Group_Entry{Bind_Group_Entry_Texture{slot = slot, texture = texture, sampler = sampler}}
	reads := []Shader_Binding{Shader_Binding_Texture{slot = slot, depth_compare = depth_compare}}
	desc := Bindings_Desc {
		label   = "test",
		shader  = shader,
		entries = entries,
	}
	_, err := check_bindings(&desc, reads, 256, false, resources)
	return err
}

@(test)
gpu__validation__tests__bindings_check_depth_compare_texture_and_sampler_match :: proc(t: ^testing.T) {
	testkit.begin(t)
	textures := slot_map_make(Texture_Id, Texture_Info, nil)
	defer slot_map_destroy(&textures)
	sampled := Texture_Usage {
		sampled       = true,
		render_target = true,
		copy_src      = false,
	}
	color_tex := slot_map_insert(
		&textures,
		Texture_Info{format = .Rgba8_Unorm, size = Size{width = 4, height = 4}, usage = sampled, sample_count = 1},
	)
	depth_tex := slot_map_insert(
		&textures,
		Texture_Info{format = .Depth16_Unorm, size = Size{width = 4, height = 4}, usage = sampled, sample_count = 1},
	)
	samplers := slot_map_make(Sampler_Id, Sampler_Info, nil)
	defer slot_map_destroy(&samplers)
	plain_sampler := slot_map_insert(&samplers, Sampler_Info{compare = false})
	compare_sampler := slot_map_insert(&samplers, Sampler_Info{compare = true})
	shader := some_shader()
	resources := lookup(&{textures = &textures, samplers = &samplers})
	slot := Texture_Slot(0)
	testing.expect(t, check_texture(&resources, shader, slot, depth_tex, compare_sampler, true) == nil)
	testing.expect(t, check_texture(&resources, shader, slot, color_tex, plain_sampler, false) == nil)
	testing.expect(t, check_texture(&resources, shader, slot, color_tex, compare_sampler, true) != nil)
	testing.expect(t, check_texture(&resources, shader, slot, depth_tex, plain_sampler, true) != nil)
	testing.expect(t, check_texture(&resources, shader, slot, depth_tex, plain_sampler, false) != nil)
	testing.expect(t, check_texture(&resources, shader, slot, color_tex, compare_sampler, false) != nil)
}

// What `Layout_Tags` and `Dependents` keep comes from the allocator they were
// made with, whatever the caller's `context.allocator` is.
@(test)
port__gpu__validation__tags_and_dependents_keep_memory_of_their_own_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	shader := some_shader()
	tags := layout_tags_make()
	defer layout_tags_destroy(&tags)
	dependents := dependents_make()
	defer dependents_destroy(&dependents)
	vertices, instances := layout(.Vertex), layout(.Instance)
	defer vertex_buffer_layout_destroy(&vertices)
	defer vertex_buffer_layout_destroy(&instances)
	{
		context.allocator = runtime.panic_allocator()
		first := layout_tags_tag(&tags, shader, {&vertices, &instances})
		testing.expect_value(t, layout_tags_tag(&tags, shader, {&vertices, &instances}), first)
		testing.expect(t, layout_tags_tag(&tags, shader, {&vertices}) != first)
		dependents_pipeline(&dependents, {}, shader)
		dependents_bindings(&dependents, {}, &Bindings_Desc{shader = shader})
		dependents_geometry(&dependents, {}, &Geometry_Desc{shader = shader})
		in_use, is_in_use := dependents_remove(&dependents, shader).(Gpu_Error_In_Use)
		testing.expect(t, is_in_use && string(in_use) == "shader")
		for made in ([]Resource_Id{Pipeline_Id{}, Bindings_Id{}, Geometry_Id{}}) {
			testing.expect(t, dependents_remove(&dependents, made) == nil)
		}
		testing.expect(t, dependents_remove(&dependents, shader) == nil)
	}
}
