# Third-party notices

Wave derives from MIT-licensed Echo and retains its copyright and license. The following source components are embedded in the native audio engine and
retain their own copyright notices and license texts.

## FFTConvolver

- Upstream: <https://github.com/HiFi-LoFi/FFTConvolver>
- Revision: `f2cdeb04c42141d2caec19ca4f137398b2a76b85`
- License: MIT
- Copyright: Copyright (c) 2017 HiFi-LoFi
- Vendored files: `FFTConvolver.{h,cpp}`, `Utilities.{h,cpp}`
- License text: `cpp/echo-audio/third_party/fftconvolver/COPYING.txt`
- Local changes: see `cpp/echo-audio/third_party/fftconvolver/PATCHES.md`

## Signalsmith DSP

- Upstream: <https://github.com/Signalsmith-Audio/dsp>
- Revision: `2d20161915e733f117545c6be8cd3275a739a1e3`
- License: MIT
- Copyright: Copyright (c) 2021 Geraint Luff / Signalsmith Audio Ltd.
- Vendored files: `fft.h`, `perf.h`, `common.h`
- License text: `cpp/echo-audio/third_party/signalsmith-dsp/LICENSE.txt`
- Local changes: none

## Vox and Storybook Co-Editor conversation transport

The Codex app-server and Gemini/Antigravity ACP/MCP integration in
`crates/echo-desktop-bridge/src/assistant/` adapts the MIT-licensed Vox and
Storybook Co-Editor implementations. Copyright (c) 2026 Glen Li. Wave's own
editor tools, project context, proposal review and persistence use the local
Wave engine. The license terms are retained under [LICENSE](LICENSE).

## Infer Runtime client

Wave includes a [snapshot of the Infer Runtime Rust client](vendor/infer-runtime/README.md)
under the upstream [Apache 2.0 license](vendor/infer-runtime/LICENSE-APACHE).
Infer Runtime distributes its model weights under the licenses documented by
the Runtime project.
