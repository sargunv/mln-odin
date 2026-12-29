#+test
// The integration tests of `mln:ffi/runtime`, in one binary rather than one per
// file: each binary links the renderer and every backend, which makes many
// large ones.
//
// - support*.odin: the harness that the tests share.
// - actor*.odin: the runtime's threads, commands, events and resources, through
//   maps that draw nothing. CI's backend jobs leave them out
//   (.config/nextest.toml's `backend` profile), since no backend runs them: a
//   test that draws belongs outside them.
// - devices*.odin
// - display.odin: continuous maps that the tests draw as a display does, on a
//   held clock.
// - driver.odin
// - exported*.odin
// - frame_depth*.odin
// - gestures.odin
// - lent_commands*.odin: a layer that draws with the backend's own commands,
//   which the frame lends it.
// - pacing.odin: sessions that a frame pacer demands frames of.
// - placement.odin
// - sessions.odin
// - surfaces.odin
// - surfaces_win32_windows.odin: sessions that present to Win32 windows.
// - teardown.odin
// - video_sources*.odin (feature: video)
// - d3d12_host_windows.odin: the Direct3D 12 calls of a host that reads its textures
//   (feature: d3d12)
// - vulkan_host.odin: the Vulkan objects of a host that wraps its own device
//   (feature: vulkan)
package mln_ffi_runtime_tests_integration
