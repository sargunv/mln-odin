package mln_engine

// Directional shadow mapping driven by `light.shadow-intensity` and
// `light.position`.
//
// Shadow rendering is layer-agnostic:
// 1. Layers report `Evaluation.casts_shadow` so the engine knows before
//    `prepare` whether to allocate and fit the frame's shadow map
//    (`Shadow_Pass`).
// 2. During `prepare`, layers read `Layer_Frame.shadow` (`Frame_Shadow`) to
//    push shadow casters into `draws_shadow` and bind `SHADOW_MAP` + receiver
//    matrices on shadow-receiving draws.
// 3. Before the main render pass, the engine renders all layers' shadow groups
//    into a single `Depth16_Unorm` depth map.
// 4. Ground surfaces receive shadows either via `Ground_Shadow_Pass` (flat
//    Mercator and globe) or directly inside the `programs_terrain` fragment
//    shader.
