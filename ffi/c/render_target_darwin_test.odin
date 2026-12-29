#+test
#+private file
#+build darwin
package mln_ffi_c

// Tests of render_target.odin's CAMetalLayer target.

@(require) import "base:intrinsics" // feature: metal
@(require) import "base:runtime" // feature: metal
@(require) import "core:fmt" // feature: metal
@(require) import "core:sync" // feature: metal
@(require) import "core:testing" // feature: metal
@(require) import MTL "vendor:darwin/Metal" // feature: metal
@(require) import CA "vendor:darwin/QuartzCore" // feature: metal

@(require) import "mln:support" // feature: metal
@(require) import "mln:support/testkit" // feature: metal

when BACKEND_METAL {
	// Whether a drawable takes a handler of its presentation. The simulator's have no such
	// method.
	TELLS_OF_PRESENTS :: ODIN_PLATFORM_SUBTARGET != .iPhoneSimulator

	// A layer that keeps the drawable it last handed out, whose texture can be
	// read, and tells when one is presented.
	@(objc_class = "MLNOdinTestLayer", objc_superclass = CA.MetalLayer, objc_implement, objc_context_provider = layer_context)
	Recording_Layer :: struct {
		using _: CA.MetalLayer,
	}

	layer_context :: proc "c" (self: ^Recording_Layer) -> runtime.Context {
		return support.thread_context(support.process_allocator())
	}

	// What the test's layer did. Only one test uses it.
	recorded: struct {
		mutex:     sync.Mutex,
		drawable:  ^CA.MetalDrawable, // Strong (+1). guarded by mutex
		handed:    int, // guarded by mutex
		presented: sync.Sema,
	}

	@(objc_type = Recording_Layer, objc_name = "nextDrawable", objc_selector = "nextDrawable", objc_implement)
	Recording_Layer_nextDrawable :: proc(self: ^Recording_Layer) -> ^CA.MetalDrawable {
		self->setFramebufferOnly(false)
		drawable := intrinsics.objc_super(self)->nextDrawable()
		if drawable == nil {
			return nil
		}
		when TELLS_OF_PRESENTS {
			drawable->addPresentedHandler(
				MTL.DrawablePresentedHandler(intrinsics.objc_block(proc "c" (_: ^MTL.Drawable) {
							sync.sema_post(&recorded.presented)
						})),
			)
		}
		sync.guard(&recorded.mutex)
		if recorded.drawable != nil {
			recorded.drawable->release()
		}
		recorded.drawable = (^CA.MetalDrawable)(drawable->retain())
		recorded.handed += 1
		return drawable
	}

	// The BGRA bytes of `texture`, in temp memory.
	texture_pixels :: proc(texture: ^MTL.Texture, loc := #caller_location) -> [][4]u8 {
		width, height := texture->width(), texture->height()
		device := texture->device()
		buffer := device->newBufferWithLength(width * height * 4, {})
		defer buffer->release()
		queue := device->newCommandQueue()
		defer queue->release()
		commands := queue->commandBuffer()
		blit := commands->blitCommandEncoder()
		blit->copyFromTexture(
			texture,
			0,
			0,
			MTL.Origin{0, 0, 0},
			MTL.Size{width, height, 1},
			buffer,
			0,
			width * 4,
			width * height * 4,
		)
		blit->endEncoding()
		commands->commit()
		commands->waitUntilCompleted()
		fmt.assertf(commands->status() == .Completed, "the copy: %v", commands->status(), loc = loc)
		pixels := make([][4]u8, int(width * height), context.temp_allocator)
		copy(pixels, ([^][4]u8)(buffer->contents())[:len(pixels)])
		return pixels
	}

	// A map draws its frames into the drawables of a host's layer, and presents
	// them.
	@(test)
	port__render_target__a_map_presents_its_frames_to_a_layer :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_device()) do return
		support.autorelease_scope()
		context.allocator = support.process_allocator()
		layer := Recording_Layer.alloc()->init()
		defer layer->release()

		runtime_ := create()
		map_options_ := tests_options(2.0)
		map_ := create_map(runtime_, &map_options_)
		styled := waiter_make()
		style := style_text(
			`{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#ff8000"}}]}`,
		)
		status_ := _export_mln_map_set_style(map_, &style, &styled.descriptor, nil)
		fmt.assertf(status_ == .OK, "mln_map_set_style(): %v", status_)
		testing.expect_value(t, waiter_status(styled), mln_status.OK)
		target := sized(mln_render_target)
		target.kind = .METAL_LAYER
		target.data.metal_layer = {
			logical_size = {width = 16, height = 8},
			layer = layer,
		}
		options := tests_attach_options()
		attached := waiter_make()
		status_ = _export_mln_map_attach_target(map_, &target, NULL, &options, &attached.descriptor, nil)
		fmt.assertf(status_ == .OK, "mln_map_attach_target(): %v", status_)
		testing.expect_value(t, waiter_status(attached), mln_status.OK)

		for token in u64(1) ..= 2 {
			testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK)
			result := wait_for_result(map_)
			testing.expect_value(t, result.token, token)
			testing.expect_value(t, result.disposition, mln_render_result.RENDERED)
			when TELLS_OF_PRESENTS {
				sync.sema_wait(&recorded.presented)
			}
		}
		release_map(map_)
		release(runtime_)

		sync.guard(&recorded.mutex)
		testing.expect_value(t, recorded.handed, 2)
		texture := recorded.drawable->texture()
		testing.expect_value(t, texture->width(), 32)
		testing.expect_value(t, texture->height(), 16)
		expected := [4]u8{0, 128, 255, 255} when FEATURE_LAYER_BACKGROUND else [4]u8{0, 0, 0, 0}
		for pixel in texture_pixels(texture) {
			testing.expect_value(t, pixel, expected) or_break
		}
		recorded.drawable->release()
		recorded.drawable = nil
	}
}
