#+build darwin
#+test
#+private file
package mln_backends_metal_tests_unit

// Compiles every built-in program's MSL with the system's Metal compiler, the
// way `Metal_Gpu` does: as `compose` writes it, MSL 2.4, fast math unless the
// program's MSL turns it off, a `HAS_UNIFORM_u_<name>` define per property
// passed as a uniform, and `PROJECTION_GLOBE` for the globe variant. Also
// checks that the shaders' pipelines build with vertex buffers of the
// attributes their programs declare, in both projection variants.

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import "core:testing"

import mln_mtl "mln:backends/metal"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import MTL "vendor:darwin/Metal"

// The iterator that `sources` returns: iterate with `sources_next`.
Sources_Iter :: struct {
	programs: mln_builtins.Every_Program_Iter,
}

// Every program the renderer draws with that has MSL, with its MSL.
sources :: proc() -> Sources_Iter {
	return {programs = mln_builtins.every_program()}
}

// The next program and its MSL. Both are Borrowed: static.
sources_next :: proc(it: ^Sources_Iter) -> (program: ^mln_gfx.Program, source: ^mln_gfx.Msl_Source, ok: bool) {
	for {
		program = mln_builtins.every_program_next(&it.programs) or_return
		if program.sources.msl != nil {
			return program, program.sources.msl, true
		}
	}
}

// The library of `source` with `defines_`, and with fast math if
// `fast_math`, or the compiler's error, in temp memory. The library is Strong
// (+1): the caller releases it.
compile :: proc(
	device_: ^MTL.Device,
	source: string,
	defines_: []mln_gfx.Define_Value,
	fast_math: bool,
) -> (
	library: ^MTL.Library,
	err: Maybe(string),
) {
	macros := NS.Dictionary.alloc()
	if len(defines_) > 0 {
		keys := make([]^NS.Object, len(defines_), context.temp_allocator)
		values := make([]^NS.Object, len(defines_), context.temp_allocator)
		for define, i in defines_ {
			keys[i] = NS.to_ns_string(define.name)
			values[i] = NS.to_ns_string(define.value)
		}
		macros = macros->initWithObjects(
			(^NS.id)(raw_data(values)),
			(^^NS.Copying)(raw_data(keys)),
			NS.UInteger(len(defines_)),
		)
		for i in 0 ..< len(defines_) {
			keys[i]->release()
			values[i]->release()
		}
	} else {
		macros = macros->init()
	}
	defer macros->release()

	options := MTL.CompileOptions.alloc()->init()
	defer options->release()
	// The macros map NSString names to NSString values.
	options->setPreprocessorMacros(macros)
	// Fast math is Metal's default.
	if !fast_math {
		// Its replacement, mathMode, needs macOS 15 and iOS 18.
		options->setFastMathEnabled(false)
	}
	options->setLanguageVersion(._2_4)
	options->setPreserveInvariance(true)
	text := NS.to_ns_string(source)
	defer text->release()
	error: ^NS.Error
	library, error = device_->newLibraryWithSource(text, options)
	if library == nil {
		return nil, error_description(error)
	}
	return library, nil
}

// What the compiler says, in temp memory.
error_description :: proc(error: ^NS.Error) -> string {
	if error == nil do return ""
	return strings.clone(error->localizedDescription()->odinString(), context.temp_allocator)
}

// `source` as `compose` writes it for `program`, in temp memory. False fails
// the test with the error.
full_source :: proc(
	t: ^testing.T,
	program: ^mln_gfx.Program,
	source: ^mln_gfx.Msl_Source,
	loc := #caller_location,
) -> (
	text: string,
	ok: bool,
) {
	err: mln_gfx.Gpu_Error
	text, err = mln_mtl.testing_compose(source, program, context.temp_allocator)
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_gfx.gpu_error_format(&b, err)
		testing.expect(t, false, strings.to_string(b), loc = loc)
		return "", false
	}
	return text, true
}

// Sorts `names` and drops each that is equal to the one before it.
name_set :: proc(names: ^[dynamic]string) {
	slice.sort(names[:])
	kept := slice.unique(names[:])
	resize(names, len(kept))
}

// The `<name>`s of the `HAS_UNIFORM_u_<name>` the shader tests: a set, sorted,
// in temp memory, of parts of `text`.
uniform_properties :: proc(text: string) -> []string {
	PREFIX :: "HAS_UNIFORM_u_"
	names := make([dynamic]string, context.temp_allocator)
	rest := text
	for {
		start := strings.index(rest, PREFIX)
		if start < 0 do break
		rest = rest[start + len(PREFIX):]
		end := 0
		scan: for end < len(rest) {
			switch rest[end] {
			case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
				end += 1
			case:
				break scan
			}
		}
		append(&names, rest[:end])
		rest = rest[end:]
	}
	name_set(&names)
	return names[:]
}

// The names of the program's properties, sorted, in temp memory.
program_properties :: proc(program: ^mln_gfx.Program) -> []string {
	names := make([dynamic]string, 0, len(program.properties), context.temp_allocator)
	for property in program.properties {
		append(&names, string(property))
	}
	name_set(&names)
	return names[:]
}

// The projection defines, and a uniform define per name. In temp memory.
defines :: proc(
	program: ^mln_gfx.Program,
	projection: mln_gfx.Projection_Variant,
	uniforms: []string,
) -> []mln_gfx.Define_Value {
	made := make([dynamic]mln_gfx.Define_Value, context.temp_allocator)
	if program.clip_layer_depth {
		append(&made, mln_gfx.Define_Value{"CLIP_LAYER_DEPTH", ""})
	}
	if mln_gfx.projection_variant_is_globe(projection) {
		append(&made, mln_gfx.Define_Value{mln_gfx.GLOBE_DEFINE, ""})
	}
	if mln_gfx.projection_variant_stands(projection) {
		append(&made, mln_gfx.Define_Value{mln_gfx.TERRAIN_DEFINE, ""})
	}
	for name in uniforms {
		append(&made, mln_gfx.Define_Value{fmt.tprintf("HAS_UNIFORM_u_%s", name), ""})
	}
	return made[:]
}

// A variant's name and its defines.
Variant :: struct {
	name:    string,
	defines: []mln_gfx.Define_Value,
}

@(test)
shaders__msl_compile_test__every_shader_source_compiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	device_ := MTL.CreateSystemDefaultDevice() // Strong (+1)
	if !testkit.require_metal(t, device_ != nil) do return
	defer device_->release()
	failures := make([dynamic]string, context.temp_allocator)
	compiled := 0
	sources_ := sources()
	for program, source in sources_next(&sources_) {
		text, composed := full_source(t, program, source)
		if !composed do return
		properties := program_properties(program)
		read := uniform_properties(text)
		if !testing.expectf(
			t,
			slice.equal(read[:], properties[:]),
			"%s: the properties its MSL reads from uniforms: %v, not %v",
			program.name,
			read,
			properties,
		) {
			return
		}
		for projection in mln_builtins.projection_variants(program) {
			// Every property per vertex, every property as a uniform, and each
			// one alone as a uniform.
			variants := make([dynamic]Variant, context.temp_allocator)
			append(&variants, Variant{"no uniforms", defines(program, projection, {})})
			append(&variants, Variant{"all uniforms", defines(program, projection, properties[:])})
			for name in properties {
				append(&variants, Variant{fmt.tprintf("uniform %s", name), defines(program, projection, {name})})
			}
			for variant in variants {
				support.autorelease_scope()
				library, err := compile(device_, text, variant.defines[:], source.fast_math)
				if error, failed := err.?; failed {
					append(
						&failures,
						fmt.tprintf(
							"%s (%s, %s):\n%s",
							program.name,
							mln_gfx.projection_variant_debug_names[projection],
							variant.name,
							error,
						),
					)
					continue
				}
				defer library->release()
				compiled += 1
				for function in ([2]string{source.vertex_main_function, source.fragment_main_function}) {
					made := new_function(library, function)
					if made == nil {
						append(
							&failures,
							fmt.tprintf(
								"%s (%s, %s): no function %s",
								program.name,
								mln_gfx.projection_variant_debug_names[projection],
								variant.name,
								function,
							),
						)
						continue
					}
					made->release()
				}
			}
		}
	}
	testing.expectf(
		t,
		len(failures) == 0,
		"%d of %d variants failed:\n%s",
		len(failures),
		compiled + len(failures),
		strings.join(failures[:], "\n\n", context.temp_allocator),
	)
}

// The function `name`, or nil. The caller releases it.
new_function :: proc(library: ^MTL.Library, name: string) -> ^MTL.Function {
	text := NS.to_ns_string(name)
	defer text->release()
	return library->newFunctionWithName(text)
}

// The vertex format of `data_type` and the stride of a buffer of it: its
// size, at least the 4 bytes Metal takes.
vertex_format :: proc(data_type: mln_gfx.Attribute_Data_Type) -> (format: MTL.VertexFormat, stride: int) {
	#partial switch data_type {
	case .Byte2:
		return .Char2, 4
	case .Byte4:
		return .Char4, 4
	case .U_Byte4:
		return .UChar4, 4
	case .Short2:
		return .Short2, 4
	case .Short4:
		return .Short4, 8
	case .U_Int:
		return .UInt, 4
	case .U_Short2:
		return .UShort2, 4
	case .U_Short4:
		return .UShort4, 8
	case .Float:
		return .Float, 4
	case .Float2:
		return .Float2, 8
	case .Float3:
		return .Float3, 12
	case .Float4:
		return .Float4, 16
	case:
		fmt.panicf("no vertex format for %s", mln_gfx.attribute_data_type_debug_names[data_type])
	}
}

// A vertex descriptor with every attribute of `program` at its location,
// each in a buffer of its own, from the shader's first vertex buffer on, the
// instance attributes' buffers stepping per instance. Strong (+1): the caller
// releases it.
vertex_descriptor :: proc(
	program: ^mln_gfx.Program,
	data_type: proc(data_type: mln_gfx.Attribute_Data_Type) -> mln_gfx.Attribute_Data_Type,
) -> ^MTL.VertexDescriptor {
	descriptor := MTL.VertexDescriptor.alloc()->init()
	first := mln_mtl.testing_first_vertex_buffer(program) or_else 0
	locations := mln_gfx.program_locations(program)
	for location, step, attribute in mln_gfx.program_locations_next(&locations) {
		format, size := vertex_format(data_type(attribute.format))
		buffer_index := first + location
		// The attribute and buffer indices are below 31.
		descriptor_attribute := descriptor->attributes()->objectAtIndexedSubscript(NS.UInteger(location))
		descriptor_attribute->setFormat(format)
		descriptor_attribute->setOffset(0)
		descriptor_attribute->setBufferIndex(NS.UInteger(buffer_index))
		layout := descriptor->layouts()->objectAtIndexedSubscript(NS.UInteger(buffer_index))
		layout->setStride(NS.UInteger(size))
		if step == .Instance {
			layout->setStepFunction(.PerInstance)
		}
	}
	return descriptor
}

// A vertex layout, by name.
Layout :: struct {
	name:       string,
	descriptor: ^MTL.VertexDescriptor, // Strong (+1).
}

// The format of one value instead of two.
narrow :: proc(data_type: mln_gfx.Attribute_Data_Type) -> mln_gfx.Attribute_Data_Type {
	#partial switch data_type {
	case .Float2:
		return .Float
	case .Float4:
		return .Float2
	case:
		return data_type
	}
}

// The format as the program declares it.
declared :: proc(data_type: mln_gfx.Attribute_Data_Type) -> mln_gfx.Attribute_Data_Type {
	return data_type
}

// Builds each shader's render pipeline with a buffer of each attribute its
// program declares: the vertex attributes the MSL reads are all the
// program's, at their locations, in formats Metal can convert to the MSL's
// types. The data-driven attributes also come as one value instead of two
// (source functions instead of composite functions), which leaves the MSL's
// second component 0.
@(test)
shaders__msl_compile_test__pipelines_build_with_the_programs_attributes :: proc(t: ^testing.T) {
	testkit.begin(t)
	device_ := MTL.CreateSystemDefaultDevice() // Strong (+1)
	if !testkit.require_metal(t, device_ != nil) do return
	defer device_->release()
	failures := make([dynamic]string, context.temp_allocator)
	sources_ := sources()
	for program, source in sources_next(&sources_) {
		support.autorelease_scope()
		text, composed := full_source(t, program, source)
		if !composed do return
		properties := program_properties(program)
		read := uniform_properties(text)
		if !testing.expectf(
			t,
			slice.equal(read[:], properties[:]),
			"%s: the properties its MSL reads from uniforms: %v, not %v",
			program.name,
			read,
			properties,
		) {
			return
		}
		layouts := [2]Layout {
			{"declared formats", vertex_descriptor(program, declared)},
			{"single-value formats", vertex_descriptor(program, narrow)},
		}
		defer for layout in layouts {
			layout.descriptor->release()
		}
		for projection in mln_builtins.projection_variants(program) {
			projection_name := mln_gfx.projection_variant_debug_names[projection]
			variants := [2]Variant {
				{fmt.tprintf("%s, no uniforms", projection_name), defines(program, projection, {})},
				{fmt.tprintf("%s, all uniforms", projection_name), defines(program, projection, properties[:])},
			}
			for variant in variants {
				if !pipelines_build(t, device_, program, source, text, variant, layouts, &failures) do return
			}
		}
	}
	testing.expectf(t, len(failures) == 0, "%s", strings.join(failures[:], "\n", context.temp_allocator))
}

// Builds the pipelines of a program's variants, and appends what fails to
// `failures`, in temp memory. False fails the test.
pipelines_build :: proc(
	t: ^testing.T,
	device_: ^MTL.Device,
	program: ^mln_gfx.Program,
	source: ^mln_gfx.Msl_Source,
	text: string,
	variant: Variant,
	layouts: [2]Layout,
	failures: ^[dynamic]string,
) -> bool {
	support.autorelease_scope()
	library, err := compile(device_, text, variant.defines[:], source.fast_math)
	if error, failed := err.?; failed {
		return testing.expectf(t, false, "%s (%s): %s", program.name, variant.name, error)
	}
	defer library->release()
	vertex := new_function(library, source.vertex_main_function)
	if !testing.expectf(t, vertex != nil, "no function %s", source.vertex_main_function) do return false
	defer vertex->release()
	fragment := new_function(library, source.fragment_main_function)
	if !testing.expectf(t, fragment != nil, "no function %s", source.fragment_main_function) do return false
	defer fragment->release()
	// A vertex function without `[[stage_in]]` has no attributes.
	if attributes := vertex->vertexAttributes(); attributes != nil {
		for i in 0 ..< attributes->count() {
			attribute := (^MTL.VertexAttribute)(attributes->objectAtIndex(i))
			if !attribute->isActive() do continue
			if _, _, found := mln_gfx.program_attribute_at(program, int(attribute->attributeIndex())); !found {
				append(
					failures,
					fmt.tprintf(
						"%s (%s): [[attribute(%d)]] %s isn't the program's",
						program.name,
						variant.name,
						attribute->attributeIndex(),
						attribute->name()->odinString(),
					),
				)
			}
		}
	}
	for layout in layouts {
		descriptor := MTL.RenderPipelineDescriptor.alloc()->init()
		defer descriptor->release()
		descriptor->setVertexFunction(vertex)
		descriptor->setFragmentFunction(fragment)
		descriptor->setVertexDescriptor(layout.descriptor)
		// Index 0 of the 8 color attachments.
		descriptor->colorAttachments()->objectAtIndexedSubscript(0)->setPixelFormat(.BGRA8Unorm)
		descriptor->setDepthAttachmentPixelFormat(.Depth32Float_Stencil8)
		descriptor->setStencilAttachmentPixelFormat(.Depth32Float_Stencil8)
		state, error := device_->newRenderPipelineStateWithDescriptor(descriptor)
		if state == nil {
			append(
				failures,
				fmt.tprintf("%s (%s, %s): %s", program.name, variant.name, layout.name, error_description(error)),
			)
			continue
		}
		state->release()
	}
	return true
}

@(test)
shaders__msl_compile_test__the_programs_fit_the_argument_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Metal's argument tables have 31 buffers, 31 vertex attributes and 16
	// samplers.
	sources_ := sources()
	for program, _ in sources_next(&sources_) {
		attributes := 0
		locations := mln_gfx.program_locations(program)
		for _ in mln_gfx.program_locations_next(&locations) {
			attributes += 1
		}
		testing.expectf(t, attributes < 31, "%s", program.name)
		first, has_first := mln_mtl.testing_first_vertex_buffer(program)
		testing.expectf(t, has_first == (attributes > 0), "%s", program.name)
		testing.expectf(t, !has_first || first + attributes <= 31, "%s", program.name)
		testing.expectf(t, len(program.textures) <= 16, "%s", program.name)
	}
}

// What the tests above and gpu_test.odin's shader tables walk is what the
// oracle's do: the programs in their order, their composed MSL, vertex
// descriptors, variants, defines and tables, against testdata/programs.txt.
@(test)
port__shaders__msl_compile_test__the_programs_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	golden, read_err := os.read_entire_file(testkit.package_file("testdata/programs.txt"), context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "programs.txt: %v", read_err) do return
	b := strings.builder_make(context.temp_allocator)
	sources_ := sources()
	for program, source in sources_next(&sources_) {
		text, composed := full_source(t, program, source)
		if !composed do return
		read := uniform_properties(text)
		fmt.sbprintf(
			&b,
			"program %s msl=%d:%016x fast_math=%t vertex=%s fragment=%s first=",
			program.name,
			len(text),
			hash.fnv64a(transmute([]u8)text),
			source.fast_math,
			source.vertex_main_function,
			source.fragment_main_function,
		)
		if first, ok := mln_mtl.testing_first_vertex_buffer(program); ok {
			strings.write_int(&b, first)
		} else {
			strings.write_string(&b, "-")
		}
		fmt.sbprintfln(&b, " properties=%s", strings.join(read[:], ",", context.temp_allocator))
		write_layout(&b, "declared", vertex_descriptor(program, declared))
		write_layout(&b, "single", vertex_descriptor(program, narrow))
		for projection in mln_builtins.projection_variants(program) {
			for all in ([2]bool{false, true}) {
				fmt.sbprintf(&b, "  variant %s defines=", mln_gfx.projection_variant_debug_names[projection])
				for define, i in defines(program, projection, read[:] if all else {}) {
					if i > 0 do strings.write_string(&b, ",")
					strings.write_string(&b, define.name)
					strings.write_string(&b, define.value)
				}
				strings.write_string(&b, " table=")
				key := mln_gfx.program_variant_key(program, program.properties if all else {}, projection)
				write_table(&b, &key, true)
				strings.write_string(&b, "|")
				write_table(&b, &key, false)
				strings.write_string(&b, "\n")
			}
		}
	}
	made, rusts := strings.to_string(b), string(golden)
	line := 1
	for made != rusts {
		ours, _, our_rest := strings.partition(made, "\n")
		theirs, _, their_rest := strings.partition(rusts, "\n")
		if ours != theirs {
			testing.expectf(t, false, "programs.txt:%d:\n%s, not\n%s", line, ours, theirs)
			return
		}
		made, rusts = our_rest, their_rest
		line += 1
	}
}

// Writes the attributes and layouts of `descriptor` as programs.txt has them,
// and releases it.
write_layout :: proc(b: ^strings.Builder, name: string, descriptor: ^MTL.VertexDescriptor) {
	defer descriptor->release()
	fmt.sbprintf(b, "  layout %s", name)
	for location in 0 ..< NS.UInteger(31) {
		attribute := descriptor->attributes()->objectAtIndexedSubscript(location)
		if attribute->format() == .Invalid do continue
		layout := descriptor->layouts()->objectAtIndexedSubscript(attribute->bufferIndex())
		fmt.sbprintf(
			b,
			" %d:%d:%d:%d:%d:%d",
			location,
			uint(attribute->format()),
			attribute->offset(),
			attribute->bufferIndex(),
			layout->stride(),
			uint(layout->stepFunction()),
		)
	}
	strings.write_string(b, "\n")
}

// Writes the shader table of `key` as programs.txt has it.
write_table :: proc(b: ^strings.Builder, key: ^mln_gfx.Shader_Key, has_fragment: bool) {
	table := mln_mtl.testing_shader_table(key, has_fragment, context.temp_allocator)
	for binding, i in table.bindings {
		if i > 0 do strings.write_string(b, ",")
		switch resource in binding.resource {
		case mln_mtl.TESTING_Resource_Global_Index:
			strings.write_string(b, "g")
		case mln_mtl.TESTING_Resource_Buffer:
			fmt.sbprintf(b, "b%d", mln_gfx.buffer_binding_index(mln_gfx.Buffer_Binding(resource)))
		case mln_mtl.TESTING_Resource_Texture:
			fmt.sbprintf(b, "t%d", int(resource))
		case mln_mtl.TESTING_Resource_Sampler:
			fmt.sbprintf(b, "s%d", int(resource))
		}
		slot := binding.slot
		fmt.sbprintf(b, ":%d:%d%d", slot.index, int(slot.vertex), int(slot.fragment))
	}
	strings.write_string(b, ";")
	for read, i in table.reads {
		if i > 0 do strings.write_string(b, ",")
		switch binding in read {
		case mln_gfx.Shader_Binding_Buffer:
			fmt.sbprintf(b, "b%d:%d", mln_gfx.buffer_binding_index(binding.id), binding.min_size)
		case mln_gfx.Shader_Binding_Texture:
			fmt.sbprintf(b, "t%d:%d", int(binding.slot), int(binding.depth_compare))
		}
	}
}

// The helpers above see what they are to report: the compiler's options and
// defines, a source that doesn't compile, a function that isn't there, and an
// attribute that isn't the program's.
@(test)
port__shaders__msl_compile_test__failures_are_reported :: proc(t: ^testing.T) {
	testkit.begin(t)
	device_ := MTL.CreateSystemDefaultDevice() // Strong (+1)
	if !testkit.require_metal(t, device_ != nil) do return
	defer device_->release()
	support.autorelease_scope()

	probe ::
		"#if __METAL_VERSION__ != 240\n#error \"version\"\n#endif\n" +
		"#if FIRST != 1 || SECOND != 2\n#error \"defines\"\n#endif\n" +
		"#if defined(__FAST_MATH__) != FAST\n#error \"fast math\"\n#endif\n" +
		"vertex float4 probe() { return 0.0; }\n"
	for fast_math in ([2]bool{false, true}) {
		library, err := compile(
			device_,
			probe,
			{{"FIRST", "1"}, {"SECOND", "2"}, {"FAST", "1" if fast_math else "0"}},
			fast_math,
		)
		if !testing.expectf(t, err == nil, "fast math %t: %s", fast_math, err.? or_else "") do return
		defer library->release()
		made := new_function(library, "probe")
		testing.expect(t, made != nil, "the probe's function")
		made->release()
		testing.expect(t, new_function(library, "prob") == nil, "a function that isn't there")
	}
	library, err := compile(device_, probe, {}, true)
	testing.expect(t, library == nil, "a source that doesn't compile")
	testing.expectf(t, strings.contains(err.? or_else "", "defines"), "the compiler's error: %s", err.? or_else "")

	// The recorded values are of a build with every layer type.
	when mln_builtins.FEATURE_LAYER_BACKGROUND && mln_builtins.FEATURE_LAYER_FILL {
		// The fills' shaders as those of the background, which has no feature
		// attribute.
		background, fill := &mln_builtins.programs_background, &mln_builtins.programs_fill
		text, composed := full_source(t, fill, fill.sources.msl)
		if !composed do return
		descriptor := vertex_descriptor(background, declared)
		defer descriptor->release()
		failures := make([dynamic]string, context.temp_allocator)
		variant := Variant{"no uniforms", defines(fill, .Mercator, {})}
		layouts := [2]Layout{{"first", descriptor}, {"second", descriptor}}
		if !pipelines_build(t, device_, background, fill.sources.msl, text, variant, layouts, &failures) do return
		joined := strings.join(failures[:], "\n", context.temp_allocator)
		testing.expectf(
			t,
			strings.contains(joined, " (no uniforms): [[attribute(1)]] feature isn't the program's\n"),
			"%s",
			joined,
		)
		testing.expectf(t, !strings.contains(joined, "[[attribute(0)]]"), "%s", joined)
		testing.expectf(t, strings.contains(joined, " (no uniforms, first): "), "%s", joined)
		testing.expectf(t, strings.contains(joined, " (no uniforms, second): "), "%s", joined)
	}
}

// The names end at what no name holds or with the text, sorted, each once.
@(test)
port__shaders__msl_compile_test__uniform_properties_are_a_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := uniform_properties(
		"HAS_UNIFORM_u_b_2Z) HAS_UNIFORM_u_a\n HAS_UNIFORM_u_b_2Z HAS_UNIFORM_v HAS_UNIFORM_u_A9",
	)
	testing.expectf(t, slice.equal(names[:], []string{"A9", "a", "b_2Z"}), "%v", names)
}
