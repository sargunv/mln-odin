package mln_backends_vulkan

// The private items that the tests in tests/unit reach.

@(require) import "core:strings" // feature: testing
@(require) import "core:sync" // feature: testing
@(require) import mln_gfx "mln:gfx" // feature: testing
@(require) import "mln:support" // feature: testing
@(require) import vk "vendor:vulkan" // feature: testing

when FEATURE_TESTING {
	TESTING_Stages :: Stages
	TESTING_EXECUTION_MODEL_VERTEX :: EXECUTION_MODEL_VERTEX
	TESTING_EXECUTION_MODEL_FRAGMENT :: EXECUTION_MODEL_FRAGMENT

	// `stages_load`. A strong reference; release with `support.arc_release`. The
	// error lives in temp memory.
	testing_stages_load :: proc(key: ^mln_gfx.Shader_Key) -> (stages: ^TESTING_Stages, err: Maybe(string)) {
		return stages_load(key)
	}

	// `stages_unpack`. A strong reference; release with `support.arc_release`. The
	// error lives in temp memory.
	testing_stages_unpack :: proc(
		key: ^mln_gfx.Shader_Key,
		pack: []u8,
	) -> (
		stages: ^TESTING_Stages,
		err: Maybe(string),
	) {
		return stages_unpack(key, pack)
	}

	// `check_stage`. The error is static.
	testing_check_stage :: proc(words: []u32le, model: u32) -> (err: Maybe(string)) {
		return check_stage(words, model)
	}

	@(private = "file")
	validation: struct {
		subscriber: support.Subscriber,
		mutex:      sync.Mutex,
		messages:   [dynamic]string, // guarded by mutex
	}

	// Remarks on what the library means to do, which aren't collected: MoltenVK's, through
	// the same messenger, on each pipeline of strips, though no draw has the index that
	// restarts one; and the layer's on a program that writes a color in a pass without one,
	// as the passes that draw only depth do.
	@(private = "file", rodata)
	expected_messages := [?]string {
		"Metal does not support disabling primitive restart.",
		"but there is no VkSubpassDescription::pColorAttachments[0] and this write is unused.",
	}

	// Has the process collect what the validation layer says, for
	// `testing_validation_messages`. Call it once, before the first instance.
	testing_collect_validation_messages :: proc() {
		validation.messages.allocator = support.process_allocator()
		validation.subscriber = {
			event = proc(data: rawptr, event: ^support.Event) {
				if event.level < .Warn || event.message != "Vulkan validation message" {
					return
				}
				sync.mutex_guard(&validation.mutex)
				text := strings.builder_make(support.process_allocator())
				support.event_write_line(&text, event^)
				for expected in expected_messages {
					if strings.contains(strings.to_string(text), expected) {
						strings.builder_destroy(&text)
						return
					}
				}
				append(&validation.messages, strings.to_string(text))
			},
		}
		support.log_set_global(&validation.subscriber)
	}

	// What the validation layer has said. In temp memory; the texts are the process's.
	testing_validation_messages :: proc() -> []string {
		sync.mutex_guard(&validation.mutex)
		messages := make([]string, len(validation.messages), context.temp_allocator)
		copy(messages, validation.messages[:])
		return messages
	}

	// `library_instance`, whose failure the first device reports again.
	testing_make_instance :: proc() {
		_, _ = library_instance()
	}

	// `vulkan_gpu_as_imported`.
	testing_vulkan_gpu_as_imported :: proc(
		self: ^Vulkan_Gpu,
		texture: mln_gfx.Texture_Id,
	) -> (
		imported: Imported_Image,
		ok: bool,
	) {
		return vulkan_gpu_as_imported(self, texture)
	}

	// `vulkan_device_make`.
	testing_vulkan_device :: proc(get: vk.ProcGetDeviceProcAddr, device: vk.Device) -> Vulkan_Device {
		return vulkan_device_make(get, device)
	}

	TESTING_Surface_Provider :: Surface_Provider

	// `surface_target_from_provider`. Takes ownership of `provider`.
	testing_surface_target_from_provider :: proc(
		backend: ^Renderer_Backend,
		provider: TESTING_Surface_Provider,
		framebuffer_size: mln_gfx.Size,
		cap_frame_rate: bool,
	) -> (
		target: Surface_Target,
		err: mln_gfx.Error,
	) {
		return surface_target_from_provider(backend, provider, framebuffer_size, cap_frame_rate)
	}

	// Whether surfaces of no window can be made: the instance of `device` has
	// `VK_EXT_headless_surface`, and `device` presents.
	testing_presents_headless :: proc(device: ^Device) -> bool {
		return device_presents_through(device, vk.EXT_HEADLESS_SURFACE_EXTENSION_NAME)
	}

	// A surface that no window system shows.
	testing_headless_surface :: proc(device: ^Device) -> (surface: vk.SurfaceKHR, err: mln_gfx.Error) {
		instance := device.shared.instance.handle
		create := vk.ProcCreateHeadlessSurfaceEXT(
			device.shared.entry.GetInstanceProcAddr(instance, "vkCreateHeadlessSurfaceEXT"),
		)
		info := vk.HeadlessSurfaceCreateInfoEXT {
			sType = .HEADLESS_SURFACE_CREATE_INFO_EXT,
		}
		if result := create(instance, &info, nil, &surface); result != .SUCCESS {
			return 0, mln_gfx.error_failedf("Failed to create a headless surface: %s", result_string(result))
		}
		return surface, nil
	}

	// `vulkan_gpu_last_serial`.
	testing_vulkan_gpu_last_serial :: proc(self: ^Vulkan_Gpu) -> u64 {
		return vulkan_gpu_last_serial(self)
	}

	// The properties of `device`'s GPU, and its driver, if it says which.
	testing_device_driver :: proc(
		device: ^Device,
	) -> (
		properties: vk.PhysicalDeviceProperties,
		driver: Maybe(vk.DriverId),
	) {
		shared := device.shared
		properties = shared.properties
		return properties, driver_id(&shared.instance, device_raw(device).physical_device, &properties, nil)
	}

	// The disk cache's pipelines for the GPU of `properties`. In temp memory.
	testing_stored_pipelines :: proc(properties: ^vk.PhysicalDeviceProperties) -> (data: string, ok: bool) {
		key := pipeline_cache_key(properties)
		disk := mln_gfx.disk_cache_open("vulkan", context.temp_allocator) or_return
		name := pipeline_cache_entry_name(key)
		bytes := mln_gfx.disk_cache_load(&disk, name, key[:], context.temp_allocator) or_return
		return string(bytes), true
	}
}
