# engine-target-02

What Rust prints, for `target_ring_test.odin` and `target_attachment_test.odin`:

- `debug.txt`: the derived `Debug` text of frame results, frame textures, a producer's `GpuSync` and `SyncKinds`, one a
  line, in the order that `port__target__ring__debug_format` builds them.
- `check.txt`: what `TargetKind::check` answers for each of 4 kinds, then `acquired` false and true, then 11 changes: `ok`,
  or the error's kind and message.

A Rust program wrote them.
