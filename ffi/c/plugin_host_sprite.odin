package mln_ffi_c

@(require) import "base:runtime" // feature: plugins
@(require) import "core:slice" // feature: plugins
@(require) import "core:strings" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_plugin "mln:plugin_sdk" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins
@(require) import "mln:support" // feature: plugins

// Sprite type registration, the preparation of images on workers, and the instances
// that draw them on the render thread (`HOST_OP_REGISTER_SPRITE`,
// `GUEST_OP_SPRITE_*`).

when FEATURE_PLUGINS {
	// The most bytes of pixels or of a recipe that a plugin answers with.
	@(private = "file")
	MAX_SPRITE_PAYLOAD_BYTES :: 64 * 1024 * 1024

	// A guest's sprite type. Crosses threads.
	@(private = "file")
	Plugin_Sprite_Provider :: struct {
		using arc:       support.Arc,
		sprite_provider: mln_engine.Sprite_Provider, // `name` is Owned, from `arc.allocator`.
		registration_id: u64,
		target:          ^Shared_Guest_Target, // Strong.
	}

	@(private = "file", rodata)
	plugin_sprite_provider_vtable := mln_engine.Sprite_Provider_VTable {
		prepare = plugin_sprite_provider_prepare,
		create  = plugin_sprite_provider_create_renderer,
	}

	// Copies `name`, and adds a reference to `target`. Returns a strong reference from
	// `allocator`, which must be thread-safe.
	@(private = "file", require_results)
	plugin_sprite_provider_make :: proc(
		name: string,
		registration_id: u64,
		target: ^Shared_Guest_Target,
		allocator: runtime.Allocator,
	) -> ^mln_engine.Sprite_Provider {
		self := support.arc_create(
			Plugin_Sprite_Provider{registration_id = registration_id, target = support.arc_clone(target)},
			proc(self: ^Plugin_Sprite_Provider) {
				delete(self.sprite_provider.name, self.arc.allocator)
				support.arc_release(self.target)
			},
			allocator,
		)
		self.sprite_provider = {
			owner  = &self.arc,
			name   = strings.clone(name, allocator),
			vtable = &plugin_sprite_provider_vtable,
		}
		return &self.sprite_provider
	}

	// `err` as the SDK's. nil maps to nil. Lives as long as `err`.
	@(private = "file", require_results)
	native_error :: proc(err: Error) -> mln_plugin.Error {
		return mln_plugin.error_native(err.message) if err != nil else nil
	}

	@(private = "file")
	plugin_sprite_provider_prepare :: proc(
		provider: ^mln_engine.Sprite_Provider,
		request: ^mln_plugin.Sprite_Request,
		allocator: runtime.Allocator,
	) -> (
		prepared: mln_plugin.Prepared_Sprite,
		err: mln_plugin.Error,
	) {
		Decoded :: struct {
			prepared:  Maybe(mln_plugin.Prepared_Sprite), // Owned, from `allocator`.
			allocator: runtime.Allocator,
		}
		self := container_of(provider, Plugin_Sprite_Provider, "sprite_provider")
		data, has_data := request.data.?
		req_json := mln_plugin_abi.Sprite_Request_Json {
			name    = request.name,
			options = request.options,
			density = request.density,
			file    = has_data,
		}
		req, encode_err := mln_plugin_abi.encode_json(&req_json, context.temp_allocator)
		native_error(abi_error(encode_err)) or_return
		decoded := Decoded {
			allocator = allocator,
		}
		call_err := guest_target_invoke_isolated_with(
			&self.target.guest_target,
			.Sprite_Prepare,
			self.registration_id,
			req[:],
			data,
			proc(reply, data: []u8, out: ^Decoded) -> Error {
				m, abi_err := mln_plugin_abi.decode_json(
					mln_plugin_abi.Sprite_Info_Json,
					reply,
					context.temp_allocator,
				)
				abi_error(abi_err) or_return
				if len(data) > MAX_SPRITE_PAYLOAD_BYTES {
					return error_invalid_argument("sprite payload too large")
				}
				info := mln_plugin.Style_Image_Info{m.width, m.height, m.pixel_ratio, m.sdf}
				bytes_ := slice.clone(data, out.allocator)
				if m.render {
					out.prepared = mln_plugin.Prepared_Sprite_Render{info, bytes_}
				} else {
					out.prepared = mln_plugin.Prepared_Sprite_Pixels{info, bytes_}
				}
				return nil
			},
			&decoded,
		)
		if call_err != nil {
			if made, ok := &decoded.prepared.?; ok {
				mln_plugin.prepared_sprite_destroy(made, allocator)
			}
			return {}, native_error(call_err)
		}
		return decoded.prepared.? or_else {}, nil
	}

	@(private = "file")
	plugin_sprite_provider_create_renderer :: proc(
		provider: ^mln_engine.Sprite_Provider,
		info: mln_plugin.Style_Image_Info,
		recipe: []u8,
		allocator: runtime.Allocator,
	) -> (
		renderer: ^mln_engine.Sprite_Renderer,
		err: mln_plugin.Error,
	) {
		self := container_of(provider, Plugin_Sprite_Provider, "sprite_provider")
		req_json := mln_plugin_abi.Sprite_Info_Json{info.width, info.height, info.pixel_ratio, info.sdf, true}
		req, encode_err := mln_plugin_abi.encode_json(&req_json, context.temp_allocator)
		native_error(abi_error(encode_err)) or_return
		instance_handle: u64
		call_err := guest_target_invoke_isolated_with(
			&self.target.guest_target,
			.Sprite_Create_Instance,
			self.registration_id,
			req[:],
			recipe,
			proc(reply, _: []u8, out: ^u64) -> Error {
				handle, abi_err := mln_plugin_abi.decode_u64(reply)
				out^ = handle
				return abi_error(abi_err)
			},
			&instance_handle,
		)
		native_error(call_err) or_return
		if instance_handle == 0 {
			return nil, mln_plugin.error_invalid_argument("null sprite instance")
		}
		made := new_clone(
			Plugin_Sprite_Renderer {
				sprite_renderer = {vtable = &plugin_sprite_renderer_vtable},
				instance_handle = instance_handle,
				target = support.arc_clone(self.target),
				size = int(info.width) * int(info.height) * 4,
				allocator = allocator,
			},
			allocator,
		)
		return &made.sprite_renderer, nil
	}

	// A guest's instance. In a box that its vtable's `destroy` frees.
	@(private = "file")
	Plugin_Sprite_Renderer :: struct {
		sprite_renderer: mln_engine.Sprite_Renderer,
		instance_handle: u64,
		target:          ^Shared_Guest_Target, // Strong.
		size:            int, // a frame's bytes
		allocator:       runtime.Allocator, // the box's
	}

	@(private = "file", rodata)
	plugin_sprite_renderer_vtable := mln_engine.Sprite_Renderer_VTable {
		render  = plugin_sprite_renderer_render,
		destroy = plugin_sprite_renderer_destroy,
	}

	@(private = "file")
	plugin_sprite_renderer_destroy :: proc(renderer: ^mln_engine.Sprite_Renderer) {
		self := container_of(renderer, Plugin_Sprite_Renderer, "sprite_renderer")
		if !exiting() {
			install_logger()
			reply, _ := guest_target_invoke_isolated(
				&self.target.guest_target,
				.Sprite_Destroy_Instance,
				self.instance_handle,
				nil,
				nil,
			)
			guest_reply_destroy(&reply)
		}
		support.arc_release(self.target)
		free(self, self.allocator)
	}

	@(private = "file")
	plugin_sprite_renderer_render :: proc(
		renderer: ^mln_engine.Sprite_Renderer,
		time_point_ns: Maybe(i64),
		resources: ^mln_engine.Resources,
		group: ^mln_engine.Group,
		allocator: runtime.Allocator,
	) -> (
		result: mln_engine.Sprite_Result,
		err: mln_plugin.Error,
	) {
		Decoded :: struct {
			result:    mln_engine.Sprite_Result, // Owned, from `allocator`.
			size:      int,
			allocator: runtime.Allocator,
		}
		self := container_of(renderer, Plugin_Sprite_Renderer, "sprite_renderer")
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		req := mln_plugin_abi.sprite_render_req_pod_to_bytes(
			{
				resources = call_scope_register(&scope, resources),
				draws = call_scope_register(&scope, group),
				time_ns = time_point_ns,
			},
		)
		decoded := Decoded {
			size      = self.size,
			allocator = allocator,
		}
		call_err := guest_target_invoke_scoped_with(
			&self.target.guest_target,
			&scope,
			.Sprite_Render,
			self.instance_handle,
			req[:],
			nil,
			proc(reply, data: []u8, out: ^Decoded) -> Error {
				if len(data) != 0 && len(data) != out.size {
					return error_invalid_argument("invalid sprite frame size")
				}
				if len(reply) != 0 {
					delay_ns, abi_err := mln_plugin_abi.decode_u64(reply)
					abi_error(abi_err) or_return
					out.result.delay_ns = delay_ns
				}
				if len(data) != 0 {
					out.result.pixels = slice.clone(data, out.allocator)
				}
				return nil
			},
			&decoded,
		)
		if call_err != nil {
			delete(decoded.result.pixels.? or_else nil, allocator)
			return {}, native_error(call_err)
		}
		return decoded.result, nil
	}

	@(private)
	register_sprite :: proc(owner: Handle_Owner, req: []u8, payload: []u8) -> (reply: Host_Reply, err: Error) {
		Commit_Env :: struct {
			provider: ^mln_engine.Sprite_Provider, // Strong, until the commit stages it.
			target:   ^Shared_Guest_Target, // Strong, until the commit stages it.
		}
		check :: proc(builder: ^mln_engine.Registry_Builder, staged: ^Staged_Load, name: string) -> Error {
			if mln_engine.registry_builder_has_sprite_type(builder, name) || staged_load_has_sprite(staged, name) {
				return error_makef(.Already_Exists, "sprite type '%s' already registered", name)
			}
			return nil
		}
		stage :: proc(captures: ^Commit_Env) -> Error {
			builder, staged := registration_scope() or_return
			check(builder, staged, captures.provider.name) or_return
			guest_target_accept(&captures.target.guest_target)
			staged_load_stage_sprite(staged, captures.provider, captures.target)
			captures^ = {}
			return nil
		}

		if _, valid := support.utf8_validate(req); !valid {
			return {}, error_invalid_argument("invalid sprite type")
		}
		name := string(req)
		plugin_error(mln_engine.validate_sprite_type(name)) or_return
		allocator := context.allocator
		registration_id := next_handle()
		target := parse_registration_target(owner, payload, registration_id, true, allocator) or_return
		defer if err != nil {
			support.arc_release(target)
		}
		builder, staged := registration_scope() or_return
		check(builder, staged, name) or_return

		commit := support.task_make(
			Commit_Env{plugin_sprite_provider_make(name, registration_id, target, allocator), target},
			proc(captures: ^Commit_Env, out: ^Error) {
				out^ = stage(captures)
			},
			proc(captures: ^Commit_Env) {
				if captures.provider != nil {
					support.arc_release(captures.provider.owner)
				}
				support.arc_release(captures.target)
			},
			allocator,
		)
		id_bytes := mln_plugin_abi.encode_u64(registration_id)
		return {reply = slice.clone_to_dynamic(id_bytes[:], allocator), on_commit = commit}, nil
	}
}
