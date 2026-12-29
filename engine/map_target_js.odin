package mln_engine// lint: os-token (only a browser gives a device on a later turn)

@(require) import mln_style "mln:style"
@(require) import "mln:support"

when HAS_WEBGPU || HAS_WEBGL {
	// What `map_set_target_async` calls once: nil when the target is attached. The
	// error lives in temp memory.
	Set_Target_Done :: support.Closure(proc(env: rawptr, err: mln_style.Error))

	// Attaches a render target as `map_set_target` does, after asking the browser
	// for a WebGPU device where the target names none, and after the browser
	// restores the lost WebGL2 context of the target's canvas. `done` runs before
	// this returns unless one of them has to come first, and then on a later turn of
	// the event loop, until when the map must live and stay in place.
	//
	// Takes ownership of `target` and `done`.
	map_set_target_async :: proc(self: ^Map, target: Map_Target, done: Set_Target_Done) {
		plan, err := map_target_plan(target, self.allocator)
		waiting := Waiting_Target{self, plan, done}
		if err != nil {
			waiting_target_finish(&waiting, err)
			return
		}
		when HAS_WEBGPU {
			if target_plan_needs_web_gpu_device(&waiting.plan, device_surface_presents_with_web_gpu) {
				target_device_request_web_gpu(
					DEVICE_OPTIONS_DEFAULT,
					support.closure_create(waiting, proc(env: rawptr, device: Target_Device, err: mln_style.Error) {
							waiting := (^Waiting_Target)(env)
							if err != nil {
								waiting_target_finish(waiting, err)
								return
							}
							target_plan_set_web_gpu_device(&waiting.plan, device)
							ready := waiting^
							waiting^ = {}
							waiting_target_attach_restored(ready)
						}, waiting_target_destroy, self.allocator),
					self.allocator,
				)
				return
			}
		}
		waiting_target_attach_restored(waiting)
	}

	// A planned target that attaches once the browser gave what it needs.
	@(private = "file")
	Waiting_Target :: struct {
		map_: ^Map, // Borrowed: valid until `done` runs.
		plan: Target_Plan(Device_Surface), // Owned.
		done: Set_Target_Done, // Owned.
	}

	@(private = "file")
	waiting_target_destroy :: proc(self: ^Waiting_Target) {
		target_plan_destroy(&self.plan)
		support.closure_destroy(&self.done)
	}

	// Attaches the target once its canvas has a context, now or on a later turn.
	// Takes ownership of `self`.
	@(private = "file")
	waiting_target_attach_restored :: proc(self: Waiting_Target) {
		self := self
		when HAS_WEBGL {
			allocator := self.map_.allocator
			restored := support.closure_create(self, proc(env: rawptr) {
					waiting_target_attach((^Waiting_Target)(env))
				}, waiting_target_destroy, allocator)
			if !target_plan_wait_web_gl_restored(&self.plan, device_surface_canvas, restored, allocator) {
				restored.call(restored.env)
				support.closure_destroy(&restored)
			}
		} else {
			waiting_target_attach(&self)
		}
	}

	// Attaches the target, which leaves `self` empty.
	@(private = "file")
	waiting_target_attach :: proc(self: ^Waiting_Target) {
		plan := self.plan
		self.plan = {}
		waiting_target_finish(self, map_attach_planned_target(self.map_, plan))
	}

	// Calls `done` with `err`, and leaves `self` empty.
	@(private = "file")
	waiting_target_finish :: proc(self: ^Waiting_Target, err: mln_style.Error) {
		self.done.call(self.done.env, err)
		waiting_target_destroy(self)
		self^ = {}
	}
}
