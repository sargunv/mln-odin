package mln_backends_gl

// The constants of OpenGL ES 3.0 and desktop OpenGL 3.3 that the backend names, as every
// system it builds for needs them: vendor:OpenGL's don't build for a browser.

@(private)
GL_NONE :: 0
@(private)
GL_NO_ERROR :: 0
@(private)
GL_POINTS :: 0
@(private)
GL_ZERO :: 0
@(private)
GL_CONTEXT_FLAG_FORWARD_COMPATIBLE_BIT :: 1
@(private)
GL_LINES :: 1
@(private)
GL_ONE :: 1
@(private)
GL_SYNC_FLUSH_COMMANDS_BIT :: 1
@(private)
GL_LINE_LOOP :: 0x0002
@(private)
GL_LINE_STRIP :: 0x0003
@(private)
GL_TRIANGLES :: 0x0004
@(private)
GL_TRIANGLE_STRIP :: 0x0005
@(private)
GL_TRIANGLE_FAN :: 0x0006
@(private)
GL_DEPTH_BUFFER_BIT :: 0x00000100
@(private)
GL_NEVER :: 0x0200
@(private)
GL_LESS :: 0x0201
@(private)
GL_EQUAL :: 0x0202
@(private)
GL_LEQUAL :: 0x0203
@(private)
GL_GREATER :: 0x0204
@(private)
GL_NOTEQUAL :: 0x0205
@(private)
GL_GEQUAL :: 0x0206
@(private)
GL_ALWAYS :: 0x0207
@(private)
GL_SRC_COLOR :: 0x0300
@(private)
GL_ONE_MINUS_SRC_COLOR :: 0x0301
@(private)
GL_SRC_ALPHA :: 0x0302
@(private)
GL_ONE_MINUS_SRC_ALPHA :: 0x0303
@(private)
GL_DST_ALPHA :: 0x0304
@(private)
GL_ONE_MINUS_DST_ALPHA :: 0x0305
@(private)
GL_DST_COLOR :: 0x0306
@(private)
GL_ONE_MINUS_DST_COLOR :: 0x0307
@(private)
GL_SRC_ALPHA_SATURATE :: 0x0308
@(private)
GL_STENCIL_BUFFER_BIT :: 0x00000400
@(private)
GL_FRONT :: 0x0404
@(private)
GL_BACK :: 0x0405
@(private)
GL_FRONT_AND_BACK :: 0x0408
@(private)
GL_INVALID_OPERATION :: 0x0502
@(private)
GL_OUT_OF_MEMORY :: 0x0505
@(private)
GL_CW :: 0x0900
@(private)
GL_CCW :: 0x0901
@(private)
GL_CULL_FACE :: 0x0B44
@(private)
GL_DEPTH_TEST :: 0x0B71
@(private)
GL_STENCIL_TEST :: 0x0B90
@(private)
GL_BLEND :: 0x0BE2
@(private)
GL_SCISSOR_TEST :: 0x0C11
@(private)
GL_UNPACK_ALIGNMENT :: 0x0CF5
@(private)
GL_PACK_ALIGNMENT :: 0x0D05
@(private)
GL_MAX_TEXTURE_SIZE :: 0x0D33
@(private)
GL_TEXTURE_2D :: 0x0DE1
@(private)
GL_BYTE :: 0x1400
@(private)
GL_UNSIGNED_BYTE :: 0x1401
@(private)
GL_SHORT :: 0x1402
@(private)
GL_UNSIGNED_SHORT :: 0x1403
@(private)
GL_INT :: 0x1404
@(private)
GL_UNSIGNED_INT :: 0x1405
@(private)
GL_FLOAT :: 0x1406
@(private)
GL_HALF_FLOAT :: 0x140B
@(private)
GL_INVERT :: 0x150A
@(private)
GL_COLOR :: 0x1800
@(private)
GL_DEPTH :: 0x1801
@(private)
GL_STENCIL :: 0x1802
@(private)
GL_DEPTH_COMPONENT :: 0x1902
@(private)
GL_RED :: 0x1903
@(private)
GL_RGBA :: 0x1908
@(private)
GL_KEEP :: 0x1E00
@(private)
GL_REPLACE :: 0x1E01
@(private)
GL_INCR :: 0x1E02
@(private)
GL_DECR :: 0x1E03
@(private)
GL_RENDERER :: 0x1F01
@(private)
GL_VERSION :: 0x1F02
@(private)
GL_EXTENSIONS :: 0x1F03
@(private)
GL_NEAREST :: 0x2600
@(private)
GL_LINEAR :: 0x2601
@(private)
GL_NEAREST_MIPMAP_LINEAR :: 0x2702
@(private)
GL_LINEAR_MIPMAP_LINEAR :: 0x2703
@(private)
GL_TEXTURE_MAG_FILTER :: 0x2800
@(private)
GL_TEXTURE_MIN_FILTER :: 0x2801
@(private)
GL_TEXTURE_WRAP_S :: 0x2802
@(private)
GL_TEXTURE_WRAP_T :: 0x2803
@(private)
GL_REPEAT :: 0x2901
@(private)
GL_COLOR_BUFFER_BIT :: 0x00004000
@(private)
GL_CONSTANT_COLOR :: 0x8001
@(private)
GL_ONE_MINUS_CONSTANT_COLOR :: 0x8002
@(private)
GL_CONSTANT_ALPHA :: 0x8003
@(private)
GL_ONE_MINUS_CONSTANT_ALPHA :: 0x8004
@(private)
GL_FUNC_ADD :: 0x8006
@(private)
GL_MAX :: 0x8008
@(private)
GL_FUNC_SUBTRACT :: 0x800A
@(private)
GL_FUNC_REVERSE_SUBTRACT :: 0x800B
@(private)
GL_RGBA8 :: 0x8058
@(private)
GL_RGB10_A2 :: 0x8059
@(private)
GL_CLAMP_TO_EDGE :: 0x812F
@(private)
GL_TEXTURE_MAX_LEVEL :: 0x813D
@(private)
GL_DEPTH_COMPONENT16 :: 0x81A5
@(private)
GL_DEPTH_STENCIL_ATTACHMENT :: 0x821A
@(private)
GL_SAMPLES :: 0x80A9
@(private)
GL_NUM_EXTENSIONS :: 0x821D
@(private)
GL_CONTEXT_FLAGS :: 0x821E
@(private)
GL_RG :: 0x8227
@(private)
GL_R8 :: 0x8229
@(private)
GL_RG8 :: 0x822B
@(private)
GL_R16F :: 0x822D
@(private)
GL_R32F :: 0x822E
@(private)
GL_UNSIGNED_INT_2_10_10_10_REV :: 0x8368
@(private)
GL_ALIASED_LINE_WIDTH_RANGE :: 0x846E
@(private)
GL_TEXTURE0 :: 0x84C0
@(private)
GL_DEPTH_STENCIL :: 0x84F9
@(private)
GL_UNSIGNED_INT_24_8 :: 0x84FA
@(private)
GL_TEXTURE_MAX_ANISOTROPY :: 0x84FE
@(private)
GL_MAX_TEXTURE_MAX_ANISOTROPY :: 0x84FF
@(private)
GL_INCR_WRAP :: 0x8507
@(private)
GL_DECR_WRAP :: 0x8508
@(private)
GL_RGBA32F :: 0x8814
@(private)
GL_RGBA16F :: 0x881A
@(private)
GL_TEXTURE_COMPARE_MODE :: 0x884C
@(private)
GL_TEXTURE_COMPARE_FUNC :: 0x884D
@(private)
GL_COMPARE_REF_TO_TEXTURE :: 0x884E
@(private)
GL_QUERY_RESULT :: 0x8866
@(private)
GL_QUERY_RESULT_AVAILABLE :: 0x8867
@(private)
GL_ARRAY_BUFFER :: 0x8892
@(private)
GL_ELEMENT_ARRAY_BUFFER :: 0x8893
@(private)
GL_TIME_ELAPSED :: 0x88BF
@(private)
GL_STATIC_DRAW :: 0x88E4
@(private)
GL_DYNAMIC_DRAW :: 0x88E8
@(private)
GL_DEPTH24_STENCIL8 :: 0x88F0
@(private)
GL_UNIFORM_BUFFER :: 0x8A11
@(private)
GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT :: 0x8A34
@(private)
GL_ACTIVE_UNIFORM_BLOCK_MAX_NAME_LENGTH :: 0x8A35
@(private)
GL_ACTIVE_UNIFORM_BLOCKS :: 0x8A36
@(private)
GL_UNIFORM_BLOCK_DATA_SIZE :: 0x8A40
@(private)
GL_FRAGMENT_SHADER :: 0x8B30
@(private)
GL_VERTEX_SHADER :: 0x8B31
@(private)
GL_COMPILE_STATUS :: 0x8B81
@(private)
GL_LINK_STATUS :: 0x8B82
@(private)
GL_INFO_LOG_LENGTH :: 0x8B84
@(private)
GL_SRGB8_ALPHA8 :: 0x8C43
@(private)
GL_DEPTH_COMPONENT32F :: 0x8CAC
@(private)
GL_DEPTH32F_STENCIL8 :: 0x8CAD
@(private)
GL_READ_FRAMEBUFFER :: 0x8CA8
@(private)
GL_DRAW_FRAMEBUFFER :: 0x8CA9
@(private)
GL_FRAMEBUFFER_COMPLETE :: 0x8CD5
@(private)
GL_COLOR_ATTACHMENT0 :: 0x8CE0
@(private)
GL_DEPTH_ATTACHMENT :: 0x8D00
@(private)
GL_STENCIL_ATTACHMENT :: 0x8D20
@(private)
GL_FRAMEBUFFER :: 0x8D40
@(private)
GL_RENDERBUFFER :: 0x8D41
@(private)
GL_MAX_SAMPLES :: 0x8D57
@(private)
GL_FLOAT_32_UNSIGNED_INT_24_8_REV :: 0x8DAD
@(private)
GL_FRAMEBUFFER_SRGB :: 0x8DB9
@(private)
GL_GPU_DISJOINT :: 0x8FBB
@(private)
GL_SYNC_GPU_COMMANDS_COMPLETE :: 0x9117
@(private)
GL_ALREADY_SIGNALED :: 0x911A
@(private)
GL_TIMEOUT_EXPIRED :: 0x911B
@(private)
GL_CONDITION_SATISFIED :: 0x911C
@(private)
GL_NUM_SAMPLE_COUNTS :: 0x9380
@(private)
GL_TIMEOUT_IGNORED :: 0xFFFF_FFFF_FFFF_FFFF
