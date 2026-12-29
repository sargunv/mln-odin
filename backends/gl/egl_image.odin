#+build !js
package mln_backends_gl

// A display's `EGLImage`s (`EGL_KHR_image_base`): memory that another API or process shares,
// such as a dmabuf, which GL samples or renders into as a texture (`GL_OES_EGL_image`).

@(private)
Egl_Image :: distinct rawptr

@(private = "file")
Egl_Image_Functions :: struct {
	CreateImageKHR:  proc "c" (
		display: Egl_Display,
		handle: Egl_Handle,
		target: u32,
		buffer: rawptr,
		attributes: [^]i32,
	) -> Egl_Image,
	DestroyImageKHR: proc "c" (display: Egl_Display, image: Egl_Image) -> b32,
}

// The functions that make a display's images, and textures of them. They may be called from
// any thread, `image_target_texture` with a context of the display current.
@(private)
Egl_Images :: struct {
	egl:                  ^Egl, // Borrowed: valid for the life of the process.
	display:              Egl_Display,
	using functions:      Egl_Image_Functions,
	image_target_texture: proc "c" (target: u32, image: Egl_Image),
	// `eglQueryDmaBufModifiersEXT` with `EGL_EXT_image_dma_buf_import_modifiers`; nil where
	// the display takes only layouts that the driver knows.
	query_modifiers:      proc "c" (
		display: Egl_Display,
		format: i32,
		size: i32,
		modifiers: [^]u64,
		external_only: [^]b32,
		count: ^i32,
	) -> b32,
}

// `EGL_EXT_image_dma_buf_import` and its `_modifiers`.
@(private)
EGL_IMAGE_PRESERVED :: 0x30D2
@(private)
EGL_LINUX_DMA_BUF :: 0x3270
@(private)
EGL_LINUX_DRM_FOURCC :: 0x3271
@(private)
EGL_DMA_BUF_PLANE0_FD :: 0x3272
@(private)
EGL_DMA_BUF_PLANE0_OFFSET :: 0x3273
@(private)
EGL_DMA_BUF_PLANE0_PITCH :: 0x3274
@(private)
EGL_DMA_BUF_PLANE0_MODIFIER_LO :: 0x3443
@(private)
EGL_DMA_BUF_PLANE0_MODIFIER_HI :: 0x3444

// The images of `display`, or false where it makes none.
@(private)
@(require_results)
egl_images_load :: proc(egl: ^Egl, display: Egl_Display) -> (images: Egl_Images, ok: bool) {
	extensions := egl_string(egl, display, EGL_EXTENSIONS)
	if !has_name(extensions, "EGL_KHR_image_base") {
		return {}, false
	}
	images.egl, images.display = egl, display
	find :: proc(egl: rawptr, name: cstring) -> rawptr {
		return (^Egl)(egl).GetProcAddress(name)
	}
	missing := functions_fill(&images.functions, type_info_of(Egl_Image_Functions), "egl", egl, find)
	images.image_target_texture = auto_cast egl.GetProcAddress("glEGLImageTargetTexture2DOES")
	if missing != "" || images.image_target_texture == nil {
		return {}, false
	}
	if has_name(extensions, "EGL_EXT_image_dma_buf_import_modifiers") {
		images.query_modifiers = auto_cast egl.GetProcAddress("eglQueryDmaBufModifiersEXT")
	}
	return images, true
}

// An image of `buffer`, of the kind `target`, without a context; nil when EGL makes none.
// `attributes` ends with `EGL_NONE`. The caller destroys the image with `egl_images_destroy`:
// the textures over it keep its memory until they are deleted (`EGL_KHR_image_base`, section
// 2.5.2).
@(private)
@(require_results)
egl_images_create :: proc(self: ^Egl_Images, target: u32, buffer: rawptr, attributes: []i32) -> Egl_Image {
	return self.CreateImageKHR(self.display, nil, target, buffer, raw_data(attributes))
}

@(private)
egl_images_destroy :: proc(self: ^Egl_Images, image: Egl_Image) {
	self.DestroyImageKHR(self.display, image)
}

// The modifiers of dmabufs of `fourcc` that the display imports as `GL_TEXTURE_2D` textures,
// rather than only as external ones, in temp memory. None where it takes only layouts that
// the driver knows.
@(private)
@(require_results)
egl_images_modifiers :: proc(self: ^Egl_Images, fourcc: u32) -> []u64 {
	count, written: i32
	if self.query_modifiers == nil ||
	   !self.query_modifiers(self.display, i32(fourcc), 0, nil, nil, &count) ||
	   count <= 0 {
		return nil
	}
	modifiers := make([]u64, int(count), context.temp_allocator)
	external_only := make([]b32, int(count), context.temp_allocator)
	if !self.query_modifiers(
		self.display,
		i32(fourcc),
		count,
		raw_data(modifiers),
		raw_data(external_only),
		&written,
	) {
		return nil
	}
	kept := 0
	for i in 0 ..< clamp(int(written), 0, len(modifiers)) {
		if !external_only[i] {
			modifiers[kept] = modifiers[i]
			kept += 1
		}
	}
	return modifiers[:kept]
}
