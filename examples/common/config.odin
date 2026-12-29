package mln_examples_common

// The Metal backend, which the engine implements: this reads the engine's
// define, so one define sets it in both packages.
FEATURE_METAL :: #config(MLN_ENGINE_METAL, true)

// Whether this build draws with Metal.
HAS_METAL :: FEATURE_METAL && ODIN_OS == .Darwin
