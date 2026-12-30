#+test
#+private file
package mln_gfx

import "base:runtime"
import "core:slice"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// A `Gpu` of textures alone, which records what its submits wait for.
Fake_Gpu :: struct {
	gpu:             Gpu,
	// Each texture, and the host's image it imports, if any.
	textures:        Slot_Map(Texture_Id, Maybe(u32)), // Owned.
	texture_waits:   map[Texture_Id][dynamic]u32, // Owned.
	next_waits:      [dynamic]u32, // Owned.
	// What each flush waited for.
	submits:         [dynamic][dynamic]u32, // Owned.
	// Whether each flush waited on the CPU.
	flush_waits:     [dynamic]Wait, // Owned.
	signals:         u64,
	// The waits that the ring let go of after a submit.
	waited:          [dynamic]u32, // Owned.
	// The handed objects released with the `Gpu`.
	released_handed: [dynamic]u64, // Owned.
	// The slots and consumer waits prepared before submission (nil for
	// release/replace).
	prepared:        [dynamic]Fake_Gpu_Prepared, // Owned.
	// Whether `prepare_submit` fails for frames.
	reject_prepare:  bool,
	// Whether flushes fail, as on a lost device.
	lost:            bool,
	allocator:       runtime.Allocator,
}

// A slot and a consumer wait, prepared before a submission.
Fake_Gpu_Prepared :: struct {
	slot: Maybe(int),
	wait: Maybe(u32),
}

// Free it with `fake_gpu_destroy`.
fake_gpu_make :: proc(allocator := context.allocator) -> Fake_Gpu {
	return Fake_Gpu {
		gpu = {vtable = &fake_gpu_vtable},
		textures = slot_map_make(Texture_Id, Maybe(u32), nil, allocator),
		texture_waits = make(map[Texture_Id][dynamic]u32, allocator),
		next_waits = make([dynamic]u32, allocator),
		submits = make([dynamic][dynamic]u32, allocator),
		flush_waits = make([dynamic]Wait, allocator),
		signals = 0,
		waited = make([dynamic]u32, allocator),
		released_handed = make([dynamic]u64, allocator),
		prepared = make([dynamic]Fake_Gpu_Prepared, allocator),
		reject_prepare = false,
		lost = false,
		allocator = allocator,
	}
}

// Destroys the fake itself. Its `Gpu`'s `destroy` is `fake_gpu_destroy_resource`.
fake_gpu_destroy :: proc(self: ^Fake_Gpu) {
	slot_map_destroy(&self.textures)
	for _, waits in self.texture_waits {
		delete(waits)
	}
	delete(self.texture_waits)
	delete(self.next_waits)
	for submit in self.submits {
		delete(submit)
	}
	delete(self.submits)
	delete(self.flush_waits)
	delete(self.waited)
	delete(self.released_handed)
	delete(self.prepared)
	self^ = {}
}

// The images the live textures import, sorted, in temp memory.
fake_gpu_imported :: proc(self: ^Fake_Gpu) -> []u32 {
	images := make([dynamic]u32, context.temp_allocator)
	values := slot_map_values(&self.textures)
	for image in slot_map_values_next(&values) {
		if name, ok := image.?; ok {
			append(&images, name)
		}
	}
	support.sort_unstable(images[:])
	return images[:]
}

as_fake_gpu :: proc(gpu: ^Gpu) -> ^Fake_Gpu {
	return container_of(gpu, Fake_Gpu, "gpu")
}

unsupported :: proc($T: typeid) -> (value: T, err: Gpu_Error) {
	return {}, Gpu_Error_Unsupported("a fake")
}

@(rodata)
fake_gpu_vtable := Gpu_VTable {
	caps             = fake_gpu_caps,
	create_buffer    = fake_gpu_create_buffer,
	write_buffer     = fake_gpu_write_buffer,
	create_texture   = fake_gpu_create_texture,
	write_texture    = fake_gpu_write_texture,
	generate_mipmaps = fake_gpu_generate_mipmaps,
	create_sampler   = fake_gpu_create_sampler,
	create_shader    = fake_gpu_create_shader,
	create_pipeline  = fake_gpu_create_pipeline,
	create_bindings  = fake_gpu_create_bindings,
	create_geometry  = fake_gpu_create_geometry,
	destroy          = fake_gpu_destroy_resource,
	begin_pass       = fake_gpu_begin_pass,
	draw             = fake_gpu_draw,
	lend             = fake_gpu_lend,
	end_pass         = fake_gpu_end_pass,
	flush            = fake_gpu_flush,
	read_texture     = fake_gpu_read_texture,
	take_readback    = fake_gpu_take_readback,
}

fake_gpu_caps :: proc(gpu: ^Gpu) -> ^Caps {
	@(static, rodata)
	caps := Caps {
		buffer_offset_alignment   = 4,
		max_texture_size          = 4096,
		half_float_render_targets = false,
		clip_depth                = .Zero_To_One,
		framebuffer_origin        = .Top_Left,
		stencil_clear             = .Draw,
		cpu_rasterizer            = false,
		max_line_width            = 1.0,
		binds_vertex_buffers      = false,
		shader_tile_clip          = false,
		sample_counts             = {.One},
	}
	return &caps
}

fake_gpu_create_buffer :: proc(gpu: ^Gpu, desc: ^Buffer_Desc) -> (id: Buffer_Id, err: Gpu_Error) {
	return unsupported(Buffer_Id)
}

fake_gpu_write_buffer :: proc(gpu: ^Gpu, buffer: Buffer_Id, offset: u64, data: []u8) -> Gpu_Error {
	_, err := unsupported(struct {})
	return err
}

fake_gpu_create_texture :: proc(gpu: ^Gpu, desc: ^Texture_Desc) -> (id: Texture_Id, err: Gpu_Error) {
	if desc.size.width == 0 {
		return {}, Gpu_Error_Invalid("an empty texture")
	}
	return slot_map_insert(&as_fake_gpu(gpu).textures, nil), nil
}

fake_gpu_write_texture :: proc(gpu: ^Gpu, texture: Texture_Id, region: Texture_Region, data: []u8) -> Gpu_Error {
	_, err := unsupported(struct {})
	return err
}

fake_gpu_generate_mipmaps :: proc(gpu: ^Gpu, texture: Texture_Id) -> Gpu_Error {
	_, err := unsupported(struct {})
	return err
}

fake_gpu_create_sampler :: proc(gpu: ^Gpu, state: Sampler_State) -> (id: Sampler_Id, err: Gpu_Error) {
	return unsupported(Sampler_Id)
}

fake_gpu_create_shader :: proc(gpu: ^Gpu, key: ^Shader_Key) -> (id: Shader_Id, err: Gpu_Error) {
	return unsupported(Shader_Id)
}

fake_gpu_create_pipeline :: proc(gpu: ^Gpu, desc: ^Pipeline_Desc) -> (id: Pipeline_Id, err: Gpu_Error) {
	return unsupported(Pipeline_Id)
}

fake_gpu_create_bindings :: proc(gpu: ^Gpu, desc: ^Bindings_Desc) -> (id: Bindings_Id, err: Gpu_Error) {
	return unsupported(Bindings_Id)
}

fake_gpu_create_geometry :: proc(gpu: ^Gpu, desc: ^Geometry_Desc) -> (id: Geometry_Id, err: Gpu_Error) {
	return unsupported(Geometry_Id)
}

fake_gpu_destroy_resource :: proc(gpu: ^Gpu, resource: Resource_Id) -> Gpu_Error {
	self := as_fake_gpu(gpu)
	if texture, ok := resource.(Texture_Id); ok {
		_, _ = slot_map_remove(&self.textures, texture)
		if texture in self.texture_waits {
			_, waits := delete_key(&self.texture_waits, texture)
			delete(waits)
		}
	}
	return nil
}

fake_gpu_begin_pass :: proc(gpu: ^Gpu, desc: ^Pass_Desc) -> Gpu_Error {
	_, err := unsupported(struct {})
	return err
}

fake_gpu_draw :: proc(gpu: ^Gpu, draw: ^Draw) -> Gpu_Error {
	_, err := unsupported(struct {})
	return err
}

fake_gpu_lend :: proc(gpu: ^Gpu, f: support.Closure(proc(env: rawptr, value: any))) -> Gpu_Error {
	_, err := unsupported(struct {})
	return err
}

fake_gpu_end_pass :: proc(gpu: ^Gpu) -> Gpu_Error {
	_, err := unsupported(struct {})
	return err
}

fake_gpu_flush :: proc(gpu: ^Gpu, wait: Wait) -> Gpu_Error {
	self := as_fake_gpu(gpu)
	if self.lost {
		return Gpu_Error_Invalid("lost")
	}
	next_waits := self.next_waits
	self.next_waits = make([dynamic]u32, self.allocator)
	append(&self.submits, next_waits)
	append(&self.flush_waits, wait)
	return nil
}

fake_gpu_read_texture :: proc(
	gpu: ^Gpu,
	texture: Texture_Id,
	region: Texture_Region,
) -> (
	readback: Readback_Id,
	err: Gpu_Error,
) {
	return unsupported(Readback_Id)
}

fake_gpu_take_readback :: proc(
	gpu: ^Gpu,
	readback: Readback_Id,
	wait: Wait,
	allocator: runtime.Allocator,
) -> (
	texels: Maybe([dynamic]u8),
	err: Gpu_Error,
) {
	return unsupported(Maybe([dynamic]u8))
}

Fake_Backend :: struct {
	renderer_backend: Renderer_Backend,
	gpu:              Fake_Gpu, // Owned.
	// The name of the next image that an exporter allocates.
	next_image:       u32,
}

// Free it with `fake_backend_destroy`.
fake_backend_make :: proc(allocator := context.allocator) -> Fake_Backend {
	return Fake_Backend {
		renderer_backend = {vtable = &fake_backend_vtable},
		gpu = fake_gpu_make(allocator),
		next_image = 0,
	}
}

fake_backend_destroy :: proc(self: ^Fake_Backend) {
	fake_gpu_destroy(&self.gpu)
	self^ = {}
}

@(rodata)
fake_backend_vtable := Renderer_Backend_VTable {
	gpu = fake_backend_gpu,
}

fake_backend_gpu :: proc(backend: ^Renderer_Backend) -> ^Gpu {
	return &container_of(backend, Fake_Backend, "renderer_backend").gpu.gpu
}

// The host's images, by name, and whether it gave depth textures,
// which are named one past each image's name.
Images :: struct {
	names: [dynamic]u32, // Owned.
	size:  Size,
	depth: bool,
}

// Returns memory from `allocator`; free with `images_destroy`.
images :: proc(names: []u32, allocator := context.allocator) -> Images {
	return Images{names = slice.clone_to_dynamic(names, allocator), size = {4, 4}, depth = false}
}

images_destroy :: proc(self: ^Images) {
	delete(self.names)
	self^ = {}
}

images_images :: proc(textures: ^Images) -> []u32 {
	return textures.names[:]
}

images_same_image :: proc(a, b: ^u32) -> bool {
	return a^ == b^
}

images_size :: proc(textures: ^Images) -> Size {
	return textures.size
}

images_has_depth :: proc(textures: ^Images) -> bool {
	return textures.depth
}

IMAGES_TEXTURES :: Ring_Textures_VTable(Images, u32) {
	images     = images_images,
	same_image = images_same_image,
	size       = images_size,
	has_depth  = images_has_depth,
	destroy    = images_destroy,
}

// What the test's rings did apart from their `Gpu`.
Record :: struct {
	// How many times they waited for the frames drawn so far.
	frames_waited: int,
	// How many times a tear-down deferred the release of their objects.
	torn_down:     int,
	// The waits that they let go of without a submit.
	forgotten:     [dynamic]u32, // Owned.
	// Whether `record` registered `record_destroy` as a thread destructor.
	registered:    bool,
}

// The thread's `Record`, behind `record`.
@(thread_local)
record_static: Record

record_destroy :: proc(self: ^Record) {
	delete(self.forgotten)
	self^ = {}
}

// Each test thread's own. It owns memory, so the first use registers its
// destructor, which `support.run_thread_destructors` at the test's end runs,
// leaving it zero for the thread's next test.
record :: proc() -> ^Record {
	if !record_static.registered {
		record_static.registered = true
		support.thread_destructor_register({
			run = proc(data: rawptr) {record_destroy((^Record)(data))},
			data = &record_static,
		})
	}
	return &record_static
}

frames_waited :: proc() -> int {
	return record().frames_waited
}

torn_down :: proc() -> int {
	return record().torn_down
}

// In temp memory.
forgotten :: proc() -> []u32 {
	return slice.clone(record().forgotten[:], context.temp_allocator)
}

// A ring whose waits are reads by number, and whose frames signal a
// counter.
Fake_Ring :: struct {
	value: u64,
}

fake_ring_make :: proc(
	backend: ^Renderer_Backend,
	images: ^Images,
	producer: Sync_Kind,
) -> (
	ring: Fake_Ring,
	err: Error,
) {
	if len(images.names) == 0 {
		return {}, error_invalid_argument("no images")
	}
	if producer == .Sync_Fd {
		return {}, error_unsupported("no sync files")
	}
	return Fake_Ring{value = 0}, nil
}

fake_ring_check_replacement :: proc(ring: ^Fake_Ring, current: ^Images, next: ^Images) -> Error {
	if current.depth == next.depth {
		return nil
	} else {
		return error_unsupported("a ring keeps its depth")
	}
}

fake_ring_targets :: proc(gpu: ^Gpu, images: ^Images) -> (formats: Target_Formats, err: Error) {
	return Target_Formats{color = .Rgba8_Unorm, depth_stencil = .Depth24_Plus_Stencil8, sample_count = 1}, nil
}

fake_ring_import :: proc(gpu: ^Gpu, images: ^Images, slot: int, depth: bool) -> (texture: Texture_Id, err: Gpu_Error) {
	if slot < 0 || slot >= len(images.names) {
		return {}, Gpu_Error_Unknown_Id("slot")
	}
	name := images.names[slot] + (1 if depth else 0)
	return slot_map_insert(&as_fake_gpu(gpu).textures, Maybe(u32)(name)), nil
}

fake_ring_wait_for :: proc(ring: ^Fake_Ring, gpu: ^Gpu, consumer: Consumer_Sync) -> (wait: Maybe(u32), err: Error) {
	switch kind := consumer.sync.kind; kind {
	case .Queue_Order:
		return nil, nil
	case .Vulkan_Timeline_Semaphore:
		return u32(consumer.sync.value), nil
	case .Cpu_Complete, .Open_Gl_Fence, .Sync_Fd, .Metal_Shared_Event, .D3d12_Fence:
		return nil, error_unsupportedf("no %s", sync_kind_debug_names[kind])
	}
	return nil, nil
}

fake_ring_wait_before_using :: proc(gpu: ^Gpu, texture: Texture_Id, wait: ^u32) -> Gpu_Error {
	self := as_fake_gpu(gpu)
	if waits, ok := &self.texture_waits[texture]; ok {
		append(waits, wait^)
	} else {
		waits := make([dynamic]u32, self.allocator)
		append(&waits, wait^)
		self.texture_waits[texture] = waits
	}
	return nil
}

fake_ring_take_waits_into_next_submit :: proc(gpu: ^Gpu, texture: Texture_Id) {
	self := as_fake_gpu(gpu)
	if texture in self.texture_waits {
		_, waits := delete_key(&self.texture_waits, texture)
		append(&self.next_waits, ..waits[:])
		delete(waits)
	}
}

fake_ring_forget_waits :: proc(gpu: ^Gpu, texture: Texture_Id) -> bool {
	self := as_fake_gpu(gpu)
	if texture in self.texture_waits {
		_, waits := delete_key(&self.texture_waits, texture)
		delete(waits)
		return true
	}
	return false
}

fake_ring_waited :: proc(gpu: ^Gpu, wait: u32) {
	append(&as_fake_gpu(gpu).waited, wait)
}

fake_ring_prepare_submit :: proc(
	ring: ^Fake_Ring,
	gpu: ^Gpu,
	textures: ^Images,
	slot: Maybe(int),
	wait: ^u32,
) -> bool {
	self := as_fake_gpu(gpu)
	copied: Maybe(u32)
	if wait != nil {
		copied = wait^
	}
	append(&self.prepared, Fake_Gpu_Prepared{slot, copied})
	return !(self.reject_prepare && slot != nil)
}

fake_ring_signal_after_next_submit :: proc(ring: ^Fake_Ring, gpu: ^Gpu) {
	ring.value += 1
	as_fake_gpu(gpu).signals = ring.value
}

fake_ring_producer_sync :: proc(ring: ^Fake_Ring, gpu: ^Gpu) -> (sync_: Producer_Sync, handed: Maybe(u64), ok: bool) {
	return Producer_Sync_Vulkan_Timeline{1, ring.value}, ring.value, true
}

fake_ring_release_handed :: proc(gpu: ^Gpu, handed: u64) {
	append(&as_fake_gpu(gpu).released_handed, handed)
}

fake_ring_tear_down :: proc(ring: ^Fake_Ring, gpu: ^Gpu) {
	record().torn_down += 1
}

fake_ring_wait_for_frames :: proc(ring: ^Fake_Ring, what: string) {
	record().frames_waited += 1
}

fake_ring_forget :: proc(wait: u32) {
	append(&record().forgotten, wait)
}

// The ring's waits are the numbers of the host's reads, and what it hands
// over is the value of the frame's signal.
FAKE_RING_VTABLE :: Ring_Backend_VTable(Fake_Ring, Images, u32, u32, u64) {
	textures                    = IMAGES_TEXTURES,
	make                        = fake_ring_make,
	check_replacement           = fake_ring_check_replacement,
	targets                     = fake_ring_targets,
	import_                     = fake_ring_import,
	wait_for                    = fake_ring_wait_for,
	wait_before_using           = fake_ring_wait_before_using,
	take_waits_into_next_submit = fake_ring_take_waits_into_next_submit,
	forget_waits                = fake_ring_forget_waits,
	waited                      = fake_ring_waited,
	prepare_submit              = fake_ring_prepare_submit,
	signal_after_next_submit    = fake_ring_signal_after_next_submit,
	producer_sync               = fake_ring_producer_sync,
	release_handed              = fake_ring_release_handed,
	tear_down                   = fake_ring_tear_down,
	wait_for_frames             = fake_ring_wait_for_frames,
	forget                      = fake_ring_forget,
}

@(rodata)
fake_ring_vtable := FAKE_RING_VTABLE

Fake_Target :: Borrowed_Target(Fake_Ring, Images, u32, u32, u64)

fake_ring := Ring_Backend(Fake_Ring, Images, u32, u32, u64) {
	vtable = &fake_ring_vtable,
}

timeline :: proc(value: u64) -> Consumer_Sync {
	return Consumer_Sync{sync = {kind = .Vulkan_Timeline_Semaphore, handle = 1, value = value}}
}

// Ends the test on an error.
expect_ok :: proc(t: ^testing.T, err: Error, message: string, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, message, loc)
	}
}

target :: proc(t: ^testing.T, backend: ^Fake_Backend, names: []u32, loc := #caller_location) -> Fake_Target {
	ring, err := borrowed_target_make(fake_ring, &backend.renderer_backend, images(names), .Vulkan_Timeline_Semaphore)
	expect_ok(t, err, "a ring", loc)
	return ring
}

// The image; ends the test where there is none.
expect_image :: proc(
	t: ^testing.T,
	image: Frame_Image,
	ok: bool,
	message: string,
	loc := #caller_location,
) -> Frame_Image {
	if !ok {
		testing.fail_now(t, message, loc)
	}
	return image
}

expect_u32s :: proc(t: ^testing.T, got: []u32, want: []u32, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "%v != %v", got, want, loc = loc)
}

submits_equal :: proc(got: [dynamic][dynamic]u32, want: [][]u32) -> bool {
	if len(got) != len(want) {
		return false
	}
	for submit, i in got {
		if !slice.equal(submit[:], want[i]) {
			return false
		}
	}
	return true
}

expect_submits :: proc(t: ^testing.T, gpu: ^Fake_Gpu, want: [][]u32, loc := #caller_location) {
	testing.expectf(t, submits_equal(gpu.submits, want), "%v != %v", gpu.submits, want, loc = loc)
}

expect_last_submit :: proc(t: ^testing.T, gpu: ^Fake_Gpu, want: []u32, loc := #caller_location) {
	n := len(gpu.submits)
	testing.expectf(
		t,
		n > 0 && slice.equal(gpu.submits[n - 1][:], want),
		"%v != Some(%v)",
		gpu.submits[n - 1] if n > 0 else nil,
		want,
		loc = loc,
	)
}

// Takes ownership of `handoff` and `want`.
expect_handoff :: proc(t: ^testing.T, handoff: Handoff, err: Error, want: Handoff, loc := #caller_location) {
	handoff, want := handoff, want
	defer handoff_destroy(&handoff)
	defer handoff_destroy(&want)
	testing.expectf(t, err == nil && handoff_equal(&handoff, &want), "%v, %v != Ok(%v)", handoff, err, want, loc = loc)
}

// Ends the test where ending a frame failed. Takes ownership of `handoff`.
expect_ended :: proc(t: ^testing.T, handoff: Handoff, err: Error, message: string, loc := #caller_location) {
	handoff := handoff
	defer handoff_destroy(&handoff)
	expect_ok(t, err, message, loc)
}

// Whether the frame at `slot` was given back. Takes ownership of `handoff`.
given_back :: proc(handoff: Handoff, err: Error, slot: int) -> bool {
	handoff := handoff
	defer handoff_destroy(&handoff)
	given, ok := handoff.(Handoff_Given_Back)
	return err == nil && ok && given.slot == slot
}

// Whether the frame at `slot` was queued. Takes ownership of `handoff`.
queued :: proc(handoff: Handoff, err: Error, slot: int) -> bool {
	handoff := handoff
	defer handoff_destroy(&handoff)
	queued, ok := handoff.(Handoff_Queued)
	return err == nil && ok && queued.slot == slot
}

// Takes ownership of `handoff`.
failed :: proc(handoff: Handoff, err: Error) -> bool {
	handoff := handoff
	defer handoff_destroy(&handoff)
	return err != nil
}

@(test)
ring__tests__a_frame_waits_for_the_hosts_reads_of_its_slot_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10, 20})
	defer borrowed_target_destroy(&ring)
	gpu := &backend.gpu
	expect_u32s(t, fake_gpu_imported(gpu), []u32{10, 20})
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 1, timeline(7)), "a release")
	borrowed_target_select(&ring, 1)
	image := expect_image(t, borrowed_target_begin_frame(&ring, &gpu.gpu), "a frame")
	// A frame begun again attaches its wait once.
	testing.expect_value(t, expect_image(t, borrowed_target_begin_frame(&ring, &gpu.gpu), "a frame"), image)
	expect_u32s(t, gpu.texture_waits[image.color][:], []u32{7})
	own_depth := false
	if depth, ok := image.depth_stencil.?; ok {
		value := slot_map_get(&gpu.textures, depth)
		own_depth = value != nil && value^ == nil
	}
	testing.expect(t, own_depth)
	handoff, err := borrowed_target_end_frame(&ring, &gpu.gpu)
	expect_handoff(t, handoff, err, Handoff_Given_Back{slot = 1, sync = Producer_Sync_Vulkan_Timeline{1, 1}})
	expect_submits(t, gpu, [][]u32{{7}})
	testing.expect_value(t, gpu.signals, 1)
	// The submit took the wait: the next frame waits for nothing.
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	handoff, err = borrowed_target_end_frame(&ring, &gpu.gpu)
	expect_ended(t, handoff, err, "the frame")
	expect_last_submit(t, gpu, []u32{})
	// A slot that the host gave up waits for nothing, and a slot the ring
	// lacks fails.
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(8)), "a release")
	borrowed_target_discard(&ring, &gpu.gpu, 0)
	testing.expect(t, borrowed_target_release(&ring, &gpu.gpu, 2, timeline(9)) != nil)
	borrowed_target_tear_down(&ring, &gpu.gpu)
	testing.expect(t, slot_map_is_empty(&gpu.textures))
	// A torn-down ring has no slots.
	testing.expect(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(9)) != nil)
}

@(test)
ring__tests__a_ring_lets_go_of_each_wait_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10, 20})
	defer borrowed_target_destroy(&ring)
	gpu := &backend.gpu
	// The submit that takes a frame's wait has it go after its work.
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(7)), "a release")
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	handoff, err := borrowed_target_end_frame(&ring, &gpu.gpu)
	expect_ended(t, handoff, err, "the frame")
	expect_u32s(t, gpu.waited[:], []u32{7})
	// A release replaces the slot's wait, and one that fails leaves the
	// slot waiting for nothing.
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 1, timeline(8)), "a release")
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 1, timeline(9)), "a release")
	fence := Consumer_Sync {
		sync = {kind = .D3d12_Fence, handle = 1, value = 10},
	}
	testing.expect(t, borrowed_target_release(&ring, &gpu.gpu, 1, fence) != nil)
	expect_u32s(t, forgotten(), []u32{8, 9})
	borrowed_target_select(&ring, 1)
	image := expect_image(t, borrowed_target_begin_frame(&ring, &gpu.gpu), "a frame")
	testing.expect(t, image.color not_in gpu.texture_waits)
	handoff, err = borrowed_target_end_frame(&ring, &gpu.gpu)
	expect_ended(t, handoff, err, "the frame")
	expect_last_submit(t, gpu, []u32{})
	// A tear-down lets go of the waits that no frame took at once.
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(100)), "a release")
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 1, timeline(11)), "a release")
	borrowed_target_tear_down(&ring, &gpu.gpu)
	expect_u32s(t, forgotten(), []u32{8, 9, 100, 11})
	expect_u32s(t, gpu.waited[:], []u32{7})
}

sync_ :: proc(value: u64) -> Gpu_Sync {
	return Gpu_Sync{kind = .Vulkan_Timeline_Semaphore, handle = 1, value = value}
}

// The host's reads don't hold up a release: its sync comes after the
// ring's own work, which waits for them on the GPU.
@(test)
ring__tests__a_release_hands_over_the_sync_after_its_work_on_the_textures :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10, 20})
	defer borrowed_target_destroy(&ring)
	gpu := &backend.gpu
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(7)), "a release")
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 1, timeline(8)), "a release")
	image := expect_image(t, borrowed_target_begin_frame(&ring, &gpu.gpu), "a frame")
	// A pass of the frame took the wait into the work recorded so far.
	fake_ring_take_waits_into_next_submit(&gpu.gpu, image.color)
	got, err := borrowed_target_release_textures(&ring, &gpu.gpu)
	expect_ok(t, err, "a release of the textures")
	testing.expect_value(t, got, sync_(1))
	testing.expectf(
		t,
		submits_equal(gpu.submits, [][]u32{{7}}) && gpu.signals == 1,
		"(%v, %v) != ([[7]], 1)",
		gpu.submits,
		gpu.signals,
	)
	waited, gone := gpu.waited[:], forgotten()
	testing.expectf(
		t,
		slice.equal(waited, []u32{7}) && slice.equal(gone, []u32{8}),
		"(%v, %v) != ([7], [8])",
		waited,
		gone,
	)
	// It keeps what the sync handed over, and draws no frame.
	testing.expect_value(t, ring.handed, Maybe(u64)(1))
	testing.expect(t, slot_map_is_empty(&gpu.textures))
	_, begun := borrowed_target_begin_frame(&ring, &gpu.gpu)
	testing.expect(t, !begun)
	handoff, ended := borrowed_target_end_frame(&ring, &gpu.gpu)
	expect_handoff(t, handoff, ended, Handoff_Dropped{})
	_, err = borrowed_target_release_textures(&ring, &gpu.gpu)
	testing.expect(t, err != nil)
	_, err = borrowed_target_replace(&ring, &gpu.gpu, images([]u32{10, 20}))
	testing.expect(t, err != nil)
	borrowed_target_tear_down(&ring, &gpu.gpu)
	testing.expectf(t, frames_waited() == 0 && torn_down() == 1, "(%v, %v) != (0, 1)", frames_waited(), torn_down())
}

// A submit that fails, as on a lost device, gives no sync to wait for:
// the release, replacement, or frame handoff fails, and the ring keeps its
// textures.
@(test)
ring__tests__a_release_or_replacement_whose_submit_fails_keeps_the_textures :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10, 20})
	defer borrowed_target_destroy(&ring)
	gpu := &backend.gpu
	gpu.lost = true
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	testing.expect(t, failed(borrowed_target_end_frame(&ring, &gpu.gpu)))
	_, err := borrowed_target_replace(&ring, &gpu.gpu, images([]u32{20, 30}))
	testing.expect(t, err != nil)
	_, err = borrowed_target_release_textures(&ring, &gpu.gpu)
	testing.expect(t, err != nil)
	expect_u32s(t, fake_gpu_imported(gpu), []u32{10, 20})
	gpu.lost = false
	got: Gpu_Sync
	got, err = borrowed_target_replace(&ring, &gpu.gpu, images([]u32{20, 30}))
	expect_ok(t, err, "a replacement")
	testing.expect_value(t, got.kind, Sync_Kind.Vulkan_Timeline_Semaphore)
	expect_u32s(t, fake_gpu_imported(gpu), []u32{20, 30})
}

// A tear-down or a replacement never blocks: the ring's objects go once
// the frames are done. Only a target destroyed without its tear-down, and
// so without a `Gpu` to defer to, waits for its frames.
@(test)
ring__tests__a_ring_waits_for_its_frames_only_when_dropped_without_a_tear_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10, 20})
	defer borrowed_target_destroy(&ring)
	expect_ok(t, borrowed_target_release(&ring, &backend.gpu.gpu, 0, timeline(7)), "a release")
	_, err := borrowed_target_replace(&ring, &backend.gpu.gpu, images([]u32{20, 30}))
	expect_ok(t, err, "a replacement")
	borrowed_target_tear_down(&ring, &backend.gpu.gpu)
	testing.expectf(t, frames_waited() == 0 && torn_down() == 1, "(%v, %v) != (0, 1)", frames_waited(), torn_down())
	expect_u32s(t, forgotten(), []u32{7})
	borrowed_target_destroy(&ring)
	testing.expect_value(t, frames_waited(), 0)
	// Destroyed without a tear-down, it waits.
	ring = target(t, &backend, []u32{10})
	expect_ok(t, borrowed_target_release(&ring, &backend.gpu.gpu, 0, timeline(8)), "a release")
	borrowed_target_destroy(&ring)
	testing.expectf(t, frames_waited() == 1 && torn_down() == 1, "(%v, %v) != (1, 1)", frames_waited(), torn_down())
	expect_u32s(t, forgotten(), []u32{7, 8})
}

@(test)
ring__tests__a_frame_left_unended_lets_go_of_a_wait_that_no_pass_took_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10})
	defer borrowed_target_destroy(&ring)
	gpu := &backend.gpu
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(7)), "a release")
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	// A tear-down submits the frame, which drew nothing and so waits for
	// no host, and lets go of the wait at once.
	borrowed_target_tear_down(&ring, &gpu.gpu)
	expect_submits(t, gpu, [][]u32{{}})
	gone, waited := forgotten(), gpu.waited[:]
	testing.expectf(
		t,
		slice.equal(gone, []u32{7}) && slice.equal(waited, []u32{}),
		"(%v, %v) != ([7], [])",
		gone,
		waited,
	)
	borrowed_target_destroy(&ring)
	// Without a `Gpu`, a destroy leaves the wait to the backend.
	ring = target(t, &backend, []u32{10})
	expect_ok(t, borrowed_target_release(&ring, &backend.gpu.gpu, 0, timeline(8)), "a release")
	borrowed_target_begin_frame(&ring, &backend.gpu.gpu)
	borrowed_target_destroy(&ring)
	expect_u32s(t, forgotten(), []u32{7})
}

@(test)
ring__tests__a_replaced_ring_keeps_the_waits_of_the_images_it_has_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10, 20})
	defer borrowed_target_destroy(&ring)
	gpu := &backend.gpu
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(7)), "a release")
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 1, timeline(8)), "a release")
	// Of another depth, or with depth textures, the ring keeps its own.
	_, err := borrowed_target_replace(&ring, &gpu.gpu, images([]u32{30}))
	testing.expect(t, err != nil)
	with_depth := images([]u32{20, 30})
	with_depth.depth = true
	_, err = borrowed_target_replace(&ring, &gpu.gpu, with_depth)
	testing.expect(t, err != nil)
	got: Gpu_Sync
	got, err = borrowed_target_replace(&ring, &gpu.gpu, images([]u32{20, 30}))
	expect_ok(t, err, "a replacement")
	testing.expect_value(t, got, sync_(1))
	expect_u32s(t, fake_gpu_imported(gpu), []u32{20, 30})
	// The ring lets go of image 10's read at once.
	expect_u32s(t, forgotten(), []u32{7})
	// Image 20 keeps its read, at slot 0.
	image := expect_image(t, borrowed_target_begin_frame(&ring, &gpu.gpu), "a frame")
	expect_u32s(t, gpu.texture_waits[image.color][:], []u32{8})
	handoff, ended := borrowed_target_end_frame(&ring, &gpu.gpu)
	expect_ended(t, handoff, ended, "the frame")
	expect_last_submit(t, gpu, []u32{8})
}

@(test)
ring__tests__a_ring_that_lets_go_of_a_begun_frame_submits_only_the_waits_that_it_drew_with :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10, 20})
	defer borrowed_target_destroy(&ring)
	gpu := &backend.gpu
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(7)), "a release")
	image := expect_image(t, borrowed_target_begin_frame(&ring, &gpu.gpu), "a frame")
	// A pass of the frame took the wait into the work recorded so far.
	fake_ring_take_waits_into_next_submit(&gpu.gpu, image.color)
	_, err := borrowed_target_replace(&ring, &gpu.gpu, images([]u32{20, 30}))
	expect_ok(t, err, "a replacement")
	expect_submits(t, gpu, [][]u32{{7}})
	expect_u32s(t, gpu.waited[:], []u32{7})
	// A frame begun on a texture that the new ring has again, which
	// drew nothing, leaves the wait to the texture's next frame: the
	// replacement's submit waits for no host.
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(8)), "a release")
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	_, err = borrowed_target_replace(&ring, &gpu.gpu, images([]u32{20, 40}))
	expect_ok(t, err, "a replacement")
	expect_submits(t, gpu, [][]u32{{7}, {}})
	image = expect_image(t, borrowed_target_begin_frame(&ring, &gpu.gpu), "a frame")
	expect_u32s(t, gpu.texture_waits[image.color][:], []u32{8})
	handoff, ended := borrowed_target_end_frame(&ring, &gpu.gpu)
	expect_ended(t, handoff, ended, "the frame")
	expect_last_submit(t, gpu, []u32{8})
	expect_u32s(t, gpu.waited[:], []u32{7, 8})
	// A frame that drew nothing waits for no host as the ring goes, and
	// lets go of its wait at once.
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 1, timeline(9)), "a release")
	borrowed_target_select(&ring, 1)
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	borrowed_target_tear_down(&ring, &gpu.gpu)
	expect_last_submit(t, gpu, []u32{})
	expect_u32s(t, gpu.waited[:], []u32{7, 8})
	testing.expect(t, len(gpu.texture_waits) == 0)
	expect_u32s(t, forgotten(), []u32{9})
}

@(test)
ring__tests__a_ring_imports_the_hosts_depth_or_makes_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	with_depth := images([]u32{10, 20})
	with_depth.depth = true
	ring, err := borrowed_target_make(fake_ring, &backend.renderer_backend, with_depth, .Queue_Order)
	defer borrowed_target_destroy(&ring)
	expect_ok(t, err, "a ring")
	expect_u32s(t, fake_gpu_imported(&backend.gpu), []u32{10, 11, 20, 21})
	borrowed_target_destroy(&ring)
	// An own depth texture that fails leaves nothing imported.
	empty := images([]u32{10})
	empty.size = {0, 4}
	defer images_destroy(&empty)
	imports: Imports
	imports, err = imports_make(fake_ring, &backend.gpu.gpu, &empty)
	defer imports_destroy(&imports)
	testing.expect(t, err != nil)
	expect_u32s(t, fake_gpu_imported(&backend.gpu), []u32{10, 11, 20, 21})
	refused: Fake_Target
	refused, err = borrowed_target_make(fake_ring, &backend.renderer_backend, images([]u32{10}), .Sync_Fd)
	defer borrowed_target_destroy(&refused)
	testing.expect(t, err != nil)
}

// A frame stores the depth that the host gave the ring, which the host
// reads after it, and discards the ring's own.
@(test)
ring__tests__a_frame_keeps_the_hosts_depth_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	Case :: struct {
		hosts: bool,
		keeps: bool,
	}
	for c_ in ([?]Case{{true, true}, {false, false}}) {
		textures := images([]u32{10})
		textures.depth = c_.hosts
		imports, err := imports_make(fake_ring, &backend.gpu.gpu, &textures)
		expect_ok(t, err, "the imports")
		image := expect_image(t, imports_frame_image(&imports, 0), "the frame's image")
		testing.expectf(t, image.keeps_depth == c_.keeps, "the host's depth: %v", c_.hosts)
		imports_tear_down(&imports, &backend.gpu.gpu)
		imports_destroy(&imports)
		images_destroy(&textures)
	}
}

// Images by name, of the backend's counter.
Fake_Exporter :: struct {
	depth: int,
}

fake_exporter_make :: proc(
	backend: ^Renderer_Backend,
	ring: ^Exported_Ring,
	kind: Export_Kind,
	producer: Sync_Kind,
) -> (
	exporter: Fake_Exporter,
	err: Error,
) {
	return Fake_Exporter{depth = ring.depth}, nil
}

fake_exporter_allocate :: proc(
	exporter: ^Fake_Exporter,
	backend: ^Renderer_Backend,
	size: Size,
	allocator: runtime.Allocator,
) -> (
	images: struct{},
	textures: Images,
	err: Error,
) {
	fake := container_of(backend, Fake_Backend, "renderer_backend")
	names := make([dynamic]u32, 0, exporter.depth, allocator)
	for _ in 0 ..< exporter.depth {
		fake.next_image += 10
		append(&names, fake.next_image)
	}
	return {}, Images{names = names, size = size, depth = false}, nil
}

fake_exporter_frame :: proc(
	exporter: ^Fake_Exporter,
	images: ^struct{},
	textures: ^Images,
	slot: int,
	allocator: runtime.Allocator,
) -> (
	frame: Exported_Frame,
	ok: bool,
) {
	if slot < 0 || slot >= len(textures.names) {
		return {}, false
	}
	surface := u64(textures.names[slot])
	frame = {
		size = textures.size,
		image = Exported_Image_Io_Surface{surface = surface},
		texture = nil,
		depth = nil,
	}
	return frame, true
}

@(rodata)
fake_exporter_vtable := Exporter_VTable(Fake_Exporter, struct {}, Fake_Ring, Images, u32, u32, u64) {
	ring     = FAKE_RING_VTABLE,
	make     = fake_exporter_make,
	allocate = fake_exporter_allocate,
	frame    = fake_exporter_frame,
}

fake_exporter := Exporter(Fake_Exporter, struct {}, Fake_Ring, Images, u32, u32, u64) {
	vtable = &fake_exporter_vtable,
}

// Takes ownership of `frame`.
surface :: proc(frame: Exported_Frame, ok: bool) -> Maybe(u64) {
	if !ok {
		return nil
	}
	frame := frame
	defer exported_frame_destroy(&frame)
	switch image in frame.image {
	case Exported_Image_Io_Surface:
		return image.surface
	case Exported_Image_Dma_Buf,
	     Exported_Image_Android_Hardware_Buffer,
	     Exported_Image_Opaque_Fd,
	     Exported_Image_Dxgi_Shared_Texture:
		return nil
	}
	return nil
}

@(test)
ring__tests__a_held_frame_keeps_its_generation_until_it_comes_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := Exported_Ring {
		depth                         = 2,
		kinds                         = EXPORT_KINDS_NONE,
		dma_buf_formats               = make([dynamic]Dma_Buf_Format),
		android_hardware_buffer_usage = 0,
		keep_depth                    = false,
	}
	defer exported_ring_destroy(&ring)
	size := Size{4, 4}
	target, err := exported_target_make(
		fake_exporter,
		&backend.renderer_backend,
		&ring,
		.Opaque_Fd,
		size,
		.Vulkan_Timeline_Semaphore,
	)
	defer exported_target_destroy(&target)
	expect_ok(t, err, "a ring")
	exported_target_select(&target, 1)
	exported_target_begin_frame(&target, &backend.gpu.gpu)
	testing.expect(t, queued(exported_target_end_frame(&target, &backend.gpu.gpu), 1))
	renewed: bool
	renewed, err = exported_target_resize(&target, &backend.renderer_backend, size, []int{1})
	expect_ok(t, err, "no resize")
	testing.expect(t, !renewed)
	renewed, err = exported_target_resize(&target, &backend.renderer_backend, {8, 8}, []int{1})
	expect_ok(t, err, "a resize")
	testing.expect(t, renewed)
	resized, has_size := exported_target_size(&target)
	testing.expect(t, has_size)
	testing.expect_value(t, resized, Size{8, 8})
	// The host holds slot 1 of the first generation.
	first, second := surface(exported_target_image(&target, 0)), surface(exported_target_image(&target, 1))
	testing.expectf(t, first == 30 && second == 20, "(%v, %v) != (Some(30), Some(20))", first, second)
	expect_u32s(t, fake_gpu_imported(&backend.gpu), []u32{10, 20, 30, 40})
	expect_ok(t, exported_target_release(&target, &backend.gpu.gpu, 1, timeline(7)), "a release")
	expect_u32s(t, fake_gpu_imported(&backend.gpu), []u32{30, 40})
	testing.expect_value(t, surface(exported_target_image(&target, 1)), Maybe(u64)(40))
	// A frame of an older generation that the host gives up lets go of
	// its generation too.
	exported_target_select(&target, 0)
	exported_target_begin_frame(&target, &backend.gpu.gpu)
	testing.expect(t, queued(exported_target_end_frame(&target, &backend.gpu.gpu), 0))
	renewed, err = exported_target_resize(&target, &backend.renderer_backend, size, []int{0})
	expect_ok(t, err, "a resize")
	testing.expect(t, renewed)
	expect_u32s(t, fake_gpu_imported(&backend.gpu), []u32{30, 40, 50, 60})
	exported_target_discard(&target, &backend.gpu.gpu, 0)
	expect_u32s(t, fake_gpu_imported(&backend.gpu), []u32{50, 60})
	exported_target_tear_down(&target, &backend.gpu.gpu)
	testing.expect(t, slot_map_is_empty(&backend.gpu.textures))
}

expect_prepared :: proc(t: ^testing.T, gpu: ^Fake_Gpu, want: []Fake_Gpu_Prepared, loc := #caller_location) {
	testing.expectf(t, slice.equal(gpu.prepared[:], want), "%v != %v", gpu.prepared, want, loc = loc)
}

@(test)
ring__tests__a_ring_releases_handed_objects_and_prepares_submits :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10, 20})
	defer borrowed_target_destroy(&ring)
	gpu := &backend.gpu
	// Two frames into slot 0 replace the first handed object.
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	testing.expect(t, given_back(borrowed_target_end_frame(&ring, &gpu.gpu), 0))
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	testing.expect(t, given_back(borrowed_target_end_frame(&ring, &gpu.gpu), 0))
	testing.expect(t, slice.equal(gpu.released_handed[:], []u64{1}))
	expect_prepared(t, gpu, []Fake_Gpu_Prepared{{0, nil}, {0, nil}})
	// A failing prepare_submit fails the frame before flushing.
	gpu.reject_prepare = true
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	testing.expect(t, failed(borrowed_target_end_frame(&ring, &gpu.gpu)))
	testing.expect_value(t, len(gpu.submits), 2)
	gpu.reject_prepare = false
	// A frame in slot 1 followed by replace releases slot 0 (unkept) and
	// slot 1 (kept).
	borrowed_target_select(&ring, 1)
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	testing.expect(t, given_back(borrowed_target_end_frame(&ring, &gpu.gpu), 1))
	_, err := borrowed_target_replace(&ring, &gpu.gpu, images([]u32{20, 30}))
	expect_ok(t, err, "a replacement")
	testing.expectf(t, slice.equal(gpu.released_handed[:], []u64{1, 2, 3}), "%v != [1, 2, 3]", gpu.released_handed)
	n := len(gpu.prepared)
	testing.expect(t, n > 0 && gpu.prepared[n - 1] == Fake_Gpu_Prepared{nil, nil})
	// A release_textures replaces the previous self.handed (4) with 5, and
	// tear_down releases 5.
	_, err = borrowed_target_release_textures(&ring, &gpu.gpu)
	expect_ok(t, err, "release")
	testing.expectf(
		t,
		slice.equal(gpu.released_handed[:], []u64{1, 2, 3, 4}),
		"%v != [1, 2, 3, 4]",
		gpu.released_handed,
	)
	borrowed_target_tear_down(&ring, &gpu.gpu)
	testing.expectf(
		t,
		slice.equal(gpu.released_handed[:], []u64{1, 2, 3, 4, 5}),
		"%v != [1, 2, 3, 4, 5]",
		gpu.released_handed,
	)
}

@(test)
ring__tests__prepare_submit_receives_only_its_own_slots_consumer_wait :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring := target(t, &backend, []u32{10, 20})
	defer borrowed_target_destroy(&ring)
	gpu := &backend.gpu
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 0, timeline(7)), "release slot 0")
	expect_ok(t, borrowed_target_release(&ring, &gpu.gpu, 1, timeline(9)), "release slot 1")

	// Ending a frame on slot 1 sees only slot 1's wait and leaves slot 0's
	// intact.
	borrowed_target_select(&ring, 1)
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	testing.expect(t, given_back(borrowed_target_end_frame(&ring, &gpu.gpu), 1))
	expect_prepared(t, gpu, []Fake_Gpu_Prepared{{1, 9}})
	expect_u32s(t, gpu.waited[:], []u32{9})

	// Ending a frame on slot 0 consumes slot 0's wait once; a second frame
	// sees none.
	borrowed_target_select(&ring, 0)
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	testing.expect(t, given_back(borrowed_target_end_frame(&ring, &gpu.gpu), 0))
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	testing.expect(t, given_back(borrowed_target_end_frame(&ring, &gpu.gpu), 0))
	expect_prepared(t, gpu, []Fake_Gpu_Prepared{{1, 9}, {0, 7}, {0, nil}})
	expect_u32s(t, gpu.waited[:], []u32{9, 7})
}

@(test)
ring__tests__a_cpu_complete_ring_flushes_once_with_wait :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	backend := fake_backend_make()
	defer fake_backend_destroy(&backend)
	ring, err := borrowed_target_make(fake_ring, &backend.renderer_backend, images([]u32{10}), .Cpu_Complete)
	defer borrowed_target_destroy(&ring)
	expect_ok(t, err, "a ring")
	gpu := &backend.gpu
	borrowed_target_begin_frame(&ring, &gpu.gpu)
	handoff, ended := borrowed_target_end_frame(&ring, &gpu.gpu)
	expect_handoff(t, handoff, ended, Handoff_Given_Back{slot = 0, sync = Producer_Sync_Cpu_Complete{}})
	testing.expectf(t, slice.equal(gpu.flush_waits[:], []Wait{.Until_Done}), "%v != [Until_Done]", gpu.flush_waits)
	got: Gpu_Sync
	got, err = borrowed_target_release_textures(&ring, &gpu.gpu)
	expect_ok(t, err, "release")
	testing.expect_value(t, got, Gpu_Sync{kind = .Cpu_Complete})
	testing.expectf(
		t,
		slice.equal(gpu.flush_waits[:], []Wait{.Until_Done, .Until_Done}),
		"%v != [Until_Done, Until_Done]",
		gpu.flush_waits,
	)
	borrowed_target_tear_down(&ring, &gpu.gpu)
}
