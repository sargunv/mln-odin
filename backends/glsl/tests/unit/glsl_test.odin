#+test
#+private file
package mln_backends_glsl_tests_unit

// Checks the offline compiler's declarations in the modules that the programs'
// packs have: that the buffers, textures, samplers and vertex inputs that a
// module has are the ones the descriptor set layouts and the program's
// declaration describe, that the buffers have the sizes of what the renderer
// binds there, and that the stages of a shader agree on what passes between
// them, in every variant.

import "core:slice"
import "core:strings"
import "core:testing"

import mln_glsl "mln:backends/glsl"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import brotli_decompressor "mln:third_party/brotli_decompressor"

// Every program the renderer draws with that has GLSL. In temp memory.
glsl_programs :: proc() -> []^mln_gfx.Program {
	programs := make([dynamic]^mln_gfx.Program, context.temp_allocator)
	every := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&every) {
		if program.sources.glsl != nil {
			append(&programs, program)
		}
	}
	return programs[:]
}

// A variant of a program, and its modules.
Variant :: struct {
	key:     mln_gfx.Shader_Key,
	// For a failure's message.
	name:    string,
	modules: [mln_gfx.Stage]Module,
}

// The variants of `program` in its pack, in temp memory.
pack_variants :: proc(t: ^testing.T, program: ^mln_gfx.Program) -> []Variant {
	context.allocator = context.temp_allocator
	keys, keys_err := mln_glsl.variants(program, mln_builtins.projection_variants(program))
	testing.expectf(t, keys_err == nil, "%s: %v", program.name, keys_err)
	compressed, err := mln_gfx.spirv_payload(program, program.sources.spirv)
	if !testing.expectf(t, err == nil, "%s: %v", program.name, err) do return nil
	content := make([]u8, 16 * 1024 * 1024)
	result, written := brotli_decompressor.brotli_decompress_stream(compressed, content)
	if !testing.expect_value(t, result, brotli_decompressor.Brotli_Result.Result_Success) do return nil
	words := slice.reinterpret([]u32, content[:written])
	table, code := words[1:][:words[0]], words[1 + words[0]:]
	testing.expectf(
		t,
		len(table) == 8 * len(keys),
		"%s: %d words for %d variants",
		program.name,
		len(table),
		len(keys),
	)
	made := make([dynamic]Variant)
	for &key in keys {
		id := transmute([4]u32)mln_gfx.spirv_variant(&key)
		found := false
		for at := 0; at < len(table); at += 8 {
			row := table[at:][:8]
			if !slice.equal(row[:4], id[:]) {
				continue
			}
			found = true
			variant := Variant {
				key  = key,
				name = key_text(&key),
			}
			variant.modules[.Vertex] = module_read(code[row[4]:][:row[5]])
			variant.modules[.Fragment] = module_read(code[row[6]:][:row[7]])
			append(&made, variant)
		}
		testing.expectf(t, found, "%s: the pack lacks a variant", key_text(&key))
	}
	return made[:]
}

// `key`, for a failure's message, in temp memory.
key_text :: proc(key: ^mln_gfx.Shader_Key) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.shader_key_debug_format(&b, key)
	return strings.to_string(b)
}

@(test)
tests__glsl_test__every_program_declares_the_properties_its_glsl_reads_from_uniforms :: proc(t: ^testing.T) {
	testkit.begin(t)
	PREFIX :: "HAS_UNIFORM_u_"
	for program in glsl_programs() {
		tested := make(map[string]struct{}, context.temp_allocator)
		for text in ([?]string{program.sources.glsl.vertex, program.sources.glsl.fragment}) {
			rest := text
			for start := strings.index(rest, PREFIX); start >= 0; start = strings.index(rest, PREFIX) {
				rest = rest[start + len(PREFIX):]
				end := 0
				for end < len(rest) {
					switch rest[end] {
					case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
						end += 1
						continue
					}
					break
				}
				tested[rest[:end]] = {}
			}
		}
		testing.expectf(t, len(tested) == len(program.properties), "%s: %v", program.name, tested)
		for property in program.properties {
			testing.expectf(t, string(property) in tested, "%s: %s", program.name, property)
		}
	}
}

// Every variant of every program has its two modules, which declare nothing that
// a pipeline layout can't hold.
@(test)
tests__glsl_test__every_stage_validates :: proc(t: ^testing.T) {
	testkit.begin(t)
	programs := glsl_programs()
	testing.expect(t, len(programs) > 0)
	for program in programs {
		for variant in pack_variants(t, program) {
			for module, stage in variant.modules {
				for failure in module.failures {
					testing.expectf(t, false, "%s (%v): %s", variant.name, stage, failure)
				}
			}
		}
	}
}

// The texture slot that `binding_of` gives `binding`.
slot_of :: proc(
	binding_of: proc(slot: mln_gfx.Texture_Slot) -> u32,
	binding: u32,
) -> (
	slot: mln_gfx.Texture_Slot,
	ok: bool,
) {
	for i in 0 ..< mln_gfx.IMAGE_TEXTURE_COUNT {
		slot = mln_gfx.Texture_Slot(i)
		if binding_of(slot) == binding {
			return slot, true
		}
	}
	return 0, false
}

// Every resource a stage declares has a binding of its kind in the
// descriptor set layouts, the global set holds the paint parameters alone,
// the stages declare the program's textures between them, each with its
// sampler but those whose texels they read, and the push constants are the
// general pipeline layout's index.
@(test)
tests__glsl_test__resources_are_in_the_descriptor_set_layouts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, u32(mln_gfx.Descriptor_Set_Type.Global), 0)
	testing.expect_value(t, u32(mln_gfx.Descriptor_Set_Type.Layer), 1)
	testing.expect_value(t, u32(mln_gfx.Descriptor_Set_Type.Drawable_Uniform), 2)
	testing.expect_value(t, u32(mln_gfx.Descriptor_Set_Type.Drawable_Image), 3)
	// Whether the descriptor set layouts have a binding of the resource's kind.
	in_layout :: proc(slot: Slot, resource: Resource) -> bool {
		binding := int(slot[1])
		within :: proc(binding, start, count: int) -> bool {
			return binding >= start && binding < start + count
		}
		switch r in resource {
		case Resource_Uniform:
			switch slot[0] {
			case 0:
				return binding < mln_gfx.GLOBAL_UNIFORM_COUNT
			case 1:
				return within(binding, mln_gfx.LAYER_STORAGE_COUNT, mln_gfx.LAYER_UNIFORM_COUNT)
			case 2:
				return binding < mln_gfx.DRAWABLE_UNIFORM_COUNT
			}
		case Resource_Storage:
			switch slot[0] {
			case 1:
				return binding < mln_gfx.LAYER_STORAGE_COUNT
			case 2:
				return within(binding, mln_gfx.DRAWABLE_UNIFORM_COUNT, mln_gfx.DRAWABLE_VERTEX_COUNT)
			}
		case Resource_Texture:
			_, found := slot_of(mln_gfx.image_texture_binding, slot[1])
			return slot[0] == 3 && found
		case Resource_Sampler:
			_, found := slot_of(mln_gfx.image_sampler_binding, slot[1])
			return slot[0] == 3 && found
		}
		return false
	}
	for program in glsl_programs() {
		for &variant in pack_variants(t, program) {
			declared: bit_set[0 ..< 32]
			for module, stage in variant.modules {
				for slot, resource in module.bindings {
					testing.expectf(
						t,
						in_layout(slot, resource),
						"%s (%v): no %v at %v in the layout",
						variant.name,
						stage,
						resource,
						slot,
					)
					testing.expectf(
						t,
						slot[0] != 0 || int(slot[1]) == mln_gfx.buffer_binding_index(mln_gfx.PAINT_PARAMS_ID),
						"%s (%v): %v is not the paint parameters",
						variant.name,
						stage,
						slot,
					)
					#partial switch _ in resource {
					case Resource_Texture:
						declared += {int(slot[1])}
						texture, _ := slot_of(mln_gfx.image_texture_binding, slot[1])
						if !testing.expect(t, int(texture) < len(program.textures)) do continue
						_, has_sampler := module.bindings[{3, mln_gfx.image_sampler_binding(texture)}]
						testing.expectf(
							t,
							has_sampler == mln_gfx.program_texture_sampled(&program.textures[texture]),
							"%s (%v): the sampler of texture %d",
							variant.name,
							stage,
							texture,
						)
					case Resource_Sampler:
						texture, _ := slot_of(mln_gfx.image_sampler_binding, slot[1])
						testing.expectf(
							t,
							(Slot{3, mln_gfx.image_texture_binding(texture)}) in module.bindings,
							"%s (%v): a sampler without the texture %d",
							variant.name,
							stage,
							texture,
						)
					}
				}
				testing.expectf(
					t,
					(module.push_constants.? or_else mln_gfx.UBO_INDEX_PUSH_CONSTANT_SIZE) ==
					mln_gfx.UBO_INDEX_PUSH_CONSTANT_SIZE,
					"%s (%v): push constants of %v bytes",
					variant.name,
					stage,
					module.push_constants,
				)
			}
			// A variant reads the textures of its variants: one that doesn't
			// stand on terrain none of the ground's depth, and one without a
			// texture's define not that texture.
			expected: bit_set[0 ..< 32]
			for &texture, slot in program.textures {
				if !mln_gfx.program_texture_is_unused(&texture) &&
				   mln_gfx.shader_key_includes(&variant.key, texture.variants) {
					expected += {int(mln_gfx.image_texture_binding(mln_gfx.Texture_Slot(slot)))}
				}
			}
			testing.expectf(t, declared == expected, "%s: textures %v, not %v", variant.name, declared, expected)
		}
	}
}

// The stages that the program says read each of its buffers and textures, and
// the paint parameters, read it in some variant: a module has only what its stage
// reads.
@(test)
tests__glsl_test__every_stage_reads_what_it_declares :: proc(t: ^testing.T) {
	testkit.begin(t)
	for program in glsl_programs() {
		read: [mln_gfx.Stage]map[Slot]struct{}
		for &slots in read {
			slots.allocator = context.temp_allocator
		}
		for variant in pack_variants(t, program) {
			for module, stage in variant.modules {
				for slot in module.bindings {
					read[stage][slot] = {}
				}
			}
		}
		for slots, stage in read {
			buffers := mln_gfx.program_all_buffers(program)
			for buffer in mln_gfx.program_all_buffers_next(&buffers) {
				set, binding, bound := mln_gfx.buffer_binding(buffer)
				testing.expect(t, bound)
				declares := mln_gfx.stage_reads(stage, buffer.stages)
				testing.expectf(
					t,
					(Slot{u32(set), binding} in slots) == declares,
					"%s (%v): declares %s %v, and reads it %v",
					program.name,
					stage,
					buffer.name,
					declares,
					!declares,
				)
			}
			for &texture, slot in program.textures {
				if mln_gfx.program_texture_is_unused(&texture) {
					continue
				}
				binding := mln_gfx.image_texture_binding(mln_gfx.Texture_Slot(slot))
				declares := mln_gfx.stage_reads(stage, texture.stages)
				testing.expectf(
					t,
					(Slot{3, binding} in slots) == declares,
					"%s (%v): declares %s %v, and reads it %v",
					program.name,
					stage,
					texture.name,
					declares,
					!declares,
				)
			}
		}
	}
}

// Every buffer a stage declares is one the renderer binds for the shader, at
// the binding its id has, as a uniform or a storage buffer as the id is, and
// with the size of the renderer's struct: the GLSL blocks are std140, as the
// renderer's structs are laid out. Every buffer the renderer binds is declared
// by a stage.
@(test)
tests__glsl_test__buffers_are_the_renderers :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, size_of(mln_gfx.Projection_UBO), 208)
	testing.expect_value(t, size_of(mln_gfx.Global_Paint_Params_UBO), 176)
	for program in glsl_programs() {
		expected := make(map[Slot]Resource, context.temp_allocator)
		buffers := mln_gfx.program_all_buffers(program)
		for read in mln_gfx.program_all_buffers_next(&buffers) {
			buffer := read
			set, binding, bound := mln_gfx.buffer_binding(buffer)
			testing.expect(t, bound)
			at_set, resource, at_ok := mln_gfx.resource_at(u32(set), binding)
			testing.expect(t, at_ok && at_set == set)
			testing.expect_value(t, resource, mln_gfx.Resource(buffer.id))
			slot := Slot{u32(set), binding}
			testing.expectf(t, slot not_in expected, "%s: two buffers at a binding", program.name)
			switch kind in buffer.kind {
			case mln_gfx.Buffer_Kind_Uniform, mln_gfx.Buffer_Kind_Draw_Uniform:
				expected[slot] = Resource_Uniform(mln_gfx.program_buffer_block(&buffer).size)
			case mln_gfx.Buffer_Kind_Storage:
				expected[slot] = Resource_Storage(kind.stride)
			case mln_gfx.Vertex_Word:
				expected[slot] = Resource_Storage(mln_gfx.program_buffer_min_size(&buffer))
			}
		}
		declared := make(map[Slot]struct{}, context.temp_allocator)
		for variant in pack_variants(t, program) {
			for module, stage in variant.modules {
				for slot, resource in module.bindings {
					if slot[0] == 3 {
						continue
					}
					declared[slot] = {}
					testing.expectf(
						t,
						expected[slot] == resource,
						"%s (%v): %v is %v, the renderer binds %v",
						variant.name,
						stage,
						slot,
						resource,
						expected[slot],
					)
				}
			}
		}
		for slot in expected {
			testing.expectf(t, slot in declared, "%s: no stage declares the buffer at %v", program.name, slot)
		}
	}
}

// The scalar kind and component count of the GLSL type that reads
// `data_type`: the integer formats as integers of their signedness.
input_type :: proc(data_type: mln_gfx.Attribute_Data_Type) -> (kind: Scalar_Kind, components: int, ok: bool) {
	#partial switch data_type {
	case .Byte2, .Short2:
		return .Sint, 2, true
	case .Byte4, .Short4:
		return .Sint, 4, true
	case .U_Int:
		return .Uint, 1, true
	case .U_Short2:
		return .Uint, 2, true
	case .U_Byte4, .U_Short4:
		return .Uint, 4, true
	case .Float:
		return .Float, 1, true
	case .Float2:
		return .Float, 2, true
	case .Float3:
		return .Float, 3, true
	case .Float4:
		return .Float, 4, true
	}
	return
}

// The inputs of a vertex stage are the program's vertex and instance
// attributes, at their locations (`program_location`) and in the types
// that read their formats, or, for a property's attribute, which may come as
// one value instead of two, in types of as many components or more. A
// module has those that its variant reads.
@(test)
tests__glsl_test__vertex_inputs_are_the_programs_attributes :: proc(t: ^testing.T) {
	testkit.begin(t)
	for program in glsl_programs() {
		for &variant in pack_variants(t, program) {
			for location, input in variant.modules[.Vertex].inputs {
				_, attribute, has_attribute := mln_gfx.program_attribute_at(program, int(location))
				if !testing.expectf(t, has_attribute, "%s: no attribute at %d", variant.name, location) do continue
				kind, components, known := input_type(attribute.format)
				testing.expectf(t, known, "no input type for %v", attribute.format)
				property := mln_gfx.program_is_property(program, attribute)
				testing.expectf(
					t,
					mln_gfx.shader_key_includes(&variant.key, attribute.variants) &&
					input.kind == kind &&
					(input.components == components || property && components < input.components),
					"%s: %s, a %v, is %v",
					variant.name,
					attribute.name,
					attribute.format,
					input,
				)
			}
		}
	}
}

// A fill extrusion wall reads its next outline vertex from the buffer of its
// outline vertex, a vertex further on: the two have the same formats. The
// ground occlusion reads the next vertex's position alone.
@(test)
tests__glsl_test__a_walls_next_outline_vertex_has_the_formats_of_its_outline_vertex :: proc(t: ^testing.T) {
	testkit.begin(t)
	format :: proc(
		t: ^testing.T,
		program: ^mln_gfx.Program,
		name: string,
	) -> (
		found: Maybe(mln_gfx.Attribute_Data_Type),
	) {
		for attribute in program.instance_attributes {
			if attribute.name == name {
				testing.expect(t, found == nil)
				found = attribute.format
			}
		}
		return found
	}
	instanced := 0
	for program in glsl_programs() {
		if !strings.has_prefix(program.name, "FillExtrusion") || len(program.instance_attributes) == 0 {
			continue
		}
		instanced += 1
		ground := strings.has_prefix(program.name, "FillExtrusionGroundOcclusion")
		for names in ([?][2]string{{"outline_pos", "next_outline_pos"}, {"decimals_ed", "next_decimals_ed"}}) {
			if ground && names[1] == "next_decimals_ed" {
				continue
			}
			first := format(t, program, names[0])
			testing.expectf(t, first != nil, "%s: no instance attribute %s", program.name, names[0])
			testing.expectf(t, first == format(t, program, names[1]), "%s", program.name)
		}
	}
	testing.expect_value(t, instanced, 6)
}

// The fragment stage reads, at each location, what the vertex stage compiled
// with the same defines writes there, flat where the other is, and the
// fragment stage writes one color.
@(test)
tests__glsl_test__stages_agree_on_what_passes_between_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	for program in glsl_programs() {
		for variant in pack_variants(t, program) {
			outputs := variant.modules[.Vertex].outputs
			for location, input in variant.modules[.Fragment].inputs {
				output, written := outputs[location]
				// Interpolation is the fragment stage's to say.
				output.flat ||= input.flat
				testing.expectf(
					t,
					written && output == input,
					"%s: location %d is read as %v, written as %v",
					variant.name,
					location,
					input,
					output,
				)
			}
			colors := variant.modules[.Fragment].outputs
			testing.expectf(
				t,
				len(colors) == 1 && colors[0] == Varying{.Float, 4, false},
				"%s: the fragment stage writes %v",
				variant.name,
				colors,
			)
		}
	}
}

@(test)
tests__glsl_test__descriptor_slots_resolve_to_the_packed_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A layer storage buffer and a layer uniform can both have id 5.
	Set_Ids :: struct {
		set: mln_gfx.Descriptor_Set_Type,
		ids: []int,
	}
	sets := [?]Set_Ids{{.Global, {0, 1}}, {.Layer, {2, 3, 4, 5, 5, 6}}, {.Drawable_Uniform, {2, 3, 4, 5, 6, 7, 8, 9}}}
	for expected in sets {
		shape := mln_gfx.BUFFER_SET_SHAPES[expected.set]
		testing.expect_value(t, mln_gfx.buffer_set_shape_len(shape), len(expected.ids))
		for id, binding in expected.ids {
			set, resource, ok := mln_gfx.resource_at(u32(expected.set), u32(binding))
			testing.expect(t, ok)
			testing.expect_value(t, set, expected.set)
			buffer, made := mln_gfx.buffer_binding_make(id)
			testing.expect(t, made)
			testing.expect_value(t, resource, mln_gfx.Resource(buffer))
		}
		_, _, ok := mln_gfx.resource_at(u32(expected.set), u32(len(expected.ids)))
		testing.expect(t, !ok)
	}
	layer := mln_gfx.BUFFER_SET_SHAPES[.Layer]
	testing.expect(t, mln_gfx.buffer_set_shape_is_storage(layer, 3))
	testing.expect(t, !mln_gfx.buffer_set_shape_is_storage(layer, 4))
	for texture in 0 ..< mln_gfx.IMAGE_TEXTURE_COUNT {
		slot := mln_gfx.Texture_Slot(texture)
		_, resource, _ := mln_gfx.resource_at(3, mln_gfx.image_texture_binding(slot))
		testing.expect_value(t, resource, mln_gfx.Resource(mln_gfx.Resource_Texture(slot)))
		_, resource, _ = mln_gfx.resource_at(3, mln_gfx.image_sampler_binding(slot))
		testing.expect_value(t, resource, mln_gfx.Resource(mln_gfx.Resource_Sampler(slot)))
	}
	_, _, ok := mln_gfx.resource_at(4, 0)
	testing.expect(t, !ok)
	_, _, ok = mln_gfx.resource_at(3, 2 * mln_gfx.IMAGE_TEXTURE_COUNT)
	testing.expect(t, !ok)
}

@(test)
tests__glsl_test__compiled_plugins_keep_their_original_texture_and_sampler_bindings :: proc(t: ^testing.T) {
	testkit.begin(t)
	for index in u32(0) ..< 3 {
		slot := mln_gfx.Texture_Slot(index)
		testing.expect_value(t, mln_gfx.image_texture_binding(slot), index)
		testing.expect_value(t, mln_gfx.image_sampler_binding(slot), index + 3)
	}
}

// No program has more attributes and textures than a shader can have. Only
// circles, the fill extrusion walls, the ground occlusion around them, the
// instanced fill outlines, and the instanced heatmap programs have instance
// attributes.
@(test)
tests__glsl_test__the_programs_fit_a_shader :: proc(t: ^testing.T) {
	testkit.begin(t)
	INSTANCED := [?]string {
		"CircleShader",
		"CircleBufferShader",
		"HeatmapGridShader",
		"HeatmapGridBufferShader",
		"HeatmapShapeShader",
		"HeatmapShapeBufferShader",
		"FillExtrusionGroundOcclusionShader",
		"FillExtrusionGroundOcclusionBufferShader",
		"FillExtrusionInstancedShader",
		"FillExtrusionInstancedBufferShader",
		"FillExtrusionPatternInstancedShader",
		"FillExtrusionPatternInstancedBufferShader",
		"FillOutlineInstancedShader",
		"FillOutlineInstancedBufferShader",
		"FillOutlinePatternInstancedShader",
		"FillOutlinePatternInstancedBufferShader",
	}
	for program in glsl_programs() {
		attributes := len(program.attributes) + len(program.instance_attributes)
		testing.expectf(t, attributes <= mln_gfx.MAX_ATTRIBUTES, "%s", program.name)
		testing.expectf(t, len(program.textures) <= mln_gfx.IMAGE_TEXTURE_COUNT, "%s", program.name)
		instanced := slice.contains(INSTANCED[:], program.name)
		testing.expectf(t, (len(program.instance_attributes) > 0) == instanced, "%s", program.name)
	}
}

// A property comes from a named attribute, a shared feature index into paint
// rows, or a program that pulls all its inputs from storage.
@(test)
tests__glsl_test__properties_have_a_source_and_binding_names_are_unique :: proc(t: ^testing.T) {
	testkit.begin(t)
	for program in glsl_programs() {
		attributes := make(map[string]struct{}, context.temp_allocator)
		locations := mln_gfx.program_locations(program)
		for _, _, attribute in mln_gfx.program_locations_next(&locations) {
			testing.expectf(t, attribute.name not_in attributes, "%s: two attributes %s", program.name, attribute.name)
			attributes[attribute.name] = {}
		}
		textures := make(map[string]struct{}, context.temp_allocator)
		for &texture in program.textures {
			if mln_gfx.program_texture_is_unused(&texture) {
				continue
			}
			testing.expectf(t, texture.name not_in textures, "%s: two textures %s", program.name, texture.name)
			textures[texture.name] = {}
		}
		has_rows := "feature_rows" in textures
		for buffer in program.buffers {
			has_rows ||= buffer.name == "featureRows"
		}
		if "feature" in attributes {
			testing.expectf(t, has_rows, "%s: no feature rows", program.name)
			continue
		}
		if len(attributes) == 0 || has_rows {
			continue
		}
		for property in program.properties {
			testing.expectf(t, string(property) in attributes, "%s: no attribute %s", program.name, property)
		}
	}
}

// Clip space is y-up: no vertex stage flips Y, which the back end for a
// y-down clip space does.
@(test)
tests__glsl_test__no_stage_flips_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	for program in glsl_programs() {
		text, _ := strings.replace_all(program.sources.glsl.vertex, " ", "", context.temp_allocator)
		testing.expectf(t, !strings.contains(text, "gl_Position.y*=-1"), "%s", program.name)
		testing.expectf(t, !strings.contains(text, "applySurfaceTransform"), "%s", program.name)
	}
	testing.expect(t, !strings.contains(mln_glsl.VERTEX_PRELUDE, "applySurfaceTransform"))
	testing.expect(t, !strings.contains(mln_gfx.GLSL_VERTEX, "applySurfaceTransform"))
}
