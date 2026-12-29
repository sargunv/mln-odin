package mln_ffi_plugin_c

// The handles that the guest owns, over the memory-isolated Plugin ABI: GPU
// objects, resources and after-GPU queues.
//
// The vtables are private to this file, so other files build the handles and
// contexts with the `abi_<x>_make` and, for a boxed handle, `abi_<x>_create`
// procs.

import "base:runtime"
import "core:sync"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// Host

@(private)
Abi_Host :: struct {
	host_backend: mln_plugin.Host,
	host:         Host_Client,
}

@(private = "file", rodata)
abi_host_vtable := mln_plugin.Host_VTable {
	create_program = abi_host_create_program,
}

@(private, require_results)
abi_host_make :: proc(host: Host_Client) -> Abi_Host {
	return {host_backend = {vtable = &abi_host_vtable}, host = host}
}

@(private = "file")
abi_host_create_program :: proc(
	backend: ^mln_plugin.Host,
	desc: ^mln_plugin.Program_Desc,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Host, "host_backend")
	return create_program(self.host, desc)
}

// Owned GPU resource handles

// A host vertex buffer, released with this box. Render thread only.
@(private)
Abi_Vertex_Buffer :: struct {
	vertex_buffer_handle: mln_plugin.Vertex_Buffer,
	host:                 Host_Client,
	handle:               u64,
	allocator:            runtime.Allocator, // the box's
}

@(private = "file", rodata)
abi_vertex_buffer_vtable := mln_plugin.Vertex_Buffer_VTable {
	destroy = abi_vertex_buffer_destroy,
}

// Takes over the host's `handle`. Returns memory from `allocator`.
@(private, require_results)
abi_vertex_buffer_create :: proc(
	host: Host_Client,
	handle: u64,
	allocator := context.allocator,
) -> ^mln_plugin.Vertex_Buffer {
	self := new_clone(
		Abi_Vertex_Buffer {
			vertex_buffer_handle = {vtable = &abi_vertex_buffer_vtable},
			host = host,
			handle = handle,
			allocator = allocator,
		},
		allocator,
	)
	return &self.vertex_buffer_handle
}

// Releases the host's vertex buffer, then frees the box.
@(private = "file")
abi_vertex_buffer_destroy :: proc(handle: ^mln_plugin.Vertex_Buffer) {
	self := container_of(handle, Abi_Vertex_Buffer, "vertex_buffer_handle")
	host_client_release_handle(self.host, .Vertex_Buffer_Release, self.handle)
	free(self, self.allocator)
}

// A host index buffer, released with this box. Render thread only.
@(private)
Abi_Index_Buffer :: struct {
	index_buffer_handle: mln_plugin.Index_Buffer,
	host:                Host_Client,
	handle:              u64,
	allocator:           runtime.Allocator, // the box's
}

@(private = "file", rodata)
abi_index_buffer_vtable := mln_plugin.Index_Buffer_VTable {
	destroy = abi_index_buffer_destroy,
}

// Takes over the host's `handle`. Returns memory from `allocator`.
@(private, require_results)
abi_index_buffer_create :: proc(
	host: Host_Client,
	handle: u64,
	allocator := context.allocator,
) -> ^mln_plugin.Index_Buffer {
	self := new_clone(
		Abi_Index_Buffer {
			index_buffer_handle = {vtable = &abi_index_buffer_vtable},
			host = host,
			handle = handle,
			allocator = allocator,
		},
		allocator,
	)
	return &self.index_buffer_handle
}

// Releases the host's index buffer, then frees the box.
@(private = "file")
abi_index_buffer_destroy :: proc(handle: ^mln_plugin.Index_Buffer) {
	self := container_of(handle, Abi_Index_Buffer, "index_buffer_handle")
	host_client_release_handle(self.host, .Index_Buffer_Release, self.handle)
	free(self, self.allocator)
}

// A host texture, released when its last strong reference is. Render thread
// only.
@(private)
Abi_Texture :: struct {
	using arc:      support.Arc,
	texture_handle: mln_plugin.Texture,
	host:           Host_Client,
	handle:         u64,
	id:             u64,
}

@(private = "file", rodata)
abi_texture_vtable := mln_plugin.Texture_VTable {
	id = abi_texture_id,
}

// Takes over the host's `info.handle`. The texture's handle is from
// `allocator`; free it with `mln_plugin.texture_destroy`.
@(private, require_results)
abi_texture_from_info :: proc(
	host: Host_Client,
	info: mln_plugin_abi.Texture_Info_Reply,
	allocator := context.allocator,
) -> ^mln_plugin.Texture {
	self := support.arc_create(
		Abi_Texture{host = host, handle = info.handle, id = info.id},
		abi_texture_destroy,
		allocator,
	)
	self.texture_handle = {
		owner  = &self.arc,
		vtable = &abi_texture_vtable,
	}
	return &self.texture_handle
}

// Runs with the last strong reference: releases the host's texture.
@(private = "file")
abi_texture_destroy :: proc(self: ^Abi_Texture) {
	host_client_release_handle(self.host, .Texture_Release, self.handle)
}

@(private = "file")
abi_texture_id :: proc(handle: ^mln_plugin.Texture) -> u64 {
	return container_of(handle, Abi_Texture, "texture_handle").id
}

// A host render target, released with this box. Render thread only.
@(private)
Abi_Target :: struct {
	target_handle: mln_plugin.Target,
	host:          Host_Client,
	handle:        u64,
	allocator:     runtime.Allocator, // the box's
}

@(private = "file", rodata)
abi_target_vtable := mln_plugin.Target_VTable {
	texture = abi_target_texture,
	destroy = abi_target_destroy,
}

// Takes over the host's `handle`. Returns memory from `allocator`.
@(private, require_results)
abi_target_create :: proc(host: Host_Client, handle: u64, allocator := context.allocator) -> ^mln_plugin.Target {
	self := new_clone(
		Abi_Target{target_handle = {vtable = &abi_target_vtable}, host = host, handle = handle, allocator = allocator},
		allocator,
	)
	return &self.target_handle
}

// Releases the host's render target, then frees the box.
@(private = "file")
abi_target_destroy :: proc(handle: ^mln_plugin.Target) {
	self := container_of(handle, Abi_Target, "target_handle")
	host_client_release_handle(self.host, .Target_Release, self.handle)
	free(self, self.allocator)
}

// A new handle to the target's texture, which the caller destroys with
// `mln_plugin.texture_destroy`; nil when the host has none or does not answer.
@(private = "file")
abi_target_texture :: proc(handle: ^mln_plugin.Target) -> ^mln_plugin.Texture {
	self := container_of(handle, Abi_Target, "target_handle")
	info, err := host_call_value_no_req(
		self.host,
		Maybe(mln_plugin_abi.Texture_Info_Reply),
		.Target_Texture,
		self.handle,
		support.heap_allocator(),
	)
	if err != nil {
		return nil
	}
	if meta, ok := info.?; ok {
		return abi_texture_from_info(self.host, meta, self.allocator)
	}
	return nil
}

// A host paint-attribute snapshot, released with this box. Render thread only.
@(private)
Abi_Paint_Attributes :: struct {
	paint_attributes_handle: mln_plugin.Paint_Attributes,
	host:                    Host_Client,
	handle:                  u64,
	allocator:               runtime.Allocator, // the box's
}

@(private = "file", rodata)
abi_paint_attributes_vtable := mln_plugin.Paint_Attributes_VTable {
	destroy = abi_paint_attributes_destroy,
}

// Takes over the host's `handle`. Returns memory from `allocator`.
@(private, require_results)
abi_paint_attributes_create :: proc(
	host: Host_Client,
	handle: u64,
	allocator := context.allocator,
) -> ^mln_plugin.Paint_Attributes {
	self := new_clone(
		Abi_Paint_Attributes {
			paint_attributes_handle = {vtable = &abi_paint_attributes_vtable},
			host = host,
			handle = handle,
			allocator = allocator,
		},
		allocator,
	)
	return &self.paint_attributes_handle
}

// Releases the host's paint-attribute snapshot, then frees the box.
@(private = "file")
abi_paint_attributes_destroy :: proc(handle: ^mln_plugin.Paint_Attributes) {
	self := container_of(handle, Abi_Paint_Attributes, "paint_attributes_handle")
	host_client_release_handle(self.host, .Paint_Attributes_Release, self.handle)
	free(self, self.allocator)
}

// A host mesh, released with this box. Render thread only.
@(private)
Abi_Mesh :: struct {
	mesh_handle: mln_plugin.Mesh,
	host:        Host_Client,
	handle:      u64,
	seq:         i64,
	allocator:   runtime.Allocator, // the box's
}

@(private = "file", rodata)
abi_mesh_vtable := mln_plugin.Mesh_VTable {
	seq     = abi_mesh_seq,
	destroy = abi_mesh_destroy,
}

// Takes over the host's `handle`. Returns memory from `allocator`.
@(private, require_results)
abi_mesh_create :: proc(host: Host_Client, handle: u64, seq: i64, allocator := context.allocator) -> ^mln_plugin.Mesh {
	self := new_clone(
		Abi_Mesh {
			mesh_handle = {vtable = &abi_mesh_vtable},
			host = host,
			handle = handle,
			seq = seq,
			allocator = allocator,
		},
		allocator,
	)
	return &self.mesh_handle
}

// Releases the host's mesh, then frees the box.
@(private = "file")
abi_mesh_destroy :: proc(handle: ^mln_plugin.Mesh) {
	self := container_of(handle, Abi_Mesh, "mesh_handle")
	host_client_release_handle(self.host, .Mesh_Release, self.handle)
	free(self, self.allocator)
}

@(private = "file")
abi_mesh_seq :: proc(handle: ^mln_plugin.Mesh) -> i64 {
	return container_of(handle, Abi_Mesh, "mesh_handle").seq
}

// A host ground-height cache, released with this box. Render thread only.
@(private)
Abi_Ground_Heights :: struct {
	ground_heights_handle: mln_plugin.Ground_Heights,
	host:                  Host_Client,
	handle:                u64,
	allocator:             runtime.Allocator, // the box's
}

@(private = "file", rodata)
abi_ground_heights_vtable := mln_plugin.Ground_Heights_VTable {
	destroy = abi_ground_heights_destroy,
}

// Takes over the host's `handle`. Returns memory from `allocator`.
@(private, require_results)
abi_ground_heights_create :: proc(
	host: Host_Client,
	handle: u64,
	allocator := context.allocator,
) -> ^mln_plugin.Ground_Heights {
	self := new_clone(
		Abi_Ground_Heights {
			ground_heights_handle = {vtable = &abi_ground_heights_vtable},
			host = host,
			handle = handle,
			allocator = allocator,
		},
		allocator,
	)
	return &self.ground_heights_handle
}

// Releases the host's ground-height cache, then frees the box.
@(private = "file")
abi_ground_heights_destroy :: proc(handle: ^mln_plugin.Ground_Heights) {
	self := container_of(handle, Abi_Ground_Heights, "ground_heights_handle")
	host_client_release_handle(self.host, .Ground_Heights_Release, self.handle)
	free(self, self.allocator)
}

// After-GPU handles

// An owned reference to a host's post-GPU cleanup queue, released when its last
// strong reference is. Crosses threads.
@(private)
Abi_After_Gpu :: struct {
	using arc:        support.Arc,
	after_gpu_handle: mln_plugin.After_Gpu,
	host:             Host_Client,
	handle:           u64,
}

@(private = "file", rodata)
abi_after_gpu_vtable := mln_plugin.After_Gpu_VTable {
	push = abi_after_gpu_push,
}

// Runs with the last strong reference: releases the host's reference.
@(private = "file")
abi_after_gpu_destroy :: proc(self: ^Abi_After_Gpu) {
	host_client_release_handle(self.host, .After_Gpu_Release, self.handle)
}

// Takes ownership of `callback`, which runs or is discarded exactly once.
@(private = "file")
abi_after_gpu_push :: proc(
	handle: ^mln_plugin.After_Gpu,
	callback: support.Task(mln_plugin.Gpu_End),
) -> mln_plugin.Error {
	self := container_of(handle, Abi_After_Gpu, "after_gpu_handle")
	return host_client_push_after_gpu(self.host, self.handle, callback)
}

@(private)
Abi_After_Gpu_Ref :: struct {
	after_gpu_ref_backend: mln_plugin.After_Gpu_Ref,
	host:                  Host_Client,
	handle:                u64, // Borrowed: valid until the host's `Layer_Lend` call returns.
}

@(private = "file", rodata)
abi_after_gpu_ref_vtable := mln_plugin.After_Gpu_Ref_VTable {
	clone_handle = abi_after_gpu_ref_clone_handle,
	push         = abi_after_gpu_ref_push,
}

@(private, require_results)
abi_after_gpu_ref_make :: proc(host: Host_Client, handle: u64) -> Abi_After_Gpu_Ref {
	return {after_gpu_ref_backend = {vtable = &abi_after_gpu_ref_vtable}, host = host, handle = handle}
}

// The clone's handle is from `context.allocator`, which must be thread-safe;
// free it with `mln_plugin.after_gpu_destroy`.
@(private = "file")
abi_after_gpu_ref_clone_handle :: proc(
	backend: ^mln_plugin.After_Gpu_Ref,
) -> (
	after_gpu: ^mln_plugin.After_Gpu,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_After_Gpu_Ref, "after_gpu_ref_backend")
	cloned := host_client_call_u64(self.host, .After_Gpu_Clone, self.handle, nil, nil) or_return
	owned := support.arc_create(Abi_After_Gpu{host = self.host, handle = cloned}, abi_after_gpu_destroy)
	owned.after_gpu_handle = {
		owner  = &owned.arc,
		vtable = &abi_after_gpu_vtable,
	}
	return &owned.after_gpu_handle, nil
}

// Takes ownership of `callback`, which runs or is discarded exactly once.
@(private = "file")
abi_after_gpu_ref_push :: proc(
	backend: ^mln_plugin.After_Gpu_Ref,
	callback: support.Task(mln_plugin.Gpu_End),
) -> mln_plugin.Error {
	self := container_of(backend, Abi_After_Gpu_Ref, "after_gpu_ref_backend")
	return host_client_push_after_gpu(self.host, self.handle, callback)
}

// Decoded resource handles and worker decode contexts

@(private = "file")
Cached_Decoded_Image :: struct {
	width:  u32,
	height: u32,
	alpha:  mln_plugin.Image_Alpha,
	pixels: []u8, // Owned.
}

// Frees the pixels, which are from `allocator`.
@(private = "file")
cached_decoded_image_destroy :: proc(self: ^Cached_Decoded_Image, allocator := context.allocator) {
	delete(self.pixels, allocator)
	self^ = {}
}

// A host's weak resource reference, released when its last strong reference is.
// Crosses threads.
@(private)
Abi_Weak_Resource :: struct {
	using arc:            support.Arc,
	weak_resource_handle: mln_plugin.Weak_Resource_Handle,
	host:                 Host_Client,
	handle:               u64,
}

@(private = "file", rodata)
abi_weak_resource_vtable := mln_plugin.Weak_Resource_Handle_VTable {
	is_alive = abi_weak_resource_is_alive,
}

// Runs with the last strong reference: releases the host's reference.
@(private = "file")
abi_weak_resource_destroy :: proc(self: ^Abi_Weak_Resource) {
	host_client_release_handle(self.host, .Weak_Resource_Release, self.handle)
}

@(private = "file")
abi_weak_resource_is_alive :: proc(handle: ^mln_plugin.Weak_Resource_Handle) -> bool {
	self := container_of(handle, Abi_Weak_Resource, "weak_resource_handle")
	reply, err := host_call_value_no_req(
		self.host,
		mln_plugin_abi.Bool_Reply,
		.Weak_Resource_Is_Alive,
		self.handle,
		support.heap_allocator(),
	)
	return err == nil && reply.value
}

// A buffer of an `Abi_Loaded_Resource`. Crosses threads.
@(private = "file")
Abi_Loaded_Resource_Buffer :: struct {
	once:  sync.Once, // fetches `bytes` from the host
	bytes: Maybe([]u8), // Owned. nil when the host has none or did not answer.
}

// An image of an `Abi_Loaded_Resource`. Crosses threads.
@(private = "file")
Abi_Loaded_Resource_Image :: struct {
	once:  sync.Once, // fetches `image` from the host
	image: Maybe(Cached_Decoded_Image), // Owned. nil when the host has none or did not answer.
}

// A host's loaded resource, released with this box. Each buffer and image is
// fetched once, on its first use. Crosses threads.
@(private)
Abi_Loaded_Resource :: struct {
	loaded_resource_handle: mln_plugin.Loaded_Resource,
	host:                   Host_Client,
	handle:                 u64,
	id:                     mln_plugin.Resource_Id,
	buffers:                [dynamic]Abi_Loaded_Resource_Buffer, // Owned.
	images:                 [dynamic]Abi_Loaded_Resource_Image, // Owned.
	allocator:              runtime.Allocator, // the box's and its contents', which must be thread-safe
}

@(private = "file", rodata)
abi_loaded_resource_vtable := mln_plugin.Loaded_Resource_VTable {
	id           = abi_loaded_resource_id,
	buffer_count = abi_loaded_resource_buffer_count,
	buffer       = abi_loaded_resource_buffer,
	image_count  = abi_loaded_resource_image_count,
	image        = abi_loaded_resource_image,
	downgrade    = abi_loaded_resource_downgrade,
	destroy      = abi_loaded_resource_destroy,
}

// The buffer or image that a `once` of an `Abi_Loaded_Resource` fetches.
@(private = "file")
Abi_Loaded_Resource_Fetch :: struct {
	self:  ^Abi_Loaded_Resource, // Borrowed: valid until the fetch returns.
	index: int,
}

// What an empty buffer is lent as.
@(private = "file", rodata)
empty_buffer_storage := [1]u8{0}

// Fetches a buffer from the host; `data` is an `Abi_Loaded_Resource_Fetch`.
@(private = "file")
abi_loaded_resource_fetch_buffer :: proc(data: rawptr) {
	fetch := (^Abi_Loaded_Resource_Fetch)(data)
	self := fetch.self
	idx, fits := support.try_int_cast(u32, fetch.index)
	if !fits {
		return
	}
	req := mln_plugin_abi.U32_Req {
		value = idx,
	}
	present, payload, err := host_client_call_wire(
		self.host,
		mln_plugin_abi.Bool_Reply,
		.Loaded_Resource_Buffer,
		self.handle,
		&req,
		nil,
		self.allocator,
	)
	if err != nil || !present.value {
		delete(payload)
		return
	}
	shrink(&payload)
	self.buffers[fetch.index].bytes = payload[:]
}

// Fetches an image from the host; `data` is an `Abi_Loaded_Resource_Fetch`.
@(private = "file")
abi_loaded_resource_fetch_image :: proc(data: rawptr) {
	fetch := (^Abi_Loaded_Resource_Fetch)(data)
	self := fetch.self
	idx, fits := support.try_int_cast(u32, fetch.index)
	if !fits {
		return
	}
	req := mln_plugin_abi.U32_Req {
		value = idx,
	}
	meta_opt, payload, err := host_client_call_wire(
		self.host,
		Maybe(mln_plugin_abi.Decoded_Image_Meta),
		.Loaded_Resource_Image,
		self.handle,
		&req,
		nil,
		self.allocator,
	)
	meta, ok := meta_opt.?
	if err != nil || !ok {
		delete(payload)
		return
	}
	shrink(&payload)
	self.images[fetch.index].image = Cached_Decoded_Image {
		width  = meta.width,
		height = meta.height,
		alpha  = image_alpha_from_wire(meta.alpha),
		pixels = payload[:],
	}
}

// Takes over the host's `meta.handle`. The resource's handle is from
// `allocator`, which must be thread-safe; free it with
// `mln_plugin.loaded_resource_destroy`.
@(private, require_results)
abi_loaded_resource_from_meta :: proc(
	host: Host_Client,
	meta: mln_plugin_abi.Loaded_Resource_Meta,
	allocator := context.allocator,
) -> ^mln_plugin.Loaded_Resource {
	self := new_clone(
		Abi_Loaded_Resource {
			loaded_resource_handle = {vtable = &abi_loaded_resource_vtable},
			host = host,
			handle = meta.handle,
			id = mln_plugin.Resource_Id(meta.id),
			buffers = make([dynamic]Abi_Loaded_Resource_Buffer, int(meta.buffer_count), allocator),
			images = make([dynamic]Abi_Loaded_Resource_Image, int(meta.image_count), allocator),
			allocator = allocator,
		},
		allocator,
	)
	return &self.loaded_resource_handle
}

// Releases the host's resource, then frees the fetched buffers and images and
// the box.
@(private = "file")
abi_loaded_resource_destroy :: proc(handle: ^mln_plugin.Loaded_Resource) {
	self := container_of(handle, Abi_Loaded_Resource, "loaded_resource_handle")
	host_client_release_handle(self.host, .Loaded_Resource_Release, self.handle)
	// What the host calls that fetched them allocated from.
	contents_allocator := host_call_allocator(self.allocator)
	for buffer in self.buffers {
		delete(buffer.bytes.? or_else nil, contents_allocator)
	}
	delete(self.buffers)
	for &slot in self.images {
		if image, ok := &slot.image.?; ok {
			cached_decoded_image_destroy(image, contents_allocator)
		}
	}
	delete(self.images)
	free(self, self.allocator)
}

@(private = "file")
abi_loaded_resource_id :: proc(handle: ^mln_plugin.Loaded_Resource) -> mln_plugin.Resource_Id {
	return container_of(handle, Abi_Loaded_Resource, "loaded_resource_handle").id
}

@(private = "file")
abi_loaded_resource_buffer_count :: proc(handle: ^mln_plugin.Loaded_Resource) -> int {
	return len(container_of(handle, Abi_Loaded_Resource, "loaded_resource_handle").buffers)
}

// The result borrows `handle`; nil when the host has none, not nil when the
// buffer is empty.
@(private = "file")
abi_loaded_resource_buffer :: proc(handle: ^mln_plugin.Loaded_Resource, index: int) -> []u8 {
	self := container_of(handle, Abi_Loaded_Resource, "loaded_resource_handle")
	if index < 0 || index >= len(self.buffers) {
		return nil
	}
	slot := &self.buffers[index]
	fetch := Abi_Loaded_Resource_Fetch {
		self  = self,
		index = index,
	}
	sync.once_do(&slot.once, abi_loaded_resource_fetch_buffer, &fetch)
	cached, ok := slot.bytes.?
	if !ok {
		return nil
	}
	// An empty allocation is nil, which would say that there is no buffer.
	return cached if raw_data(cached) != nil else empty_buffer_storage[:0]
}

@(private = "file")
abi_loaded_resource_image_count :: proc(handle: ^mln_plugin.Loaded_Resource) -> int {
	return len(container_of(handle, Abi_Loaded_Resource, "loaded_resource_handle").images)
}

// The result borrows `handle`.
@(private = "file")
abi_loaded_resource_image :: proc(
	handle: ^mln_plugin.Loaded_Resource,
	index: int,
) -> (
	image: mln_plugin.Decoded_Image,
	ok: bool,
) {
	self := container_of(handle, Abi_Loaded_Resource, "loaded_resource_handle")
	if index < 0 || index >= len(self.images) {
		return {}, false
	}
	slot := &self.images[index]
	fetch := Abi_Loaded_Resource_Fetch {
		self  = self,
		index = index,
	}
	sync.once_do(&slot.once, abi_loaded_resource_fetch_image, &fetch)
	img := slot.image.? or_return
	return {width = img.width, height = img.height, alpha = img.alpha, pixels = img.pixels}, true
}

@(private = "file")
abi_loaded_resource_downgrade :: proc(
	handle: ^mln_plugin.Loaded_Resource,
) -> (
	weak: mln_plugin.Weak_Resource,
	err: mln_plugin.Error,
) {
	self := container_of(handle, Abi_Loaded_Resource, "loaded_resource_handle")
	weak_handle := host_client_call_u64(self.host, .Loaded_Resource_Downgrade, self.handle, nil, nil) or_return
	owned := support.arc_create(
		Abi_Weak_Resource{host = self.host, handle = weak_handle},
		abi_weak_resource_destroy,
		self.allocator,
	)
	owned.weak_resource_handle = {
		owner  = &owned.arc,
		vtable = &abi_weak_resource_vtable,
	}
	return {id = self.id, handle = &owned.weak_resource_handle}, nil
}

@(private)
Abi_Resource_Decode_Cx :: struct {
	resource_decode_cx_backend: mln_plugin.Resource_Decode_Cx,
	kind:                       u32,
	url:                        string, // Borrowed: valid until the host's `Layer_Decode_Resource` call returns.
	bytes:                      []u8, // Borrowed: valid until the host's `Layer_Decode_Resource` call returns.
}

@(private = "file", rodata)
abi_resource_decode_cx_vtable := mln_plugin.Resource_Decode_Cx_VTable {
	kind  = abi_resource_decode_cx_kind,
	url   = abi_resource_decode_cx_url,
	bytes = abi_resource_decode_cx_bytes,
}

// Borrows `url` and `bytes_`.
@(private, require_results)
abi_resource_decode_cx_make :: proc(kind: u32, url: string, bytes_: []u8) -> Abi_Resource_Decode_Cx {
	return {
		resource_decode_cx_backend = {vtable = &abi_resource_decode_cx_vtable},
		kind = kind,
		url = url,
		bytes = bytes_,
	}
}

@(private = "file")
abi_resource_decode_cx_kind :: proc(backend: ^mln_plugin.Resource_Decode_Cx) -> u32 {
	return container_of(backend, Abi_Resource_Decode_Cx, "resource_decode_cx_backend").kind
}

@(private = "file")
abi_resource_decode_cx_url :: proc(backend: ^mln_plugin.Resource_Decode_Cx) -> string {
	return container_of(backend, Abi_Resource_Decode_Cx, "resource_decode_cx_backend").url
}

@(private = "file")
abi_resource_decode_cx_bytes :: proc(backend: ^mln_plugin.Resource_Decode_Cx) -> []u8 {
	return container_of(backend, Abi_Resource_Decode_Cx, "resource_decode_cx_backend").bytes
}

@(private)
Abi_Resource_Builder :: struct {
	resource_builder_backend: mln_plugin.Resource_Builder,
	host:                     Host_Client,
	handle:                   u64,
}

@(private = "file", rodata)
abi_resource_builder_vtable := mln_plugin.Resource_Builder_VTable {
	set_layout        = abi_resource_builder_set_layout,
	add_buffer        = abi_resource_builder_add_buffer,
	add_encoded_image = abi_resource_builder_add_encoded_image,
}

@(private, require_results)
abi_resource_builder_make :: proc(host: Host_Client, handle: u64) -> Abi_Resource_Builder {
	return {resource_builder_backend = {vtable = &abi_resource_builder_vtable}, host = host, handle = handle}
}

@(private = "file")
abi_resource_builder_set_layout :: proc(backend: ^mln_plugin.Resource_Builder, bytes_: []u8) -> mln_plugin.Error {
	self := container_of(backend, Abi_Resource_Builder, "resource_builder_backend")
	return host_client_call_ignoring_reply(self.host, .Resource_Builder_Set_Layout, self.handle, nil, bytes_)
}

@(private = "file")
abi_resource_builder_add_buffer :: proc(
	backend: ^mln_plugin.Resource_Builder,
	bytes_: []u8,
) -> (
	index: int,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resource_Builder, "resource_builder_backend")
	res := host_client_call_raw(
		self.host,
		.Resource_Builder_Add_Buffer,
		self.handle,
		nil,
		bytes_,
		support.heap_allocator(),
	) or_return
	defer host_reply_destroy(&res)
	reply, abi_error := mln_plugin_abi.decode_wire(mln_plugin_abi.U32_Reply, res.reply[:])
	abi_err(abi_error) or_return
	return int(reply.value), nil
}

@(private = "file")
abi_resource_builder_add_encoded_image :: proc(
	backend: ^mln_plugin.Resource_Builder,
	bytes_: []u8,
	alpha: mln_plugin.Image_Alpha,
) -> (
	index: int,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resource_Builder, "resource_builder_backend")
	wire_alpha := image_alpha_to_wire(alpha)
	reply := host_call_value(
		self.host,
		mln_plugin_abi.U32_Reply,
		.Resource_Builder_Add_Encoded_Image,
		self.handle,
		&wire_alpha,
		bytes_,
		support.heap_allocator(),
	) or_return
	return int(reply.value), nil
}

// Handle downcasting helpers: the host's handle, or an error for an object
// another host created.

@(private)
downcast_program :: proc(p: ^mln_plugin.Program) -> (handle: u64, err: mln_plugin.Error) {
	program, ok := as_abi_program(p)
	if !ok {
		return 0, mln_plugin.error_invalid_argument("program was not created by the Plugin ABI host")
	}
	return program.handle, nil
}

@(private)
downcast_vertex_buffer :: proc(vb: ^mln_plugin.Vertex_Buffer) -> (handle: u64, err: mln_plugin.Error) {
	if vb == nil || vb.vtable != &abi_vertex_buffer_vtable {
		return 0, mln_plugin.error_invalid_argument("vertex buffer was not created by the Plugin ABI host")
	}
	return container_of(vb, Abi_Vertex_Buffer, "vertex_buffer_handle").handle, nil
}

@(private)
downcast_index_buffer :: proc(ib: ^mln_plugin.Index_Buffer) -> (handle: u64, err: mln_plugin.Error) {
	if ib == nil || ib.vtable != &abi_index_buffer_vtable {
		return 0, mln_plugin.error_invalid_argument("index buffer was not created by the Plugin ABI host")
	}
	return container_of(ib, Abi_Index_Buffer, "index_buffer_handle").handle, nil
}

@(private)
downcast_texture :: proc(tex: ^mln_plugin.Texture) -> (handle: u64, err: mln_plugin.Error) {
	if tex == nil || tex.vtable != &abi_texture_vtable {
		return 0, mln_plugin.error_invalid_argument("texture was not created by the Plugin ABI host")
	}
	return container_of(tex, Abi_Texture, "texture_handle").handle, nil
}

@(private)
downcast_target :: proc(target: ^mln_plugin.Target) -> (handle: u64, err: mln_plugin.Error) {
	if target == nil || target.vtable != &abi_target_vtable {
		return 0, mln_plugin.error_invalid_argument("target was not created by the Plugin ABI host")
	}
	return container_of(target, Abi_Target, "target_handle").handle, nil
}

@(private)
downcast_paint_attributes :: proc(paint: ^mln_plugin.Paint_Attributes) -> (handle: u64, err: mln_plugin.Error) {
	if paint == nil || paint.vtable != &abi_paint_attributes_vtable {
		return 0, mln_plugin.error_invalid_argument("paint attributes were not created by the Plugin ABI host")
	}
	return container_of(paint, Abi_Paint_Attributes, "paint_attributes_handle").handle, nil
}

@(private)
downcast_mesh :: proc(mesh: ^mln_plugin.Mesh) -> (handle: u64, err: mln_plugin.Error) {
	if mesh == nil || mesh.vtable != &abi_mesh_vtable {
		return 0, mln_plugin.error_invalid_argument("mesh was not created by the Plugin ABI host")
	}
	return container_of(mesh, Abi_Mesh, "mesh_handle").handle, nil
}

@(private)
downcast_ground_heights :: proc(heights: ^mln_plugin.Ground_Heights) -> (handle: u64, err: mln_plugin.Error) {
	if heights == nil || heights.vtable != &abi_ground_heights_vtable {
		return 0, mln_plugin.error_invalid_argument("ground heights were not created by the Plugin ABI host")
	}
	return container_of(heights, Abi_Ground_Heights, "ground_heights_handle").handle, nil
}
