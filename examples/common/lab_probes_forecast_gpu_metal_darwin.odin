package mln_examples_common

// The Metal compute pipeline and dispatch of the forecast's icon sheet.

import "core:fmt"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import mln_mtl "mln:backends/metal"
import mln_gfx "mln:gfx"
import "mln:support"
import MTL "vendor:darwin/Metal"

// naga's translation of the sheet's WGSL shader; the file's head has the source.
@(private = "file")
SHADER :: #load("forecast_sheet.metal", string)

@(private = "file")
Slot :: struct {
	texture: ^MTL.Texture, // Strong (+1).
	frame:   mln_gfx.Weak_Gpu_Image, // Weak.
}

@(private = "file")
slot_destroy :: proc(self: ^Slot) {
	self.texture->release()
	support.weak_release(&self.frame)
	self^ = {}
}

// Free it with `metal_painter_destroy`. Crosses threads: Metal queues,
// pipeline states, events, and textures are thread-safe Objective-C objects,
// and only its owner changes the painter.
@(private)
Metal_Painter :: struct {
	device:       mln_mtl.Device, // Owned.
	queue:        ^MTL.CommandQueue, // Strong (+1).
	pipeline:     ^MTL.ComputePipelineState, // Strong (+1).
	event:        ^MTL.Event, // Strong (+1).
	signal_value: u64,
	slots:        [dynamic]Slot, // Owned, as each slot is.
}

@(private)
metal_painter_destroy :: proc(self: ^Metal_Painter) {
	mln_mtl.device_destroy(&self.device)
	self.queue->release()
	self.pipeline->release()
	self.event->release()
	support.destroy_list(&self.slots, slot_destroy)
	self^ = {}
}

// The code, description and domain of `error` for a log event, in temp memory.
// Its `userInfo` is left out, as it prints with addresses.
@(private)
metal_error_text :: proc(error: ^NS.Error) -> string {
	if error == nil {
		return ""
	}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "NSError {{ code: %d, localizedDescription: ", error->code())
	support.write_rust_debug_str(&b, error->localizedDescription()->odinString())
	strings.write_string(&b, ", domain: ")
	support.write_rust_debug_str(&b, (^NS.String)(error->domain())->odinString())
	strings.write_string(&b, ", .. }")
	return strings.to_string(b)
}

// A painter on `device`, which it takes a handle of; `ok` is false when Metal
// refuses to make its objects. Returns memory from `allocator`, which must be
// thread-safe, as the renderer lets go of the painter's images on its own
// thread; free it with `metal_painter_destroy`.
@(private, require_results)
metal_painter_make :: proc(
	device: ^mln_mtl.Device,
	allocator := context.allocator,
) -> (
	painter: Metal_Painter,
	ok: bool,
) {
	support.autorelease_scope()
	raw := device.device
	queue := raw->newCommandQueue()
	if queue == nil {
		return {}, false
	}
	defer if !ok {
		queue->release()
	}
	event := raw->newEvent()
	if event == nil {
		return {}, false
	}
	defer if !ok {
		event->release()
	}
	source := NS.to_ns_string(SHADER)
	defer source->release()
	// The library, not the error, says whether it compiled: Metal may also
	// report warnings through the error.
	library, library_error := raw->newLibraryWithSource(source, nil)
	if library == nil {
		support.log_event(
			.Warn,
			"mln_example::lab",
			"Cannot compile Metal forecast shader",
			{"error", metal_error_text(library_error)},
		)
		return {}, false
	}
	defer library->release()
	name := NS.to_ns_string("cs_main")
	defer name->release()
	cs := library->newFunctionWithName(name)
	if cs == nil {
		return {}, false
	}
	defer cs->release()
	pipeline, pipeline_error := raw->newComputePipelineStateWithFunction(cs)
	if pipeline == nil {
		support.log_event(
			.Warn,
			"mln_example::lab",
			"Cannot build Metal forecast pipeline",
			{"error", metal_error_text(pipeline_error)},
		)
		return {}, false
	}
	return Metal_Painter {
			device = mln_mtl.device_clone(device),
			queue = queue,
			pipeline = pipeline,
			event = event,
			slots = make([dynamic]Slot, allocator),
		},
		true
}

@(private, require_results)
metal_painter_matches :: proc(self: ^Metal_Painter, device: ^mln_mtl.Device) -> bool {
	return self.device.device == device.device
}

// The sheet drawn for `seconds` into a texture that no frame uses any more: a
// new strong reference, from the painter's allocator, freed with
// `mln_gfx.gpu_image_destroy`.
@(private, require_results)
metal_painter_render :: proc(self: ^Metal_Painter, seconds: f32) -> (image: ^mln_gfx.Gpu_Image, ok: bool) {
	support.autorelease_scope()
	idx := -1
	for &slot, i in self.slots {
		if !mln_gfx.weak_gpu_image_is_live(&slot.frame) {
			idx = i
			break
		}
	}
	if idx < 0 {
		allocated, err := mln_mtl.metal_image_allocate(self.device.device, {SHEET_WIDTH, SHEET_HEIGHT})
		if err != nil {
			return {}, false
		}
		defer mln_mtl.metal_image_destroy(&allocated)
		texture := (^MTL.Texture)(allocated.texture->retain())
		append(&self.slots, Slot{texture = texture})
		idx = len(self.slots) - 1
	}
	slot := &self.slots[idx]

	cmd := self.queue->commandBuffer()
	if cmd == nil {
		return {}, false
	}
	enc := cmd->computeCommandEncoder()
	if enc == nil {
		return {}, false
	}
	enc->setComputePipelineState(self.pipeline)
	params := [4]f32{seconds, 0.0, 0.0, 0.0}
	enc->setBytes(&params, size_of(params), 0)
	enc->setTexture(slot.texture, 0)
	groups := MTL.Size {
		width  = NS.UInteger(SHEET_WIDTH / 8),
		height = NS.UInteger(SHEET_HEIGHT / 8),
		depth  = 1,
	}
	threads := MTL.Size {
		width  = 8,
		height = 8,
		depth  = 1,
	}
	enc->dispatchThreadgroups(groups, threads)
	enc->endEncoding()

	self.signal_value += 1
	cmd->encodeSignalEvent(self.event, self.signal_value)
	cmd->commit()

	metal_image, err := mln_mtl.metal_image_make(slot.texture)
	if err != nil {
		return {}, false
	}
	mln_mtl.metal_image_wait_for(&metal_image, self.event, self.signal_value)
	image = mln_gfx.gpu_image_create(metal_image, mln_mtl.metal_image_destroy, self.slots.allocator)
	support.weak_release(&slot.frame)
	slot.frame = support.arc_downgrade(image)
	return image, true
}
