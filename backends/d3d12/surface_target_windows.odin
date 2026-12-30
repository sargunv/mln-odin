package mln_backends_d3d12

import win32 "core:sys/windows"
import mln_gfx "mln:gfx"
import "mln:support"
import raw_window_handle "mln:third_party/raw_window_handle"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// Frames presented through a DXGI flip-model swap chain: of a Win32 window, or for
// composition, whose swap chain a DirectComposition visual or a XAML `SwapChainPanel`
// shows.
//
// - Frames present with a sync interval of 0 and without tearing, so a frame that the
//   display hasn't shown yet gives way to the next, as Vulkan's mailbox mode does.
// - The swap chain's frame latency waitable object paces the frames: each frame waits on it
//   before it draws, so that no more than `LATENCY` frames wait to be shown. A frame that
//   has waited keeps its turn until it is presented (`waited`).
// - A resize resizes the swap chain's buffers before the next frame, once the GPU is done
//   with them: DXGI resizes buffers that nothing holds.
// - A window that is minimized or has an empty client area takes no frame
//   (`surface_target_begin_frame`), and presents nothing while it is occluded.

// The swap chain's buffers: one that the display shows, one that waits to be shown, and one
// to draw into.
@(private = "file")
BUFFERS :: 3
// The frames that may wait to be shown.
@(private = "file")
LATENCY :: 2
// How long a frame waits for its turn before the target skips it.
@(private = "file")
WAIT_MILLISECONDS :: 1000
// The format of the swap chain's buffers.
@(private = "file")
SURFACE_COLOR :: mln_gfx.Texture_Format.Bgra8_Unorm
@(private = "file")
SURFACE_DXGI_FORMAT :: dxgi.FORMAT.B8G8R8A8_UNORM
@(private = "file")
SURFACE_DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth24_Plus_Stencil8
@(private = "file")
SWAP_CHAIN_FLAGS :: dxgi.SWAP_CHAIN{.FRAME_LATENCY_WAITABLE_OBJECT}

// What a composition swap chain is shown by: an `IDCompositionVisual`, whose content the
// target sets to its swap chain, or a XAML `SwapChainPanel`'s `ISwapChainPanelNative`, of
// WinUI or UWP, whose swap chain the target sets. A `SwapChainPanel` takes its swap chain
// only on its UI thread, so make the target there.
//
// Copy it with `composition_clone`; free it with `composition_destroy`. Crosses threads:
// DirectComposition's objects may be called from any thread, and a panel's interface is
// only moved, and called on its UI thread (`surface_target_for_composition`).
Composition :: union {
	Composition_Visual,
	Composition_Swap_Chain_Panel,
}

// An `IDCompositionVisual`. Owned: one reference.
@(private)
Composition_Visual :: distinct ^Dcomp_Visual

// An `ISwapChainPanelNative`. Owned: one reference.
@(private)
Composition_Swap_Chain_Panel :: distinct ^Swap_Chain_Panel_Native

// `IDCompositionVisual`, as far as its `SetContent`.
@(private)
Dcomp_Visual :: struct #raw_union {
	#subtype unknown: win32.IUnknown,
	using vtable:     ^Dcomp_Visual_VTable,
}
@(private)
Dcomp_Visual_VTable :: struct {
	using unknown_vtable: win32.IUnknown_VTable,
	// `SetOffsetX` to `SetClip`, of which some have two overloads.
	_:                    [12]rawptr,
	SetContent:           proc "system" (this: ^Dcomp_Visual, content: ^win32.IUnknown) -> win32.HRESULT,
}

// `ISwapChainPanelNative`, the same in WinUI and UWP.
@(private)
Swap_Chain_Panel_Native :: struct #raw_union {
	#subtype unknown: win32.IUnknown,
	using vtable:     ^Swap_Chain_Panel_Native_VTable,
}
@(private)
Swap_Chain_Panel_Native_VTable :: struct {
	using unknown_vtable: win32.IUnknown_VTable,
	SetSwapChain:         proc "system" (
		this: ^Swap_Chain_Panel_Native,
		swap_chain: ^dxgi.ISwapChain,
	) -> win32.HRESULT,
}
@(private = "file")
swap_chain_panel_native_uuid := win32.GUID {
	0x63aad0b8,
	0x7c24,
	0x40ff,
	{0x85, 0xa8, 0x64, 0x0d, 0x94, 0x4c, 0xc3, 0x25},
}

// The host's `IDCompositionVisual`, which the composition takes a reference to: nil or a
// live `IDCompositionVisual*`. Free it with `composition_destroy`.
//
// Fails with `mln_gfx.Error_Kind.Invalid_Argument` for nil.
@(require_results)
composition_from_visual :: proc(visual: rawptr) -> (composition: Composition, err: mln_gfx.Error) {
	if visual == nil {
		return nil, mln_gfx.error_invalid_argument("a DirectComposition visual is a live IDCompositionVisual")
	}
	return Composition_Visual(com_clone((^Dcomp_Visual)(visual))), nil
}

// The host's `ISwapChainPanelNative`, which the composition takes a reference to: nil or a
// live COM object. Free it with `composition_destroy`.
//
// Fails with `mln_gfx.Error_Kind.Invalid_Argument` for an object that isn't one.
@(require_results)
composition_from_swap_chain_panel :: proc(panel: rawptr) -> (composition: Composition, err: mln_gfx.Error) {
	if panel == nil {
		return nil, mln_gfx.error_invalid_argument("a SwapChainPanel is a live ISwapChainPanelNative")
	}
	native := com_query((^win32.IUnknown)(panel), Swap_Chain_Panel_Native, &swap_chain_panel_native_uuid)
	if native == nil {
		return nil, mln_gfx.error_invalid_argument("the object is no ISwapChainPanelNative")
	}
	return Composition_Swap_Chain_Panel(native), nil
}

// Another reference to the same object. Free it with `composition_destroy`.
@(require_results)
composition_clone :: proc(self: Composition) -> Composition {
	switch object in self {
	case Composition_Visual:
		com_clone((^Dcomp_Visual)(object))
	case Composition_Swap_Chain_Panel:
		com_clone((^Swap_Chain_Panel_Native)(object))
	}
	return self
}

composition_destroy :: proc(self: ^Composition) {
	switch object in self {
	case Composition_Visual:
		visual := (^Dcomp_Visual)(object)
		com_release(&visual)
	case Composition_Swap_Chain_Panel:
		panel := (^Swap_Chain_Panel_Native)(object)
		com_release(&panel)
	}
	self^ = nil
}

// Whether it is a `SwapChainPanel`, which takes its swap chain only on its UI thread.
@(require_results)
composition_is_swap_chain_panel :: proc(self: Composition) -> bool {
	_, is_panel := self.(Composition_Swap_Chain_Panel)
	return is_panel
}

// Shows `swap_chain`, which the object takes a reference to.
@(private = "file")
composition_show :: proc(self: Composition, swap_chain: ^dxgi.ISwapChain1) -> win32.HRESULT {
	switch object in self {
	case Composition_Visual:
		visual := (^Dcomp_Visual)(object)
		return visual->SetContent(swap_chain)
	case Composition_Swap_Chain_Panel:
		panel := (^Swap_Chain_Panel_Native)(object)
		return panel->SetSwapChain(swap_chain)
	}
	// `E_POINTER`.
	return transmute(win32.HRESULT)u32(0x80004003)
}

// What an overlay draws with (`Overlay`). Its pointer is Borrowed: valid until the overlay
// returns.
Overlay_Target :: struct {
	// The backend's `Gpu`, for the overlay's buffers and textures. What the overlay writes
	// to them now is written before its draws run, and what it destroys goes once they are
	// done (`d3d12_gpu_destroy_later` for its own objects).
	gpu:    ^D3d12_Gpu,
	// The size of the frame's buffer, in pixels, and its format.
	size:   mln_gfx.Size,
	format: dxgi.FORMAT,
}

// Draws over each frame of a `Surface_Target` (`surface_target_set_overlay`). An
// implementation embeds it and finds itself with `container_of`.
Overlay :: struct {
	vtable: ^Overlay_VTable,
}

Overlay_VTable :: struct {
	// Writes what the frame's draws read, before they are recorded.
	prepare: proc(self: ^Overlay, target: ^Overlay_Target),
	// Records the overlay's draws into a render pass over the frame's buffer, which keeps
	// what the map drew and has no depth or stencil, as a custom layer draws
	// (`Custom_Layer_Pass`).
	draw:    proc(self: ^Overlay, pass: ^Custom_Layer_Pass, size: mln_gfx.Size),
	// Destroys what the overlay made on `gpu`, which no frame it records will use, and
	// frees it: it is replaced, or its target goes. `gpu` is nil where the backend's `Gpu`
	// goes too, which destroys what was made on it.
	destroy: proc(self: ^Overlay, gpu: ^D3d12_Gpu),
}

// The window or composition that a target presents to.
@(private = "file")
Presentee :: union {
	^mln_gfx.Window, // Strong.
	Composition, // Owned.
}

@(private = "file")
presentee_destroy :: proc(self: ^Presentee) {
	switch &object in self {
	case ^mln_gfx.Window:
		mln_gfx.window_release(object)
	case Composition:
		composition_destroy(&object)
	}
	self^ = nil
}

// A swap chain's buffers as textures of the backend's `Gpu`, and a depth and stencil
// texture of their size.
@(private = "file")
Buffers :: struct {
	size:          mln_gfx.Size,
	color:         [BUFFERS]mln_gfx.Texture_Id,
	depth_stencil: mln_gfx.Texture_Id,
}

@(private = "file")
buffers_destroy_textures :: proc(self: ^Buffers, gpu: ^mln_gfx.Gpu) {
	resources: [BUFFERS + 1]mln_gfx.Resource_Id
	for color, i in self.color {
		resources[i] = color
	}
	resources[BUFFERS] = self.depth_stencil
	mln_gfx.destroy_unused(gpu, resources[:])
}

// Frames presented through a flip-model swap chain.
//
// It implements `mln_gfx.Frame_Target` through `frame_target`, and is held by value. Make
// it with `surface_target_make` or `surface_target_for_composition`; free it with
// `surface_target_destroy`.
Surface_Target :: struct {
	frame_target: mln_gfx.Frame_Target,
	device:       Device, // Owned.
	swap_chain:   ^dxgi.ISwapChain3, // Owned: one reference.
	// The swap chain's frame latency waitable object. Owned.
	waitable:     win32.HANDLE,
	presentee:    Presentee, // Owned.
	// The size of the frames, which the buffers take before the next frame.
	size:         mln_gfx.Size,
	buffers:      Maybe(Buffers),
	// Whether a frame has waited for its turn and not yet been presented.
	waited:       bool,
	// The frame begun and not yet ended.
	frame:        Maybe(mln_gfx.Frame_Image),
	overlay:      ^Overlay, // Owned. Nil is allowed.
}

// A target on `backend` that presents to `window`, a Win32 window, through a swap chain of
// `size` pixels. Takes ownership of `window`, a strong reference.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` for a window that isn't a Win32 window, with
// `mln_gfx.Error_Kind.Invalid_State` for one that is minimized or has no client area, and
// with `mln_gfx.Error_Kind.Failed` when DXGI makes no swap chain for it.
//
// Free it with `surface_target_destroy`.
@(require_results)
surface_target_make :: proc(
	backend: ^Renderer_Backend,
	window: ^mln_gfx.Window,
	size: mln_gfx.Size,
) -> (
	target: Surface_Target,
	err: mln_gfx.Error,
) {
	defer if err != nil {
		mln_gfx.window_release(window)
	}
	borrowed, handle_err := window.vtable.window_handle((^raw_window_handle.Has_Window_Handle)(window))
	if handle_err != .None {
		return {}, mln_gfx.error_failedf("The window has no handle: %v", handle_err)
	}
	handle, is_win32 := borrowed.raw.(raw_window_handle.Win32_Window_Handle)
	if !is_win32 {
		return {}, mln_gfx.error_unsupported("D3D12 presents to Win32 windows only")
	}
	if !mln_gfx.has_area(window) {
		return {}, mln_gfx.error_invalid_state("The window is minimized or has no client area")
	}
	hwnd := win32.HWND(uintptr(handle.hwnd))
	device := renderer_backend_device(backend)
	factory := device_factory(device)
	desc := swap_chain_desc(size, .IGNORE)
	swap_chain: ^dxgi.ISwapChain1
	defer com_release(&swap_chain)
	native_error(
		"CreateSwapChainForHwnd",
		factory->CreateSwapChainForHwnd(device_queue(device), hwnd, &desc, nil, nil, &swap_chain),
	) or_return
	// Fullscreen is the window's host's to switch, not DXGI's.
	_ = factory->MakeWindowAssociation(hwnd, {.NO_ALT_ENTER})
	return surface_target_with_swap_chain(device, swap_chain, window, size)
}

// A target on `backend` that presents through a composition swap chain of `size` pixels,
// which `composition` shows. A DirectComposition visual shows it once the host commits its
// device. Make the target of a `SwapChainPanel` on the panel's UI thread. Takes ownership
// of `composition`.
//
// Fails with `mln_gfx.Error_Kind.Failed` when DXGI makes no swap chain, or `composition`
// takes none.
//
// Free it with `surface_target_destroy`.
@(require_results)
surface_target_for_composition :: proc(
	backend: ^Renderer_Backend,
	composition: Composition,
	size: mln_gfx.Size,
) -> (
	target: Surface_Target,
	err: mln_gfx.Error,
) {
	defer if err != nil {
		composition := composition
		composition_destroy(&composition)
	}
	device := renderer_backend_device(backend)
	// A composition swap chain has a size even before its host has one.
	desc := swap_chain_desc({max(size.width, 1), max(size.height, 1)}, .PREMULTIPLIED)
	swap_chain: ^dxgi.ISwapChain1
	defer com_release(&swap_chain)
	native_error(
		"CreateSwapChainForComposition",
		device_factory(device)->CreateSwapChainForComposition(device_queue(device), &desc, nil, &swap_chain),
	) or_return
	native_error("Showing the swap chain", composition_show(composition, swap_chain)) or_return
	return surface_target_with_swap_chain(device, swap_chain, composition, size)
}

// Takes ownership of `presentee` unless it fails.
@(private = "file")
surface_target_with_swap_chain :: proc(
	device: ^Device,
	swap_chain: ^dxgi.ISwapChain1,
	presentee: Presentee,
	size: mln_gfx.Size,
) -> (
	target: Surface_Target,
	err: mln_gfx.Error,
) {
	swap_chain3: ^dxgi.ISwapChain3
	native_error(
		"IDXGISwapChain3",
		swap_chain->QueryInterface(dxgi.ISwapChain3_UUID, (^rawptr)(&swap_chain3)),
	) or_return
	if err = native_error("SetMaximumFrameLatency", swap_chain3->SetMaximumFrameLatency(LATENCY)); err != nil {
		com_release(&swap_chain3)
		return {}, err
	}
	return {
			frame_target = {vtable = &surface_target_vtable},
			device = device_clone(device),
			swap_chain = swap_chain3,
			waitable = swap_chain3->GetFrameLatencyWaitableObject(),
			presentee = presentee,
			size = size,
		},
		nil
}

// Destroys what `mln_gfx.frame_target_tear_down` didn't, and leaves the target's textures
// to the `Gpu`.
surface_target_destroy :: proc(self: ^Surface_Target) {
	if self.overlay != nil {
		self.overlay.vtable.destroy(self.overlay, nil)
	}
	if self.waitable != nil {
		win32.CloseHandle(self.waitable)
	}
	com_release(&self.swap_chain)
	presentee_destroy(&self.presentee)
	device_destroy(&self.device)
	self^ = {}
}

// The size of the frames, in physical pixels.
@(require_results)
surface_target_size :: proc(self: ^Surface_Target) -> mln_gfx.Size {
	return self.size
}

// Draws `overlay` over each frame from now on, after the map and before the frame is
// presented, or stops with nil. The overlay it replaces destroys what it made on `gpu`.
// Takes ownership of `overlay`.
surface_target_set_overlay :: proc(self: ^Surface_Target, gpu: ^D3d12_Gpu, overlay: ^Overlay) {
	old := self.overlay
	self.overlay = overlay
	if old != nil {
		old.vtable.destroy(old, gpu)
	}
}

@(private = "file")
surface_target_resize_buffers :: proc(self: ^Surface_Target) -> mln_gfx.Error {
	return native_error(
		"ResizeBuffers",
		self.swap_chain->ResizeBuffers(0, self.size.width, self.size.height, .UNKNOWN, SWAP_CHAIN_FLAGS),
	)
}

// Makes or resizes the buffers for the target's size in `gpu`: the textures of buffers of
// another size go, and the GPU finishes with them, before the swap chain resizes them.
@(private = "file")
surface_target_make_buffers :: proc(self: ^Surface_Target, gpu: ^D3d12_Gpu) -> mln_gfx.Error {
	if old, made := &self.buffers.?; made {
		if old.size == self.size {
			return nil
		}
		buffers_destroy_textures(old, &gpu.gpu)
		self.buffers = nil
		if err := mln_gfx.gpu_flush(&gpu.gpu, .Until_Done); err != nil {
			return mln_gfx.error_failedf("Waiting for the GPU failed: %s", gpu_error_text(err))
		}
		// Nothing holds the buffers any more: their textures went with the work that used
		// them.
		surface_target_resize_buffers(self) or_return
	} else {
		desc: dxgi.SWAP_CHAIN_DESC1
		native_error("GetDesc1", self.swap_chain->GetDesc1(&desc)) or_return
		if desc.Width != self.size.width || desc.Height != self.size.height {
			surface_target_resize_buffers(self) or_return
		}
	}
	buffers := Buffers {
		size = self.size,
	}
	for index in 0 ..< BUFFERS {
		texture, err := surface_target_import_buffer(self, gpu, u32(index))
		if err != nil {
			surface_target_destroy_colors(gpu, buffers.color[:index])
			return err
		}
		buffers.color[index] = texture
	}
	desc := mln_gfx.Texture_Desc {
		label = "surface depth and stencil",
		size = self.size,
		format = SURFACE_DEPTH_STENCIL,
		usage = {render_target = true},
		sample_count = 1,
	}
	depth_stencil, err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
	if err != nil {
		surface_target_destroy_colors(gpu, buffers.color[:])
		return mln_gfx.error_failedf("Making the depth and stencil texture failed: %s", gpu_error_text(err))
	}
	buffers.depth_stencil = depth_stencil
	self.buffers = buffers
	return nil
}

@(private = "file")
surface_target_import_buffer :: proc(
	self: ^Surface_Target,
	gpu: ^D3d12_Gpu,
	index: u32,
) -> (
	texture: mln_gfx.Texture_Id,
	err: mln_gfx.Error,
) {
	buffer: ^d3d12.IResource
	defer com_release(&buffer)
	native_error(
		"IDXGISwapChain::GetBuffer",
		self.swap_chain->GetBuffer(index, d3d12.IResource_UUID, (^rawptr)(&buffer)),
	) or_return
	imported, import_err := d3d12_gpu_import_texture(gpu, buffer, d3d12.RESOURCE_STATE_PRESENT)
	if import_err != nil {
		return {}, mln_gfx.error_failedf("Importing a swap chain buffer failed: %s", gpu_error_text(import_err))
	}
	return imported, nil
}

@(private = "file")
surface_target_destroy_colors :: proc(gpu: ^D3d12_Gpu, colors: []mln_gfx.Texture_Id) {
	for color in colors {
		mln_gfx.destroy_unused(&gpu.gpu, {color})
	}
}

// Waits for the frame's turn, once until it is presented. Returns whether it came.
@(private = "file")
surface_target_wait_turn :: proc(self: ^Surface_Target) -> bool {
	if !self.waited {
		self.waited = win32.WaitForSingleObjectEx(self.waitable, WAIT_MILLISECONDS, true) == win32.WAIT_OBJECT_0
	}
	return self.waited
}

// Draws the overlay over the frame's buffer.
@(private = "file")
surface_target_draw_overlay :: proc(
	self: ^Surface_Target,
	gpu: ^D3d12_Gpu,
	color: mln_gfx.Texture_Id,
	size: mln_gfx.Size,
) -> mln_gfx.Error {
	Draw :: struct {
		overlay: ^Overlay,
		size:    mln_gfx.Size,
	}
	record :: proc(self: ^Draw, gpu: ^D3d12_Gpu, color: mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
		pass := mln_gfx.Pass_Desc {
			label = "overlay",
			color = mln_gfx.Color_Attachment{texture = color, load = mln_gfx.Load_Op_Load{}},
		}
		mln_gfx.gpu_begin_pass(&gpu.gpu, &pass) or_return
		lent := mln_gfx.gpu_lend(&gpu.gpu, {
			call = proc(env: rawptr, value: any) {
				draw := (^Draw)(env)
				if pass, is_pass := &value.(Custom_Layer_Pass); is_pass {
					draw.overlay.vtable.draw(draw.overlay, pass, draw.size)
				}
			},
			env = self,
		})
		ended := mln_gfx.gpu_end_pass(&gpu.gpu)
		return lent if lent != nil else ended
	}
	if self.overlay == nil {
		return nil
	}
	target := Overlay_Target{gpu, size, SURFACE_DXGI_FORMAT}
	self.overlay.vtable.prepare(self.overlay, &target)
	draw := Draw{self.overlay, size}
	if err := record(&draw, gpu, color); err != nil {
		text := gpu_error_text(err)
		support.log_event(.Error, LOG_TARGET_RENDER, "Drawing the overlay failed", {"error", text})
		return mln_gfx.error_failedf("Drawing the overlay failed: %s", text)
	}
	return nil
}

// A flip-model swap chain of `size` pixels, of the target's format.
@(private = "file")
swap_chain_desc :: proc(size: mln_gfx.Size, alpha_mode: dxgi.ALPHA_MODE) -> dxgi.SWAP_CHAIN_DESC1 {
	return {
		Width = size.width,
		Height = size.height,
		Format = SURFACE_DXGI_FORMAT,
		SampleDesc = {Count = 1},
		BufferUsage = {.RENDER_TARGET_OUTPUT},
		BufferCount = BUFFERS,
		Scaling = .STRETCH,
		SwapEffect = .FLIP_DISCARD,
		AlphaMode = alpha_mode,
		Flags = SWAP_CHAIN_FLAGS,
	}
}

// `destroy` is nil: the target is held by value.
@(private = "file", rodata)
surface_target_vtable := mln_gfx.Frame_Target_VTable {
	begin_frame = surface_target_begin_frame,
	end_frame   = surface_target_end_frame,
	resize      = surface_target_resize,
	tear_down   = surface_target_tear_down,
}

// Sets the size of the frames, in pixels, which the swap chain's buffers take before the
// next frame. No frame is drawn at an empty size.
@(private = "file")
surface_target_resize :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu, size: mln_gfx.Size) {
	container_of(target, Surface_Target, "frame_target").size = size
}

// Waits for the frame's turn and takes the swap chain's next buffer. No frame is drawn at
// an empty size or into a window without an area.
@(private = "file")
surface_target_begin_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	image: mln_gfx.Frame_Image,
	ok: bool,
) {
	self := container_of(target, Surface_Target, "frame_target")
	if begun, has_frame := self.frame.?; has_frame {
		return begun, true
	}
	if mln_gfx.size_is_empty(self.size) {
		return {}, false
	}
	if window, is_window := self.presentee.(^mln_gfx.Window); is_window && !mln_gfx.has_area(window) {
		return {}, false
	}
	if err := surface_target_make_buffers(self, container_of(gpu, D3d12_Gpu, "gpu")); err != nil {
		support.log_event(.Error, LOG_TARGET_RENDER, "Making the swap chain's buffers failed", {"error", err.message})
		return {}, false
	}
	if !surface_target_wait_turn(self) {
		return {}, false
	}
	index := self.swap_chain->GetCurrentBackBufferIndex()
	buffers := (&self.buffers.?) or_return
	if index >= BUFFERS {
		return {}, false
	}
	image = {
		size = self.size,
		color = buffers.color[index],
		depth_stencil = buffers.depth_stencil,
		depth_attachable_to_any_color = true,
		targets = {color = SURFACE_COLOR, depth_stencil = SURFACE_DEPTH_STENCIL, sample_count = 1},
	}
	self.frame = image
	return image, true
}

// Draws the overlay over the frame, submits it, and presents it.
@(private = "file")
surface_target_end_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_gfx.Error,
) {
	self := container_of(target, Surface_Target, "frame_target")
	image, begun := self.frame.?
	if !begun {
		return mln_gfx.Handoff_Dropped{}, nil
	}
	self.frame = nil
	overlay := surface_target_draw_overlay(self, container_of(gpu, D3d12_Gpu, "gpu"), image.color, image.size)
	if failed := mln_gfx.gpu_flush(gpu, .No); failed != nil {
		text := gpu_error_text(failed)
		support.log_event(.Error, LOG_TARGET_RENDER, "Submitting the frame failed", {"error", text})
		if overlay != nil {
			return mln_gfx.Handoff_Dropped{}, overlay
		}
		return mln_gfx.Handoff_Dropped{}, mln_gfx.error_failedf("Submitting the frame failed: %s", text)
	}
	// The frame's work went to the queue that the swap chain presents on.
	presented := self.swap_chain->Present(0, {})
	self.waited = false
	if presented < 0 {
		reason, removed := device_removed_reason(&self.device).?
		if !removed {
			reason = hresult_text(presented)
		}
		support.log_event(.Error, LOG_TARGET_RENDER, "Presenting failed", {"error", reason})
		if overlay != nil {
			return mln_gfx.Handoff_Dropped{}, overlay
		}
		return mln_gfx.Handoff_Dropped{}, mln_gfx.error_failedf("Presenting failed: %s", reason)
	}
	if overlay != nil {
		return mln_gfx.Handoff_Dropped{}, overlay
	}
	if presented == dxgi.STATUS_OCCLUDED {
		return mln_gfx.Handoff_Dropped{}, nil
	}
	return mln_gfx.Handoff_Presented{}, nil
}

// Destroys the buffers' textures and the overlay's objects, and waits for the GPU's work on
// the buffers, which the swap chain releases as it is destroyed.
@(private = "file")
surface_target_tear_down :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu) {
	self := container_of(target, Surface_Target, "frame_target")
	if self.overlay != nil {
		self.overlay.vtable.destroy(self.overlay, container_of(gpu, D3d12_Gpu, "gpu"))
		self.overlay = nil
	}
	self.frame = nil
	if buffers, made := &self.buffers.?; made {
		buffers_destroy_textures(buffers, gpu)
		self.buffers = nil
	}
	_ = mln_gfx.gpu_flush(gpu, .Until_Done)
}
