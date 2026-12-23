# Wave

[中文](#中文) · [English](#english)

## 中文

Wave 是一款本地、非破坏性的音频编辑器。从 Echo 的独立编辑功能拆出，支持单音处理、多轨编排、修复、效果、试听、版本保存和多格式导出。

- 默认打开独立编辑窗口，工程、恢复目录、设置和缓存独立。
- 支持便携式 `.wave` 工程，也可读取旧的 `.echo` 工程并另存。
- 素材和处理版本保留原始来源，录音不会被覆盖。
- 在多轨编辑器中通过 Vox 补充叠加、替换和插入配音。返回音频经过校验和显式确认后进入工程。

在已安装 Qt 6、FFmpeg、Rust 与 CMake 的 macOS 开发环境中：

```sh
./scripts/build_and_promote_debug.sh
./scripts/run_debug.sh
```

## English

Wave is a local, non-destructive audio editor derived from Echo's independent editor. It includes single-source processing, multitrack arrangement, restoration, effects, audition, versioned projects and multiformat delivery.

Wave owns its application settings and project workspaces. It saves portable `.wave` files and reads legacy `.echo` projects. Original source bytes are immutable. Vox integration adds explicitly reviewed voice material to the timeline through overlay, replacement and ripple insertion.

The inherited engine remains under the original MIT [license](LICENSE), with [third-party notices](THIRD_PARTY_NOTICES.md). The committed source baseline is Echo `4b12b55b12cb02dcd88c8ca443335ab4d8532c5a`. Wave builds from this repository; no Echo checkout is required.

See [ROADMAP.md](ROADMAP.md) for the editor and handoff contracts.
