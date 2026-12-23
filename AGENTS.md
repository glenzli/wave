# Wave development conventions

Read ROADMAP.md before changing architecture, data models, or milestone boundaries. Wave inherits Echo's non-destructive audio engine and portable project contract.

- Follow maintain-source-cohesion. Keep coherent production owners whole, give new responsibilities a focused owner, and update the nearest index when adding one.
- Avoid speculative machinery. Keep milestone commits buildable.
- Rust production owners end with `#[cfg(test)] mod tests;`; implementations belong in `<owner>/tests.rs`. Crate-level `tests/` contains public API contracts.
- Run `cargo xtask format` for Rust and repository clang-format for native code.
- English tr()/qsTr() source text is canonical; every user-visible string has a finished Simplified Chinese translation.
- Apple Silicon is first class. Retain platform-neutral Rust/CXX interfaces and the immutable Original contract.
- Wave's default app and all user data belong to Wave. Do not attach or migrate an Echo Library. Opening a legacy .echo project creates a private Wave working copy; save uses .wave.
- Use scripts/build_and_promote_debug.sh for runnable Debug and scripts/build_desktop_scratch.sh for temporary validation. Build outputs belong in .wave-local-* siblings.
