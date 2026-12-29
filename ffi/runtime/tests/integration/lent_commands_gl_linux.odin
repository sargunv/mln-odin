#+build linux
#+test
#+private file
package mln_ffi_runtime_tests_integration

// The host that draws the quad in the OpenGL context that a frame lends it.

@(require) import "core:fmt" // feature: gl
@(require) import "core:sync" // feature: gl
@(require) import "core:testing" // feature: gl
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_runtime "mln:ffi/runtime" // feature: gl
@(require) import mln_style "mln:style" // feature: gl
@(require) import "mln:support" // feature: gl
@(require) import "mln:support/testkit" // feature: gl
@(require) import gl "vendor:OpenGL" // feature: gl

when mln_runtime.HAS_NATIVE_GL {
	VERTEX :: `#version 300 es
const vec2 corners[6] = vec2[6](
	vec2(-0.5, -0.5), vec2(0.5, -0.5), vec2(-0.5, 0.5),
	vec2(-0.5, 0.5), vec2(0.5, -0.5), vec2(0.5, 0.5));
void main() { gl_Position = vec4(corners[gl_VertexID], 0.0, 1.0); }
`
	FRAGMENT :: `#version 300 es
precision mediump float;
out vec4 color;
void main() { color = vec4(0.0, 1.0, 0.0, 1.0); }
`

	// The EGL context current on the thread, or nil.
	current_handle :: proc() -> mln_gl.Egl_Handle {
		egl, err := mln_gl.testing_egl_library()
		fmt.assertf(err == nil, "EGL: %v", err)
		return egl.GetCurrentContext()
	}

	Objects :: struct {
		program:      u32,
		vertex_array: u32,
	}

	Gl_Quad_Host :: struct {
		using arc:                    support.Arc,
		lending_host:                 Lending_Host,
		calls:                        ^Calls, // Strong.
		mutex:                        sync.Mutex,
		// They go with the session's context.
		objects:                      Maybe(Objects), // guarded by mutex
		// The context the host drew on, nil before it does.
		drawn_on:                     mln_gl.Egl_Handle, // guarded by mutex
		// Whether that context was current when the host deinitialized.
		deinitialized_on_its_context: Maybe(bool), // guarded by mutex
	}

	@(rodata)
	gl_quad_host_vtable := Lending_Host_VTable {
		prerender    = gl_quad_host_prerender,
		render       = gl_quad_host_render,
		deinitialize = gl_quad_host_deinitialize,
	}

	// A strong reference; let go of it with `support.arc_release`.
	gl_quad_host_create :: proc() -> ^Gl_Quad_Host {
		allocator := support.process_allocator()
		self := support.arc_create(
			Gl_Quad_Host{calls = support.arc_create(Calls{}, allocator)},
			proc(self: ^Gl_Quad_Host) {support.arc_release(self.calls)},
			allocator,
		)
		self.lending_host = {
			owner  = &self.arc,
			vtable = &gl_quad_host_vtable,
		}
		return self
	}

	gl_quad_host_prerender :: proc(lending_host: ^Lending_Host, parameters: ^Prerender_Parameters) {
		_, ok := parameters.encoder.(mln_gl.Custom_Layer_Encoder)
		fmt.assertf(ok, "an OpenGL encoder")
		calls_prerender(container_of(lending_host, Gl_Quad_Host, "lending_host").calls, parameters)
	}

	gl_quad_host_render :: proc(lending_host: ^Lending_Host, parameters: ^Render_Parameters) {
		self := container_of(lending_host, Gl_Quad_Host, "lending_host")
		calls_render(self.calls, parameters)
		pass, ok := &parameters.pass.(mln_gl.Custom_Layer_Pass)
		fmt.assertf(ok, "an OpenGL pass")
		functions := pass.gl
		sync.guard(&self.mutex)
		self.drawn_on = current_handle()
		if self.objects == nil {
			made := Objects {
				program = gl_program(functions, VERTEX, FRAGMENT),
			}
			functions.GenVertexArrays(1, &made.vertex_array)
			self.objects = made
		}
		objects := &self.objects.?
		for capability in ([?]u32{gl.DEPTH_TEST, gl.STENCIL_TEST, gl.BLEND, gl.SCISSOR_TEST, gl.CULL_FACE}) {
			functions.Disable(capability)
		}
		functions.ColorMask(true, true, true, true)
		functions.UseProgram(objects.program)
		functions.BindVertexArray(objects.vertex_array)
		draw_arrays := (proc "c" (mode: u32, first, count: i32))(gl_function("glDrawArrays"))
		draw_arrays(gl.TRIANGLES, 0, 6)
	}

	gl_function :: proc(name: cstring) -> rawptr {
		egl, err := mln_gl.testing_egl_library()
		fmt.assertf(err == nil, "EGL: %v", err)
		return egl.GetProcAddress(name)
	}

	gl_quad_host_deinitialize :: proc(lending_host: ^Lending_Host) {
		self := container_of(lending_host, Gl_Quad_Host, "lending_host")
		if sync.guard(&self.mutex) {
			self.objects = nil
			self.deinitialized_on_its_context = self.drawn_on != nil && current_handle() == self.drawn_on
		}
		calls_add(&self.calls.deinitializations)
	}

	@(test)
	lent_commands__gl__a_quad_draws_at_its_place_among_the_layers :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		check(t, .Open_GL, proc() -> (host: ^Lending_Host, calls: ^Calls) {
			made := gl_quad_host_create()
			return &made.lending_host, support.arc_clone(made.calls)
		})
	}

	@(test)
	lent_commands__gl__a_host_deinitializes_on_its_context_however_its_layer_goes :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		End :: struct {
			name:   string,
			let_go: proc(map_: ^mln_runtime.Map),
		}
		draw :: proc(map_: ^mln_runtime.Map) {
			image := lent_still(map_)
			mln_style.bitmap_image_destroy(&image)
		}
		ends := [4]End{{"a removed layer", proc(map_: ^mln_runtime.Map) {
					wait(command(map_, mln_runtime.map_remove_style_layer, "quad"))
					draw(map_)
				}}, {"a replaced host", proc(map_: ^mln_runtime.Map) {
					wait(command(map_, mln_runtime.map_remove_style_layer, "quad"))
					other := gl_quad_host_create()
					above: Maybe(string)
					wait(command(map_, mln_runtime.map_add_style_layer, layer("quad", &other.lending_host), above))
					draw(map_)
				}}, {
				"cleared data",
				proc(map_: ^mln_runtime.Map) {wait(command(map_, mln_runtime.map_clear_data))},
			}, {"a released map", proc(map_: ^mln_runtime.Map) {wait(command(map_, mln_runtime.map_release))}}}
		runtime_ := lends_runtime_()
		defer test_runtime_destroy(&runtime_)
		for end in ends {
			host_ := gl_quad_host_create()
			defer support.arc_release(host_)
			map_, has_device := lent_session(&runtime_, .Open_GL, support.arc_clone(&host_.lending_host), nil)
			if !has_device do return
			defer mln_runtime.map_destroy(&map_)
			draw(&map_)
			testing.expectf(t, calls_count(&host_.calls.renders) == 1, "%s", end.name)
			end.let_go(&map_)
			testing.expectf(t, calls_count(&host_.calls.deinitializations) == 1, "%s", end.name)
			sync.guard(&host_.mutex)
			testing.expectf(t, host_.deinitialized_on_its_context == true, "%s: the context was current", end.name)
		}
	}
}
