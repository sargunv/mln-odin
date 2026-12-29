package mln_engine// lint: os-token (only a browser gives a device on a later turn)

@(require) import mln_style "mln:style"
@(require) import "mln:support"

when HAS_WEBGPU {
	// What `map_set_target_async` calls once: nil when the target is attached. The
	// error lives in temp memory.
	Set_Target_Done :: support.Closure(proc(env: rawptr, err: mln_style.Error))

	// Attaches a render target as `map_set_target` does, after asking the browser
	// for a WebGPU device where the target names none. `done` runs before this
	// returns unless a device has to come first, and then on a later turn of the
	// event loop, until when the map must live and stay in place.
	//
	// Takes ownership of `target` and `done`.
	map_set_target_async :: proc(self: ^Map, target: Map_Target, done: Set_Target_Done) {
		Waiting :: struct {
			map_: ^Map, // Borrowed: valid until `done` runs.
			plan: Target_Plan(Device_Surface), // Owned.
			done: Set_Target_Done, // Owned.
		}
		plan, err := map_target_plan(target, self.allocator)
		if err == nil && target_plan_needs_web_gpu_device(&plan, device_surface_presents_with_web_gpu) {
			target_device_request_web_gpu(
				DEVICE_OPTIONS_DEFAULT,
				support.closure_create(
					Waiting{self, plan, done},
					proc(env: rawptr, device: Target_Device, err: mln_style.Error) {
						waiting := (^Waiting)(env)
						err := err
						if err == nil {
							target_plan_set_web_gpu_device(&waiting.plan, device)
							plan := waiting.plan
							waiting.plan = {}
							err = map_attach_planned_target(waiting.map_, plan)
						}
						waiting.done.call(waiting.done.env, err)
					},
					proc(waiting: ^Waiting) {
						target_plan_destroy(&waiting.plan)
						support.closure_destroy(&waiting.done)
					},
					self.allocator,
				),
				self.allocator,
			)
			return
		}
		if err == nil {
			err = map_attach_planned_target(self, plan)
		}
		done := done
		done.call(done.env, err)
		support.closure_destroy(&done)
	}
}
