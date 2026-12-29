#+build linux
#+test
#+private file
package mln_ffi_runtime_tests_integration

// The depth textures of rings on OpenGL.

@(require) import "core:fmt" // feature: gl
@(require) import "core:log" // feature: gl
@(require) import "core:testing" // feature: gl
@(require) import mln_engine "mln:engine" // feature: gl
@(require) import mln_runtime "mln:ffi/runtime" // feature: gl
@(require) import mln_gfx "mln:gfx" // feature: gl
@(require) import "mln:support" // feature: gl
@(require) import "mln:support/testkit" // feature: gl
@(require) import gl "vendor:OpenGL" // feature: gl

when mln_runtime.HAS_NATIVE_GL {
	// `DEPTH_SIZE`, which the backends take as gfx's.
	RING_SIZE :: mln_gfx.Size{DEPTH_SIZE.width, DEPTH_SIZE.height}

	// Reads a depth texture by drawing its depth, as 24 bits, into the bytes of a color
	// texture.
	VERTEX :: `#version 300 es
void main() {
	vec2 corner = vec2(float((gl_VertexID & 1) << 2), float((gl_VertexID & 2) << 1)) - 1.0;
	gl_Position = vec4(corner, 0.0, 1.0);
}`
	FRAGMENT :: `#version 300 es
precision highp float;
precision highp int;
uniform highp sampler2D depth;
out vec4 color;
void main() {
	uint value = uint(texelFetch(depth, ivec2(gl_FragCoord.xy), 0).r * 16777215.0 + 0.5);
	color = vec4(uvec4(value & 255u, (value >> 8) & 255u, (value >> 16) & 255u, 255u)) / 255.0;
}`

	// The depth of `texture` at each pixel, row by row from OpenGL's bottom, in temp memory.
	read_depth :: proc(host_: ^Gl_Host, texture: u32) -> []f64 {
		target := gl_host_texture(host_, gl.RGBA8)
		width, height := i32(RING_SIZE.width), i32(RING_SIZE.height)
		pixels := make([][4]u8, int(width * height), context.temp_allocator)
		{
			gl_host_current(host_)
			defer gl_host_done(host_)
			program := gl_program(&host_.renderers, VERTEX, FRAGMENT)
			framebuffer, vertex_array: u32
			host_.GenFramebuffers(1, &framebuffer)
			host_.BindFramebuffer(gl.FRAMEBUFFER, framebuffer)
			host_.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, target, 0)
			host_.GenVertexArrays(1, &vertex_array)
			host_.BindVertexArray(vertex_array)
			host_.Viewport(0, 0, width, height)
			host_.UseProgram(program)
			host_.ActiveTexture(gl.TEXTURE0)
			host_.BindTexture(gl.TEXTURE_2D, texture)
			host_.Uniform1i(host_.GetUniformLocation(program, "depth"), 0)
			host_.DrawArrays(gl.TRIANGLES, 0, 3)
			host_.ReadPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(pixels))
			host_.BindFramebuffer(gl.FRAMEBUFFER, 0)
			host_.DeleteFramebuffers(1, &framebuffer)
			host_.DeleteVertexArrays(1, &vertex_array)
			host_.DeleteProgram(program)
			host_.DeleteTextures(1, &target)
		}
		depths := make([]f64, len(pixels), context.temp_allocator)
		for texel, i in pixels {
			depths[i] = f64(u32(texel[0]) | u32(texel[1]) << 8 | u32(texel[2]) << 16) / 0x00ff_ffff
		}
		return depths
	}

	// An OpenGL ring's depth textures get the frame's depth, which the frame's projection
	// predicts in OpenGL's clip space: the same depth that the other backends write.
	@(test)
	frame_depth__gl__an_open_gl_rings_depth_textures_hold_the_frames_depth :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		host_, has_host := gl_host_make(.Gles, RING_SIZE)
		if !has_host do return
		defer gl_host_destroy(&host_)
		colors := [2]u32{gl_host_texture(&host_), gl_host_texture(&host_)}
		Env :: struct {
			host:   ^Gl_Host,
			depths: [2]u32,
		}
		env := Env {
			&host_,
			{gl_host_texture(&host_, gl.DEPTH32F_STENCIL8), gl_host_texture(&host_, gl.DEPTH32F_STENCIL8)},
		}
		target := mln_engine.Map_Target_Borrowed {
			size                = DEPTH_SIZE,
			ring                = gl_host_ring(&host_, colors[:], env.depths[:]),
			device              = gl_host_device(&host_),
			producer_sync_kinds = {.Cpu_Complete},
		}
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		check_frame_depth(
			t,
			&runtime_,
			"an OpenGL ring",
			target,
			.Negative_One_To_One,
			nil,
			&env,
			proc(env: ^Env, frame: ^mln_runtime.Acquired_Frame) -> []f64 {
				// The host samples the texture in its own context, as a host that reads the
				// frame's depth does. OpenGL's rows start at the bottom.
				depths := read_depth(env.host, env.depths[frame.frame.slot])
				flipped := make([dynamic]f64, 0, len(depths), context.temp_allocator)
				width := int(RING_SIZE.width)
				for row := int(RING_SIZE.height) - 1; row >= 0; row -= 1 {
					append(&flipped, ..depths[row * width:][:width])
				}
				return flipped[:]
			},
		)
	}

	// An OpenGL device's exported ring that keeps depth copies each frame's depth beside its
	// dmabuf, top row first as the dmabuf holds its frame, into a texture of the device's
	// share group.
	@(test)
	frame_depth__gl__an_open_gl_exported_ring_keeps_the_frames_depth :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		host_, has_host := gl_host_make(.Gles, RING_SIZE)
		if !has_host do return
		defer gl_host_destroy(&host_)
		device := gl_host_device(&host_)
		if .Dma_Buf not_in mln_engine.target_device_export_kinds(&device) {
			log.info("skipped: the OpenGL device exports no dmabufs")
			mln_engine.target_device_destroy(&device)
			return
		}
		target := mln_engine.Map_Target_Exported {
			size = DEPTH_SIZE,
			ring = {
				depth = 2,
				kinds = {.Dma_Buf},
				dma_buf_formats = make([dynamic]mln_gfx.Dma_Buf_Format, support.process_allocator()),
				keep_depth = true,
			},
			device = device,
			producer_sync_kinds = {.Cpu_Complete},
		}
		append(&target.ring.dma_buf_formats, mln_gfx.Dma_Buf_Format{fourcc = ABGR8888, modifier = LINEAR})
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		Env :: struct {
			t:    ^testing.T,
			host: ^Gl_Host,
		}
		env := Env{t, &host_}
		check_frame_depth(
			t,
			&runtime_,
			"an OpenGL exported ring",
			target,
			.Negative_One_To_One,
			nil,
			&env,
			proc(env: ^Env, frame: ^mln_runtime.Acquired_Frame) -> []f64 {
				texture := mln_runtime.acquired_frame_texture(frame)
				_, is_gl := texture.native.?.(mln_engine.Frame_Texture_Kind_Open_Gl)
				testing.expect(env.t, is_gl)
				depth, has_depth := &texture.depth.?
				fmt.assertf(has_depth, "the frame keeps no depth texture: %v", texture^)
				native, is_gl_depth := depth.texture.(mln_gfx.Native_Texture_Open_Gl)
				fmt.assertf(is_gl_depth, "the frame keeps no OpenGL depth texture: %v", texture^)
				testing.expect_value(env.t, native.internal_format, u32(gl.DEPTH24_STENCIL8))
				return read_depth(env.host, native.texture)
			},
		)
	}
}
