package mln_gfx

import "mln:support"

// Frames drawn into textures of the library's and read back, which headless
// rendering and render tests draw into.

// The format of an offscreen frame's color, which
// `offscreen_target_read_image` reads as it is.
@(private = "file")
COLOR :: Texture_Format.Rgba8_Unorm
@(private = "file")
DEPTH_STENCIL :: Texture_Format.Depth24_Plus_Stencil8

// Frames drawn into a color texture and a depth and stencil one of a
// backend's `Gpu`, which `offscreen_target_read_image` reads back.
//
// It implements `Frame_Target` through `frame_target`, and is held by value.
Offscreen_Target :: struct {
	frame_target: Frame_Target,
	size:         Size,
	// The textures, made with the first frame of a size.
	image:        Maybe(Image),
}

// A frame's color and depth-stencil textures, of `size`.
@(private = "file")
Image :: struct {
	size:          Size,
	color:         Texture_Id,
	depth_stencil: Texture_Id,
}

// A target of `size` physical pixels, whose frames are textures of the
// `Gpu` its calls take.
@(require_results)
offscreen_target_make :: proc(size: Size) -> Offscreen_Target {
	return Offscreen_Target{frame_target = {vtable = &offscreen_target_vtable}, size = size}
}

// The last frame's pixels.
//
// Fails with `Error_Kind.Invalid_State` before the first frame of the size,
// and with `Error_Kind.Failed` where the backend reads nothing back.
//
// Returns memory from `allocator`; free with `frame_pixels_destroy`.
offscreen_target_read_image :: proc(
	target: ^Offscreen_Target,
	gpu: ^Gpu,
	allocator := context.allocator,
) -> (
	pixels: Frame_Pixels,
	err: Error,
) {
	image, ok := target.image.?
	if !ok {
		return {}, error_invalid_state("the target has no frame since it was made or resized")
	}
	data, read_err := read_texels(gpu, image.color, texture_region_whole(image.size), allocator)
	if read_err != nil {
		return {}, gpu_failure("reading the frame back failed: ", read_err)
	}
	return Frame_Pixels{size = image.size, data = data}, nil
}

@(private = "file")
offscreen_target_make_image :: proc(gpu: ^Gpu, size: Size) -> (image: Image, err: Gpu_Error) {
	texture :: proc(
		gpu: ^Gpu,
		size: Size,
		label: string,
		format: Texture_Format,
		copy_src: bool,
	) -> (
		id: Texture_Id,
		err: Gpu_Error,
	) {
		desc := Texture_Desc {
			label = label,
			size = size,
			format = format,
			usage = {render_target = true, copy_src = copy_src},
			sample_count = 1,
		}
		return gpu_create_texture(gpu, &desc)
	}
	color := texture(gpu, size, "offscreen color", COLOR, true) or_return
	depth_stencil, depth_err := texture(gpu, size, "offscreen depth and stencil", DEPTH_STENCIL, false)
	if depth_err != nil {
		destroy_unused(gpu, {color})
		return {}, depth_err
	}
	return Image{size = size, color = color, depth_stencil = depth_stencil}, nil
}

@(private = "file", rodata)
offscreen_target_vtable := Frame_Target_VTable {
	begin_frame = offscreen_target_begin_frame,
	end_frame   = offscreen_target_end_frame,
	resize      = offscreen_target_resize,
	tear_down   = offscreen_target_tear_down,
}

// Destroys the textures of the last frame where `size` is new.
@(private = "file")
offscreen_target_resize :: proc(target: ^Frame_Target, gpu: ^Gpu, size: Size) {
	self := container_of(target, Offscreen_Target, "frame_target")
	previous := self.size
	self.size = size
	if previous != size {
		offscreen_target_tear_down(target, gpu)
	}
}

@(private = "file")
offscreen_target_begin_frame :: proc(target: ^Frame_Target, gpu: ^Gpu) -> (image: Frame_Image, ok: bool) {
	self := container_of(target, Offscreen_Target, "frame_target")
	size := self.size
	if size_is_empty(size) {
		return {}, false
	}
	textures, has_textures := self.image.?
	if !has_textures {
		made, err := offscreen_target_make_image(gpu, size)
		if err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Making an offscreen frame's textures failed",
				{"error", gpu_error_text(err)},
			)
			return {}, false
		}
		self.image = made
		textures = made
	}
	image = {
		size = size,
		color = textures.color,
		depth_stencil = textures.depth_stencil,
		depth_attachable_to_any_color = true,
		targets = Target_Formats{color = COLOR, depth_stencil = DEPTH_STENCIL, sample_count = 1},
	}
	return image, true
}

// Submits the frame's work; the image is read back when it is read.
@(private = "file")
offscreen_target_end_frame :: proc(target: ^Frame_Target, gpu: ^Gpu) -> (handoff: Handoff, err: Error) {
	self := container_of(target, Offscreen_Target, "frame_target")
	if self.image == nil {
		return Handoff_Dropped{}, nil
	}
	if flush_err := gpu_flush(gpu, .No); flush_err != nil {
		return {}, gpu_failure("Submitting an offscreen frame failed: ", flush_err)
	}
	return Handoff_Read_Back{}, nil
}

// Destroys the textures of the last frame, which the `Gpu` keeps until
// the work that uses them finishes.
@(private = "file")
offscreen_target_tear_down :: proc(target: ^Frame_Target, gpu: ^Gpu) {
	self := container_of(target, Offscreen_Target, "frame_target")
	if image, ok := self.image.?; ok {
		self.image = nil
		destroy_unused(gpu, {image.color, image.depth_stencil})
	}
}
