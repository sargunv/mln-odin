#+test
#+private file
package mln_builtins

// Tests of the conformance cases (conformance.odin, conformance_cases.odin,
// conformance_terrain.odin), of `assert_checks_pass` and of the cases' programs
// (conformance_programs.odin, conformance_msl.odin), without a device.
//
// The backends' tests run the cases on a backend that passes them, so they
// don't tell a check that holds from one that never fails, and Metal's never
// run `wall_quads`, a stencil clear inside a pass, a triangle fan or a line
// loop. testdata/builtins-conformance-03/cases.txt holds every call that the
// oracle's cases make on a backend, and what the backend returned (its README
// says how it is made). `Replay` is a backend that checks that a case makes
// these calls, in this order, and returns what the oracle's got.

@(require) import "base:runtime" // feature: gpu-conformance
@(require) import "core:fmt" // feature: gpu-conformance
@(require) import "core:hash" // feature: gpu-conformance
@(require) import "core:os" // feature: gpu-conformance
@(require) import "core:strconv" // feature: gpu-conformance
@(require) import "core:strings" // feature: gpu-conformance
@(require) import "core:testing" // feature: gpu-conformance

@(require) import mln_gfx "mln:gfx" // feature: gpu-conformance
@(require) import "mln:support" // feature: gpu-conformance
@(require) import "mln:support/testkit" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	// A case of cases.txt. Its strings are slices of the file's text.
	Recorded :: struct {
		name:    string,
		caps:    mln_gfx.Caps,
		// Whether the oracle's case passed; it failed with `message` otherwise.
		passes:  bool,
		message: string,
		// Each call, as `<backend> <call> -> <what it returned>`, and each end
		// of a job that a call returned.
		calls:   []string,
		// For each call, the bytes of the texels it returned whose change the
		// oracle's case notices, as `<from>-<to>` ranges; "" for a call that
		// returned none.
		watched: []string,
	}

	// How a replay answers one call otherwise than cases.txt.
	Change :: enum {
		// It doesn't.
		None,
		// The call fails with `Gpu_Error_Out_Of_Memory`, which no case expects.
		Fails,
		// A call that failed succeeds; texels and flags are inverted; a lending
		// succeeds without a call of the closure.
		Differs,
		// The byte `Changed.byte` of the texels is `Changed.value`.
		Byte,
	}

	// The one call that a replay answers otherwise.
	Changed :: struct {
		call:   int,
		change: Change,
		byte:   int,
		value:  u8,
	}

	Replay_Stream :: struct {
		calls:    []string,
		next:     int,
		changed:  Changed,
		// The first call that isn't the recorded one. In temp memory.
		diverged: string,
		// How many jobs calls returned.
		jobs:     int,
		// The jobs that ended since the last call, in order. The thread that a
		// job runs on writes it, which its caller joins before the next call.
		ended:    [4]Replay_End,
		ends:     int,
		// Whether `replay_drop` ran.
		dropped:  bool,
	}

	// The end of a job.
	Replay_End :: struct {
		job: int,
		// Whether it ran, or was dropped unrun.
		ran: bool,
	}

	// What a job of `replay_job` captures.
	Replay_Job :: struct {
		stream: ^Replay_Stream, // Borrowed: valid for the case, which ends its jobs.
		end:    Replay_End,
	}

	Replay :: struct {
		gpu:    mln_gfx.Gpu,
		caps:   mln_gfx.Caps,
		// Which of a case's backends this is, from 0.
		tag:    int,
		stream: ^Replay_Stream, // Borrowed: valid for the case.
	}

	// What the backend answers `call` with, and how the caller changes that.
	// Every call from the first that isn't the recorded one fails.
	replay_call :: proc(self: ^Replay, call: string) -> (result: string, change: Change) {
		s := self.stream
		replay_end_jobs(self)
		if s.diverged != "" {
			return "err OutOfMemory", .None
		}
		index := s.next
		s.next += 1
		recorded := s.calls[index] if index < len(s.calls) else "nothing -> err OutOfMemory"
		arrow := strings.last_index(recorded, " -> ")
		expected, answer := recorded[:arrow], recorded[arrow + len(" -> "):]
		made := fmt.tprintf("%d %s", self.tag, call)
		if made != expected {
			s.diverged = fmt.tprintf("call %d is\n%s\nnot\n%s", index, made, expected)
			return "err OutOfMemory", .None
		}
		if index != s.changed.call || s.changed.change == .None {
			return answer, .None
		}
		if s.changed.change == .Fails {
			return "err OutOfMemory", .None
		}
		return answer, s.changed.change
	}

	// Checks the ends of the jobs that ended since the last call.
	replay_end_jobs :: proc(self: ^Replay) {
		s := self.stream
		for end in s.ended[:s.ends] {
			index := s.next
			s.next += 1
			made := fmt.tprintf("%d job%d %s -> ok", self.tag, end.job, "ran" if end.ran else "dropped")
			recorded := s.calls[index] if index < len(s.calls) else "nothing"
			if s.diverged == "" && made != recorded {
				s.diverged = fmt.tprintf("call %d is\n%s\nnot\n%s", index, made, recorded)
			}
		}
		s.ends = 0
	}

	// The job that the backend answers `call` with, if any.
	replay_job :: proc(self: ^Replay, call: string) -> mln_gfx.Compile_Job {
		result, _ := replay_call(self, call)
		if !strings.has_prefix(result, "job") {
			return {}
		}
		job := self.stream.jobs
		self.stream.jobs += 1
		return support.job_make(
			Replay_Job{stream = self.stream, end = {job = job}},
			proc(job: ^Replay_Job) {job.end.ran = true},
			proc(job: ^Replay_Job) {
				s := job.stream
				s.ended[s.ends] = job.end
				s.ends += 1
			},
		)
	}

	replay_flag :: proc(self: ^Replay, call: string) -> bool {
		result, change := replay_call(self, call)
		return (result == "true") != (change == .Differs)
	}

	// The error that `result` names; nil for another result.
	replay_error :: proc(result: string) -> mln_gfx.Gpu_Error {
		text, failed := support.strip_prefix(result, "err ")
		if !failed {
			return nil
		}
		variant, kind, _ := support.split_once(text, " ")
		switch variant {
		case "UnknownId":
			return mln_gfx.Gpu_Error_Unknown_Id(kind)
		case "InUse":
			return mln_gfx.Gpu_Error_In_Use(kind)
		case "Unsupported":
			return mln_gfx.Gpu_Error_Unsupported("replayed")
		case "Invalid":
			return mln_gfx.Gpu_Error_Invalid("replayed")
		case "OutOfMemory":
			return mln_gfx.Gpu_Error_Out_Of_Memory("replayed")
		}
		fmt.panicf("no such error: %s", text)
	}

	replay_unit :: proc(self: ^Replay, call: string) -> mln_gfx.Gpu_Error {
		result, change := replay_call(self, call)
		if change == .Differs {
			return nil
		}
		return replay_error(result)
	}

	// The id that `result` names, `<kind><number>`.
	replay_id :: proc(self: ^Replay, $T: typeid, call: string) -> (id: T, err: mln_gfx.Gpu_Error) {
		result, change := replay_call(self, call)
		number := 9999
		if change != .Differs {
			replay_error(result) or_return
			digits := strings.trim_left(result, "abcdefghijklmnopqrstuvwxyz")
			ok: bool
			number, ok = strconv.parse_int(digits, 10)
			fmt.assertf(ok, "no id: %s", result)
		}
		return T(mln_gfx.Id_Data{slot = {idx = u32(number) + 1, gen = 1}, map_ = u32(self.tag) + 1}), nil
	}

	id_name :: proc(kind: string, data: mln_gfx.Id_Data) -> string {
		return fmt.tprintf("%s%d", kind, int(data.slot.idx) - 1)
	}
	name :: proc {
		buffer_name,
		texture_name,
		sampler_name,
		shader_name,
		pipeline_name,
		bindings_name,
		geometry_name,
		readback_name,
		resource_name,
	}
	buffer_name :: proc(id: mln_gfx.Buffer_Id) -> string {return id_name("b", mln_gfx.Id_Data(id))}
	texture_name :: proc(id: mln_gfx.Texture_Id) -> string {return id_name("t", mln_gfx.Id_Data(id))}
	sampler_name :: proc(id: mln_gfx.Sampler_Id) -> string {return id_name("s", mln_gfx.Id_Data(id))}
	shader_name :: proc(id: mln_gfx.Shader_Id) -> string {return id_name("sh", mln_gfx.Id_Data(id))}
	pipeline_name :: proc(id: mln_gfx.Pipeline_Id) -> string {return id_name("p", mln_gfx.Id_Data(id))}
	bindings_name :: proc(id: mln_gfx.Bindings_Id) -> string {return id_name("bg", mln_gfx.Id_Data(id))}
	geometry_name :: proc(id: mln_gfx.Geometry_Id) -> string {return id_name("g", mln_gfx.Id_Data(id))}
	readback_name :: proc(id: mln_gfx.Readback_Id) -> string {return id_name("rb", mln_gfx.Id_Data(id))}
	resource_name :: proc(id: mln_gfx.Resource_Id) -> string {
		text: string
		switch v in id {
		case mln_gfx.Buffer_Id:
			text = name(v)
		case mln_gfx.Texture_Id:
			text = name(v)
		case mln_gfx.Sampler_Id:
			text = name(v)
		case mln_gfx.Shader_Id:
			text = name(v)
		case mln_gfx.Pipeline_Id:
			text = name(v)
		case mln_gfx.Bindings_Id:
			text = name(v)
		case mln_gfx.Geometry_Id:
			text = name(v)
		case mln_gfx.Readback_Id:
			text = name(v)
		}
		return text
	}

	hash_text :: proc(data: []u8) -> string {
		return fmt.tprintf("%d %016x", len(data), hash.fnv64a(data))
	}

	region_text :: proc(r: mln_gfx.Texture_Region) -> string {
		return fmt.tprintf("%d %d %dx%d", r.x, r.y, r.size.width, r.size.height)
	}

	f32_text :: proc(v: f32) -> string {
		b := strings.builder_make(context.temp_allocator)
		support.write_rust_display_f32(&b, v)
		return strings.to_string(b)
	}

	rgba_text :: proc(color: mln_gfx.Rgba) -> string {
		return strings.join(
			{f32_text(color.r), f32_text(color.g), f32_text(color.b), f32_text(color.a)},
			",",
			context.temp_allocator,
		)
	}

	replay_caps :: proc(gpu: ^mln_gfx.Gpu) -> ^mln_gfx.Caps {
		return &container_of(gpu, Replay, "gpu").caps
	}

	replay_create_buffer :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Buffer_Desc,
	) -> (
		id: mln_gfx.Buffer_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		usage := mln_gfx.buffer_usage_debug_names[desc.usage]
		return replay_id(
			self,
			mln_gfx.Buffer_Id,
			fmt.tprintf("create_buffer \"%s\" %s %d", desc.label, usage, desc.size),
		)
	}

	replay_write_buffer :: proc(
		gpu: ^mln_gfx.Gpu,
		buffer: mln_gfx.Buffer_Id,
		offset: u64,
		data: []u8,
	) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Replay, "gpu")
		return replay_unit(self, fmt.tprintf("write_buffer %s %d %s", name(buffer), offset, hash_text(data)))
	}

	replay_create_texture :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Texture_Desc,
	) -> (
		id: mln_gfx.Texture_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		call := fmt.tprintf(
			"create_texture \"%s\" %dx%d %s sampled=%t render_target=%t copy_src=%t mipmapped=%t",
			desc.label,
			desc.size.width,
			desc.size.height,
			mln_gfx.texture_format_debug_names[desc.format],
			desc.usage.sampled,
			desc.usage.render_target,
			desc.usage.copy_src,
			desc.mipmapped,
		)
		return replay_id(self, mln_gfx.Texture_Id, call)
	}

	replay_write_texture :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		region: mln_gfx.Texture_Region,
		data: []u8,
	) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Replay, "gpu")
		call := fmt.tprintf("write_texture %s %s %s", name(texture), region_text(region), hash_text(data))
		return replay_unit(self, call)
	}

	replay_generate_mipmaps :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Replay, "gpu")
		return replay_unit(self, fmt.tprintf("generate_mipmaps %s", name(texture)))
	}

	replay_create_sampler :: proc(
		gpu: ^mln_gfx.Gpu,
		state: mln_gfx.Sampler_State,
	) -> (
		id: mln_gfx.Sampler_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		compare := "none"
		if function, ok := state.compare.?; ok {
			compare = mln_gfx.compare_function_debug_names[function]
		}
		call := fmt.tprintf(
			"create_sampler %s %s %s %d mipmapped=%t %s",
			mln_gfx.texture_filter_type_debug_names[state.filter],
			mln_gfx.texture_wrap_type_debug_names[state.wrap_u],
			mln_gfx.texture_wrap_type_debug_names[state.wrap_v],
			state.max_anisotropy,
			state.mipmapped,
			compare,
		)
		return replay_id(self, mln_gfx.Sampler_Id, call)
	}

	replay_create_shader :: proc(
		gpu: ^mln_gfx.Gpu,
		key: ^mln_gfx.Shader_Key,
	) -> (
		id: mln_gfx.Shader_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "create_shader ")
		mln_gfx.shader_key_debug_format(&b, key)
		return replay_id(self, mln_gfx.Shader_Id, strings.to_string(b))
	}

	replay_prepare_shader :: proc(gpu: ^mln_gfx.Gpu, key: ^mln_gfx.Shader_Key) -> mln_gfx.Compile_Job {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "prepare_shader ")
		mln_gfx.shader_key_debug_format(&b, key)
		return replay_job(container_of(gpu, Replay, "gpu"), strings.to_string(b))
	}

	replay_prepares_shaders :: proc(gpu: ^mln_gfx.Gpu) -> bool {
		return replay_flag(container_of(gpu, Replay, "gpu"), "prepares_shaders")
	}

	// The shader of `desc`, and the rest of its key.
	pipeline_text :: proc(desc: ^mln_gfx.Pipeline_Desc) -> string {
		key := mln_gfx.pipeline_desc_to_key(desc^, context.temp_allocator)
		b := strings.builder_make(context.temp_allocator)
		mln_gfx.pipeline_key_debug_format(&b, &key)
		text := strings.to_string(b)
		return fmt.tprintf("%s %s", name(desc.shader), text[strings.index(text, "vertex_buffers"):])
	}

	replay_prepare_pipeline :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pipeline_Desc) -> mln_gfx.Compile_Job {
		return replay_job(container_of(gpu, Replay, "gpu"), fmt.tprintf("prepare_pipeline %s", pipeline_text(desc)))
	}

	replay_prepares_pipelines :: proc(gpu: ^mln_gfx.Gpu) -> bool {
		return replay_flag(container_of(gpu, Replay, "gpu"), "prepares_pipelines")
	}

	replay_create_pipeline :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Pipeline_Desc,
	) -> (
		id: mln_gfx.Pipeline_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		return replay_id(self, mln_gfx.Pipeline_Id, fmt.tprintf("create_pipeline %s", pipeline_text(desc)))
	}

	replay_create_bindings :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Bindings_Desc,
	) -> (
		id: mln_gfx.Bindings_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "create_bindings \"%s\" %s", desc.label, name(desc.shader))
		for entry in desc.entries {
			switch e in entry {
			case mln_gfx.Bind_Group_Entry_Buffer:
				_, block := e.id.(mln_gfx.Block_Binding)
				fmt.sbprintf(
					&b,
					" %s%d=%s+%d..%d",
					"block" if block else "vertices",
					mln_gfx.buffer_binding_index(e.id),
					name(e.buffer),
					e.offset,
					e.size,
				)
			case mln_gfx.Bind_Group_Entry_Texture:
				slot := int(e.slot)
				fmt.sbprintf(&b, " slot%d=%s/%s", slot, name(e.texture), name(e.sampler))
			}
		}
		return replay_id(self, mln_gfx.Bindings_Id, strings.to_string(b))
	}

	replay_create_geometry :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Geometry_Desc,
	) -> (
		id: mln_gfx.Geometry_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "create_geometry %s", name(desc.shader))
		for binding in desc.vertex_buffers {
			fmt.sbprintf(&b, " [%d %s", binding.layout.stride, mln_gfx.vertex_step_debug_names[binding.layout.step])
			for a in binding.layout.attributes {
				format := mln_gfx.attribute_data_type_debug_names[a.format]
				fmt.sbprintf(&b, " %d:%s@%d", a.location, format, a.offset)
			}
			fmt.sbprintf(&b, "]%s+%d", name(binding.slice.buffer), binding.slice.offset)
		}
		fmt.sbprintf(&b, " indices=%s", name(desc.index_buffer))
		return replay_id(self, mln_gfx.Geometry_Id, strings.to_string(b))
	}

	replay_destroy :: proc(gpu: ^mln_gfx.Gpu, resource: mln_gfx.Resource_Id) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Replay, "gpu")
		return replay_unit(self, fmt.tprintf("destroy %s", name(resource)))
	}

	replay_begin_pass :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pass_Desc) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Replay, "gpu")
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "begin_pass \"%s\"", desc.label)
		if color, ok := desc.color.?; ok {
			fmt.sbprintf(&b, " color=%s ", name(color.texture))
			switch load in color.load {
			case mln_gfx.Load_Op_Load:
				strings.write_string(&b, "load")
			case mln_gfx.Rgba:
				fmt.sbprintf(&b, "clear(%s)", rgba_text(load))
			}
		}
		if d, ok := desc.depth_stencil.?; ok {
			fmt.sbprintf(&b, " depth_stencil=%s ", name(d.texture))
			switch load in d.depth {
			case mln_gfx.Load_Op_Load:
				strings.write_string(&b, "load")
			case f32:
				fmt.sbprintf(&b, "clear(%s)", f32_text(load))
			}
			fmt.sbprintf(&b, " %s ", mln_gfx.store_op_debug_names[d.depth_store])
			switch load in d.stencil {
			case mln_gfx.Load_Op_Load:
				strings.write_string(&b, "load")
			case u32:
				fmt.sbprintf(&b, "clear(%d)", load)
			}
			fmt.sbprintf(&b, " %s", mln_gfx.store_op_debug_names[d.stencil_store])
		}
		return replay_unit(self, strings.to_string(b))
	}

	replay_draw :: proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Replay, "gpu")
		d := &draw.dynamic_
		what := fmt.tprintf("%s %s %s", name(draw.pipeline), name(draw.bindings), name(draw.geometry))
		call := fmt.tprintf(
			"draw %s %d+%d base=%d instances=%d+%d global=%d depth=%s..%s scissor=%d,%d,%d,%d ref=%d blend=%s line=%s",
			what,
			draw.first_index,
			draw.index_count,
			draw.base_vertex,
			draw.first_instance,
			draw.instance_count,
			draw.global_index,
			f32_text(d.depth_range.near),
			f32_text(d.depth_range.far),
			d.scissor.x,
			d.scissor.y,
			d.scissor.width,
			d.scissor.height,
			d.stencil_reference,
			rgba_text(d.blend_constant),
			f32_text(d.line_width),
		)
		return replay_unit(self, call)
	}

	replay_clear_stencil :: proc(gpu: ^mln_gfx.Gpu, value: u32) -> mln_gfx.Gpu_Error {
		return replay_unit(container_of(gpu, Replay, "gpu"), fmt.tprintf("clear_stencil %d", value))
	}

	replay_lend :: proc(gpu: ^mln_gfx.Gpu, f: support.Closure(proc(env: rawptr, value: any))) -> mln_gfx.Gpu_Error {
		result, change := replay_call(container_of(gpu, Replay, "gpu"), "lend")
		if change == .Differs {
			return nil
		}
		replay_error(result) or_return
		lent: int
		f.call(f.env, lent)
		return nil
	}

	replay_end_pass :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		return replay_unit(container_of(gpu, Replay, "gpu"), "end_pass")
	}

	replay_flush :: proc(gpu: ^mln_gfx.Gpu, wait: mln_gfx.Wait) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Replay, "gpu")
		return replay_unit(self, fmt.tprintf("flush %s", mln_gfx.wait_debug_names[wait]))
	}

	replay_read_texture :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		region: mln_gfx.Texture_Region,
	) -> (
		readback: mln_gfx.Readback_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		call := fmt.tprintf("read_texture %s %s", name(texture), region_text(region))
		return replay_id(self, mln_gfx.Readback_Id, call)
	}

	// The texels of `runs`: `<count>*<hex>` for each run of equal ones. Returns
	// memory from `allocator`; free with `delete`.
	texels_of :: proc(runs: string, allocator: runtime.Allocator) -> [dynamic]u8 {
		runs := runs
		bytes_ := make([dynamic]u8, allocator)
		for run in strings.split_iterator(&runs, " ") {
			count_text, hex, _ := support.split_once(run, "*")
			count, _ := strconv.parse_int(count_text, 10)
			color, _ := strconv.parse_uint(hex, 16)
			for _ in 0 ..< count {
				append(
					&bytes_,
					u8(color >> 24 & 0xff),
					u8(color >> 16 & 0xff),
					u8(color >> 8 & 0xff),
					u8(color & 0xff),
				)
			}
		}
		return bytes_
	}

	replay_take_readback :: proc(
		gpu: ^mln_gfx.Gpu,
		readback: mln_gfx.Readback_Id,
		wait: mln_gfx.Wait,
		allocator: runtime.Allocator,
	) -> (
		texels: Maybe([dynamic]u8),
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		wait_name := mln_gfx.wait_debug_names[wait]
		result, change := replay_call(self, fmt.tprintf("take_readback %s %s", name(readback), wait_name))
		if change == .None {
			replay_error(result) or_return
		}
		runs, read := support.strip_prefix(result, "px ")
		if !read {
			return nil, nil
		}
		bytes_ := texels_of(runs, allocator)
		if change == .Differs {
			for &byte in bytes_ {
				byte = ~byte
			}
		}
		if change == .Byte {
			bytes_[self.stream.changed.byte] = self.stream.changed.value
		}
		return bytes_, nil
	}

	// Imports the native texture of `texture` again.
	replay_import :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
	) -> (
		id: mln_gfx.Texture_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Replay, "gpu")
		return replay_id(self, mln_gfx.Texture_Id, fmt.tprintf("import %s", name(texture)))
	}

	@(rodata)
	replay_vtable := mln_gfx.Gpu_VTable {
		caps               = replay_caps,
		create_buffer      = replay_create_buffer,
		write_buffer       = replay_write_buffer,
		create_texture     = replay_create_texture,
		write_texture      = replay_write_texture,
		generate_mipmaps   = replay_generate_mipmaps,
		create_sampler     = replay_create_sampler,
		create_shader      = replay_create_shader,
		prepare_shader     = replay_prepare_shader,
		prepares_shaders   = replay_prepares_shaders,
		prepare_pipeline   = replay_prepare_pipeline,
		prepares_pipelines = replay_prepares_pipelines,
		create_pipeline    = replay_create_pipeline,
		create_bindings    = replay_create_bindings,
		create_geometry    = replay_create_geometry,
		destroy            = replay_destroy,
		begin_pass         = replay_begin_pass,
		draw               = replay_draw,
		clear_stencil      = replay_clear_stencil,
		lend               = replay_lend,
		end_pass           = replay_end_pass,
		flush              = replay_flush,
		read_texture       = replay_read_texture,
		take_readback      = replay_take_readback,
	}

	// The cases of cases.txt, in temp memory; none where it can't be read,
	// which fails the test. Its header lines are `@ <name> <offset alignment>
	// <clip depth> <framebuffer origin> <stencil clear> <binds vertex buffers>
	// -> <outcome>`, and a line `watched <ranges>` follows a call that returned
	// texels.
	recorded_cases :: proc(t: ^testing.T) -> []Recorded {
		path := testkit.package_file("testdata/builtins-conformance-03/cases.txt")
		text, err := os.read_entire_file(path, context.temp_allocator)
		if !testing.expectf(t, err == nil, "could not read %s", path) {
			return nil
		}
		lines := strings.split(strings.trim_suffix(string(text), "\n"), "\n", context.temp_allocator)
		cases := make([dynamic]Recorded, context.temp_allocator)
		start := 0
		for line, i in lines {
			header, is_header := support.strip_prefix(line, "@ ")
			if !is_header {
				continue
			}
			words := strings.split(header, " ", context.temp_allocator)
			alignment, _ := strconv.parse_int(words[1], 10)
			end := i + 1
			for end < len(lines) && !strings.has_prefix(lines[end], "@ ") {
				end += 1
			}
			start = i + 1
			calls := make([dynamic]string, context.temp_allocator)
			watched := make([dynamic]string, context.temp_allocator)
			for call in lines[start:end] {
				if ranges, ok := support.strip_prefix(call, "watched "); ok {
					watched[len(watched) - 1] = ranges
					continue
				}
				append(&calls, call)
				append(&watched, "")
			}
			append(
				&cases,
				Recorded {
					name = words[0],
					caps = {
						buffer_offset_alignment = u32(alignment),
						clip_depth = .Zero_To_One if words[2] == "ZeroToOne" else .Negative_One_To_One,
						framebuffer_origin = .Top_Left if words[3] == "TopLeft" else .Bottom_Left,
						stencil_clear = .Command if words[4] == "Command" else .Draw,
						binds_vertex_buffers = words[5] == "true",
					},
					passes = words[7] == "ok",
					message = strings.trim_prefix(
						strings.join(words[min(8, len(words)):], " ", context.temp_allocator),
						"assertion `left == right` failed: ",
					),
					calls = calls[:],
					watched = watched[:],
				},
			)
		}
		return cases[:]
	}

	// Runs the case on a replay of its calls, one answered as `changed` says.
	replay :: proc(recorded: Recorded, changed := Changed{}) -> (stream: Replay_Stream, err: mln_gfx.Gpu_Error) {
		stream = {
			calls   = recorded.calls,
			changed = changed,
		}
		first := Replay {
			gpu = {vtable = &replay_vtable},
			caps = recorded.caps,
			tag = 0,
			stream = &stream,
		}
		second := Replay {
			gpu = {vtable = &replay_vtable},
			caps = recorded.caps,
			tag = 1,
			stream = &stream,
		}
		gpu := &first.gpu
		switch recorded.name {
		case "invalid_calls":
			err = invalid_calls(gpu)
		case "transparent_replace":
			err = transparent_replace(gpu)
		case "max_blend":
			err = max_blend(gpu)
		case "topologies", "topologies_all":
			err = topologies(gpu)
		case "depth_only":
			err = depth_only(gpu)
		case "depth_compare", "depth_compare_gl":
			err = depth_compare(gpu)
		case "stencil_cleared_in_pass", "stencil_cleared_in_pass_command":
			err = stencil_cleared_in_pass(gpu)
		case "written_vertex_texels":
			err = written_vertex_texels(gpu)
		case "drawn_vertex_texels":
			err = drawn_vertex_texels(gpu)
		case "mipmapped_targets":
			err = mipmapped_targets(gpu)
		case "mipmapped_targets_of_bgra":
			err = mipmapped_targets_of(gpu, .Bgra8_Unorm)
		case "mipmapped_writes":
			err = mipmapped_writes(gpu)
		case "vertex_layouts":
			err = vertex_layouts(gpu)
		case "cases_instanced_walls":
			err = cases_instanced_walls(gpu)
		case "wall_quads":
			err = wall_quads(gpu)
		case "pulled_walls", "pulled_walls_unbound":
			err = pulled_walls(gpu)
		case "readbacks":
			err = readbacks(gpu)
		case "resources_in_use":
			err = resources_in_use(gpu)
		case "custom_layers":
			ignore :: proc(env: rawptr, value: any) {}
			err = custom_layers(gpu, {call = ignore}, {call = ignore})
		case "foreign_ids":
			err = foreign_ids(gpu, &second.gpu)
		case "clip_mask_and_background":
			err = clip_mask_and_background(gpu)
		case "stored_stencil":
			err = stored_stencil(gpu)
		case "imported_textures":
			err = imported_textures(gpu, replay_import)
		case "prepared_shaders",
		     "prepared_shaders_none",
		     "prepared_shaders_pipelines",
		     "prepared_shaders_untold",
		     "prepared_shaders_pipelines_untold":
			err = prepared_shaders(gpu)
		case "msaa_resolve":
			err = msaa_resolve(gpu)
		case "terrain_heights":
			err = terrain_heights(gpu)
		case:
			fmt.panicf("no such case: %s", recorded.name)
		}
		replay_end_jobs(&first)
		return stream, err
	}

	@(test)
	port__conformance_cases__make_the_calls_of_rusts :: proc(t: ^testing.T) {
		testkit.begin(t)
		cases := recorded_cases(t)
		testing.expect_value(t, len(cases), 34)
		for recorded in cases {
			stream, err := replay(recorded)
			testing.expectf(t, stream.diverged == "", "%s: %s", recorded.name, stream.diverged)
			testing.expectf(
				t,
				stream.next == len(recorded.calls),
				"%s: %d calls, not %d",
				recorded.name,
				stream.next,
				len(recorded.calls),
			)
			if recorded.passes {
				testing.expectf(t, err == nil, "%s: %v", recorded.name, err)
				continue
			}
			// The message of the check that doesn't hold.
			invalid, is_invalid := err.(mln_gfx.Gpu_Error_Invalid)
			testing.expectf(
				t,
				is_invalid && strings.has_prefix(string(invalid), recorded.message),
				"%s: %v, not %s",
				recorded.name,
				err,
				recorded.message,
			)
		}
	}

	// A backend that answers one call wrong passes no case: one that fails a
	// call that should succeed, takes a call it should refuse, draws other
	// texels, lends nothing or says that it returns no jobs where it did. Each
	// case also frees what it holds where it ends.
	@(test)
	port__conformance_cases__notice_each_wrong_answer :: proc(t: ^testing.T) {
		testkit.begin(t)
		for recorded in recorded_cases(t) {
			if !recorded.passes {
				continue
			}
			for call, i in recorded.calls {
				answer := call[strings.last_index(call, " -> ") + len(" -> "):]
				if strings.contains(call, " prepare_") || strings.contains(call, " job") {
					// A backend may return no job, and a job's end is no call.
					continue
				}
				if answer == "true" {
					expect_noticed(t, recorded, {call = i, change = .Differs}, true)
					continue
				}
				failed := strings.has_prefix(answer, "err ")
				if !failed {
					expect_noticed(t, recorded, {call = i, change = .Fails}, true)
				}
				if failed || strings.has_prefix(answer, "px ") {
					expect_noticed(t, recorded, {call = i, change = .Differs}, true)
				}
				if strings.has_suffix(call, " lend -> ok") {
					// The oracle's case doesn't count the calls of its last
					// lending.
					later := strings.join(recorded.calls[i + 1:], "\n", context.temp_allocator)
					counted := strings.contains(later, " lend ")
					expect_noticed(t, recorded, {call = i, change = .Differs}, counted)
				}
			}
		}
	}

	// A case notices a change of the texels that the oracle's looks at, and of
	// no others: each end of the ranges of bytes that the oracle's notices, and
	// of the gaps between them, and some bytes inside.
	@(test)
	port__conformance_cases__watch_the_texels_that_rusts_watch :: proc(t: ^testing.T) {
		testkit.begin(t)
		for recorded in recorded_cases(t) {
			for ranges, i in recorded.watched {
				if ranges == "" {
					continue
				}
				call := recorded.calls[i]
				texels := texels_of(
					call[strings.last_index(call, " -> px ") + len(" -> px "):],
					context.temp_allocator,
				)
				rest := ranges
				// The first byte after the range before.
				at := 0
				for range in strings.split_iterator(&rest, " ") {
					from_text, to_text, _ := support.split_once(range, "-")
					from, _ := strconv.parse_int(from_text, 10)
					to, _ := strconv.parse_int(to_text, 10)
					expect_bytes(t, recorded, i, texels[:], at, from - 1, false)
					expect_bytes(t, recorded, i, texels[:], from, to, true)
					at = to + 1
				}
				expect_bytes(t, recorded, i, texels[:], at, len(texels) - 1, false)
			}
		}
	}

	// The average of the mips may be 3 off in a channel, and no more.
	@(test)
	port__conformance_cases__the_mips_average_is_within_three :: proc(t: ^testing.T) {
		testkit.begin(t)
		seen := 0
		for recorded in recorded_cases(t) {
			if !strings.has_prefix(recorded.name, "mipmapped_") {
				continue
			}
			for call, i in recorded.calls {
				if !strings.contains(call, " take_readback ") {
					continue
				}
				seen += 1
				expected := [4]u8{64, 0, 191, 255}
				for value, channel in expected {
					for delta in ([4]int{-4, -3, 3, 4}) {
						changed := int(value) + delta
						if changed < 0 || changed > 255 {
							continue
						}
						expect_noticed(
							t,
							recorded,
							{call = i, change = .Byte, byte = channel, value = u8(changed)},
							abs(delta) > 3,
						)
					}
				}
				break
			}
		}
		testing.expect_value(t, seen, 3)
	}

	// A height of flat ground may be 1 mm off, and no more: the last texels are
	// the bits of its heights, 0, least significant byte first.
	@(test)
	port__conformance_cases__a_height_is_within_a_millimeter :: proc(t: ^testing.T) {
		testkit.begin(t)
		recorded, call := recorded_heights(t)
		if len(recorded.calls) == 0 {
			return
		}
		// 0.00049 m, and 0.00195 m of either sign.
		expect_noticed(t, recorded, {call = call, change = .Byte, byte = 7, value = 0x3a}, false)
		expect_noticed(t, recorded, {call = call, change = .Byte, byte = 7, value = 0x3b}, true)
		expect_noticed(t, recorded, {call = call, change = .Byte, byte = 7, value = 0xbb}, true)
	}

	// The recorded `terrain_heights`, and its readback of the heights of flat
	// ground, the last; no calls where it isn't there, which fails the test.
	recorded_heights :: proc(t: ^testing.T) -> (recorded: Recorded, call: int) {
		for heights in recorded_cases(t) {
			if heights.name != "terrain_heights" {
				continue
			}
			#reverse for line, i in heights.calls {
				if strings.contains(line, " take_readback ") {
					texels := line[strings.last_index(line, " -> ") + len(" -> "):]
					testing.expect(t, strings.has_suffix(texels, "*00000000"), texels)
					testing.expect_value(t, strings.count(texels, "*"), 1)
					return heights, i
				}
			}
		}
		testing.fail(t)
		return {}, 0
	}

	// What makes the backends of a run of `assert_checks_pass`.
	Replays :: struct {
		cases:   []Recorded,
		// The replay of each check that ran, and of its calls.
		gpus:    [dynamic; 32]Replay,
		streams: [dynamic; 32]Replay_Stream,
		// The check, by its index, whose replay answers a call as `changed` says.
		check:   int,
		changed: Changed,
		// The check, by its index, that gets no backend.
		gone:    int,
	}

	// The next check's backend: a replay of its recorded case, or of no calls
	// for one of the caller's own. Those before it are dropped by now.
	replays_next :: proc(self: ^Replays) -> ^mln_gfx.Gpu {
		index := len(self.gpus)
		if index == self.gone {
			return nil
		}
		recorded: Recorded
		if index < len(checks) {
			name := checks[index].name
			if name == "instanced_walls" {
				name = "cases_instanced_walls"
			}
			for c in self.cases {
				if c.name == name {
					recorded = c
				}
			}
			fmt.assertf(recorded.name == name, "no case of %s", name)
		}
		append(
			&self.streams,
			Replay_Stream{calls = recorded.calls, changed = self.changed if index == self.check else {}},
		)
		append(
			&self.gpus,
			Replay{gpu = {vtable = &replay_vtable}, caps = recorded.caps, tag = 0, stream = &self.streams[index]},
		)
		return &self.gpus[index].gpu
	}

	replay_drop :: proc(gpu: ^mln_gfx.Gpu) {
		self := container_of(gpu, Replay, "gpu")
		replay_end_jobs(self)
		self.stream.dropped = true
	}

	// `assert_checks_pass` runs each check on a backend of its own, which it
	// drops, then the caller's checks, and returns one line for each that fails.
	@(test)
	port__conformance__assert_checks_pass_tells_each_failure :: proc(t: ^testing.T) {
		testkit.begin(t)
		cases := recorded_cases(t)
		if len(cases) == 0 {
			return
		}
		run :: proc(replays: ^Replays, own: []Checks_Result) -> []string {
			failures := assert_checks_pass(own, replays_next, replays, replay_drop, context.temp_allocator)
			return failures[:]
		}
		passes := Checks_Result{"mine", proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {return nil}}
		fails := Checks_Result {
			"theirs",
			proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {return mln_gfx.Gpu_Error_Invalid("no")},
		}
		none := Replays {
			cases = cases,
			check = -1,
			gone  = -1,
		}

		all := none
		testing.expect_value(t, len(run(&all, {passes})), 0)
		testing.expect_value(t, len(all.gpus), len(checks) + 1)
		for stream in all.streams {
			testing.expect_value(t, stream.diverged, "")
			testing.expect_value(t, stream.next, len(stream.calls))
			testing.expect(t, stream.dropped)
		}

		one := none
		one.check = 5
		one.changed = {
			call   = 0,
			change = .Fails,
		}
		invalid := strings.builder_make(context.temp_allocator)
		mln_gfx.gpu_error_format(&invalid, mln_gfx.Gpu_Error_Invalid("no"))
		out_of_memory := strings.builder_make(context.temp_allocator)
		mln_gfx.gpu_error_format(&out_of_memory, mln_gfx.Gpu_Error_Out_Of_Memory("replayed"))
		failures := run(&one, {fails, passes})
		if testing.expect_value(t, len(failures), 2) {
			testing.expect_value(
				t,
				failures[0],
				fmt.tprintf("transparent_replace: %s", strings.to_string(out_of_memory)),
			)
			testing.expect_value(t, failures[1], fmt.tprintf("theirs: %s", strings.to_string(invalid)))
		}
		testing.expect_value(t, len(one.gpus), len(checks) + 2)
		for stream in one.streams {
			testing.expect(t, stream.dropped)
		}

		// No device at all, and one that goes.
		without := none
		without.gone = 0
		testing.expect_value(t, len(run(&without, {fails})), 0)
		gone := none
		gone.gone = 2
		failures = run(&gone, {fails})
		if testing.expect_value(t, len(failures), 1) {
			testing.expect_value(t, failures[0], "no device for stored_stencil after earlier checks had one")
		}
		testing.expect_value(t, len(gone.gpus), 2)
	}

	// `expect_noticed` of the bytes `from` and `to`, and of every 499th between.
	expect_bytes :: proc(t: ^testing.T, recorded: Recorded, call: int, texels: []u8, from, to: int, noticed: bool) {
		if to < from {
			return
		}
		for byte := from; byte < to; byte += 499 {
			expect_noticed(t, recorded, {call = call, change = .Byte, byte = byte, value = ~texels[byte]}, noticed)
		}
		expect_noticed(t, recorded, {call = call, change = .Byte, byte = to, value = ~texels[to]}, noticed)
	}

	expect_noticed :: proc(t: ^testing.T, recorded: Recorded, changed: Changed, noticed: bool) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		_, err := replay(recorded, changed)
		testing.expectf(
			t,
			(err != nil) == noticed,
			"%s returns %v where %v of %s",
			recorded.name,
			err,
			changed,
			recorded.calls[changed.call],
		)
	}

	// `programs` as the oracle prints them: of the MSL its length and FNV-1a
	// hash.
	EXPECTED_PROGRAMS :: `program VertexTexelShader None clip_layer_depth=false
attribute pos_texel Short4 All
texture image Texels Vertex All
msl vertexMain fragmentMain fast_math=true 449 3b38f67838554108
program TerrainProbeShader None clip_layer_depth=false
buffer terrain 5 Vertex All
attribute pos Float4 All
attribute dem_coords Float4 All
texture  Filtered Both All
texture  Filtered Both All
texture ground_dem Texels Vertex All
msl vertexMain fragmentMain fast_math=false 2258 43dc45ddec295727
program DepthCompareShader None clip_layer_depth=false
attribute pos_uv Float4 All
texture shadow DepthCompare Fragment All
msl vertexMain fragmentMain fast_math=true 493 4a715e5e9f67b429
`

	variants_text :: proc(variants: mln_gfx.Variants) -> string {
		_, all := variants.(mln_gfx.Variants_All)
		return "All" if all else "some"
	}

	@(test)
	port__conformance_programs__hold_what_rusts_hold :: proc(t: ^testing.T) {
		testkit.begin(t)
		b := strings.builder_make(context.temp_allocator)
		for p in ([3]^mln_gfx.Program{&programs_vertex_texel, &programs_terrain_probe, &programs_depth_compare}) {
			fmt.sbprintfln(
				&b,
				"program %s %s clip_layer_depth=%t",
				p.name,
				mln_gfx.projection_debug_names[p.projection],
				p.clip_layer_depth,
			)
			testing.expectf(
				t,
				p.paint_params == nil && len(p.properties) + len(p.defines) + len(p.instance_attributes) == 0,
				"%s reads more than Rust's",
				p.name,
			)
			for buffer in p.buffers {
				fmt.sbprintfln(
					&b,
					"buffer %s %d %s %s",
					buffer.name,
					mln_gfx.buffer_binding_index(buffer.id),
					mln_gfx.stages_debug_names[buffer.stages],
					variants_text(buffer.variants),
				)
			}
			for a in p.attributes {
				format := mln_gfx.attribute_data_type_debug_names[a.format]
				fmt.sbprintfln(&b, "attribute %s %s %s", a.name, format, variants_text(a.variants))
			}
			for texture in p.textures {
				fmt.sbprintfln(
					&b,
					"texture %s %s %s %s",
					texture.name,
					mln_gfx.texture_read_debug_names[texture.read],
					mln_gfx.stages_debug_names[texture.stages],
					variants_text(texture.variants),
				)
			}
			msl := p.sources.msl
			if !testing.expectf(t, msl != nil, "%s has no MSL", p.name) {
				continue
			}
			testing.expect_value(t, len(p.sources.defines), 0)
			fmt.sbprintfln(
				&b,
				"msl %s %s fast_math=%t %d %016x",
				msl.vertex_main_function,
				msl.fragment_main_function,
				msl.fast_math,
				len(msl.source),
				hash.fnv64a(transmute([]u8)msl.source),
			)
		}
		testing.expect_value(t, strings.to_string(b), EXPECTED_PROGRAMS)
	}
}
