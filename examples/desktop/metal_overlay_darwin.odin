package mln_examples_desktop

// The controls' overlay on Metal: their meshes drawn over the map's frame,
// in its command buffer, blending premultiplied colors in gamma space.

import "base:runtime"
import "core:fmt"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import mln_mtl "mln:backends/metal"
import "mln:support"
import MTL "vendor:darwin/Metal"

@(private = "file")
SHADER ::
	`
#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float2 pos [[attribute(0)]];
    float2 uv [[attribute(1)]];
    float4 color [[attribute(2)]];
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
};

// ` +
	"`screen_size`" +
	` is in points, as the vertices are.
vertex VertexOut vertexMain(VertexIn in [[stage_in]], constant float2& screen_size [[buffer(1)]]) {
    VertexOut out;
    out.position = float4(2.0 * in.pos.x / screen_size.x - 1.0, 1.0 - 2.0 * in.pos.y / screen_size.y, 0.0, 1.0);
    out.uv = in.uv;
    out.color = in.color;
    return out;
}

fragment float4 fragmentMain(VertexOut in [[stage_in]],
                             texture2d<float> tex [[texture(0)]],
                             sampler tex_sampler [[sampler(0)]]) {
    return in.color * tex.sample(tex_sampler, in.uv);
}
`

// The vertex buffer's slot; the screen size takes the next.
@(private = "file")
VERTEX_BUFFER :: 0
@(private = "file")
SCREEN_SIZE_BUFFER :: 1

@(private = "file")
Texture :: ^MTL.Texture
@(private = "file")
Sampler :: ^MTL.SamplerState

// Free it with `painter_destroy`.
@(private = "file")
Painter :: struct {
	pipeline: ^MTL.RenderPipelineState, // Strong (+1).
	textures: map[Texture_Id]Painter_Texture, // Owned, as each value is.
}

// A texture of the interface, and how it is sampled.
@(private = "file")
Painter_Texture :: struct {
	texture: Texture, // Strong (+1).
	sampler: Sampler, // Strong (+1).
}

@(private = "file")
painter_texture_destroy :: proc(self: ^Painter_Texture) {
	if self.texture != nil {
		self.texture->release()
	}
	if self.sampler != nil {
		self.sampler->release()
	}
	self^ = {}
}

// Releases the texture `id`, if the painter has it.
@(private = "file")
painter_remove_texture :: proc(self: ^Painter, id: Texture_Id) {
	_, removed := delete_key(&self.textures, id)
	painter_texture_destroy(&removed)
}

@(private = "file")
painter_destroy :: proc(self: ^Painter) {
	if self.pipeline != nil {
		self.pipeline->release()
	}
	for _, &texture in self.textures {
		painter_texture_destroy(&texture)
	}
	delete(self.textures)
	self^ = {}
}

// What the overlay keeps between frames.
@(private = "file")
Metal_Overlay_Env :: struct {
	painter:   Maybe(Painter), // Owned.
	failed:    bool,
	paint:     Shared_Paint, // Strong.
	allocator: runtime.Allocator, // the painter's
}

// The overlay that paints the controls on Metal, made with the first frame.
//
// Takes ownership of `paint` (one strong reference). Returns memory from
// `allocator`, which the painter's comes from too; free it with
// `support.closure_destroy`, unless a target took it.
@(private, require_results)
metal_overlay :: proc(paint: Shared_Paint, allocator := context.allocator) -> mln_mtl.Overlay {
	return support.closure_create(
		Metal_Overlay_Env{paint = paint, allocator = allocator},
		metal_overlay_call,
		metal_overlay_env_destroy,
		allocator,
	)
}

// The overlay's call: applies the texture updates, then paints. `env` is a
// `Metal_Overlay_Env`.
@(private = "file")
metal_overlay_call :: proc(env: rawptr, target: ^mln_mtl.Overlay_Target) {
	support.autorelease_scope()
	self := (^Metal_Overlay_Env)(env)
	Make :: struct {
		device:    ^MTL.Device,
		format:    MTL.PixelFormat,
		allocator: runtime.Allocator,
	}
	captures := Make{target.device, target.texture->pixelFormat(), self.allocator}
	painter := init_painter(
		&self.painter,
		&self.failed,
		proc(captures: ^Make) -> (painter: Painter, err: Maybe(string)) {
			return painter_make(captures.device, captures.format, captures.allocator)
		},
		&captures,
	)
	if painter == nil {
		return
	}
	paint := self.paint
	textures := paint.textures
	paint.textures = textures_delta_default(paint.contents_allocator)
	defer textures_delta_destroy(&textures)
	for &entry in textures.set {
		painter_update_texture(painter, target.device, entry.id, &entry.delta)
	}
	painter_paint(painter, target, paint.primitives[:], paint.pixels_per_point)
	for id in textures.free {
		painter_remove_texture(painter, id)
	}
}

@(private = "file")
metal_overlay_env_destroy :: proc(self: ^Metal_Overlay_Env) {
	if painter, ok := &self.painter.?; ok {
		painter_destroy(painter)
	}
	support.arc_release(self.paint)
	self^ = {}
}

// Returns memory from `allocator`; free it with `painter_destroy`. The error
// lives in temp memory.
@(private = "file")
painter_make :: proc(
	device: ^MTL.Device,
	format: MTL.PixelFormat,
	allocator := context.allocator,
) -> (
	painter: Painter,
	err: Maybe(string),
) {
	source := NS.to_ns_string(SHADER)
	defer source->release()
	library, library_err := device->newLibraryWithSource(source, nil)
	// The library, not the error, says whether it compiled: Metal may also
	// report warnings through the error.
	if library == nil {
		return {},
			"" if library_err == nil else strings.clone(library_err->localizedDescription()->odinString(), context.temp_allocator)
	}
	defer library->release()
	function :: proc(library: ^MTL.Library, name: string) -> (function: ^MTL.Function, err: Maybe(string)) {
		function_name := NS.to_ns_string(name)
		defer function_name->release()
		function = library->newFunctionWithName(function_name)
		if function == nil {
			return nil, fmt.tprintf("no function %s", name)
		}
		return function, nil
	}
	descriptor := MTL.RenderPipelineDescriptor.alloc()->init()
	defer descriptor->release()
	label := NS.to_ns_string("controls")
	defer label->release()
	descriptor->setLabel(label)
	vertex_function := function(library, "vertexMain") or_return
	defer vertex_function->release()
	fragment_function := function(library, "fragmentMain") or_return
	defer fragment_function->release()
	descriptor->setVertexFunction(vertex_function)
	descriptor->setFragmentFunction(fragment_function)

	vertex_descriptor := MTL.VertexDescriptor.alloc()->init()
	defer vertex_descriptor->release()
	// The attribute and buffer indexes are below Metal's 31.
	Attribute :: struct {
		format: MTL.VertexFormat,
		offset: NS.UInteger,
	}
	attributes := [?]Attribute{{.Float2, 0}, {.Float2, 8}, {.UChar4Normalized, 16}}
	for entry, index in attributes {
		attribute := vertex_descriptor->attributes()->objectAtIndexedSubscript(NS.UInteger(index))
		attribute->setFormat(entry.format)
		attribute->setOffset(entry.offset)
		attribute->setBufferIndex(VERTEX_BUFFER)
	}
	layout := vertex_descriptor->layouts()->objectAtIndexedSubscript(VERTEX_BUFFER)
	layout->setStride(MESH_VERTEX_STRIDE)
	layout->setStepFunction(.PerVertex)
	layout->setStepRate(1)
	descriptor->setVertexDescriptor(vertex_descriptor)

	// Index 0 is in the attachment array's bounds.
	color := descriptor->colorAttachments()->objectAtIndexedSubscript(0)
	color->setPixelFormat(format)
	color->setBlendingEnabled(true)
	color->setRgbBlendOperation(.Add)
	color->setSourceRGBBlendFactor(.One)
	color->setDestinationRGBBlendFactor(.OneMinusSourceAlpha)
	color->setAlphaBlendOperation(.Add)
	color->setSourceAlphaBlendFactor(.OneMinusDestinationAlpha)
	color->setDestinationAlphaBlendFactor(.One)

	pipeline, pipeline_err := device->newRenderPipelineStateWithDescriptor(descriptor)
	if pipeline == nil {
		return {},
			"" if pipeline_err == nil else strings.clone(pipeline_err->localizedDescription()->odinString(), context.temp_allocator)
	}
	return Painter{pipeline = pipeline, textures = make(map[Texture_Id]Painter_Texture, allocator)}, nil
}

// Applies one of the controls' texture updates: a whole new texture, or a
// region of an existing one.
@(private = "file")
painter_update_texture :: proc(self: ^Painter, device: ^MTL.Device, id: Texture_Id, delta: ^Image_Delta) {
	size, pixels, ok := mesh_texture_pixels(delta, context.temp_allocator)
	if !ok {
		return
	}
	width, height := NS.UInteger(size[0]), NS.UInteger(size[1])
	origin: MTL.Origin
	if pos, partial := delta.pos.?; partial {
		origin = {NS.UInteger(pos[0]), NS.UInteger(pos[1]), 0}
	} else {
		// The size is non-zero and the format a valid 2D one.
		descriptor := MTL.TextureDescriptor.alloc()->init()
		defer descriptor->release()
		descriptor->setPixelFormat(.RGBA8Unorm)
		descriptor->setWidth(width)
		descriptor->setHeight(height)
		descriptor->setUsage({.ShaderRead})
		// The CPU writes it (`replaceRegion`): on Apple GPUs, writing
		// GPU-optimized contents compresses them on the CPU, through one
		// queue that every thread's renderer waits for.
		descriptor->setAllowGPUOptimizedContents(false)
		made := Painter_Texture{device->newTextureWithDescriptor(descriptor), new_sampler(device, delta.options)}
		if made.texture == nil || made.sampler == nil {
			painter_texture_destroy(&made)
			return
		}
		painter_remove_texture(self, id)
		self.textures[id] = made
	}
	entry, known := self.textures[id]
	if !known {
		return
	}
	region := MTL.Region{origin, {width, height, 1}}
	// `pixels` holds the region's rows, which Metal copies, and the region is
	// inside the texture the update was made for.
	entry.texture->replaceRegion(region, 0, raw_data(pixels), width * 4)
}

// Encodes the controls' meshes over the target, clipped to their rectangles.
@(private = "file")
painter_paint :: proc(
	self: ^Painter,
	target: ^mln_mtl.Overlay_Target,
	primitives: []Clipped_Shape,
	pixels_per_point: f32,
) {
	frame, ok := mesh_prepare_frame(
		primitives,
		{target.size.width, target.size.height},
		pixels_per_point,
		Texture_Id(0) in self.textures,
		context.temp_allocator,
	)
	if !ok {
		return
	}
	vertex_buffer := new_buffer(target.device, frame.vertices[:])
	defer if vertex_buffer != nil {
		vertex_buffer->release()
	}
	index_buffer := new_buffer(target.device, frame.indices[:])
	defer if index_buffer != nil {
		index_buffer->release()
	}
	if vertex_buffer == nil || index_buffer == nil {
		return
	}

	descriptor := MTL.RenderPassDescriptor.alloc()->init()
	defer descriptor->release()
	// Index 0 is in the attachment array's bounds.
	color := descriptor->colorAttachments()->objectAtIndexedSubscript(0)
	color->setTexture(target.texture)
	color->setLoadAction(.Load)
	color->setStoreAction(.Store)
	encoder := target.command_buffer->renderCommandEncoderWithDescriptor(descriptor)
	if encoder == nil {
		return
	}
	group := NS.to_ns_string("controls")
	defer group->release()
	encoder->pushDebugGroup(group)
	encoder->setRenderPipelineState(self.pipeline)

	// Metal copies the size; the slots are below Metal's 31.
	encoder->setVertexBytes(rawptr(&frame.screen_size), size_of(frame.screen_size), SCREEN_SIZE_BUFFER)
	encoder->setVertexBuffer(vertex_buffer, 0, VERTEX_BUFFER)

	for draw in frame.draws {
		entry := self.textures[draw.texture_id] or_continue
		x0, y0, x1, y1 := draw.clip[0], draw.clip[1], draw.clip[2], draw.clip[3]
		encoder->setScissorRect(
			{x = NS.UInteger(x0), y = NS.UInteger(y0), width = NS.UInteger(x1 - x0), height = NS.UInteger(y1 - y0)},
		)
		// The texture, sampler and buffers live until the command buffer,
		// which retains them, completes; the offsets and the index count are
		// inside the buffers.
		encoder->setFragmentTexture(entry.texture, 0)
		encoder->setFragmentSamplerState(entry.sampler, 0)
		encoder->setVertexBufferOffset(NS.UInteger(draw.first_vertex) * MESH_VERTEX_STRIDE, VERTEX_BUFFER)
		encoder->drawIndexedPrimitives(
			.Triangle,
			NS.UInteger(draw.index_count),
			.UInt32,
			index_buffer,
			NS.UInteger(draw.first_index) * size_of(u32),
		)
	}
	encoder->popDebugGroup()
	encoder->endEncoding()
}

// A shared buffer (+1) with a copy of `data`, which is not empty; nil if Metal
// makes none.
@(private = "file", require_results)
new_buffer :: proc(device: ^MTL.Device, data: []u8) -> ^MTL.Buffer {
	return device->newBufferWithBytes(raw_data(data), NS.UInteger(len(data)), {})
}

// A sampler (+1); nil if Metal makes none.
@(private = "file", require_results)
new_sampler :: proc(device: ^MTL.Device, options: Texture_Options) -> Sampler {
	filter :: proc(filter: Texture_Filter) -> MTL.SamplerMinMagFilter {
		switch filter {
		case .Nearest:
			return .Nearest
		case .Linear:
			return .Linear
		}
		return .Nearest
	}
	address_mode :: proc(wrap: Texture_Wrap_Mode) -> MTL.SamplerAddressMode {
		switch wrap {
		case .Clamp_To_Edge:
			return .ClampToEdge
		case .Repeat:
			return .Repeat
		case .Mirrored_Repeat:
			return .MirrorRepeat
		}
		return .ClampToEdge
	}
	wrap := address_mode(options.wrap_mode)
	descriptor := MTL.SamplerDescriptor.alloc()->init()
	defer descriptor->release()
	descriptor->setMagFilter(filter(options.magnification))
	descriptor->setMinFilter(filter(options.minification))
	descriptor->setSAddressMode(wrap)
	descriptor->setTAddressMode(wrap)
	return device->newSamplerStateWithDescriptor(descriptor)
}
