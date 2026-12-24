# Infer Runtime client snapshot

This directory contains the Rust client and its artifact lease crate from [Infer Runtime](https://github.com/glenzli/infer-runtime). The snapshot is based on `3eaf67c5d98d8f9789ee86cf90e200fe5d1a2911` with the client additions for `infer.audio.editing@20261224.1` and `infer.audio.sound-subscription@20261224.1`. The Wave source revision fixes the exact contents of the snapshot.

Wave compiles this client and connects to the separately installed local Infer Runtime. The vendored distribution uses the upstream [Apache 2.0](LICENSE-APACHE) license option.
