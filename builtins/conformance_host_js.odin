package mln_builtins// lint: os-token (only a browser's host has JavaScript arrays)

@(require) import "core:fmt" // feature: gpu-conformance
@(require) import "core:mem" // feature: gpu-conformance
@(require) import "core:slice" // feature: gpu-conformance

@(require) import mln_gfx "mln:gfx" // feature: gpu-conformance
@(require) import web "mln:sys/web" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	// Checks writes from bytes in a JavaScript array, which `host` makes of
	// bytes and this owns, as `mln_gfx.gpu_write_buffer_from_host` takes them:
	// a write that ends inside a word writes zeros over the rest of it, and a
	// later `mln_gfx.gpu_write_buffer` that ends before the host's bytes leaves
	// them. The background shader covers the target through what the first
	// wrote, and then its left half through what the second did. Returns the
	// error of a call that should succeed, or of a check that doesn't hold.
	host_writes :: proc(gpu: ^mln_gfx.Gpu, host: proc(data: []u8) -> web.Object) -> mln_gfx.Gpu_Error {
		target := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "target",
				size = SIZE,
				format = .Rgba8_Unorm,
				usage = {render_target = true, copy_src = true},
				sample_count = 1,
			},
		) or_return
		vertices, indices := quad(gpu) or_return
		program := &programs_background
		shader := mln_gfx.gpu_create_shader(gpu, &{program = program}) or_return

		write_props :: proc(
			gpu: ^mln_gfx.Gpu,
			host: proc(data: []u8) -> web.Object,
			from_host: [4]f32,
			size: int,
			before: Maybe([4]f32),
		) -> (
			props: mln_gfx.Buffer_Id,
			err: mln_gfx.Gpu_Error,
		) {
			props = mln_gfx.gpu_create_buffer(
				gpu,
				&{label = "props", usage = .Uniform, size = size_of(Background_Props_UBO)},
			) or_return
			if color, ok := before.?; ok {
				ubo := Background_Props_UBO {
					color   = color,
					opacity = 1.0,
				}
				mln_gfx.gpu_write_buffer(gpu, props, 0, mem.ptr_to_bytes(&ubo)) or_return
			}
			ubo := Background_Props_UBO {
				color   = from_host,
				opacity = 1.0,
			}
			array := host(mem.ptr_to_bytes(&ubo)[:size])
			defer web.object_destroy(&array)
			mln_gfx.gpu_write_buffer_from_host(gpu, props, 0, array) or_return
			return props, nil
		}
		// Opaque green, then red from the host up to the middle of the alpha:
		// its low bytes, which are 0.0's. The zeros after them make the alpha
		// 0.0, where 1.0's high bytes would leave 1.0.
		tail := write_props(gpu, host, {1.0, 0.0, 0.0, 0.0}, 14, [4]f32{0.0, 1.0, 0.0, 1.0}) or_return
		// Opaque blue from the host, then red 1.0 in the first word.
		kept := write_props(gpu, host, {0.0, 0.0, 1.0, 1.0}, size_of(Background_Props_UBO), nil) or_return
		red := [1]f32{1.0}
		mln_gfx.gpu_write_buffer(gpu, kept, 0, slice.reinterpret([]u8, red[:])) or_return

		bind :: proc(
			gpu: ^mln_gfx.Gpu,
			shader: mln_gfx.Shader_Id,
			props: mln_gfx.Buffer_Id,
			x_max: f32,
		) -> (
			bindings: mln_gfx.Bindings_Id,
			err: mln_gfx.Gpu_Error,
		) {
			props_id, found := mln_gfx.program_buffer_id(&programs_background, "props")
			if !found {
				return {}, mln_gfx.Gpu_Error_Invalid("the background shader reads no props")
			}
			projection := [1]mln_gfx.Projection_UBO{{matrix_ = tile_matrix(x_max)}}
			data := slice.reinterpret([]u8, projection[:])
			entries := [3]mln_gfx.Bind_Group_Entry {
				paint_params(gpu) or_return,
				whole(mln_gfx.PROJECTION_ID, buffer(gpu, .Storage, data) or_return, data),
				mln_gfx.Bind_Group_Entry_Buffer{id = props_id, buffer = props, size = size_of(Background_Props_UBO)},
			}
			return mln_gfx.gpu_create_bindings(gpu, &{label = "host writes", shader = shader, entries = entries[:]})
		}
		whole_target := bind(gpu, shader, tail, 1.0) or_return
		left := bind(gpu, shader, kept, 0.0) or_return
		layouts := [1]mln_gfx.Vertex_Buffer_Layout{position_layout(program, context.temp_allocator)}
		stencil := mln_gfx.STENCIL_MODE_DISABLED
		pipeline := mln_gfx.gpu_create_pipeline(
			gpu,
			&{
				shader = shader,
				vertex_buffers = layouts[:],
				state = fixed(mln_gfx.COLOR_MODE_UNBLENDED, mln_gfx.stencil_state_from_stencil_mode(&stencil)),
				targets = {color = .Rgba8_Unorm, sample_count = 1},
			},
		) or_return
		geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{shader = shader, vertex_buffers = {vertex_buffer(&layouts[0], vertices, 0)}, index_buffer = indices},
		) or_return
		mln_gfx.gpu_begin_pass(
			gpu,
			&{
				label = "host writes",
				color = mln_gfx.Color_Attachment{texture = target, load = mln_gfx.Rgba{0.0, 0.0, 0.0, 1.0}},
			},
		) or_return
		for bindings in ([2]mln_gfx.Bindings_Id{whole_target, left}) {
			covered := draw(pipeline, bindings, geometry, 6)
			mln_gfx.gpu_draw(gpu, &covered) or_return
		}
		mln_gfx.gpu_end_pass(gpu) or_return

		pixels := read(gpu, target, context.temp_allocator) or_return
		y := SIZE.height / 2
		if color := texel(pixels[:], SIZE.width / 4, y); color != {255, 0, 255, 255} {
			return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("a write before the host's bytes left them: %v", color))
		}
		if color := texel(pixels[:], SIZE.width * 3 / 4, y); color != {255, 0, 0, 0} {
			return mln_gfx.Gpu_Error_Invalid(
				fmt.tprintf("the host's write zeroed the rest of its last word: %v", color),
			)
		}
		return nil
	}
}
