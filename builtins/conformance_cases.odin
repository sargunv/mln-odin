package mln_builtins

// Cases that draw a solid color, most with the background shader, and the
// calls every backend rejects.
//
// A check that doesn't hold returns its message as a `Gpu_Error_Invalid`; the
// callers of `assert_checks_pass`, `foreign_ids` and `custom_layers` expect
// none.

@(require) import "core:fmt" // feature: gpu-conformance
@(require) import "core:mem" // feature: gpu-conformance
@(require) import "core:slice" // feature: gpu-conformance
@(require) import "core:strings" // feature: gpu-conformance
@(require) import "core:sync" // feature: gpu-conformance

@(require) import mln_engine "mln:engine" // feature: gpu-conformance
@(require) import mln_gfx "mln:gfx" // feature: gpu-conformance
@(require) import "mln:support" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	@(private = "file")
	BLACK :: mln_gfx.Rgba{0.0, 0.0, 0.0, 1.0}
	@(private = "file")
	RGBA8 :: mln_gfx.Target_Formats {
		color        = .Rgba8_Unorm,
		sample_count = 1,
	}

	// A color target of `SIZE`, and what the background shader reads to cover
	// it with one color. Free it with `solid_destroy`; its resources stay
	// `gpu`'s.
	@(private = "file")
	Solid :: struct {
		target:   mln_gfx.Texture_Id,
		quad:     mln_gfx.Buffer_Id,
		indices:  mln_gfx.Buffer_Id,
		shader:   mln_gfx.Shader_Id,
		// The background shader's entries, and its bindings of them.
		entries:  [dynamic]mln_gfx.Bind_Group_Entry, // Owned.
		bindings: mln_gfx.Bindings_Id,
		geometry: mln_gfx.Geometry_Id,
		// The background shader, unblended, drawing triangles into an
		// `Rgba8_Unorm` target.
		pipeline: mln_gfx.Pipeline_Id,
	}

	@(private = "file")
	solid_destroy :: proc(self: ^Solid) {
		delete(self.entries)
		self^ = {}
	}

	// A target of `format`, which the background shader covers with `color`,
	// premultiplied. Returns memory from `allocator`; free with
	// `solid_destroy`.
	@(private = "file")
	solid :: proc(
		gpu: ^mln_gfx.Gpu,
		format: mln_gfx.Texture_Format,
		color: [4]f32,
		allocator := context.allocator,
	) -> (
		frame: Solid,
		err: mln_gfx.Gpu_Error,
	) {
		return solid_at(gpu, format, color, tile_matrix(1.0), allocator)
	}

	// `solid`, drawn through `matrix_` instead of over the whole target.
	@(private = "file")
	solid_at :: proc(
		gpu: ^mln_gfx.Gpu,
		format: mln_gfx.Texture_Format,
		color: [4]f32,
		matrix_: [16]f32,
		allocator := context.allocator,
	) -> (
		frame: Solid,
		err: mln_gfx.Gpu_Error,
	) {
		target := target(gpu, format) or_return
		quad, indices := quad(gpu) or_return
		shader := shader_of(gpu, &programs_background) or_return
		projection_ubo := [1]mln_gfx.Projection_UBO{{matrix_ = matrix_}}
		props_ubo := Background_Props_UBO {
			color   = color,
			opacity = 1.0,
		}
		projection := slice.reinterpret([]u8, projection_ubo[:])
		props := mem.ptr_to_bytes(&props_ubo)
		paint := paint_params(gpu) or_return
		projection_buffer := buffer(gpu, .Storage, projection) or_return
		props_buffer := buffer(gpu, .Uniform, props) or_return
		entries := [3]mln_gfx.Bind_Group_Entry {
			paint,
			whole(mln_gfx.PROJECTION_ID, projection_buffer, projection),
			whole(buffer_id_of(&programs_background, "props") or_return, props_buffer, props),
		}
		bindings := mln_gfx.gpu_create_bindings(
			gpu,
			&{label = "background layer", shader = shader, entries = entries[:]},
		) or_return
		geometry := background_geometry(gpu, shader, quad, indices) or_return
		pipeline_desc := background(shader, RGBA8)
		pipeline := mln_gfx.gpu_create_pipeline(gpu, &pipeline_desc) or_return
		frame = {
			target   = target,
			quad     = quad,
			indices  = indices,
			shader   = shader,
			entries  = slice.clone_to_dynamic(entries[:], allocator),
			bindings = bindings,
			geometry = geometry,
			pipeline = pipeline,
		}
		return frame, nil
	}

	// The background shader's geometry of `vertices` and `indices`.
	@(private = "file")
	background_geometry :: proc(
		gpu: ^mln_gfx.Gpu,
		shader: mln_gfx.Shader_Id,
		vertices: mln_gfx.Buffer_Id,
		indices: mln_gfx.Buffer_Id,
	) -> (
		id: mln_gfx.Geometry_Id,
		err: mln_gfx.Gpu_Error,
	) {
		layout := position_layout(&programs_background, context.temp_allocator)
		return mln_gfx.gpu_create_geometry(
			gpu,
			&{shader = shader, vertex_buffers = {vertex_buffer(&layout, vertices, 0)}, index_buffer = indices},
		)
	}

	// `matrix_`, moving what it maps to clip space depth `z`.
	@(private = "file")
	at_depth :: proc(matrix_: [16]f32, z: f32) -> [16]f32 {
		moved := matrix_
		moved[14] = z
		return moved
	}

	// A render target of `SIZE` and `format`, which can be read back.
	@(private = "file")
	target :: proc(
		gpu: ^mln_gfx.Gpu,
		format: mln_gfx.Texture_Format,
	) -> (
		id: mln_gfx.Texture_Id,
		err: mln_gfx.Gpu_Error,
	) {
		return mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "target",
				size = SIZE,
				format = format,
				usage = {render_target = true, copy_src = true},
				sample_count = 1,
			},
		)
	}

	// A pipeline of `shader`, the background shader, unblended, drawing
	// triangles into `targets`. Borrows only `background_layouts`, which live
	// as long as the process.
	@(private = "file")
	background :: proc(shader: mln_gfx.Shader_Id, targets: mln_gfx.Target_Formats) -> mln_gfx.Pipeline_Desc {
		return {
			shader = shader,
			vertex_buffers = background_layouts(),
			state = fixed(mln_gfx.COLOR_MODE_UNBLENDED, stencil_disabled()),
			targets = targets,
		}
	}

	// What `background_layouts` returns, whose attributes live in
	// `support.process_allocator()`.
	@(private = "file")
	background_layout_list: struct {
		once:    sync.Once,
		layouts: [1]mln_gfx.Vertex_Buffer_Layout,
	}

	// The background shader's layout of its vertex buffer, which every
	// pipeline of it here reads. Borrowed: lives as long as the process.
	@(private = "file")
	background_layouts :: proc() -> []mln_gfx.Vertex_Buffer_Layout {
		sync.once_do(&background_layout_list.once, proc() {
			background_layout_list.layouts = {position_layout(&programs_background, support.process_allocator())}
		})
		return background_layout_list.layouts[:]
	}

	// The pass that clears the target to opaque black.
	@(private = "file")
	solid_pass :: proc(self: ^Solid) -> mln_gfx.Pass_Desc {
		return {label = "solid", color = mln_gfx.Color_Attachment{texture = self.target, load = BLACK}}
	}

	// The draw of the quad with `pipeline`.
	@(private = "file")
	solid_draw :: proc(self: ^Solid, pipeline: mln_gfx.Pipeline_Id) -> mln_gfx.Draw {
		return draw(pipeline, self.bindings, self.geometry, 6)
	}

	// Draws `draws` in `solid_pass`, which ends where one fails.
	@(private = "file")
	solid_frame :: proc(self: ^Solid, gpu: ^mln_gfx.Gpu, draws: []mln_gfx.Draw) -> mln_gfx.Gpu_Error {
		pass := solid_pass(self)
		mln_gfx.gpu_begin_pass(gpu, &pass) or_return
		drawn: mln_gfx.Gpu_Error
		for &draw in draws {
			drawn = mln_gfx.gpu_draw(gpu, &draw)
			if drawn != nil {
				break
			}
		}
		mln_gfx.gpu_end_pass(gpu) or_return
		return drawn
	}

	// Whether `err` is the error of a call that breaks a rule.
	@(private = "file")
	invalid :: proc(err: mln_gfx.Gpu_Error) -> bool {
		_, ok := err.(mln_gfx.Gpu_Error_Invalid)
		return ok
	}

	// Nil if `ok`, else the error of a check that doesn't hold.
	@(private = "file")
	check :: proc(ok: bool, message: string) -> mln_gfx.Gpu_Error {
		if ok {
			return nil
		}
		return mln_gfx.Gpu_Error_Invalid(message)
	}

	// Checks that the texel at `x`, `y` of `pixels` is `expected`.
	@(private = "file")
	check_texel :: proc(pixels: []u8, x: u32, y: u32, expected: [4]u8, message: string) -> mln_gfx.Gpu_Error {
		return check_color(texel(pixels, x, y), expected, message)
	}

	// Checks that `color` is `expected`.
	@(private = "file")
	check_color :: proc(color: [4]u8, expected: [4]u8, message: string) -> mln_gfx.Gpu_Error {
		if color == expected {
			return nil
		}
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %v, not %v", message, color, expected))
	}

	// Whether `err` is `Gpu_Error_Unknown_Id` of a resource of the kind `what`.
	@(private = "file")
	unknown_id :: proc(err: mln_gfx.Gpu_Error, what: string) -> bool {
		kind := err.(mln_gfx.Gpu_Error_Unknown_Id) or_return
		return string(kind) == what
	}

	// Whether `err` is the error of destroying a resource in use.
	@(private = "file")
	in_use :: proc(err: mln_gfx.Gpu_Error) -> bool {
		_, ok := err.(mln_gfx.Gpu_Error_In_Use)
		return ok
	}

	// The shader of `program`, which is static, for the flat map, with every
	// attribute per vertex.
	@(private = "file")
	shader_of :: proc(
		gpu: ^mln_gfx.Gpu,
		program: ^mln_gfx.Program,
	) -> (
		id: mln_gfx.Shader_Id,
		err: mln_gfx.Gpu_Error,
	) {
		key := mln_gfx.Shader_Key {
			program = program,
		}
		return mln_gfx.gpu_create_shader(gpu, &key)
	}

	// The pipeline of `shader`, unblended, drawing triangles of `layouts` into
	// an `Rgba8_Unorm` target.
	@(private = "file")
	pipeline_of :: proc(
		gpu: ^mln_gfx.Gpu,
		shader: mln_gfx.Shader_Id,
		layouts: []mln_gfx.Vertex_Buffer_Layout,
	) -> (
		id: mln_gfx.Pipeline_Id,
		err: mln_gfx.Gpu_Error,
	) {
		desc := background(shader, RGBA8)
		desc.vertex_buffers = layouts
		return mln_gfx.gpu_create_pipeline(gpu, &desc)
	}

	// `program`'s attribute `name`, which it has, read as `format` from `offset`.
	@(private = "file")
	attribute_of :: proc(
		program: ^mln_gfx.Program,
		name: string,
		format: mln_gfx.Attribute_Data_Type,
		offset: u32,
	) -> mln_gfx.Vertex_Attribute {
		return {location = location(program, name), format = format, offset = offset}
	}

	// A layout of `attributes`, which it copies into temp memory.
	@(private = "file")
	layout_of :: proc(
		stride: u32,
		step: mln_gfx.Vertex_Step,
		attributes: []mln_gfx.Vertex_Attribute,
	) -> mln_gfx.Vertex_Buffer_Layout {
		return {stride = stride, step = step, attributes = slice.clone_to_dynamic(attributes, context.temp_allocator)}
	}

	// The id of `program`'s buffer `name`. A name that the program lacks fails
	// the check.
	@(private = "file")
	buffer_id_of :: proc(
		program: ^mln_gfx.Program,
		name: string,
	) -> (
		id: mln_gfx.Buffer_Binding,
		err: mln_gfx.Gpu_Error,
	) {
		if found, ok := mln_gfx.program_buffer_id(program, name); ok {
			return found, nil
		}
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s has no buffer %s", program.name, name))
	}

	// The slot of `program`'s texture `name`, as `buffer_id_of` finds a buffer's
	// id.
	@(private = "file")
	texture_slot_of :: proc(
		program: ^mln_gfx.Program,
		name: string,
	) -> (
		slot: mln_gfx.Texture_Slot,
		err: mln_gfx.Gpu_Error,
	) {
		if found, ok := mln_gfx.program_texture_slot(program, name); ok {
			return found, nil
		}
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s has no texture %s", program.name, name))
	}

	// The stencil state that leaves the stencil alone.
	@(private = "file")
	stencil_disabled :: proc() -> mln_gfx.Stencil_State {
		mode := mln_gfx.STENCIL_MODE_DISABLED
		return mln_gfx.stencil_state_from_stencil_mode(&mode)
	}

	// `count` bytes of `value`, in temp memory.
	@(private = "file")
	filled :: proc(value: u8, count: int) -> []u8 {
		bytes_ := make([]u8, count, context.temp_allocator)
		slice.fill(bytes_, value)
		return bytes_
	}

	// Whether each channel of `pixel` is within 3 of `expected`'s: a quarter
	// red and three quarters blue, each rounded at two levels.
	@(private = "file")
	near_color :: proc(pixel: [4]u8, expected: [4]u8) -> bool {
		for channel, i in pixel {
			if abs(int(channel) - int(expected[i])) > 3 {
				return false
			}
		}
		return true
	}

	// Whether every texel of `texels`, four bytes each, is `color`.
	@(private = "file")
	all_texels :: proc(texels: []u8, color: [4]u8) -> bool {
		for pixel in slice.reinterpret([][4]u8, texels) {
			if pixel != color {
				return false
			}
		}
		return true
	}

	// The debug text of `id`, in temp memory.
	@(private = "file")
	resource_id_text :: proc(id: mln_gfx.Resource_Id) -> string {
		b := strings.builder_make(context.temp_allocator)
		mln_gfx.resource_id_debug_format(&b, id)
		return strings.to_string(b)
	}

	// Checks that `gpu` rejects calls that break the rules of
	// gfx/gpu_validation.odin and the calls' own, as `Gpu_Error_Invalid`, and
	// takes the same calls without the fault. Returns the error of a call that
	// should succeed, or of a check that doesn't hold.
	invalid_calls :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		frame := solid(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}) or_return
		defer solid_destroy(&frame)
		solid_frame(&frame, gpu, {solid_draw(&frame, frame.pipeline)}) or_return

		// Bindings bind uniform and storage buffers, over a range inside the
		// buffer, from an aligned offset, and everything their shader reads,
		// once.
		alignment := u64(max(mln_gfx.gpu_caps(gpu).buffer_offset_alignment, 4))
		unit := support.next_multiple_of(u64(size_of(Background_Props_UBO)), alignment)
		uniform := mln_gfx.gpu_create_buffer(gpu, &{label = "uniform", usage = .Uniform, size = 2 * unit}) or_return
		props_id := buffer_id_of(&programs_background, "props") or_return
		shader := frame.shader
		// The error of making bindings of the frame's entries, with `props` instead
		// of the last, the shader's block of that name.
		bindings :: proc(
			gpu: ^mln_gfx.Gpu,
			frame: ^Solid,
			props: ..mln_gfx.Bind_Group_Entry_Buffer,
		) -> mln_gfx.Gpu_Error {
			entries := slice.clone_to_dynamic(frame.entries[:len(frame.entries) - 1], context.temp_allocator)
			for entry in props {
				append(&entries, entry)
			}
			_, err := mln_gfx.gpu_create_bindings(gpu, &{label = "test", shader = frame.shader, entries = entries[:]})
			return err
		}
		bindings(gpu, &frame, {props_id, uniform, unit, unit}) or_return
		check(invalid(bindings(gpu, &frame, {props_id, uniform, unit, unit + 4})), "a range past the buffer") or_return
		check(invalid(bindings(gpu, &frame, {props_id, uniform, unit, 0})), "an empty range") or_return
		check(
			invalid(bindings(gpu, &frame, {props_id, uniform, max(u64) - unit + 1, 2 * unit})),
			"past u64::MAX",
		) or_return
		if alignment > 4 {
			check(invalid(bindings(gpu, &frame, {props_id, uniform, 4, unit})), "an unaligned offset") or_return
		}
		check(invalid(bindings(gpu, &frame, {props_id, frame.quad, 0, 4})), "a vertex buffer") or_return
		check(invalid(bindings(gpu, &frame, {props_id, frame.indices, 0, 4})), "an index buffer") or_return
		check(invalid(bindings(gpu, &frame)), "a buffer the shader reads unbound") or_return
		check(
			invalid(bindings(gpu, &frame, {props_id, uniform, 0, unit}, {props_id, uniform, unit, unit})),
			"one id bound twice",
		) or_return

		// Geometry reads vertex and index buffers of those uses, inside them.
		geometry :: proc(
			gpu: ^mln_gfx.Gpu,
			shader: mln_gfx.Shader_Id,
			vertices: mln_gfx.Buffer_Id,
			offset: u64,
			index_buffer: mln_gfx.Buffer_Id,
		) -> mln_gfx.Gpu_Error {
			_, err := mln_gfx.gpu_create_geometry(
				gpu,
				&{
					shader = shader,
					vertex_buffers = {vertex_buffer(&background_layouts()[0], vertices, offset)},
					index_buffer = index_buffer,
				},
			)
			return err
		}
		check(invalid(geometry(gpu, shader, uniform, 0, frame.indices)), "uniform buffer vertices") or_return
		check(invalid(geometry(gpu, shader, frame.quad, 0, frame.quad)), "vertex buffer indices") or_return
		check(
			invalid(geometry(gpu, shader, frame.quad, 16, frame.indices)),
			"vertices from the end of the buffer",
		) or_return

		// Draws stay inside what they name, which their pipeline was made for.
		past_indices := solid_draw(&frame, frame.pipeline)
		past_indices.first_index = 1
		check(invalid(solid_frame(&frame, gpu, {past_indices})), "indices past the buffer") or_return
		past_elements := solid_draw(&frame, frame.pipeline)
		past_elements.global_index = 1
		check(
			invalid(solid_frame(&frame, gpu, {past_elements})),
			"a global index past the storage buffers' elements",
		) or_return
		depth_desc := background(
			shader,
			{color = .Rgba8_Unorm, depth_stencil = .Depth24_Plus_Stencil8, sample_count = 1},
		)
		depth_pipeline := mln_gfx.gpu_create_pipeline(gpu, &depth_desc) or_return
		check(
			invalid(solid_frame(&frame, gpu, {solid_draw(&frame, depth_pipeline)})),
			"a pipeline for a depth attachment",
		) or_return
		mask := shader_of(gpu, &mln_engine.programs_clipping_mask) or_return
		mask_layouts := [1]mln_gfx.Vertex_Buffer_Layout {
			position_layout(&mln_engine.programs_clipping_mask, context.temp_allocator),
		}
		mask_geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{
				shader = mask,
				vertex_buffers = {vertex_buffer(&mask_layouts[0], frame.quad, 0)},
				index_buffer = frame.indices,
			},
		) or_return
		other_geometry := solid_draw(&frame, frame.pipeline)
		other_geometry.geometry = mask_geometry
		check(invalid(solid_frame(&frame, gpu, {other_geometry})), "geometry of another shader") or_return
		mask_pipeline := pipeline_of(gpu, mask, mask_layouts[:]) or_return
		other_bindings := solid_draw(&frame, mask_pipeline)
		other_bindings.geometry = mask_geometry
		check(invalid(solid_frame(&frame, gpu, {other_bindings})), "bindings of another shader") or_return
		frame_draw := solid_draw(&frame, frame.pipeline)
		check(invalid(mln_gfx.gpu_draw(gpu, &frame_draw)), "a draw outside a pass") or_return

		// A pipeline draws into attachments of its formats, in one pass at a
		// time.
		srgb := target(gpu, .Rgba8_Unorm_Srgb) or_return
		frame_pass := solid_pass(&frame)
		srgb_pass := frame_pass
		srgb_pass.color = mln_gfx.Color_Attachment {
			texture = srgb,
			load    = BLACK,
		}
		mln_gfx.gpu_begin_pass(gpu, &srgb_pass) or_return
		check(
			invalid(mln_gfx.gpu_draw(gpu, &frame_draw)),
			"an Rgba8Unorm pipeline in an Rgba8UnormSrgb pass",
		) or_return
		check(invalid(mln_gfx.gpu_begin_pass(gpu, &frame_pass)), "a pass inside a pass") or_return
		check(invalid(mln_gfx.gpu_flush(gpu, .No)), "a flush inside a pass") or_return
		_, inside_pass := mln_gfx.gpu_read_texture(gpu, frame.target, mln_gfx.texture_region_whole(SIZE))
		check(invalid(inside_pass), "a readback inside a pass") or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		check(invalid(mln_gfx.gpu_end_pass(gpu)), "the end of no pass") or_return
		no_attachments := frame_pass
		no_attachments.color = nil
		check(invalid(mln_gfx.gpu_begin_pass(gpu, &no_attachments)), "a pass without attachments") or_return

		// Writes to a buffer start and end at multiples of 4 bytes, inside it.
		// Each of these would collapse the quad.
		check(
			invalid(mln_gfx.gpu_write_buffer(gpu, frame.quad, 2, filled(0, 12))),
			"a write at an unaligned offset",
		) or_return
		check(
			invalid(mln_gfx.gpu_write_buffer(gpu, frame.quad, 0, filled(0, 14))),
			"a write of an unaligned length",
		) or_return
		check(
			invalid(mln_gfx.gpu_write_buffer(gpu, frame.quad, max(u64) - 3, filled(0, 4))),
			"a write past u64::MAX",
		) or_return

		// Writes reach a sampled texture inside it, with a texel for each of the
		// region's.
		sampled := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "sampled",
				size = {width = 4, height = 4},
				format = .Rgba8_Unorm,
				usage = {sampled = true},
				sample_count = 1,
			},
		) or_return
		texels := filled(255, 2 * 2 * 4)
		region :: proc(x: u32, y: u32) -> mln_gfx.Texture_Region {
			return {x = x, y = y, size = {width = 2, height = 2}}
		}
		mln_gfx.gpu_write_texture(gpu, sampled, region(2, 2), texels) or_return
		check(
			invalid(mln_gfx.gpu_write_texture(gpu, sampled, region(3, 2), texels)),
			"a region past the right edge",
		) or_return
		check(
			invalid(mln_gfx.gpu_write_texture(gpu, sampled, region(2, 3), texels)),
			"a region past the bottom edge",
		) or_return
		check(
			invalid(mln_gfx.gpu_write_texture(gpu, sampled, region(max(u32), 0), texels)),
			"a region past u32::MAX",
		) or_return
		check(invalid(mln_gfx.gpu_write_texture(gpu, sampled, region(0, 0), texels[4:])), "a texel short") or_return
		check(
			invalid(mln_gfx.gpu_write_texture(gpu, frame.target, region(0, 0), texels)),
			"a texture that isn't sampled",
		) or_return

		// The faults drew nothing, and the frame still draws. Scissors extending
		// past the attachment (including past i32::MAX) are clipped rather than
		// rejected or overflowing.
		oversized := solid_draw(&frame, frame.pipeline)
		oversized.dynamic_.scissor = {
			x      = 2,
			y      = 2,
			width  = max(u32),
			height = max(u32),
		}
		solid_frame(&frame, gpu, {oversized}) or_return
		{
			pixels := read(gpu, frame.target) or_return
			defer delete(pixels)
			check_texel(
				pixels[:],
				SIZE.width / 2,
				SIZE.height / 2,
				{255, 0, 0, 255},
				"inside a scissor past the attachment",
			) or_return
			check_texel(pixels[:], 0, 0, {0, 0, 0, 255}, "outside a scissor past the attachment") or_return
		}

		outside := solid_draw(&frame, frame.pipeline)
		outside.dynamic_.scissor = {
			x      = SIZE.width + 4,
			y      = SIZE.height + 4,
			width  = max(u32),
			height = max(u32),
		}
		solid_frame(&frame, gpu, {outside}) or_return
		pixels := read(gpu, frame.target) or_return
		defer delete(pixels)
		check_texel(
			pixels[:],
			SIZE.width / 2,
			SIZE.height / 2,
			{0, 0, 0, 255},
			"a scissor outside the attachment",
		) or_return
		return nil
	}

	// Checks that each of two backends takes only its own ids: every id here is
	// of the first resource of its kind that a backend makes, which another
	// backend's slot map would hand out alike. `first` and `second` are of one
	// backend type. Returns the error of a call that should succeed, or of a
	// check that doesn't hold.
	foreign_ids :: proc(first: ^mln_gfx.Gpu, second: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		theirs := solid(first, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}) or_return
		defer solid_destroy(&theirs)
		ours := solid(second, .Rgba8_Unorm, {0.0, 1.0, 0.0, 1.0}) or_return
		defer solid_destroy(&ours)

		check(
			unknown_id(mln_gfx.gpu_write_buffer(second, theirs.quad, 0, filled(0, 4)), "buffer"),
			"a write to their buffer",
		) or_return
		entries := [1]mln_gfx.Bind_Group_Entry {
			mln_gfx.Bind_Group_Entry_Buffer {
				id = buffer_id_of(&programs_background, "props") or_return,
				buffer = theirs.quad,
				size = 4,
			},
		}
		_, bindings_err := mln_gfx.gpu_create_bindings(
			second,
			&{label = "theirs", shader = ours.shader, entries = entries[:]},
		)
		check(unknown_id(bindings_err, "buffer"), "bindings of their buffer") or_return
		_, bindings_err = mln_gfx.gpu_create_bindings(
			second,
			&{label = "theirs", shader = theirs.shader, entries = ours.entries[:]},
		)
		check(unknown_id(bindings_err, "shader"), "bindings of their shader") or_return
		pipeline_desc := background(theirs.shader, RGBA8)
		_, pipeline_err := mln_gfx.gpu_create_pipeline(second, &pipeline_desc)
		check(unknown_id(pipeline_err, "shader"), "a pipeline of their shader") or_return
		_, geometry_err := background_geometry(second, ours.shader, theirs.quad, ours.indices)
		check(unknown_id(geometry_err, "buffer"), "geometry of their buffer") or_return
		check(
			unknown_id(solid_frame(&ours, second, {solid_draw(&ours, theirs.pipeline)}), "pipeline"),
			"their pipeline",
		) or_return
		their_bindings := solid_draw(&ours, ours.pipeline)
		their_bindings.bindings = theirs.bindings
		check(unknown_id(solid_frame(&ours, second, {their_bindings}), "bindings"), "their bindings") or_return
		their_geometry := solid_draw(&ours, ours.pipeline)
		their_geometry.geometry = theirs.geometry
		check(unknown_id(solid_frame(&ours, second, {their_geometry}), "geometry"), "their geometry") or_return
		their_target := solid_pass(&ours)
		their_target.color = mln_gfx.Color_Attachment {
			texture = theirs.target,
			load    = mln_gfx.Load_Op_Load{},
		}
		check(unknown_id(mln_gfx.gpu_begin_pass(second, &their_target), "texture"), "their target") or_return

		// Destroying their ids destroys nothing of either.
		for id in ([6]mln_gfx.Resource_Id{theirs.quad, theirs.bindings, theirs.geometry, theirs.pipeline, theirs.shader, theirs.target}) {
			if err := mln_gfx.gpu_destroy(second, id); err != nil {
				return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("their %s", resource_id_text(id)))
			}
		}
		solid_frame(&theirs, first, {solid_draw(&theirs, theirs.pipeline)}) or_return
		solid_frame(&ours, second, {solid_draw(&ours, ours.pipeline)}) or_return
		their_pixels := read(first, theirs.target) or_return
		defer delete(their_pixels)
		check_texel(their_pixels[:], 0, 0, {255, 0, 0, 255}, "their frame") or_return
		our_pixels := read(second, ours.target) or_return
		defer delete(our_pixels)
		check_texel(our_pixels[:], 0, 0, {0, 255, 0, 255}, "our frame") or_return
		return nil
	}

	// The texels of `target`, of `SIZE`, once the work recorded so far is
	// done. Fails with `Gpu_Error_Invalid` where there isn't a texel for each
	// pixel. Returns memory from `allocator`; free with `delete`.
	@(private)
	read :: proc(
		gpu: ^mln_gfx.Gpu,
		target: mln_gfx.Texture_Id,
		allocator := context.allocator,
	) -> (
		pixels: [dynamic]u8,
		err: mln_gfx.Gpu_Error,
	) {
		pixels = mln_gfx.read_texels(gpu, target, mln_gfx.texture_region_whole(SIZE), allocator) or_return
		if len(pixels) != int(SIZE.width * SIZE.height * 4) {
			err = mln_gfx.Gpu_Error_Invalid(
				fmt.tprintf("a texel for each pixel: %d bytes, not %d", len(pixels), SIZE.width * SIZE.height * 4),
			)
			delete(pixels)
			return nil, err
		}
		return pixels, nil
	}

	// The texel at `x`, `y` of `pixels`, a read back of a target of `SIZE`.
	@(private)
	texel :: proc(pixels: []u8, x: u32, y: u32) -> [4]u8 {
		i := int((y * SIZE.width + x) * 4)
		return {pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]}
	}

	// Checks that `mln_gfx.Blend_Function_Replace` writes a translucent color
	// as it is, over opaque black. Returns the error of a call that should
	// succeed, or of a check that doesn't hold.
	transparent_replace :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		frame := solid(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 0.6}) or_return
		defer solid_destroy(&frame)
		solid_frame(&frame, gpu, {solid_draw(&frame, frame.pipeline)}) or_return
		pixels := read(gpu, frame.target) or_return
		defer delete(pixels)
		check_texel(
			pixels[:],
			SIZE.width / 2,
			SIZE.height / 2,
			{255, 0, 0, 153},
			"not blended with the black",
		) or_return
		return nil
	}

	// Checks that `mln_gfx.Blend_Function_Max` keeps, in each channel, the
	// greater of what two draws drew and of the opaque black they drew over.
	// Returns the error of a call that should succeed, or of a check that
	// doesn't hold.
	max_blend :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		first := solid(gpu, .Rgba8_Unorm, {0.2, 0.8, 0.0, 0.4}) or_return
		defer solid_destroy(&first)
		second := solid(gpu, .Rgba8_Unorm, {0.6, 0.4, 0.0, 0.2}) or_return
		defer solid_destroy(&second)
		draws: [2]mln_gfx.Draw
		for frame, i in ([2]^Solid{&first, &second}) {
			desc := background(frame.shader, RGBA8)
			desc.state = fixed(mln_gfx.COLOR_MODE_MAX, stencil_disabled())
			draws[i] = solid_draw(frame, mln_gfx.gpu_create_pipeline(gpu, &desc) or_return)
		}
		solid_frame(&first, gpu, draws[:]) or_return
		pixels := read(gpu, first.target) or_return
		defer delete(pixels)
		check_texel(
			pixels[:],
			SIZE.width / 2,
			SIZE.height / 2,
			{153, 204, 0, 255},
			"the greatest of each channel",
		) or_return
		return nil
	}

	// Checks that a backend draws a triangle strip, a triangle fan and a line
	// loop as they are, or fails to make the pipeline with
	// `Gpu_Error_Unsupported`: the fan covers the target, as the strip does,
	// and the loop's last segment closes it. Returns the error of a call that
	// should succeed, or of a check that doesn't hold.
	topologies :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		frame := solid(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}) or_return
		defer solid_destroy(&frame)
		e := support.saturating_cast(i16, EXTENT)
		fan_corners := [4][2]i16{{0, 0}, {e, 0}, {e, e}, {0, e}}
		fan := buffer(gpu, .Vertex, slice.reinterpret([]u8, fan_corners[:])) or_return
		// Through the centers of pixels (32, 8), (48, 16) and (32, 24), so that
		// the closing segment lights column 32 and nothing else does.
		line_loop_corners := [3][2]i16{{4160, 2176}, {6208, 4224}, {4160, 6272}}
		line_loop := buffer(gpu, .Vertex, slice.reinterpret([]u8, line_loop_corners[:])) or_return
		in_order_indices := [4]u16{0, 1, 2, 3}
		in_order := buffer(gpu, .Index, slice.reinterpret([]u8, in_order_indices[:])) or_return
		red := [4]u8{255, 0, 0, 255}
		Case :: struct {
			primitive: mln_gfx.Draw_Mode_Type,
			vertices:  mln_gfx.Buffer_Id,
			count:     u32,
		}
		for c in ([3]Case{{.Triangle_Strip, frame.quad, 4}, {.Triangle_Fan, fan, 4}, {.Line_Loop, line_loop, 3}}) {
			desc := background(frame.shader, RGBA8)
			desc.state.primitive = c.primitive
			pipeline, pipeline_err := mln_gfx.gpu_create_pipeline(gpu, &desc)
			if _, ok := pipeline_err.(mln_gfx.Gpu_Error_Unsupported); ok {
				continue
			}
			if pipeline_err != nil {
				return pipeline_err
			}
			geometry := background_geometry(gpu, frame.shader, c.vertices, in_order) or_return
			solid_frame(&frame, gpu, {draw(pipeline, frame.bindings, geometry, c.count)}) or_return
			pixels := read(gpu, frame.target) or_return
			defer delete(pixels)
			if c.primitive == .Line_Loop {
				check_texel(pixels[:], 32, 16, red, "the segment that closes the loop") or_return
				continue
			}
			right, bottom := SIZE.width - 1, SIZE.height - 1
			for at in ([5][2]u32{{0, 0}, {right, 0}, {0, bottom}, {right, bottom}, {right / 2, bottom / 2}}) {
				check_texel(
					pixels[:],
					at.x,
					at.y,
					red,
					fmt.tprintf("%s covers (%d, %d)", mln_gfx.draw_mode_type_debug_names[c.primitive], at.x, at.y),
				) or_return
			}
		}
		return nil
	}

	// Checks that a pipeline draws into a pass with a depth attachment and no
	// color one: a depth-only pass writes depth over the left half, nearer
	// than the background, and a pass that loads it draws the background only
	// where its depth test passes. Returns the error of a call that should
	// succeed, or of a check that doesn't hold.
	depth_only :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		depth := mln_gfx.gpu_create_texture(
			gpu,
			&{label = "depth", size = SIZE, format = .Depth32_Float, usage = {render_target = true}, sample_count = 1},
		) or_return
		frame := solid_at(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}, at_depth(tile_matrix(1.0), 0.5)) or_return
		defer solid_destroy(&frame)
		left := solid_at(gpu, .Rgba8_Unorm, {}, at_depth(tile_matrix(0.0), 0.25)) or_return
		defer solid_destroy(&left)

		// The left half at depth 0.25, writing no color.
		depth_desc := background(left.shader, {depth_stencil = .Depth32_Float, sample_count = 1})
		depth_desc.state.color_mask = {}
		depth_desc.state.depth = {
			compare = .Always,
			write   = true,
		}
		depth_pipeline := mln_gfx.gpu_create_pipeline(gpu, &depth_desc) or_return
		mln_gfx.gpu_begin_pass(
			gpu,
			&{label = "depth only", depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth, .Store)},
		) or_return
		left_draw := solid_draw(&left, depth_pipeline)
		mln_gfx.gpu_draw(gpu, &left_draw) or_return
		mln_gfx.gpu_end_pass(gpu) or_return

		// The background at depth 0.5, where it is nearer than what the depth
		// holds: the right half, which the depth-only pass left cleared.
		desc := background(frame.shader, {color = .Rgba8_Unorm, depth_stencil = .Depth32_Float, sample_count = 1})
		desc.state.depth = {
			compare = .Less,
		}
		tested := mln_gfx.gpu_create_pipeline(gpu, &desc) or_return
		tested_pass := solid_pass(&frame)
		tested_pass.depth_stencil = mln_gfx.depth_stencil_attachment_loaded(depth)
		mln_gfx.gpu_begin_pass(gpu, &tested_pass) or_return
		tested_draw := solid_draw(&frame, tested)
		mln_gfx.gpu_draw(gpu, &tested_draw) or_return
		mln_gfx.gpu_end_pass(gpu) or_return

		pixels := read(gpu, frame.target) or_return
		defer delete(pixels)
		red, black := [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 0, 255}
		for y in ([3]u32{0, SIZE.height / 2, SIZE.height - 1}) {
			check_texel(pixels[:], 0, y, black, "the depth-only pass's half is nearer") or_return
			check_texel(pixels[:], SIZE.width / 2 - 1, y, black, "up to the middle") or_return
			check_texel(pixels[:], SIZE.width / 2, y, red, "the other half keeps the cleared depth") or_return
			check_texel(pixels[:], SIZE.width - 1, y, red, "up to the right edge") or_return
		}
		return nil
	}

	// Checks rendering into a sampled `Depth16_Unorm` texture in a depth-only
	// pass and sampling it with a hardware comparison sampler
	// (`mln_gfx.Texture_Read.Depth_Compare`) respecting
	// `mln_gfx.Caps.framebuffer_origin`. Returns the error of a call that
	// should succeed, or of a check that doesn't hold.
	depth_compare :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		caps := mln_gfx.gpu_caps(gpu)^
		depth := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "shadow depth",
				size = SIZE,
				format = .Depth16_Unorm,
				usage = {sampled = true, render_target = true, copy_src = false},
				sample_count = 1,
			},
		) or_return
		// Top-left quadrant in NDC: x in [-1, 0], y in [0, 1], at depth 0.25.
		clip_z: f32 = 0.25 if caps.clip_depth == .Zero_To_One else -0.5
		s := 1.0 / EXTENT
		top_left_matrix := [16]f32{s, 0.0, 0.0, 0.0, 0.0, -s, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, -1.0, 1.0, clip_z, 1.0}
		caster := solid_at(gpu, .Rgba8_Unorm, {}, top_left_matrix) or_return
		defer solid_destroy(&caster)
		depth_desc := background(caster.shader, {depth_stencil = .Depth16_Unorm, sample_count = 1})
		depth_desc.state.color_mask = {}
		depth_desc.state.depth = {
			compare = .Less_Equal,
			write   = true,
		}
		depth_pipeline := mln_gfx.gpu_create_pipeline(gpu, &depth_desc) or_return

		mln_gfx.gpu_begin_pass(
			gpu,
			&{label = "shadow depth pass", depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth, .Store)},
		) or_return
		caster_draw := solid_draw(&caster, depth_pipeline)
		mln_gfx.gpu_draw(gpu, &caster_draw) or_return
		mln_gfx.gpu_end_pass(gpu) or_return

		shader := shader_of(gpu, &programs_depth_compare) or_return
		sampler_state := mln_gfx.SAMPLER_STATE_DEFAULT
		sampler_state.filter = .Linear
		sampler_state.compare = .Less_Equal
		sampler := mln_gfx.gpu_create_sampler(gpu, sampler_state) or_return
		plain_sampler := mln_gfx.gpu_create_sampler(gpu, mln_gfx.SAMPLER_STATE_DEFAULT) or_return
		slot := texture_slot_of(&programs_depth_compare, "shadow") or_return
		_, wrong_sampler := mln_gfx.gpu_create_bindings(
			gpu,
			&{
				label = "wrong sampler",
				shader = shader,
				entries = {mln_gfx.Bind_Group_Entry_Texture{slot = slot, texture = depth, sampler = plain_sampler}},
			},
		)
		check(invalid(wrong_sampler), "a depth-compare slot rejects a non-comparison sampler") or_return
		bindings := mln_gfx.gpu_create_bindings(
			gpu,
			&{
				label = "shadow bindings",
				shader = shader,
				entries = {mln_gfx.Bind_Group_Entry_Texture{slot = slot, texture = depth, sampler = sampler}},
			},
		) or_return

		v_of :: proc(origin: mln_gfx.Framebuffer_Origin, y: f32) -> f32 {
			return 0.5 - 0.5 * y if origin == .Top_Left else 0.5 + 0.5 * y
		}
		bottom_v, top_v := v_of(caps.framebuffer_origin, -1.0), v_of(caps.framebuffer_origin, 1.0)
		vertices := [4][4]f32 {
			{-1.0, -1.0, 0.0, bottom_v},
			{1.0, -1.0, 1.0, bottom_v},
			{1.0, 1.0, 1.0, top_v},
			{-1.0, 1.0, 0.0, top_v},
		}
		vbuf := buffer(gpu, .Vertex, slice.reinterpret([]u8, vertices[:])) or_return
		indices := [6]u16{0, 1, 2, 0, 2, 3}
		ibuf := buffer(gpu, .Index, slice.reinterpret([]u8, indices[:])) or_return
		layouts := [1]mln_gfx.Vertex_Buffer_Layout {
			layout_of(size_of([4]f32), .Vertex, {attribute_of(&programs_depth_compare, "pos_uv", .Float4, 0)}),
		}
		geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{shader = shader, vertex_buffers = {vertex_buffer(&layouts[0], vbuf, 0)}, index_buffer = ibuf},
		) or_return
		pipeline := pipeline_of(gpu, shader, layouts[:]) or_return
		out := target(gpu, .Rgba8_Unorm) or_return
		mln_gfx.gpu_begin_pass(
			gpu,
			&{label = "shadow sample", color = mln_gfx.Color_Attachment{texture = out, load = BLACK}},
		) or_return
		sample := draw(pipeline, bindings, geometry, 6)
		mln_gfx.gpu_draw(gpu, &sample) or_return
		mln_gfx.gpu_end_pass(gpu) or_return

		pixels := read(gpu, out) or_return
		defer delete(pixels)
		black, white := [4]u8{0, 0, 0, 255}, [4]u8{255, 255, 255, 255}
		q1x, q3x := SIZE.width / 4, SIZE.width * 3 / 4
		q1y, q3y := SIZE.height / 4, SIZE.height * 3 / 4
		check_texel(pixels[:], q1x, q1y, black, "top-left quadrant is shadowed (0.5 > 0.25)") or_return
		check_texel(pixels[:], q3x, q1y, white, "top-right quadrant is lit (0.5 <= 1.0)") or_return
		check_texel(pixels[:], q1x, q3y, white, "bottom-left quadrant is lit (0.5 <= 1.0)") or_return
		check_texel(pixels[:], q3x, q3y, white, "bottom-right quadrant is lit (0.5 <= 1.0)") or_return
		return nil
	}

	// Checks `mln_gfx.gpu_clear_stencil` on a backend that clears the stencil
	// inside a pass (`Stencil_Clear_Method.Command`); passes on others. The
	// left half is drawn at depth 0.25 with stencil 1, the stencil cleared to
	// 0 in the same pass, and then the background at depth 0.5 where the
	// stencil is 0 and the depth held is no farther: the left half alone, as
	// the clear zeroed its stencil and kept its depth. A clear outside a pass
	// fails. Returns the error of a call that should succeed, or of a check
	// that doesn't hold.
	stencil_cleared_in_pass :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		if mln_gfx.gpu_caps(gpu).stencil_clear != .Command {
			return nil
		}
		check(invalid(mln_gfx.gpu_clear_stencil(gpu, 0)), "a stencil clear outside a pass") or_return
		format := mln_gfx.Texture_Format.Depth24_Plus_Stencil8
		depth_stencil := mln_gfx.gpu_create_texture(
			gpu,
			&{label = "depth-stencil", size = SIZE, format = format, usage = {render_target = true}, sample_count = 1},
		) or_return
		targets := mln_gfx.Target_Formats {
			color         = .Rgba8_Unorm,
			depth_stencil = format,
			sample_count  = 1,
		}
		frame := solid_at(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}, at_depth(tile_matrix(1.0), 0.5)) or_return
		defer solid_destroy(&frame)
		left := solid_at(gpu, .Rgba8_Unorm, {}, at_depth(tile_matrix(0.0), 0.25)) or_return
		defer solid_destroy(&left)

		// The left half at depth 0.25 and stencil 1, writing no color.
		marking_desc := background(left.shader, targets)
		marking_desc.state.color_mask = {}
		marking_desc.state.depth = {
			compare = .Always,
			write   = true,
		}
		marking_desc.state.stencil = {
			test       = mln_gfx.Test_Always{},
			write_mask = 0xFF,
			fail       = .Keep,
			depth_fail = .Keep,
			pass       = .Replace,
		}
		marking := mln_gfx.gpu_create_pipeline(gpu, &marking_desc) or_return
		// The background where the stencil is 0 and its depth no nearer than
		// what the depth holds.
		tested_desc := background(frame.shader, targets)
		tested_desc.state.depth = {
			compare = .Greater_Equal,
		}
		tested_desc.state.stencil = {
			test = mln_gfx.Test_Equal{mask = 0xFF},
			fail = .Keep,
			depth_fail = .Keep,
			pass = .Keep,
		}
		tested := mln_gfx.gpu_create_pipeline(gpu, &tested_desc) or_return

		pass := solid_pass(&frame)
		pass.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard)
		mln_gfx.gpu_begin_pass(gpu, &pass) or_return
		mark := solid_draw(&left, marking)
		mark.dynamic_.stencil_reference = 1
		drawn := mln_gfx.gpu_draw(gpu, &mark)
		if drawn == nil {
			drawn = mln_gfx.gpu_clear_stencil(gpu, 0)
		}
		if drawn == nil {
			tested_draw := solid_draw(&frame, tested)
			drawn = mln_gfx.gpu_draw(gpu, &tested_draw)
		}
		mln_gfx.gpu_end_pass(gpu) or_return
		if drawn != nil {
			return drawn
		}

		pixels := read(gpu, frame.target) or_return
		defer delete(pixels)
		red, black := [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 0, 255}
		for y in ([3]u32{0, SIZE.height / 2, SIZE.height - 1}) {
			check_texel(pixels[:], 0, y, red, "the cleared stencil and kept depth pass the left half") or_return
			check_texel(pixels[:], SIZE.width / 2 - 1, y, red, "up to the middle") or_return
			check_texel(pixels[:], SIZE.width / 2, y, black, "the other half keeps the cleared depth") or_return
			check_texel(pixels[:], SIZE.width - 1, y, black, "up to the right edge") or_return
		}
		return nil
	}

	// Red, green, blue and white: the texels of a 2×2 texture, row by row from
	// the top.
	@(private = "file")
	QUADRANTS :: [4][4]u8{{255, 0, 0, 255}, {0, 255, 0, 255}, {0, 0, 255, 255}, {255, 255, 255, 255}}

	// Checks that a vertex stage reads a texture by texel after a write to it:
	// `vertex_texels` of a sampled texture that `QUADRANTS` are written to, in
	// the same flush. Returns the error of a call that should succeed, or of a
	// check that doesn't hold.
	written_vertex_texels :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		size := mln_gfx.Size {
			width  = 2,
			height = 2,
		}
		texture := mln_gfx.gpu_create_texture(
			gpu,
			&{label = "written", size = size, format = .Rgba8_Unorm, usage = {sampled = true}, sample_count = 1},
		) or_return
		quadrants := QUADRANTS
		mln_gfx.gpu_write_texture(
			gpu,
			texture,
			mln_gfx.texture_region_whole(size),
			slice.reinterpret([]u8, quadrants[:]),
		) or_return
		pixels := vertex_texels(gpu, texture) or_return
		defer delete(pixels)
		return check_vertex_texels(pixels[:], QUADRANTS)
	}

	// Checks that a vertex stage reads a texture by texel after a pass draws
	// into it: `vertex_texels` of a 2×2 render target that a pass clears to
	// blue and draws red into the left column of, in the same flush. (A
	// backend may store what a pass draws bottom row first, so the rows are
	// alike.) Returns the error of a call that should succeed, or of a check
	// that doesn't hold.
	drawn_vertex_texels :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		size := mln_gfx.Size {
			width  = 2,
			height = 2,
		}
		texture := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "drawn",
				size = size,
				format = .Rgba8_Unorm,
				usage = {sampled = true, render_target = true},
				sample_count = 1,
			},
		) or_return
		red_frame := solid_at(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}, tile_matrix(0.0)) or_return
		defer solid_destroy(&red_frame)
		mln_gfx.gpu_begin_pass(
			gpu,
			&{label = "drawn", color = mln_gfx.Color_Attachment{texture = texture, load = {0.0, 0.0, 1.0, 1.0}}},
		) or_return
		red_draw := solid_draw(&red_frame, red_frame.pipeline)
		red_draw.dynamic_.scissor = {
			x      = 0,
			y      = 0,
			width  = size.width,
			height = size.height,
		}
		mln_gfx.gpu_draw(gpu, &red_draw) or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		red, blue := [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 255, 255}
		pixels := vertex_texels(gpu, texture) or_return
		defer delete(pixels)
		return check_vertex_texels(pixels[:], {red, blue, red, blue})
	}

	// The texels of a target of `SIZE` that the vertex texel shader draws
	// `texture`, of 2×2 texels, into: a quad over each quarter of the target,
	// whose vertices read the color of the texel there, so that each quarter
	// has the color of its texel. Returns memory from `allocator`; free with
	// `delete`.
	@(private = "file")
	vertex_texels :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		allocator := context.allocator,
	) -> (
		pixels: [dynamic]u8,
		err: mln_gfx.Gpu_Error,
	) {
		target := target(gpu, .Rgba8_Unorm) or_return
		shader := shader_of(gpu, &programs_vertex_texel) or_return
		sampler := mln_gfx.gpu_create_sampler(gpu, mln_gfx.SAMPLER_STATE_DEFAULT) or_return
		// GL's shaders declare the projection block, which must be bound though
		// this shader doesn't read it.
		projection_ubo: [1]mln_gfx.Projection_UBO
		projection := slice.reinterpret([]u8, projection_ubo[:])
		projection_buffer := buffer(gpu, .Storage, projection) or_return
		bindings := mln_gfx.gpu_create_bindings(
			gpu,
			&{
				label = "vertex texels",
				shader = shader,
				entries = {
					mln_gfx.Bind_Group_Entry_Texture {
						slot = texture_slot_of(&programs_vertex_texel, "image") or_return,
						texture = texture,
						sampler = sampler,
					},
					whole(mln_gfx.PROJECTION_ID, projection_buffer, projection),
				},
			},
		) or_return

		// Each vertex is its clip position, then the texel it reads.
		vertices := make([dynamic][4]i16, context.temp_allocator)
		indices := make([dynamic]u16, context.temp_allocator)
		// Each row, and each column, as a texel and the clip position it starts at.
		for row in ([2][2]i16{{0, 0}, {1, -1}}) {
			for column in ([2][2]i16{{0, -1}, {1, 0}}) {
				first := u16(len(vertices))
				for i in ([6]u16{0, 1, 2, 1, 2, 3}) {
					append(&indices, first + i)
				}
				for d in ([4][2]i16{{0, 0}, {1, 0}, {0, 1}, {1, 1}}) {
					append(&vertices, [4]i16{column[1] + d.x, row[1] + d.y, column[0], row[0]})
				}
			}
		}
		vertex_buffer_ := buffer(gpu, .Vertex, slice.reinterpret([]u8, vertices[:])) or_return
		index_count := u32(len(indices))
		index_buffer := buffer(gpu, .Index, slice.reinterpret([]u8, indices[:])) or_return
		layouts := [1]mln_gfx.Vertex_Buffer_Layout {
			layout_of(8, .Vertex, {attribute_of(&programs_vertex_texel, "pos_texel", .Short4, 0)}),
		}
		geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{
				shader = shader,
				vertex_buffers = {vertex_buffer(&layouts[0], vertex_buffer_, 0)},
				index_buffer = index_buffer,
			},
		) or_return
		pipeline := pipeline_of(gpu, shader, layouts[:]) or_return
		mln_gfx.gpu_begin_pass(
			gpu,
			&{label = "vertex texels", color = mln_gfx.Color_Attachment{texture = target, load = BLACK}},
		) or_return
		quads := draw(pipeline, bindings, geometry, index_count)
		mln_gfx.gpu_draw(gpu, &quads) or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		return read(gpu, target, allocator)
	}

	// Checks that each quarter of `pixels`, the texels of `vertex_texels`, has
	// the color of its texel of `texels`, row by row from the top. Returns the
	// error of a check that doesn't hold.
	@(private = "file")
	check_vertex_texels :: proc(pixels: []u8, texels: [4][4]u8) -> mln_gfx.Gpu_Error {
		texels := texels
		half_width, half_height := SIZE.width / 2, SIZE.height / 2
		for y in 0 ..< SIZE.height {
			for x in 0 ..< SIZE.width {
				expected := texels[y / half_height * 2 + x / half_width]
				if read := texel(pixels, x, y); read != expected {
					return mln_gfx.Gpu_Error_Invalid(
						fmt.tprintf("the texel the vertices at (%d, %d) read: %v, not %v", x, y, read, expected),
					)
				}
			}
		}
		return nil
	}

	// Checks that a mipmapped render target's mips are made of what a pass
	// drew into level 0, and that a trilinear, anisotropic sampler reads them:
	// `columns` of a mipmapped texture and of one without mips, each sampled
	// at a quarter of its size by `minified`. The mipmapped one reads as the
	// average of its texels, its level 2, and through a sampler without mips
	// as the texels at its center, as the texture without mips does through
	// either. Its mips leave level 0 as the pass drew it, and the texture
	// without mips has none to make. Returns the error of a call that should
	// succeed, or of a check that doesn't hold.
	mipmapped_targets :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		return mipmapped_targets_of(gpu, .Rgba8_Unorm)
	}

	// `mipmapped_targets` with textures of `format`, `Rgba8_Unorm` or
	// `Bgra8_Unorm`, for a backend that makes the mips of one format otherwise
	// than those of another. Returns the error of a call that should succeed,
	// or of a check that doesn't hold.
	mipmapped_targets_of :: proc(gpu: ^mln_gfx.Gpu, format: mln_gfx.Texture_Format) -> mln_gfx.Gpu_Error {
		mipmapped := columns(gpu, true, format) or_return
		mln_gfx.gpu_generate_mipmaps(gpu, mipmapped) or_return
		plain := columns(gpu, false, format) or_return
		check(invalid(mln_gfx.gpu_generate_mipmaps(gpu, plain)), "the mips of a texture without them") or_return

		trilinear := mln_gfx.SAMPLER_STATE_DEFAULT
		trilinear.filter = .Linear
		trilinear.max_anisotropy = 16
		trilinear.mipmapped = true
		bilinear := mln_gfx.SAMPLER_STATE_DEFAULT
		bilinear.filter = .Linear
		average := minified(gpu, mipmapped, trilinear) or_return
		check(near_color(average, {64, 0, 191, 255}), fmt.tprintf("the mips' average, %v", average)) or_return
		blue := [4]u8{0, 0, 255, 255}
		check_color(
			minified(gpu, mipmapped, bilinear) or_return,
			blue,
			"level 0 through a sampler without mips",
		) or_return
		check_color(minified(gpu, plain, trilinear) or_return, blue, "a texture without mips") or_return
		check_color(minified(gpu, plain, bilinear) or_return, blue, "a texture and a sampler without mips") or_return

		size := mln_gfx.Size {
			width  = 4,
			height = 4,
		}
		level := mln_gfx.read_texels(gpu, mipmapped, mln_gfx.texture_region_whole(size)) or_return
		defer delete(level)
		for pixel, index in slice.reinterpret([][4]u8, level[:]) {
			expected := [4]u8{255, 0, 0, 255} if index % 4 == 0 else blue
			// The texture's own bytes, blue first in a BGRA format.
			if format == .Bgra8_Unorm {
				expected = expected.bgra
			}
			check_color(pixel, expected, fmt.tprintf("texel %d of level 0", index)) or_return
		}
		return nil
	}

	// Checks that the mips of a texture that writes fill, which no pass draws
	// into, are made of what the writes left in level 0, as
	// `mipmapped_targets` checks a render target's: a 4×4 texture written as
	// `columns` draws one, sampled at a quarter of its size by `minified`,
	// reads as the average of its texels through a trilinear, anisotropic
	// sampler, and as the texels at its center through one without mips. A
	// second write and generation replace the mips with those of the second
	// write's texels. Returns the error of a call that should succeed, or of a
	// check that doesn't hold.
	mipmapped_writes :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		size := mln_gfx.Size {
			width  = 4,
			height = 4,
		}
		texture := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "written columns",
				size = size,
				format = .Rgba8_Unorm,
				usage = {sampled = true},
				mipmapped = true,
				sample_count = 1,
			},
		) or_return
		red, green, blue := [4]u8{255, 0, 0, 255}, [4]u8{0, 255, 0, 255}, [4]u8{0, 0, 255, 255}
		columns: [16][4]u8
		for &column, index in columns {
			column = red if index % 4 == 0 else blue
		}
		mln_gfx.gpu_write_texture(
			gpu,
			texture,
			mln_gfx.texture_region_whole(size),
			slice.reinterpret([]u8, columns[:]),
		) or_return
		mln_gfx.gpu_generate_mipmaps(gpu, texture) or_return

		trilinear := mln_gfx.SAMPLER_STATE_DEFAULT
		trilinear.filter = .Linear
		trilinear.max_anisotropy = 16
		trilinear.mipmapped = true
		bilinear := mln_gfx.SAMPLER_STATE_DEFAULT
		bilinear.filter = .Linear
		average := minified(gpu, texture, trilinear) or_return
		check(near_color(average, {64, 0, 191, 255}), fmt.tprintf("the mips' average, %v", average)) or_return
		check_color(
			minified(gpu, texture, bilinear) or_return,
			blue,
			"level 0 through a sampler without mips",
		) or_return

		greens: [16][4]u8
		slice.fill(greens[:], green)
		mln_gfx.gpu_write_texture(
			gpu,
			texture,
			mln_gfx.texture_region_whole(size),
			slice.reinterpret([]u8, greens[:]),
		) or_return
		mln_gfx.gpu_generate_mipmaps(gpu, texture) or_return
		check_color(minified(gpu, texture, trilinear) or_return, green, "the mips of the second write") or_return
		return nil
	}

	// A 4×4 texture of `format`, with mips if `mipmapped`, that a pass clears
	// to blue and draws red into the left column of. (A backend may store what
	// a pass draws bottom row first, so the rows are alike.)
	@(private = "file")
	columns :: proc(
		gpu: ^mln_gfx.Gpu,
		mipmapped: bool,
		format: mln_gfx.Texture_Format,
	) -> (
		id: mln_gfx.Texture_Id,
		err: mln_gfx.Gpu_Error,
	) {
		size := mln_gfx.Size {
			width  = 4,
			height = 4,
		}
		texture := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "columns",
				size = size,
				format = format,
				usage = {sampled = true, render_target = true, copy_src = true},
				mipmapped = mipmapped,
				sample_count = 1,
			},
		) or_return
		red := solid(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}) or_return
		defer solid_destroy(&red)
		desc := background(red.shader, {color = format, sample_count = 1})
		pipeline := mln_gfx.gpu_create_pipeline(gpu, &desc) or_return
		mln_gfx.gpu_begin_pass(
			gpu,
			&{label = "columns", color = mln_gfx.Color_Attachment{texture = texture, load = {0.0, 0.0, 1.0, 1.0}}},
		) or_return
		left_column := solid_draw(&red, pipeline)
		left_column.dynamic_.scissor = {
			x      = 0,
			y      = 0,
			width  = 1,
			height = size.height,
		}
		mln_gfx.gpu_draw(gpu, &left_column) or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		return texture, nil
	}

	// The color that the raster shader draws into a 1×1 target from all of
	// `texture`, a 4×4 one of `columns`, through a sampler of `state`: at a
	// quarter of its size, where a sampler with mips reads its level 2.
	@(private = "file")
	minified :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		state: mln_gfx.Sampler_State,
	) -> (
		pixel: [4]u8,
		err: mln_gfx.Gpu_Error,
	) {
		size := mln_gfx.Size {
			width  = 1,
			height = 1,
		}
		target := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "minified",
				size = size,
				format = .Rgba8_Unorm,
				usage = {render_target = true, copy_src = true},
				sample_count = 1,
			},
		) or_return
		raster := raster_draw(gpu, texture, state) or_return
		mln_gfx.gpu_begin_pass(
			gpu,
			&{label = "minified", color = mln_gfx.Color_Attachment{texture = target, load = BLACK}},
		) or_return
		raster.dynamic_ = DYNAMIC_STATE
		raster.dynamic_.scissor = {
			x      = 0,
			y      = 0,
			width  = size.width,
			height = size.height,
		}
		mln_gfx.gpu_draw(gpu, &raster) or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		texels := mln_gfx.read_texels(gpu, target, mln_gfx.texture_region_whole(size)) or_return
		defer delete(texels)
		return {texels[0], texels[1], texels[2], texels[3]}, nil
	}

	// The draw of the raster shader that covers a target of `SIZE` with all of
	// `texture`, through a sampler of `state`.
	@(private = "file")
	raster_draw :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		state: mln_gfx.Sampler_State,
	) -> (
		raster: mln_gfx.Draw,
		err: mln_gfx.Gpu_Error,
	) {
		program := &programs_raster
		shader := shader_of(gpu, program) or_return
		sampler := mln_gfx.gpu_create_sampler(gpu, state) or_return
		projection_ubo := [1]mln_gfx.Projection_UBO{{matrix_ = tile_matrix(1.0)}}
		drawable_ubo := [1]Raster_Drawable_UBO{{scale_parent = 1.0, fade_opacity = 1.0}}
		// Each texture's color as it is.
		props_ubo := Raster_Evaluated_Props_UBO {
			spin_weights    = {1.0, 0.0, 0.0, 0.0},
			opacity         = 1.0,
			brightness_high = 1.0,
			contrast_factor = 1.0,
			coords_top      = {0.0, 0.0, 8192.0, 0.0},
			coords_bottom   = {0.0, 8192.0, 8192.0, 8192.0},
			image_warp      = {0.0, 0.0, 1.0, 0.0},
		}
		projection, drawable := slice.reinterpret([]u8, projection_ubo[:]), slice.reinterpret([]u8, drawable_ubo[:])
		props := mem.ptr_to_bytes(&props_ubo)
		paint := paint_params(gpu) or_return
		projection_buffer := buffer(gpu, .Storage, projection) or_return
		drawable_buffer := buffer(gpu, .Storage, drawable) or_return
		props_buffer := buffer(gpu, .Uniform, props) or_return
		bindings := mln_gfx.gpu_create_bindings(
			gpu,
			&{
				label = "minified",
				shader = shader,
				entries = {
					paint,
					whole(mln_gfx.PROJECTION_ID, projection_buffer, projection),
					whole(buffer_id_of(program, "drawableVector") or_return, drawable_buffer, drawable),
					whole(buffer_id_of(program, "props") or_return, props_buffer, props),
					mln_gfx.Bind_Group_Entry_Texture {
						slot = texture_slot_of(program, "image0") or_return,
						texture = texture,
						sampler = sampler,
					},
					mln_gfx.Bind_Group_Entry_Texture {
						slot = texture_slot_of(program, "image1") or_return,
						texture = texture,
						sampler = sampler,
					},
				},
			},
		) or_return
		// The tile's quad, each vertex its position, then the same as its
		// texture position.
		e := support.saturating_cast(i16, EXTENT)
		corners := [4][4]i16{{0, 0, 0, 0}, {e, 0, e, 0}, {0, e, 0, e}, {e, e, e, e}}
		quad := slice.reinterpret([]u8, corners[:])
		vertices := mln_gfx.gpu_create_buffer(gpu, &{label = "quad", usage = .Vertex, size = u64(len(quad))}) or_return
		mln_gfx.gpu_write_buffer(gpu, vertices, 0, quad) or_return
		index_data := [6]u16{0, 1, 2, 1, 2, 3}
		indices := buffer(gpu, .Index, slice.reinterpret([]u8, index_data[:])) or_return
		layouts := [1]mln_gfx.Vertex_Buffer_Layout {
			layout_of(
				8,
				.Vertex,
				{attribute_of(program, "pos", .Short2, 0), attribute_of(program, "texture_pos", .Short2, 4)},
			),
		}
		geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{shader = shader, vertex_buffers = {vertex_buffer(&layouts[0], vertices, 0)}, index_buffer = indices},
		) or_return
		pipeline := pipeline_of(gpu, shader, layouts[:]) or_return
		return draw(pipeline, bindings, geometry, 6), nil
	}

	// Checks that a pipeline reads a fill's position, feature index and arc from
	// separate vertex buffers or with the position and index interleaved. The
	// second feature row colors the quad red. Returns the error of a call that
	// should succeed, or of a check that doesn't hold.
	vertex_layouts :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		frame := solid(gpu, .Rgba8_Unorm, {0.0, 0.0, 0.0, 0.0}) or_return
		defer solid_destroy(&frame)
		program := &programs_fill
		key := mln_gfx.Shader_Key {
			program = program,
		}
		key = mln_gfx.shader_key_with_define(key, FILL_ROUNDED_CORNERS)
		key = mln_gfx.shader_key_with_define(key, SOURCE_ROWS)
		defer mln_gfx.shader_key_destroy(&key)
		shader := mln_gfx.gpu_create_shader(gpu, &key) or_return
		projection_ubo := [1]mln_gfx.Projection_UBO{{matrix_ = tile_matrix(1.0)}}
		// One element of the buffer of the layer's draws, as large as any of
		// its programs' blocks.
		drawable: [size_of(Fill_Drawable_Union_UBO)]u8
		// Each row is four floats, with packed color at zero and opacity at two.
		fill := Fill_Drawable_UBO {
			row_layout = 1 | (2 << 12),
		}
		copy(drawable[:size_of(Fill_Drawable_UBO)], mem.ptr_to_bytes(&fill))
		props_ubo := Fill_Evaluated_Props_UBO {
			opacity = 1.0,
		}
		projection := slice.reinterpret([]u8, projection_ubo[:])
		props := mem.ptr_to_bytes(&props_ubo)
		paint := paint_params(gpu) or_return
		projection_buffer := buffer(gpu, .Storage, projection) or_return
		drawable_buffer := buffer(gpu, .Storage, drawable[:]) or_return
		props_buffer := buffer(gpu, .Uniform, props) or_return
		size := mln_gfx.Size {
			width  = 2,
			height = 1,
		}
		texture := mln_gfx.gpu_create_texture(
			gpu,
			&{label = "fill paint", size = size, format = .Rgba32_Float, usage = {sampled = true}, sample_count = 1},
		) or_return
		rows := [2][4]f32{{}, {65280.0, 255.0, 1.0, 0.0}}
		mln_gfx.gpu_write_texture(
			gpu,
			texture,
			mln_gfx.texture_region_whole(size),
			slice.reinterpret([]u8, rows[:]),
		) or_return
		sampler_state := mln_gfx.SAMPLER_STATE_DEFAULT
		sampler_state.filter = .Nearest
		sampler := mln_gfx.gpu_create_sampler(gpu, sampler_state) or_return
		bindings := mln_gfx.gpu_create_bindings(
			gpu,
			&{
				label = "fill layer",
				shader = shader,
				entries = {
					mln_gfx.Bind_Group_Entry_Texture {
						slot = texture_slot_of(program, "feature_rows") or_return,
						texture = texture,
						sampler = sampler,
					},
					paint,
					whole(mln_gfx.PROJECTION_ID, projection_buffer, projection),
					whole(buffer_id_of(program, "drawableVector") or_return, drawable_buffer, drawable[:]),
					whole(buffer_id_of(program, "props") or_return, props_buffer, props),
				},
			},
		) or_return

		e := support.saturating_cast(i16, EXTENT)
		positions := [4][2]i16{{0, 0}, {e, 0}, {0, e}, {e, e}}
		feature_data := [4]u32{1, 1, 1, 1}
		features := buffer(gpu, .Vertex, slice.reinterpret([]u8, feature_data[:])) or_return
		arc_data: [4][4]i16
		arcs := buffer(gpu, .Vertex, slice.reinterpret([]u8, arc_data[:])) or_return
		interleaved_data := make([dynamic]u8, 0, 4 * 8, context.temp_allocator)
		for &position in positions {
			append(&interleaved_data, ..slice.reinterpret([]u8, position[:]))
			append(&interleaved_data, ..slice.reinterpret([]u8, feature_data[:1]))
		}
		interleaved := buffer(gpu, .Vertex, interleaved_data[:]) or_return

		pos := attribute_of(program, "pos", .Short2, 0)
		arc := layout_of(8, .Vertex, {attribute_of(program, "arc", .Short4, 0)})
		Case :: struct {
			layouts: []mln_gfx.Vertex_Buffer_Layout,
			buffers: []mln_gfx.Buffer_Id,
		}
		cases := [2]Case {
			// Each attribute in a slot of its own.
			{
				layouts = {
					layout_of(4, .Vertex, {pos}),
					layout_of(4, .Vertex, {attribute_of(program, "feature", .U_Int, 0)}),
					arc,
				},
				buffers = {frame.quad, features, arcs},
			},
			// The position and feature index interleaved in one.
			{
				layouts = {layout_of(8, .Vertex, {pos, attribute_of(program, "feature", .U_Int, 4)}), arc},
				buffers = {interleaved, arcs},
			},
		}
		for c in cases {
			pipeline := pipeline_of(gpu, shader, c.layouts) or_return
			vertex_buffers := make([]mln_gfx.Vertex_Buffer_Binding, len(c.layouts), context.temp_allocator)
			for &binding, i in vertex_buffers {
				binding = vertex_buffer(&c.layouts[i], c.buffers[i], 0)
			}
			geometry := mln_gfx.gpu_create_geometry(
				gpu,
				&{shader = shader, vertex_buffers = vertex_buffers, index_buffer = frame.indices},
			) or_return
			solid_frame(&frame, gpu, {draw(pipeline, bindings, geometry, 6)}) or_return
			pixels := read(gpu, frame.target) or_return
			defer delete(pixels)
			right, bottom := SIZE.width - 1, SIZE.height - 1
			for at in ([4][2]u32{{0, 0}, {right, 0}, {0, bottom}, {right, bottom}}) {
				check_texel(
					pixels[:],
					at.x,
					at.y,
					{255, 0, 0, 255},
					fmt.tprintf("%d vertex buffers, at (%d, %d)", len(c.layouts), at.x, at.y),
				) or_return
			}
		}
		return nil
	}

	// The corners of the wall quad: x picks the wall's outline vertex (0) or
	// the next one (1), y the base (0) or the top (1).
	@(private = "file")
	WALL_CORNERS :: [4][2]i16{{0, 0}, {1, 0}, {0, 1}, {1, 1}}

	// The outline of the walls of `cases_instanced_walls`, `wall_quads` and
	// `pulled_walls`. Each vertex is its position, then `decimals_ed`, whose x
	// is odd where the vertex ends a ring.
	@(private = "file")
	wall_outline :: proc() -> [3][4]i16 {
		e, half := support.saturating_cast(i16, EXTENT), support.saturating_cast(i16, EXTENT / 2.0)
		return {{0, 0, 0, 0}, {half, 0, 1, 0}, {e, 0, 0, 0}}
	}

	// A frame for the walls, and the shader of `program`, which is static,
	// with its bindings, which map tile x `0..EXTENT` to clip x `-1..1` and
	// elevation `0..1` to clip y `-1..1`, and color the walls opaque red, lit
	// evenly. The bindings bind `more` too. Returns memory from `allocator`;
	// free `frame` with `solid_destroy`.
	@(private = "file")
	wall_frame :: proc(
		gpu: ^mln_gfx.Gpu,
		program: ^mln_gfx.Program,
		more: []mln_gfx.Bind_Group_Entry,
		allocator := context.allocator,
	) -> (
		frame: Solid,
		shader: mln_gfx.Shader_Id,
		bindings: mln_gfx.Bindings_Id,
		err: mln_gfx.Gpu_Error,
	) {
		frame = solid(gpu, .Rgba8_Unorm, {0.0, 0.0, 0.0, 0.0}, allocator) or_return
		defer if err != nil {
			solid_destroy(&frame)
		}
		uniforms := mln_gfx.property_set_of(program, proc(property: ^mln_gfx.Property) -> bool {return true})
		key := mln_gfx.Shader_Key {
			program  = program,
			uniforms = uniforms,
		}
		shader = mln_gfx.gpu_create_shader(gpu, &key) or_return
		// At clip depth 0.5.
		s := 2.0 / EXTENT
		matrix_ := [16]f32{s, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 2.0, 0.0, 0.0, -1.0, -1.0, 0.5, 1.0}
		projection_ubo := [1]mln_gfx.Projection_UBO{{matrix_ = matrix_}}
		drawable_ubo := [1]Fill_Extrusion_Drawable_UBO{{vertex_count = u32(len(wall_outline()))}}
		tile_props_ubo: [1]Fill_Extrusion_Tile_Props_UBO
		props_ubo := Fill_Extrusion_Props_UBO {
			color          = {1.0, 0.0, 0.0, 1.0},
			light_color    = {1.0, 1.0, 1.0},
			light_position = {0.0, 0.0, 1.0},
			base           = 0.0,
			height         = 1.0,
			opacity        = 1.0,
		}
		projection, drawable := slice.reinterpret([]u8, projection_ubo[:]), slice.reinterpret([]u8, drawable_ubo[:])
		tile_props, props := slice.reinterpret([]u8, tile_props_ubo[:]), mem.ptr_to_bytes(&props_ubo)
		paint := paint_params(gpu) or_return
		projection_buffer := buffer(gpu, .Storage, projection) or_return
		drawable_buffer := buffer(gpu, .Storage, drawable) or_return
		tile_props_buffer := buffer(gpu, .Storage, tile_props) or_return
		props_buffer := buffer(gpu, .Uniform, props) or_return
		pattern := &programs_fill_extrusion_pattern
		entries := make([dynamic]mln_gfx.Bind_Group_Entry, context.temp_allocator)
		append(
			&entries,
			paint,
			whole(mln_gfx.PROJECTION_ID, projection_buffer, projection),
			whole(buffer_id_of(pattern, "drawableVector") or_return, drawable_buffer, drawable),
			whole(buffer_id_of(pattern, "tilePropsVector") or_return, tile_props_buffer, tile_props),
			whole(buffer_id_of(pattern, "props") or_return, props_buffer, props),
		)
		append(&entries, ..more)
		bindings = mln_gfx.gpu_create_bindings(
			gpu,
			&{label = "fill extrusion layer", shader = shader, entries = entries[:]},
		) or_return
		return frame, shader, bindings, nil
	}

	// Checks the texels of the walls of `cases_instanced_walls`. Returns the
	// error of a check that doesn't hold.
	@(private = "file")
	check_walls :: proc(pixels: []u8) -> mln_gfx.Gpu_Error {
		right, bottom := SIZE.width - 1, SIZE.height - 1
		for y in ([3]u32{0, bottom / 2, bottom}) {
			for x in ([2]u32{0, right / 2}) {
				wall := texel(pixels, x, y)
				check(
					wall.ra == {255, 255},
					fmt.tprintf("the first wall covers (%d, %d): %v, not [255, 255]", x, y, wall.ra),
				) or_return
			}
			for x in ([2]u32{right / 2 + 1, right}) {
				check_texel(
					pixels,
					x,
					y,
					{0, 0, 0, 255},
					fmt.tprintf("the wall that ends a ring leaves (%d, %d)", x, y),
				) or_return
			}
		}
		return nil
	}

	// Checks that the instanced fill extrusion shader reads an instance's
	// outline vertex and the next one only through the attributes of its
	// layouts, in slots of the caller's choosing, and that a draw is checked
	// against the instances it reads. The outline runs along the bottom of the
	// tile, through its middle, to its right edge; the middle vertex ends a
	// ring, so the wall from it draws nothing. The walls stand the height of
	// the target, and the first covers the left half. The next vertex comes
	// first, in a slot of its own, and the instance buffer holds the outline's
	// three vertices and no more. Returns the error of a call that should
	// succeed, or of a check that doesn't hold.
	cases_instanced_walls :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		pixels := instanced_wall_texels(gpu) or_return
		defer delete(pixels)
		return check_walls(pixels[:])
	}

	// The texels of the frame of `cases_instanced_walls`. Returns memory from
	// `allocator`; free with `delete`.
	@(private = "file")
	instanced_wall_texels :: proc(
		gpu: ^mln_gfx.Gpu,
		allocator := context.allocator,
	) -> (
		pixels: [dynamic]u8,
		err: mln_gfx.Gpu_Error,
	) {
		program := &programs_fill_extrusion_instanced
		frame, shader, bindings := wall_frame(gpu, program, {}) or_return
		defer solid_destroy(&frame)
		wall_corners := WALL_CORNERS
		corners := buffer(gpu, .Vertex, slice.reinterpret([]u8, wall_corners[:])) or_return
		outline_vertices := wall_outline()
		outline := buffer(gpu, .Vertex, slice.reinterpret([]u8, outline_vertices[:])) or_return

		layouts := [4]mln_gfx.Vertex_Buffer_Layout {
			layout_of(4, .Vertex, {attribute_of(program, "pos", .Short2, 0)}),
			layout_of(
				8,
				.Instance,
				{
					attribute_of(program, "next_decimals_ed", .U_Short2, 4),
					attribute_of(program, "next_outline_pos", .Short2, 0),
				},
			),
			layout_of(8, .Instance, {attribute_of(program, "outline_pos", .Short2, 0)}),
			layout_of(8, .Instance, {attribute_of(program, "decimals_ed", .U_Short2, 4)}),
		}
		pipeline := pipeline_of(gpu, shader, layouts[:]) or_return
		geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{
				shader = shader,
				vertex_buffers = {
					vertex_buffer(&layouts[0], corners, 0),
					vertex_buffer(&layouts[1], outline, 8),
					vertex_buffer(&layouts[2], outline, 0),
					vertex_buffer(&layouts[3], outline, 0),
				},
				index_buffer = frame.indices,
			},
		) or_return
		walls := draw(pipeline, bindings, geometry, 6)
		walls.instance_count = 3
		past := solid_frame(&frame, gpu, {walls})
		check(invalid(past), "a wall whose next vertex is past the instance buffer") or_return
		walls.instance_count = 2
		solid_frame(&frame, gpu, {walls}) or_return
		return read(gpu, frame.target, allocator)
	}

	// Checks that the fill extrusion wall shader, which reads every attribute
	// per vertex, draws the walls of `cases_instanced_walls` from quads of
	// their own into the texels that the instanced shader draws. The buffer
	// holds each outline vertex four times, once with each corner, and a wall
	// reads the next outline vertex from it four vertices further on, in a
	// slot of its own. Returns the error of a call that should succeed, or of
	// a check that doesn't hold.
	wall_quads :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		program := &programs_fill_extrusion_wall
		frame, shader, bindings := wall_frame(gpu, program, {}) or_return
		defer solid_destroy(&frame)
		quad_data := make([dynamic]i16, context.temp_allocator)
		for vertex in wall_outline() {
			for corner in WALL_CORNERS {
				append(&quad_data, corner.x, corner.y, vertex.x, vertex.y, vertex.z, vertex.w)
			}
		}
		quads := buffer(gpu, .Vertex, slice.reinterpret([]u8, quad_data[:])) or_return
		index_data := [12]u16{0, 1, 2, 1, 2, 3, 4, 5, 6, 5, 6, 7}
		indices := buffer(gpu, .Index, slice.reinterpret([]u8, index_data[:])) or_return

		layouts := [2]mln_gfx.Vertex_Buffer_Layout {
			layout_of(
				12,
				.Vertex,
				{
					attribute_of(program, "pos", .Short2, 0),
					attribute_of(program, "outline_pos", .Short2, 4),
					attribute_of(program, "decimals_ed", .U_Short2, 8),
				},
			),
			layout_of(
				12,
				.Vertex,
				{
					attribute_of(program, "next_outline_pos", .Short2, 4),
					attribute_of(program, "next_decimals_ed", .U_Short2, 8),
				},
			),
		}
		pipeline := pipeline_of(gpu, shader, layouts[:]) or_return
		geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{
				shader = shader,
				vertex_buffers = {vertex_buffer(&layouts[0], quads, 0), vertex_buffer(&layouts[1], quads, 4 * 12)},
				index_buffer = indices,
			},
		) or_return
		solid_frame(&frame, gpu, {draw(pipeline, bindings, geometry, 12)}) or_return

		pixels := read(gpu, frame.target) or_return
		defer delete(pixels)
		check_walls(pixels[:]) or_return
		instanced := instanced_wall_texels(gpu) or_return
		defer delete(instanced)
		check(
			slice.equal(pixels[:], instanced[:]),
			"the wall quads draw other texels than the instanced walls",
		) or_return
		return nil
	}

	// Checks that the pulled fill extrusion shader draws the walls of
	// `cases_instanced_walls` into the texels that the instanced shader draws,
	// from geometry without vertex buffers: a vertex reads the outline, a
	// vertex buffer its bindings bind, by its index and its instance's, which
	// includes the draw's first instance. A backend that binds no vertex
	// buffers (`mln_gfx.Caps.binds_vertex_buffers`) fails to make bindings of
	// one instead. Returns the error of a call that should succeed, or of a
	// check that doesn't hold.
	pulled_walls :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		program := &programs_fill_extrusion_pulled
		outline_vertices := wall_outline()
		outline_bytes := slice.reinterpret([]u8, outline_vertices[:])
		outline_buffer := buffer(gpu, .Vertex, outline_bytes) or_return
		outline := whole(buffer_id_of(program, "wallVertices") or_return, outline_buffer, outline_bytes)
		if !mln_gfx.gpu_caps(gpu).binds_vertex_buffers {
			unread := solid(gpu, .Rgba8_Unorm, {}) or_return
			defer solid_destroy(&unread)
			entries := slice.clone_to_dynamic(unread.entries[:], context.temp_allocator)
			append(&entries, outline)
			_, bound := mln_gfx.gpu_create_bindings(
				gpu,
				&{label = "test", shader = unread.shader, entries = entries[:]},
			)
			return check(invalid(bound), "bindings of a vertex buffer")
		}

		frame, shader, bindings := wall_frame(gpu, program, {outline}) or_return
		defer solid_destroy(&frame)
		// Five indices a vertex: the corners of its wall's quad, in the static
		// quad's order, and then its roof's.
		index_data := [12]u16{0, 2, 1, 1, 2, 3, 5, 7, 6, 6, 7, 8}
		indices := buffer(gpu, .Index, slice.reinterpret([]u8, index_data[:])) or_return
		pipeline := pipeline_of(gpu, shader, {}) or_return
		geometry := mln_gfx.gpu_create_geometry(gpu, &{shader = shader, index_buffer = indices}) or_return
		walls := draw(pipeline, bindings, geometry, 12)
		solid_frame(&frame, gpu, {walls}) or_return

		pixels := read(gpu, frame.target) or_return
		defer delete(pixels)
		check_walls(pixels[:]) or_return
		instanced := instanced_wall_texels(gpu) or_return
		defer delete(instanced)
		check(
			slice.equal(pixels[:], instanced[:]),
			"the pulled walls draw other texels than the instanced walls",
		) or_return

		// From the first instance on, the first wall's indices draw the second
		// wall, which ends a ring and draws nothing.
		solid_frame(&frame, gpu, {}) or_return
		empty := read(gpu, frame.target) or_return
		defer delete(empty)
		second_wall := walls
		second_wall.index_count = 6
		second_wall.first_instance = 1
		solid_frame(&frame, gpu, {second_wall}) or_return
		second := read(gpu, frame.target) or_return
		defer delete(second)
		check(slice.equal(second[:], empty[:]), "the wall leaves out the draw's first instance") or_return

		// A GPU may run the vertex stage for an index past the last one of the
		// outline, which must not read beyond the buffer.
		beyond := second_wall
		beyond.first_instance = u32(len(outline_vertices))
		solid_frame(&frame, gpu, {beyond}) or_return
		outside := read(gpu, frame.target) or_return
		defer delete(outside)
		check(slice.equal(outside[:], empty[:]), "a pulled vertex beyond the outline drew") or_return
		return nil
	}

	// Checks passes over multisampled attachments, on a device that has them: a
	// pass over transient ones resolves into a target of one sample whatever the
	// scissor of its last draw, transient ones are neither loaded nor stored, and
	// a pass that goes on from what another stored resolves to the same texels.
	// Returns the error of a call that should succeed, or of a check that doesn't
	// hold.
	msaa_resolve :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		samples := mln_gfx.sample_counts_resolve(mln_gfx.gpu_caps(gpu).sample_counts, 4)
		if samples <= 1 {
			return nil
		}
		attachment :: proc(
			gpu: ^mln_gfx.Gpu,
			label: string,
			format: mln_gfx.Texture_Format,
			samples: u8,
			transient: bool,
		) -> (
			mln_gfx.Texture_Id,
			mln_gfx.Gpu_Error,
		) {
			return mln_gfx.gpu_create_texture(
				gpu,
				&{
					label = label,
					size = SIZE,
					format = format,
					usage = {render_target = true, transient = transient},
					sample_count = samples,
				},
			)
		}
		format := mln_gfx.Texture_Format.Depth24_Plus_Stencil8
		transient_color := attachment(gpu, "transient msaa color", .Rgba8_Unorm, samples, true) or_return
		transient_depth := attachment(gpu, "transient msaa depth", format, samples, true) or_return
		backed_color := attachment(gpu, "backed msaa color", .Rgba8_Unorm, samples, false) or_return
		backed_depth := attachment(gpu, "backed msaa depth", format, samples, false) or_return
		resolved := target(gpu, .Rgba8_Unorm) or_return

		white := solid(gpu, .Rgba8_Unorm, {1.0, 1.0, 1.0, 1.0}) or_return
		defer solid_destroy(&white)
		desc := background(white.shader, {color = .Rgba8_Unorm, depth_stencil = format, sample_count = samples})
		pipeline := mln_gfx.gpu_create_pipeline(gpu, &desc) or_return
		// The first triangle of the quad, whose edge is the target's diagonal.
		triangle := draw(pipeline, white.bindings, white.geometry, 3)
		// Draws nothing, and leaves its scissor behind.
		last := triangle
		last.index_count = 0
		last.dynamic_.scissor = {0, 0, 1, 1}

		mln_gfx.gpu_begin_pass(
			gpu,
			&{
				label = "msaa resolve",
				color = mln_gfx.Color_Attachment {
					texture = transient_color,
					load = BLACK,
					store = .Discard,
					resolve_target = resolved,
				},
				depth_stencil = mln_gfx.depth_stencil_attachment_cleared(transient_depth, .Discard),
			},
		) or_return
		mln_gfx.gpu_draw(gpu, &triangle) or_return
		mln_gfx.gpu_draw(gpu, &last) or_return
		mln_gfx.gpu_end_pass(gpu) or_return

		pixels := read(gpu, resolved) or_return
		defer delete(pixels)
		covered, uncovered, blended: bool
		for i := 0; i < len(pixels); i += 4 {
			switch pixels[i] {
			case 0:
				uncovered = true
			case 255:
				covered = true
			case:
				blended = true
			}
		}
		check(covered && uncovered, "the triangle covers some pixels and not others") or_return
		check(blended, "the pixels along the triangle's edge are gray") or_return

		stores := mln_gfx.gpu_begin_pass(
			gpu,
			&{label = "transient store", color = mln_gfx.Color_Attachment{texture = transient_color, load = BLACK}},
		)
		check(invalid(stores), "a transient attachment can't be stored") or_return
		loads := mln_gfx.gpu_begin_pass(
			gpu,
			&{
				label = "transient load",
				color = mln_gfx.Color_Attachment {
					texture = transient_color,
					load = mln_gfx.Load_Op_Load{},
					store = .Discard,
					resolve_target = resolved,
				},
			},
		)
		check(invalid(loads), "a transient attachment can't be loaded") or_return

		mln_gfx.gpu_begin_pass(
			gpu,
			&{
				label = "msaa store",
				color = mln_gfx.Color_Attachment{texture = backed_color, load = BLACK},
				depth_stencil = mln_gfx.depth_stencil_attachment_cleared(backed_depth, .Store),
			},
		) or_return
		mln_gfx.gpu_draw(gpu, &triangle) or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		loaded := mln_gfx.depth_stencil_attachment_loaded(backed_depth)
		loaded.depth_store = .Discard
		loaded.stencil_store = .Discard
		mln_gfx.gpu_begin_pass(
			gpu,
			&{
				label = "msaa resume and resolve",
				color = mln_gfx.Color_Attachment {
					texture = backed_color,
					load = mln_gfx.Load_Op_Load{},
					store = .Discard,
					resolve_target = resolved,
				},
				depth_stencil = loaded,
			},
		) or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		resumed := read(gpu, resolved) or_return
		defer delete(resumed)
		return check(slice.equal(resumed[:], pixels[:]), "a pass that goes on from another's store resolves the same")
	}

	// Checks copies from a target that a pass drew into a sampled texture
	// (`mln_gfx.gpu_copy_texture`): a region's rows count from the top of both,
	// and a copy has what the passes before it drew, whatever a later one draws.
	// A copy of a texture into itself, from one that isn't `copy_src`, of a region
	// outside it, or inside a pass is invalid. Returns the error of a call that should
	// succeed, or of a check that doesn't hold. Not one of the shared checks, as
	// mln-rs has none of it.
	copied_targets :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		// Red over the top half: tile y 0..EXTENT to clip y 0..1.
		top_half := tile_matrix(1.0)
		top_half[5] = 1.0 / EXTENT
		top_half[13] = 0.0
		frame := solid_at(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}, top_half) or_return
		defer solid_destroy(&frame)
		solid_frame(&frame, gpu, {solid_draw(&frame, frame.pipeline)}) or_return

		// Of 8 rows, the two in the middle are those at the center that `minified`
		// samples.
		size := mln_gfx.Size {
			width  = 4,
			height = 8,
		}
		copied := mln_gfx.gpu_create_texture(
			gpu,
			&{label = "copied", size = size, format = .Rgba8_Unorm, usage = {sampled = true}, sample_count = 1},
		) or_return
		blue := [4]u8{0, 0, 255, 255}
		texels: [4 * 8][4]u8
		slice.fill(texels[:], blue)
		whole := mln_gfx.texture_region_whole(size)
		mln_gfx.gpu_write_texture(gpu, copied, whole, slice.to_bytes(texels[:])) or_return

		// Four rows of the target from `from` on, at the row `to` of the texture.
		rows :: proc(from, to: u32) -> mln_gfx.Texture_Copy {
			return {source = {x = 2, y = from, size = {4, 4}}, x = 0, y = to}
		}
		half := SIZE.height / 2
		red, black := [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 0, 255}
		Case :: struct {
			copy:  mln_gfx.Texture_Copy,
			color: [4]u8,
			what:  string,
		}
		cases := [?]Case {
			{rows(0, 2), red, "the target's top rows"},
			{rows(SIZE.height - 4, 2), black, "the target's last rows"},
			{rows(half - 2, 3), red, "the first rows of a region"},
			{rows(half - 2, 1), black, "the last rows of a region"},
		}
		state := mln_gfx.SAMPLER_STATE_DEFAULT
		for case_ in cases {
			mln_gfx.gpu_copy_texture(gpu, copied, frame.target, {case_.copy}) or_return
			check_color(minified(gpu, copied, state) or_return, case_.color, case_.what) or_return
		}
		// The pass after the copy clears the target.
		mln_gfx.gpu_copy_texture(gpu, copied, frame.target, {rows(0, 0), rows(0, 4)}) or_return
		solid_frame(&frame, gpu, {}) or_return
		check_color(minified(gpu, copied, state) or_return, red, "a copy before a pass") or_return

		check(
			invalid(mln_gfx.gpu_copy_texture(gpu, frame.target, frame.target, {rows(0, 4)})),
			"a copy of a texture into itself",
		) or_return
		check(
			invalid(mln_gfx.gpu_copy_texture(gpu, copied, copied, {rows(0, 4)})),
			"a copy from a texture that is only sampled",
		) or_return
		check(
			invalid(mln_gfx.gpu_copy_texture(gpu, copied, frame.target, {rows(SIZE.height - 3, 0)})),
			"a copy of rows that the target doesn't have",
		) or_return
		pass := solid_pass(&frame)
		mln_gfx.gpu_begin_pass(gpu, &pass) or_return
		inside := mln_gfx.gpu_copy_texture(gpu, copied, frame.target, {rows(0, 0)})
		mln_gfx.gpu_end_pass(gpu) or_return
		check(invalid(inside), "a copy inside a pass") or_return
		return nil
	}

	// Checks readbacks: a region's texels come in rows from the top, a copy
	// holds what the passes before it drew whatever later passes draw, a write
	// before a readback reaches it, and a readback is gone once taken or
	// destroyed. Returns the error of a call that should succeed, or of a
	// check that doesn't hold.
	readbacks :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		// Red over the top half: tile y 0..EXTENT to clip y 0..1.
		top_half := tile_matrix(1.0)
		top_half[5] = 1.0 / EXTENT
		top_half[13] = 0.0
		frame := solid_at(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}, top_half) or_return
		defer solid_destroy(&frame)
		solid_frame(&frame, gpu, {solid_draw(&frame, frame.pipeline)}) or_return
		corner := mln_gfx.Size {
			width  = 3,
			height = 2,
		}
		top_right := mln_gfx.Texture_Region {
			x    = SIZE.width - corner.width,
			y    = 0,
			size = corner,
		}
		bottom_left := mln_gfx.Texture_Region {
			x    = 0,
			y    = SIZE.height - corner.height,
			size = corner,
		}
		whole_target := mln_gfx.gpu_read_texture(gpu, frame.target, mln_gfx.texture_region_whole(SIZE)) or_return
		red_corner := mln_gfx.gpu_read_texture(gpu, frame.target, top_right) or_return
		black_corner := mln_gfx.gpu_read_texture(gpu, frame.target, bottom_left) or_return
		// The same pass without its draw: all black.
		solid_frame(&frame, gpu, {}) or_return
		cleared_corner := mln_gfx.gpu_read_texture(gpu, frame.target, top_right) or_return

		// Returns memory from `context.allocator`; free with `delete`.
		take :: proc(
			gpu: ^mln_gfx.Gpu,
			readback: mln_gfx.Readback_Id,
		) -> (
			texels: [dynamic]u8,
			err: mln_gfx.Gpu_Error,
		) {
			taken := mln_gfx.gpu_take_readback(gpu, readback, .Until_Done) or_return
			if held, ok := taken.?; ok {
				return held, nil
			}
			return nil, mln_gfx.Gpu_Error_Invalid("a readback that was waited for has no texels")
		}
		red, black := [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 0, 255}
		{
			pixels, ok := (mln_gfx.gpu_take_readback(gpu, whole_target, .No) or_return).?
			if !ok {
				pixels = take(gpu, whole_target) or_return
			}
			defer delete(pixels)
			check(len(pixels) == int(SIZE.width * SIZE.height * 4), "a texel for each pixel") or_return
			check_texel(pixels[:], 0, 0, red, "the top row first") or_return
			check_texel(pixels[:], SIZE.width - 1, SIZE.height / 2 - 1, red, "the top half's last texel") or_return
			check_texel(pixels[:], 0, SIZE.height / 2, black, "the bottom half's first texel") or_return
			check_texel(pixels[:], SIZE.width - 1, SIZE.height - 1, black, "the last texel") or_return
		}
		// Takes the readback of a corner, whose every texel is `color`.
		expect_all :: proc(
			gpu: ^mln_gfx.Gpu,
			readback: mln_gfx.Readback_Id,
			corner: mln_gfx.Size,
			color: [4]u8,
			what: string,
		) -> mln_gfx.Gpu_Error {
			texels := take(gpu, readback) or_return
			defer delete(texels)
			check(
				len(texels) == int(corner.width * corner.height * 4),
				fmt.tprintf("%s: the region's texels", what),
			) or_return
			check(all_texels(texels[:], color), fmt.tprintf("%s: %v", what, texels[:])) or_return
			return nil
		}
		expect_all(gpu, cleared_corner, corner, black, "the later frame") or_return
		expect_all(gpu, red_corner, corner, red, "the earlier frame, after the later one's") or_return
		expect_all(gpu, black_corner, corner, black, "the bottom left") or_return
		_, taken := mln_gfx.gpu_take_readback(gpu, whole_target, .Until_Done, context.temp_allocator)
		check(unknown_id(taken, "readback"), "taken already") or_return

		// Writes before a readback reach it, and those after it don't. The
		// part written covers both rows, since a backend may read rows back in
		// another order than it writes them.
		size := mln_gfx.Size {
			width  = 4,
			height = 2,
		}
		written := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "written",
				size = size,
				format = .Rgba8_Unorm,
				usage = {sampled = true, copy_src = true},
				sample_count = 1,
			},
		) or_return
		whole_texture := mln_gfx.texture_region_whole(size)
		mln_gfx.gpu_write_texture(gpu, written, whole_texture, filled(1, 4 * 4 * 2)) or_return
		part := mln_gfx.Texture_Region {
			x = 1,
			y = 0,
			size = {width = 2, height = 2},
		}
		mln_gfx.gpu_write_texture(gpu, written, part, filled(2, 4 * 2 * 2)) or_return
		before := mln_gfx.gpu_read_texture(gpu, written, whole_texture) or_return
		mln_gfx.gpu_write_texture(gpu, written, whole_texture, filled(3, 4 * 4 * 2)) or_return
		{
			rows := [8][4]u8{1, 2, 2, 1, 1, 2, 2, 1}
			texels := take(gpu, before) or_return
			defer delete(texels)
			check(
				slice.equal(texels[:], slice.reinterpret([]u8, rows[:])),
				fmt.tprintf("the writes before the readback, in order: %v", texels[:]),
			) or_return
			after := mln_gfx.read_texels(gpu, written, part) or_return
			defer delete(after)
			check(
				slice.equal(after[:], filled(3, 4 * 2 * 2)),
				fmt.tprintf("the write after it: %v", after[:]),
			) or_return
		}

		// A write between passes reaches the work after it, over what the
		// writes before the first pass wrote: of a texture's texels, then of
		// the vertices of a quad, which the second write narrows to the left
		// half.
		mln_gfx.gpu_write_texture(gpu, written, whole_texture, filled(4, 4 * 4 * 2)) or_return
		solid_frame(&frame, gpu, {}) or_return
		mln_gfx.gpu_write_texture(gpu, written, part, filled(5, 4 * 2 * 2)) or_return
		{
			rows := [8][4]u8{4, 5, 5, 4, 4, 5, 5, 4}
			texels := mln_gfx.read_texels(gpu, written, whole_texture) or_return
			defer delete(texels)
			check(
				slice.equal(texels[:], slice.reinterpret([]u8, rows[:])),
				fmt.tprintf("a write between passes, over one before them: %v", texels[:]),
			) or_return
		}
		e := support.saturating_cast(i16, EXTENT)
		quad := [4][2]i16{{0, 0}, {e, 0}, {0, e}, {e, e}}
		mln_gfx.gpu_write_buffer(gpu, frame.quad, 0, slice.reinterpret([]u8, quad[:])) or_return
		solid_frame(&frame, gpu, {}) or_return
		left := [4][2]i16{{0, 0}, {e / 2, 0}, {0, e}, {e / 2, e}}
		mln_gfx.gpu_write_buffer(gpu, frame.quad, 0, slice.reinterpret([]u8, left[:])) or_return
		solid_frame(&frame, gpu, {solid_draw(&frame, frame.pipeline)}) or_return
		pixels := read(gpu, frame.target) or_return
		defer delete(pixels)
		check_texel(pixels[:], 0, 0, red, "a vertex write between passes") or_return
		check_texel(
			pixels[:],
			SIZE.width - 1,
			0,
			black,
			"a vertex write between passes, over one before them",
		) or_return

		dropped := mln_gfx.gpu_read_texture(gpu, written, part) or_return
		mln_gfx.gpu_destroy(gpu, dropped) or_return
		_, gone := mln_gfx.gpu_take_readback(gpu, dropped, .Until_Done, context.temp_allocator)
		check(unknown_id(gone, "readback"), "a destroyed readback") or_return
		depth := mln_gfx.gpu_create_texture(
			gpu,
			&{label = "depth", size = size, format = .Depth32_Float, usage = {render_target = true}, sample_count = 1},
		) or_return
		_, refused := mln_gfx.gpu_read_texture(gpu, depth, whole_texture)
		check(invalid(refused), "a depth texture") or_return
		no_copy_src := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "no copy_src",
				size = size,
				format = .Rgba8_Unorm,
				usage = {render_target = true},
				sample_count = 1,
			},
		) or_return
		_, refused = mln_gfx.gpu_read_texture(gpu, no_copy_src, whole_texture)
		check(invalid(refused), "a texture without copy_src") or_return
		_, refused = mln_gfx.gpu_read_texture(gpu, written, {x = 1, y = 0, size = size})
		check(invalid(refused), "past it") or_return
		check(
			invalid(mln_gfx.gpu_write_texture(gpu, written, whole_texture, filled(0, 4))),
			"a write of too few bytes",
		) or_return
		mln_gfx.gpu_destroy(gpu, written) or_return
		_, gone = mln_gfx.gpu_read_texture(gpu, written, part)
		check(unknown_id(gone, "texture"), "a destroyed texture") or_return
		gone = mln_gfx.gpu_write_texture(gpu, written, part, filled(0, 4 * 2 * 2))
		check(unknown_id(gone, "texture"), "a write to a destroyed texture") or_return
		return nil
	}

	// Checks destroying what pipelines, bindings and geometry were made of. In
	// debug builds, destroying a buffer, texture, sampler or shader that live
	// pipelines, bindings or geometry were made of fails with
	// `Gpu_Error_In_Use` and keeps it, so that it draws as before, until the
	// last of them goes. Then it destroys, calls that name it fail, and the
	// work recorded before, flushed or not, reads it until done. Returns the
	// error of a call that should succeed, or of a check that doesn't hold.
	resources_in_use :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		size := mln_gfx.Size {
			width  = 2,
			height = 2,
		}
		image := mln_gfx.gpu_create_texture(
			gpu,
			&{label = "image", size = size, format = .Rgba8_Unorm, usage = {sampled = true}, sample_count = 1},
		) or_return
		image_texels: [4][4]u8
		slice.fill(image_texels[:], [4]u8{255, 0, 0, 255})
		mln_gfx.gpu_write_texture(
			gpu,
			image,
			mln_gfx.texture_region_whole(size),
			slice.reinterpret([]u8, image_texels[:]),
		) or_return
		sampler := mln_gfx.gpu_create_sampler(gpu, mln_gfx.SAMPLER_STATE_DEFAULT) or_return
		// The heatmap's texture, the image, looked up in its color ramp, the
		// image again, through the sampler: red over the target.
		paint_ubo: mln_gfx.Global_Paint_Params_UBO
		props_ubo := Heatmap_Texture_Props_UBO {
			opacity = 1.0,
		}
		paint, props := mem.ptr_to_bytes(&paint_ubo), mem.ptr_to_bytes(&props_ubo)
		paint_buffer := buffer(gpu, .Uniform, paint) or_return
		props_buffer := buffer(gpu, .Uniform, props) or_return
		// GL's shaders declare the projection block, which must be bound though
		// this shader doesn't read it.
		projection_ubo: [1]mln_gfx.Projection_UBO
		projection := slice.reinterpret([]u8, projection_ubo[:])
		projection_buffer := buffer(gpu, .Storage, projection) or_return
		vertices, indices := quad_with_extent(gpu, 1) or_return
		program := &programs_heatmap_texture
		shader := shader_of(gpu, program) or_return
		layouts := [1]mln_gfx.Vertex_Buffer_Layout{position_layout(program, context.temp_allocator)}
		pipeline := pipeline_of(gpu, shader, layouts[:]) or_return
		entries := [5]mln_gfx.Bind_Group_Entry {
			whole(mln_gfx.PAINT_PARAMS_ID, paint_buffer, paint),
			whole(buffer_id_of(program, "ubo") or_return, props_buffer, props),
			whole(mln_gfx.PROJECTION_ID, projection_buffer, projection),
			mln_gfx.Bind_Group_Entry_Texture {
				slot = texture_slot_of(program, "image") or_return,
				texture = image,
				sampler = sampler,
			},
			mln_gfx.Bind_Group_Entry_Texture {
				slot = texture_slot_of(program, "color_ramp") or_return,
				texture = image,
				sampler = sampler,
			},
		}
		first := mln_gfx.gpu_create_bindings(
			gpu,
			&{label = "heatmap", shader = shader, entries = entries[:]},
		) or_return
		second := mln_gfx.gpu_create_bindings(
			gpu,
			&{label = "heatmap again", shader = shader, entries = entries[:]},
		) or_return
		geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{shader = shader, vertex_buffers = {vertex_buffer(&layouts[0], vertices, 0)}, index_buffer = indices},
		) or_return
		flushed := target(gpu, .Rgba8_Unorm) or_return
		recorded := target(gpu, .Rgba8_Unorm) or_return
		// `heatmap` over `target`.
		frame :: proc(gpu: ^mln_gfx.Gpu, target: mln_gfx.Texture_Id, heatmap: mln_gfx.Draw) -> mln_gfx.Gpu_Error {
			heatmap := heatmap
			mln_gfx.gpu_begin_pass(
				gpu,
				&{label = "heatmap", color = mln_gfx.Color_Attachment{texture = target, load = BLACK}},
			) or_return
			mln_gfx.gpu_draw(gpu, &heatmap) or_return
			return mln_gfx.gpu_end_pass(gpu)
		}
		red :: proc(gpu: ^mln_gfx.Gpu, target: mln_gfx.Texture_Id, what: string) -> mln_gfx.Gpu_Error {
			pixels := read(gpu, target) or_return
			defer delete(pixels)
			return check(all_texels(pixels[:], {255, 0, 0, 255}), what)
		}
		frame(gpu, flushed, draw(pipeline, first, geometry, 6)) or_return
		red(gpu, flushed, "the draw") or_return

		resources := [7]mln_gfx.Resource_Id {
			paint_buffer,
			props_buffer,
			projection_buffer,
			vertices,
			indices,
			image,
			sampler,
		}
		// Backends check destroys only in a build with assertions.
		when !ODIN_DISABLE_ASSERT {
			mln_gfx.gpu_destroy(gpu, first) or_return
			for resource in resources {
				check(
					in_use(mln_gfx.gpu_destroy(gpu, resource)),
					fmt.tprintf("%s, which the second bindings or the geometry use", resource_id_text(resource)),
				) or_return
			}
			check(
				in_use(mln_gfx.gpu_destroy(gpu, shader)),
				fmt.tprintf("%s, which the second bindings or the geometry use", resource_id_text(shader)),
			) or_return
			mln_gfx.gpu_write_buffer(gpu, props_buffer, 0, props) or_return
			frame(gpu, flushed, draw(pipeline, second, geometry, 6)) or_return
			red(gpu, flushed, "a draw of the resources kept") or_return
		}

		frame(gpu, flushed, draw(pipeline, second, geometry, 6)) or_return
		mln_gfx.gpu_flush(gpu, .No) or_return
		frame(gpu, recorded, draw(pipeline, second, geometry, 6)) or_return
		for dependent in ([3]mln_gfx.Resource_Id{first, second, geometry}) {
			mln_gfx.gpu_destroy(gpu, dependent) or_return
		}
		for resource in resources {
			mln_gfx.gpu_destroy(gpu, resource) or_return
		}
		check(
			unknown_id(mln_gfx.gpu_write_buffer(gpu, props_buffer, 0, props), "buffer"),
			"a write to a destroyed buffer",
		) or_return
		_, destroyed := mln_gfx.gpu_create_bindings(gpu, &{label = "destroyed", shader = shader, entries = entries[:]})
		_, unknown := destroyed.(mln_gfx.Gpu_Error_Unknown_Id)
		check(unknown, "bindings of destroyed resources") or_return
		_, destroyed = mln_gfx.gpu_create_geometry(
			gpu,
			&{shader = shader, vertex_buffers = {vertex_buffer(&layouts[0], vertices, 0)}, index_buffer = indices},
		)
		check(unknown_id(destroyed, "buffer"), "geometry of destroyed buffers") or_return
		when !ODIN_DISABLE_ASSERT {
			check(in_use(mln_gfx.gpu_destroy(gpu, shader)), "the shader, which the pipeline was made of") or_return
		}
		mln_gfx.gpu_destroy(gpu, pipeline) or_return
		mln_gfx.gpu_destroy(gpu, shader) or_return
		_, destroyed = pipeline_of(gpu, shader, layouts[:])
		check(unknown_id(destroyed, "shader"), "a pipeline of a destroyed shader") or_return
		red(gpu, flushed, "the frame flushed before the destroys") or_return
		red(gpu, recorded, "the frame recorded before the destroys") or_return
		return mln_gfx.gpu_flush(gpu, .Until_Done)
	}

	// Checks custom-layer lending: `encoder` gets what the backend lends
	// outside a pass and `pass` what it lends inside one, each once and in
	// order with the work around it. What the pass drew before it lent stays,
	// a draw after it draws as the pass's first would, and the pass begins
	// with its load operations. Both are borrowed for the call. Returns the
	// error of a call that should succeed, or of a check that doesn't hold.
	custom_layers :: proc(
		gpu: ^mln_gfx.Gpu,
		encoder: support.Closure(proc(env: rawptr, value: any)),
		pass: support.Closure(proc(env: rawptr, value: any)),
	) -> mln_gfx.Gpu_Error {
		frame := solid(gpu, .Rgba8_Unorm, {1.0, 0.0, 0.0, 1.0}) or_return
		defer solid_destroy(&frame)
		left := solid_at(gpu, .Rgba8_Unorm, {0.0, 1.0, 0.0, 1.0}, tile_matrix(0.0)) or_return
		defer solid_destroy(&left)
		// Lends to `f` and counts its calls.
		Counted_Env :: struct {
			f:     support.Closure(proc(env: rawptr, value: any)),
			calls: int,
		}
		counted :: proc(env: rawptr, lent: any) {
			self := (^Counted_Env)(env)
			self.calls += 1
			self.f.call(self.f.env, lent)
		}
		encoders := Counted_Env {
			f = encoder,
		}
		passes := Counted_Env {
			f = pass,
		}
		solid_frame(&frame, gpu, {solid_draw(&frame, frame.pipeline)}) or_return
		mln_gfx.gpu_lend(gpu, {call = counted, env = &encoders}) or_return
		check(encoders.calls == 1, fmt.tprintf("the encoder is lent once, not %d times", encoders.calls)) or_return

		// Green over the left half of the red frame, before the pass is lent.
		loading := solid_pass(&frame)
		loading.color = mln_gfx.Color_Attachment {
			texture = frame.target,
			load    = mln_gfx.Load_Op_Load{},
		}
		mln_gfx.gpu_begin_pass(gpu, &loading) or_return
		left_draw := solid_draw(&left, left.pipeline)
		mln_gfx.gpu_draw(gpu, &left_draw) or_return
		mln_gfx.gpu_lend(gpu, {call = counted, env = &passes}) or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		check(passes.calls == 1, fmt.tprintf("the pass is lent once, not %d times", passes.calls)) or_return
		red, green, black := [4]u8{255, 0, 0, 255}, [4]u8{0, 255, 0, 255}, [4]u8{0, 0, 0, 255}
		{
			pixels := read(gpu, frame.target) or_return
			defer delete(pixels)
			check_texel(pixels[:], 0, 0, green, "the pass's draw before it was lent") or_return
			check_texel(pixels[:], SIZE.width - 1, SIZE.height - 1, red, "the frame before it, loaded") or_return
		}

		// A lent pass that clears, and a draw after the lending.
		clearing := solid_pass(&frame)
		mln_gfx.gpu_begin_pass(gpu, &clearing) or_return
		mln_gfx.gpu_lend(gpu, pass) or_return
		mln_gfx.gpu_draw(gpu, &left_draw) or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		pixels := read(gpu, frame.target) or_return
		defer delete(pixels)
		check_texel(pixels[:], SIZE.width - 1, SIZE.height / 2, black, "the lent pass's clear") or_return
		check_texel(pixels[:], 0, SIZE.height / 2, green, "the draw after the lending") or_return
		return mln_gfx.gpu_flush(gpu, .Until_Done)
	}
}
