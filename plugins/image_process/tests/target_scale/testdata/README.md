# The styles of the target scale tests

What `blur_style` (`blur*.json`) and `chained_style` (`chained*.json`) of
`crates/plugins/image-process/tests/target_scale.rs` return for a `max_scale` of `None` and of `Some("0.5")`
(`*_half.json`). Written by a Rust program, which includes that file.

It also writes the bytes of each rendered image (`<name>.rgba`), which depend on the GPU and are not kept here. The
styles here are its `device.json`, `half.json`, `chained_device.json` and `chained_half.json`.
