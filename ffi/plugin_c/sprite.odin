package mln_ffi_plugin_c

// The memory-isolated Plugin ABI's adapter for `mln_plugin.Sprite_Plugin_Type`.

import "core:sync"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// A sprite instance, which must stay on one thread, in a table that threads share.
//
// The host makes every call on an instance, its destruction included, on the render
// thread that created it.
//
// Crosses threads.
@(private = "file")
Sprite_Slot :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	instance:  support.Erased, // guarded by mutex; Owned.
}

// The registration of a sprite plugin, whose type the SDK's registrar has erased.
// Crosses threads. What it owns is from the block's allocator, `arc.allocator`.
@(private = "file")
Sprite_Reg :: struct {
	using arc:          support.Arc,
	guest_registration: Guest_Registration,
	plugin:             support.Erased, // Owned.
	// `plugin`'s procs, called with `plugin.ptr`. Borrowed: valid while `plugin` lives.
	table:              ^mln_plugin.Sprite_Plugin_Type(struct {}, support.Erased),
	mutex:              sync.Mutex,
	instances:          map[u64]^Sprite_Slot, // guarded by mutex; Owned, each Strong, by handle.
}

@(private = "file", rodata)
sprite_reg_vtable := Guest_Registration_VTable {
	invoke = sprite_reg_invoke,
}

// Releases the instances left, then destroys the plugin, which has their procs.
@(private = "file")
sprite_reg_destroy :: proc(self: ^Sprite_Reg) {
	for _, slot in self.instances {
		support.arc_release(slot)
	}
	delete(self.instances)
	support.erased_destroy(&self.plugin)
}

@(private = "file")
sprite_reg_invoke :: proc(
	registration: ^Guest_Registration,
	host: Host_Client,
	op: mln_plugin_abi.Guest_Op,
	handle: u64,
	request: []u8,
	payload: []u8,
) -> (
	reply: Guest_Reply,
	err: mln_plugin.Error,
) {
	self := container_of(registration, Sprite_Reg, "guest_registration")
	// The instances made here outlive the call.
	context.allocator = self.arc.allocator
	plugin := (^struct{})(self.plugin.ptr)
	#partial switch op {
	case .Sprite_Prepare:
		req, abi_error := mln_plugin_abi.decode_json(
			mln_plugin_abi.Sprite_Request_Json,
			request,
			context.temp_allocator,
		)
		abi_err(abi_error) or_return
		sprite_request := mln_plugin.Sprite_Request {
			name    = req.name,
			options = req.options,
			data    = payload if req.file else nil,
			density = req.density,
		}
		prepared := self.table.prepare(plugin, &sprite_request, context.allocator) or_return
		defer mln_plugin.prepared_sprite_destroy(&prepared)
		info: mln_plugin.Style_Image_Info
		bytes_: []u8
		render := false
		switch made in prepared {
		case mln_plugin.Prepared_Sprite_Pixels:
			info, bytes_ = made.info, made.rgba
		case mln_plugin.Prepared_Sprite_Render:
			info, bytes_, render = made.info, made.recipe, true
		}
		meta := mln_plugin_abi.Sprite_Info_Json{info.width, info.height, info.pixel_ratio, info.sdf, render}
		meta_json, encode_err := mln_plugin_abi.encode_json(&meta, context.temp_allocator)
		abi_err(encode_err) or_return
		reply = guest_reply_from_slice(meta_json[:])
		reply.payload = mln_plugin_abi.reply_bytes_from_slice(bytes_)
		return reply, nil

	case .Sprite_Create_Instance:
		meta, abi_error := mln_plugin_abi.decode_json(mln_plugin_abi.Sprite_Info_Json, request, context.temp_allocator)
		abi_err(abi_error) or_return
		if self.table.create_instance == nil {
			return {}, mln_plugin.sprite_plugin_only_returns_pixels()
		}
		info := mln_plugin.Style_Image_Info{meta.width, meta.height, meta.pixel_ratio, meta.sdf}
		instance := self.table.create_instance(plugin, info, payload) or_return
		slot := support.arc_create(Sprite_Slot{instance = instance}, proc(self: ^Sprite_Slot) {
			support.erased_destroy(&self.instance)
		})
		instance_handle := next_guest_handle()
		{
			sync.guard(&self.mutex)
			self.instances[instance_handle] = slot
		}
		bytes_ := mln_plugin_abi.encode_u64(instance_handle)
		return guest_reply_from_slice(bytes_[:]), nil

	case .Sprite_Render:
		req, abi_error := mln_plugin_abi.sprite_render_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		slot: ^Sprite_Slot
		{
			sync.guard(&self.mutex)
			slot = support.arc_clone(self.instances[handle])
		}
		if slot == nil {
			return {}, mln_plugin.error_invalid_argument("unknown sprite instance")
		}
		defer support.arc_release(slot)
		sync.guard(&slot.mutex)
		resources_backend := abi_resources_make(host, req.resources)
		group_backend := abi_draw_group_make_sprite(host, req.draws)
		cx := mln_plugin.sprite_render_cx_make(
			req.time_ns,
			&resources_backend.resources_backend,
			&group_backend.draw_group_backend,
		)
		defer mln_plugin.sprite_render_cx_destroy(&cx)
		self.table.instance_type.render(&slot.instance, &cx) or_return
		maybe_pixels, maybe_delay := mln_plugin.sprite_render_cx_finish(&cx) or_return
		if delay_ns, ok := maybe_delay.?; ok {
			bytes_ := mln_plugin_abi.encode_u64(delay_ns)
			reply = guest_reply_from_slice(bytes_[:])
		}
		if pixels, ok := maybe_pixels.?; ok {
			defer delete(pixels, cx.allocator)
			reply.payload = mln_plugin_abi.reply_bytes_from_slice(pixels)
		}
		return reply, nil

	case .Sprite_Destroy_Instance:
		removed: ^Sprite_Slot
		{
			sync.guard(&self.mutex)
			_, removed = delete_key(&self.instances, handle)
		}
		support.arc_release(removed)
		return {}, nil

	case:
		return {}, mln_plugin.error_unsupported("unsupported sprite operation")
	}
}

// Registers the sprite plugin `table` describes with the host. Takes ownership of
// `plugin` on every path: the registration, from `support.process_allocator()`,
// destroys it with its last reference.
@(private)
register_sprite :: proc(
	host: Host_Client,
	plugin: support.Erased,
	table: ^mln_plugin.Sprite_Plugin_Type(struct {}, support.Erased),
) -> (
	err: mln_plugin.Error,
) {
	allocator := support.process_allocator()
	reg := support.arc_create(
		Sprite_Reg{plugin = plugin, table = table, instances = make(map[u64]^Sprite_Slot, allocator)},
		sprite_reg_destroy,
		allocator,
	)
	reg.guest_registration = {
		owner  = &reg.arc,
		vtable = &sprite_reg_vtable,
	}
	_ = host_client_register(host, .Register_Sprite, transmute([]u8)table.name, &reg.guest_registration) or_return
	return nil
}
