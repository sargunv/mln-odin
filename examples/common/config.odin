package mln_examples_common

import mln_engine "mln:engine"

// The Metal backend, which the engine implements: this reads the engine's
// define, so one define sets it in both packages.
FEATURE_METAL :: #config(MLN_ENGINE_METAL, true)

// Whether this build draws with Metal.
HAS_METAL :: FEATURE_METAL && ODIN_OS == .Darwin

// Whether this build draws with Vulkan: the engine's maps do.
HAS_VULKAN :: mln_engine.HAS_VULKAN

// Whether this build draws with Direct3D 12: the engine's maps do.
HAS_D3D12 :: mln_engine.HAS_D3D12

// Whether this build draws with OpenGL through EGL: the engine's maps do.
HAS_NATIVE_GL :: mln_engine.HAS_NATIVE_GL
