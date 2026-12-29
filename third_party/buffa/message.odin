package mln_third_party_buffa

// Default recursion depth limit for decoding nested messages.
//
// Protobuf implementations are required to enforce a recursion limit to
// prevent stack overflow from deeply nested messages in untrusted input.
// This value (100) matches the limit used by the official protobuf
// implementations and the protobuf conformance suite.
//
// Pass it as the depth budget of `skip_field_depth` at the top level.
RECURSION_LIMIT :: u32(100)

// Default element-memory budget for one top-level decode: 32 MiB.
//
// Bounds the memory a decode may materialize in the elements of
// length-delimited containers (repeated message, string and bytes fields, and
// map entries). fast_mvt's eager reader charges its own records against it.
DEFAULT_ELEMENT_MEMORY_LIMIT :: 32 * 1024 * 1024
