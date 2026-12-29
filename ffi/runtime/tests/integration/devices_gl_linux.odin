#+build linux
#+test
#+private file
package mln_ffi_runtime_tests_integration

// Devices that share objects with a host's OpenGL context, rings of the host's textures, and
// its surface.

@(require) import "core:sync" // feature: gl
@(require) import "core:testing" // feature: gl
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_engine "mln:engine" // feature: gl
@(require) import mln_runtime "mln:ffi/runtime" // feature: gl
@(require) import mln_gfx "mln:gfx" // feature: gl
@(require) import mln_style "mln:style" // feature: gl
@(require) import "mln:support" // feature: gl
@(require) import "mln:support/testkit" // feature: gl
@(require) import gl "vendor:OpenGL" // feature: gl

when mln_runtime.HAS_NATIVE_GL {
	// devices.odin's `SIZE`, which is private to that file.
	RING_SIZE :: mln_style.Size{TEXTURE_SIZE.width, TEXTURE_SIZE.height}

	RED :: [4]u8{255, 0, 0, 255}
	BLUE :: [4]u8{0, 0, 255, 255}

	gl_fence_of :: proc(sync_: mln_gfx.Gpu_Sync) -> mln_gl.Gl_Sync {
		return mln_gl.Gl_Sync(uintptr(sync_.handle))
	}

	// A host's fence, and whether the host's context still names one by it.
	Fence :: struct {
		host:  ^Gl_Host,
		fence: mln_gl.Gl_Sync,
	}

	// A name that is no longer a fence's is no error.
	is_fence :: proc(self: ^Fence) -> bool {
		gl_host_current(self.host)
		defer gl_host_done(self.host)
		return self.host.IsSync(self.fence)
	}

	@(test)
	devices__gl__a_view_keeps_its_frames_fence_through_runtime_shutdown :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		Shutdown :: enum {
			Drop,
			Release,
			Release_In_Callback,
		}
		host_, has_host := gl_host_make(.Gles, TEXTURE_SIZE)
		if !has_host do return
		defer gl_host_destroy(&host_)
		for shutdown in Shutdown {
			textures := [2]u32{gl_host_texture(&host_), gl_host_texture(&host_)}
			runtime_ := support_runtime_()
			map_ := solid_map(&runtime_, .Continuous, "#ff0000")
			target := mln_engine.Map_Target_Borrowed {
				size                = RING_SIZE,
				ring                = gl_host_ring(&host_, textures[:]),
				device              = gl_host_device(&host_),
				producer_sync_kinds = {.Open_Gl_Fence},
			}
			session := attach_target(&map_, target)
			testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
			frame := acquire(&session)
			defer mln_runtime.acquired_frame_destroy(&frame)
			produced := mln_runtime.acquired_frame_producer_sync(&frame)
			testing.expect_value(t, produced.kind, mln_gfx.Sync_Kind.Open_Gl_Fence)
			fence := Fence{&host_, gl_fence_of(produced)}
			view, view_err := mln_runtime.acquired_frame_view(&frame)
			expect_ok(view_err)
			session_destroy(&session)
			switch shutdown {
			case .Release_In_Callback:
				// The barrier's reply, on the map's own driver, holds the last handle of the
				// map, and releases the runtime once that is gone.
				Captures :: struct {
					last:     support.Receiver(mln_runtime.Map), // Owned.
					runtime:  mln_runtime.Runtime, // Owned.
					released: Maybe(mln_runtime.Reply(struct {})), // Owned.
				}
				last, last_receiver := support.channel_make(mln_runtime.Map, nil, support.process_allocator())
				released, released_waiter := reply_waiter_pair(struct {})
				callback := support.task_make(
					Captures{last_receiver, mln_runtime.runtime_clone(&runtime_), released},
					proc(c_: ^Captures, result: mln_runtime.Reply_Result(struct {})) {
						expect_ok(result.err)
						map_, _ := support.receiver_recv(c_.last)
						mln_runtime.map_destroy(&map_)
						released, _ := c_.released.?
						c_.released = nil
						expect_ok(mln_runtime.runtime_release(&c_.runtime, released))
					},
					proc(c_: ^Captures) {
						support.receiver_destroy(&c_.last)
						mln_runtime.runtime_destroy(&c_.runtime)
					},
				)
				expect_ok(mln_runtime.map_render_barrier(&map_, mln_runtime.reply_callback(callback)))
				support.sender_send(last, map_)
				support.sender_destroy(&last)
				_, released_err := reply_waiter_wait(released_waiter)
				expect_ok(released_err)
			case .Drop, .Release:
				disposed := start(command(&map_, mln_runtime.map_dispose))
				eventually(proc(frame: ^mln_runtime.Acquired_Frame) -> bool {
						return !mln_runtime.acquired_frame_session_live(frame)
					}, &frame)
				testing.expect(t, is_fence(&fence), "the dispose deleted the fence of a frame that a view holds")
				_, disposed_err := reply_waiter_wait(disposed)
				expect_ok(disposed_err)
				mln_runtime.map_destroy(&map_)
				if shutdown == .Release {
					wait(command(&runtime_.runtime, mln_runtime.runtime_release))
				}
			}
			mln_runtime.runtime_destroy(&runtime_.runtime)
			_, lost := mln_runtime.acquired_frame_view(&frame)
			expect_kind(t, lost, .Target_Lost)
			testing.expectf(
				t,
				is_fence(&fence),
				"%v: runtime shutdown deleted the fence of a frame that a view holds",
				shutdown,
			)
			mln_runtime.frame_view_destroy(&view)
			eventually(proc(fence: ^Fence) -> bool {return !is_fence(fence)}, &fence)
		}
	}

	@(test)
	devices__gl__a_ring_of_the_hosts_textures_hands_frames_back_with_fences :: proc(t: ^testing.T) {
		testkit.begin(t)
		a_ring_of_the_hosts_textures_hands_frames_back(t, .Gles)
	}

	@(test)
	devices__gl__a_ring_of_a_desktop_hosts_textures_hands_frames_back_with_fences :: proc(t: ^testing.T) {
		testkit.begin(t)
		a_ring_of_the_hosts_textures_hands_frames_back(t, .Gl)
	}

	// A ring of the textures of a host's context of `api`, and the context's surface, which
	// a session presents to.
	a_ring_of_the_hosts_textures_hands_frames_back :: proc(t: ^testing.T, api: mln_gl.Api) {
		context.allocator = support.process_allocator()
		host_, has_host := gl_host_make(api, TEXTURE_SIZE)
		if !has_host do return
		defer gl_host_destroy(&host_)
		textures := [2]u32{gl_host_texture(&host_), gl_host_texture(&host_)}
		device := gl_host_device(&host_)
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		borrowed := mln_engine.Map_Target_Borrowed {
			size                = RING_SIZE,
			ring                = gl_host_ring(&host_, textures[:]),
			device              = mln_engine.target_device_clone(&device),
			producer_sync_kinds = {.Open_Gl_Fence, .Cpu_Complete},
		}
		on_ring := attach_target(&map_, borrowed)
		defer session_destroy(&on_ring)
		capabilities, capabilities_err := mln_runtime.map_render_capabilities(&on_ring)
		expect_ok(capabilities_err)
		testing.expect_value(t, capabilities.producer_sync_kind, mln_gfx.Sync_Kind.Open_Gl_Fence)
		Case :: struct {
			color:    string,
			expected: [4]u8,
		}
		for case_ in ([2]Case{{"#ff0000", RED}, {"#0000ff", BLUE}}) {
			wait(command(&map_, mln_runtime.map_set_style_json, solid_style(case_.color)))
			testing.expect_value(t, render(&on_ring), mln_engine.Frame_Disposition.Rendered)
			frame := acquire(&on_ring)
			produced := mln_runtime.acquired_frame_producer_sync(&frame)
			testing.expect_value(t, produced.kind, mln_gfx.Sync_Kind.Open_Gl_Fence)
			// The session's fence is of the host's share group, and stays until the frame goes
			// back.
			gl_host_current(&host_)
			host_.WaitSync(gl_fence_of(produced), 0, gl.TIMEOUT_IGNORED)
			gl_host_done(&host_)
			testing.expect_value(t, gl_host_read(&host_, textures[frame.frame.slot]), case_.expected)
			give_back(frame, {kind = .Cpu_Complete})
		}
		wait(command(&on_ring.map_, mln_runtime.map_detach_target))

		// A session in the same share group presents to the host's surface.
		surface := mln_engine.Map_Target_Surface {
			size    = RING_SIZE,
			surface = mln_engine.device_surface_gl(mln_gl.Host_Surface(host_.pbuffer)),
			device  = device,
		}
		wait(command(&map_, mln_runtime.map_set_style_json, solid_style("#ff0000")))
		on_surface := attach_target(&map_, surface)
		defer session_destroy(&on_surface)
		testing.expect_value(t, render(&on_surface), mln_engine.Frame_Disposition.Rendered)
		wait(command(&on_surface.map_, mln_runtime.map_detach_target))
		testing.expect_value(t, gl_host_read(&host_, 0), RED)
	}
}
