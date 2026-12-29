#+build darwin
#+test
#+private file
package mln_ffi_runtime_tests_integration

// Rings of the host's Metal textures, which hand frames back with shared
// events.

import "core:fmt"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import mln_mtl "mln:backends/metal"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import MTL "vendor:darwin/Metal"

when mln_runtime.HAS_METAL && ODIN_ARCH == .arm64 {
	// devices.odin's `SIZE`, which is private to that file.
	RING_SIZE :: mln_style.Size{TEXTURE_SIZE.width, TEXTURE_SIZE.height}

	// What `texture` makes is a strong reference (+1).
	Texture :: ^MTL.Texture

	// The center pixel of `texture_`, BGRA.
	read :: proc(texture_: Texture) -> [4]u8 {
		pixel_: [4]u8
		region := MTL.Region {
			origin = {x = NS.UInteger(RING_SIZE.width) / 2, y = NS.UInteger(RING_SIZE.height) / 2, z = 0},
			size = {width = 1, height = 1, depth = 1},
		}
		// The pixel holds one BGRA8 pixel, and the texture is in shared storage,
		// which the frame's sync says the GPU is done with.
		texture_->getBytes(&pixel_, 4, region, 0)
		return pixel_
	}

	// A texture of the host's on `metal`, which a ring draws into and the
	// CPU reads. The caller releases it.
	texture :: proc(metal: ^mln_mtl.Device, loc := #caller_location) -> Texture {
		support.autorelease_scope()
		descriptor := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(
			.BGRA8Unorm,
			NS.UInteger(RING_SIZE.width),
			NS.UInteger(RING_SIZE.height),
			false,
		)
		descriptor->setUsage({.RenderTarget, .ShaderRead})
		descriptor->setStorageMode(.Shared)
		made := metal.device->newTextureWithDescriptor(descriptor)
		assert(made != nil, "unwrap: no texture", loc)
		return made
	}

	// Borrows `textures`, each of which the ring retains.
	metal_ring :: proc(textures: []Texture) -> mln_engine.Borrowed_Ring {
		list := make([dynamic]^MTL.Texture, support.process_allocator())
		for texture_ in textures {
			append(&list, texture_->retain())
		}
		return mln_engine.borrowed_ring_metal(
			{
				textures = list,
				size = TEXTURE_SIZE,
				depth_textures = make([dynamic]^MTL.Texture, support.process_allocator()),
			},
		)
	}

	// Whether the shared event of `sync_`, which stays valid until the frame
	// goes back, or until the next release or replacement that handed it over,
	// reached its value.
	event_reached :: proc(sync_: mln_gfx.Gpu_Sync, loc := #caller_location) -> bool {
		event := (^MTL.SharedEvent)(uintptr(sync_.handle))
		fmt.assertf(event != nil, "unwrap: no shared event", loc = loc)
		return event->signaledValue() >= sync_.value
	}

	@(test)
	devices__metal__a_ring_of_the_hosts_textures_hands_frames_back_with_shared_events :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := device_of(.Metal)
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		metal, ok := &device.(mln_engine.Target_Device_Metal)
		testing.expect(t, ok)
		textures := [2]Texture{texture(metal), texture(metal)}
		defer for texture_ in textures {
			texture_->release()
		}
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		target := mln_engine.Map_Target_Borrowed {
			size                = RING_SIZE,
			ring                = metal_ring(textures[:]),
			device              = mln_engine.target_device_clone(&device),
			producer_sync_kinds = {.Metal_Shared_Event, .Cpu_Complete},
		}
		session := attach_target(&map_, target)
		defer session_destroy(&session)
		capabilities, capabilities_err := mln_runtime.map_render_capabilities(&session)
		expect_ok(capabilities_err)
		testing.expect_value(t, capabilities.producer_sync_kind, mln_gfx.Sync_Kind.Metal_Shared_Event)

		Case :: struct {
			color:    string,
			expected: [4]u8,
		}
		for case_ in ([?]Case{{"#ff0000", {0, 0, 255, 255}}, {"#0000ff", {255, 0, 0, 255}}}) {
			wait(command(&map_, mln_runtime.map_set_style_json, solid_style(case_.color)))
			testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
			frame := acquire(&session)
			sync_ := mln_runtime.acquired_frame_producer_sync(&frame)
			testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Metal_Shared_Event)
			// The session's shared event stays valid until the frame goes back.
			eventually(proc(env: ^mln_gfx.Gpu_Sync) -> bool {
					return event_reached(env^)
				}, &sync_)
			testing.expect_value(t, read(textures[frame.frame.slot]), case_.expected)
			give_back(frame, mln_gfx.Gpu_Sync{kind = .Cpu_Complete})
		}
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}

	// The host's device and shared event.
	Event_Host :: struct {
		syncing_host: Syncing_Host,
		device:       mln_mtl.Device, // Owned.
		event:        ^MTL.SharedEvent, // Strong (+1).
	}

	EVENT_HOST_KIND :: mln_gfx.Sync_Kind.Metal_Shared_Event

	@(rodata)
	event_host_vtable := Syncing_Host_VTable {
		texture         = event_host_texture,
		release_texture = event_host_release_texture,
		ring            = event_host_ring,
		sync            = event_host_sync,
		signal          = event_host_signal,
		reached         = event_host_reached,
	}

	event_host_destroy :: proc(self: ^Event_Host) {
		mln_mtl.device_destroy(&self.device)
		if self.event != nil {
			self.event->release()
		}
		self^ = {}
	}

	event_host_texture :: proc(syncing_host: ^Syncing_Host) -> rawptr {
		return texture(&container_of(syncing_host, Event_Host, "syncing_host").device)
	}

	event_host_release_texture :: proc(_: ^Syncing_Host, texture_: rawptr) {
		Texture(texture_)->release()
	}

	event_host_ring :: proc(_: ^Syncing_Host, textures: []rawptr) -> mln_engine.Borrowed_Ring {
		list := make([]Texture, len(textures), context.temp_allocator)
		for texture_, i in textures {
			list[i] = Texture(texture_)
		}
		return metal_ring(list)
	}

	event_host_sync :: proc(syncing_host: ^Syncing_Host, value: u64) -> mln_gfx.Gpu_Sync {
		event := container_of(syncing_host, Event_Host, "syncing_host").event
		return {kind = EVENT_HOST_KIND, handle = u64(uintptr(event)), value = value}
	}

	event_host_signal :: proc(syncing_host: ^Syncing_Host, value: u64) {
		container_of(syncing_host, Event_Host, "syncing_host").event->setSignaledValue(value)
	}

	event_host_reached :: proc(_: ^Syncing_Host, sync_: mln_gfx.Gpu_Sync) -> bool {
		return event_reached(sync_)
	}

	@(test)
	devices__metal__a_new_ring_or_a_release_hands_over_the_sync_after_its_frames :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := device_of(.Metal)
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		metal, ok := &device.(mln_engine.Target_Device_Metal)
		testing.expect(t, ok)
		host_ := Event_Host {
			syncing_host = {vtable = &event_host_vtable, kind = EVENT_HOST_KIND},
			device = mln_mtl.device_clone(metal),
			event = metal.device->newSharedEvent(),
		}
		defer event_host_destroy(&host_)
		testing.expect(t, host_.event != nil)
		a_new_ring_or_a_release_hands_over_the_sync_after_its_frames(t, &device, &host_.syncing_host)
	}
}
