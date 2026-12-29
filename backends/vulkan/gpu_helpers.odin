package mln_backends_vulkan

import "core:fmt"
import "core:strings"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"
import vk "vendor:vulkan"

// Vulkan format, aspect, layout and barrier helpers.

// `VK_QUEUE_FAMILY_FOREIGN_EXT`, which vendor:vulkan defines with another value.
@(private)
QUEUE_FAMILY_FOREIGN :: ~u32(2)

// The error of `what`, which returned `result`; nil where it succeeded. Its text
// lives in temp memory.
@(private)
@(require_results)
vk_error :: proc(what: string, result: vk.Result) -> mln_gfx.Gpu_Error {
	#partial switch result {
	case .SUCCESS:
		return nil
	case .ERROR_OUT_OF_HOST_MEMORY, .ERROR_OUT_OF_DEVICE_MEMORY:
		return mln_gfx.Gpu_Error_Out_Of_Memory(fmt.tprintf("%s: %s", what, result_string(result)))
	}
	return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s", what, result_string(result)))
}

// What `err` says. In temp memory.
@(private)
@(require_results)
gpu_error_text :: proc(err: mln_gfx.Gpu_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&b, err)
	return strings.to_string(b)
}

@(private)
@(require_results)
format_aspect :: proc(format: mln_gfx.Texture_Format) -> vk.ImageAspectFlags {
	if mln_gfx.texture_format_has_stencil(format) {
		return {.DEPTH, .STENCIL}
	} else if mln_gfx.texture_format_is_depth(format) {
		return {.DEPTH}
	}
	return {.COLOR}
}

// The layout a texture of `usage` stays in between commands.
@(private)
@(require_results)
resting_layout :: proc(format: mln_gfx.Texture_Format, usage: mln_gfx.Texture_Usage) -> vk.ImageLayout {
	if usage.sampled {
		return .SHADER_READ_ONLY_OPTIMAL
	} else if usage.render_target && mln_gfx.texture_format_is_depth(format) {
		return .DEPTH_STENCIL_ATTACHMENT_OPTIMAL
	} else if usage.render_target {
		return .COLOR_ATTACHMENT_OPTIMAL
	}
	return .TRANSFER_SRC_OPTIMAL
}

// Of `aspect`, `level_count` mip levels from `base_mip_level`.
@(private)
@(require_results)
mip_levels_range :: proc(aspect: vk.ImageAspectFlags, base_mip_level, level_count: u32) -> vk.ImageSubresourceRange {
	return {aspectMask = aspect, baseMipLevel = base_mip_level, levelCount = level_count, layerCount = 1}
}

// The single layer of `aspect` at `mip_level`.
@(private)
@(require_results)
mip_level_layers :: proc(aspect: vk.ImageAspectFlags, mip_level: u32) -> vk.ImageSubresourceLayers {
	return {aspectMask = aspect, mipLevel = mip_level, layerCount = 1}
}

@(private)
@(require_results)
clear_color :: proc(color: mln_gfx.Rgba) -> (value: vk.ClearValue) {
	value.color.float32 = {color.r, color.g, color.b, color.a}
	return value
}

// What the checks read of `texture`.
@(private)
@(require_results)
texture_info :: proc(texture: ^Texture) -> mln_gfx.Texture_Info {
	return {format = texture.format, size = texture.size, usage = texture.usage}
}

// A barrier that moves `texture` from one queue family to another, in its resting
// layout.
@(private)
@(require_results)
ownership_barrier :: proc(
	texture: ^Texture,
	from, to: u32,
	src_access, dst_access: vk.AccessFlags,
) -> vk.ImageMemoryBarrier {
	return {
		sType = .IMAGE_MEMORY_BARRIER,
		srcAccessMask = src_access,
		dstAccessMask = dst_access,
		oldLayout = texture.layout,
		newLayout = texture.layout,
		srcQueueFamilyIndex = from,
		dstQueueFamilyIndex = to,
		image = image_handle(&texture.image),
		subresourceRange = mip_levels_range(texture.aspect, 0, texture.mip_levels),
	}
}

// Records `barriers` into `command_buffer`, which is recording outside a render
// pass, with every image in the old layout of its barrier.
@(private)
image_barriers :: proc(
	device: ^Vulkan_Device,
	command_buffer: vk.CommandBuffer,
	src_stage, dst_stage: vk.PipelineStageFlags,
	barriers: []vk.ImageMemoryBarrier,
) {
	device.CmdPipelineBarrier(
		command_buffer,
		src_stage,
		dst_stage,
		{},
		0,
		nil,
		0,
		nil,
		u32(len(barriers)),
		raw_data(barriers),
	)
}

// Records a barrier between all memory accesses of the stages into
// `command_buffer`, which is recording outside a render pass.
@(private)
memory_barrier :: proc(
	device: ^Vulkan_Device,
	command_buffer: vk.CommandBuffer,
	src_stage, dst_stage: vk.PipelineStageFlags,
	src_access, dst_access: vk.AccessFlags,
) {
	barrier := vk.MemoryBarrier {
		sType         = .MEMORY_BARRIER,
		srcAccessMask = src_access,
		dstAccessMask = dst_access,
	}
	device.CmdPipelineBarrier(command_buffer, src_stage, dst_stage, {}, 1, &barrier, 0, nil, 0, nil)
}

// The system's text for `code`, in temp memory.
@(private, require_results)
os_error_text :: proc(code: platform.Errno) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_os_error(&b, i32(code))
	return strings.to_string(b)
}
