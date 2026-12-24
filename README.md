# Wave

[中文](#中文) · [English](#english)

## 中文

Wave 是一款本地、非破坏性的音频编辑器。从 Echo 的独立编辑功能拆出，支持单音处理、多轨编排、修复、效果、试听、版本保存和多格式导出。

- 默认打开独立编辑窗口，工程、恢复目录、设置和缓存独立。
- 支持便携式 `.wave` 工程，也可读取旧的 `.echo` 工程并另存。
- 素材和处理版本保留原始来源，录音不会被覆盖。
- 在多轨编辑器中通过 Vox 补充叠加、替换和插入配音。返回音频经过校验和显式确认后进入工程。

### 编辑工作台

- **波形与频谱**：精确时间选区、非破坏性裁剪、静音、片段增益、淡入淡出、频谱修复、降噪和去点击。
- **效果与混音**：参数均衡、动态压缩、混响、限幅、创意效果、响度分析和多轨混音。多轨支持 32 轨与 8 条总线，轨道和总线可排列高通、均衡、压缩和混响，轨道可分组输出和推子后发送。编排支持片段复制、剪切、播放头粘贴、分割、自动化增益、交叉淡化和标记。
- **录音**：选择输入设备，录音电平、暂停／继续、停止后试听，保留为工程素材或放入所选轨道。
- **AI 编辑会话**：在右侧工作区选择 Codex 或 Gemini 的真实模型与推理选项。会话理解当前素材、选区、编排、参数和有限数值波形证据。可审阅并采用均衡、压缩、去嗡、片段增益与轨道调整等操作，一次撤销整组编辑。已保存的会话随工程保留。
- **本地 Infer Runtime**：使用独立 Wave 授权，支持语音转写与对齐、旁白、音效及短背景音乐生成。三种音频模型提供神经网络降噪（DeepFilterNet3）、语音修复（NemotronLabs RE-USE）和人声／伴奏分离（Mel-Band RoFormer）。

模型修复从明确选择的素材或单个片段读取最多 60 秒的音频，以 48 kHz 双声道 WAV 作为本地处理输入。候选保持同样的采样帧数，试听后可保留为独立素材，或替换多轨中的原时间位置。人声与伴奏分别保存；替换时人声进入原轨道，伴奏进入对齐的新轨道。处理记录及原素材的来源标记随工程保存。工具可用于音频修复和素材创作，实际音质需要试听确认。

Codex / Gemini 会话通过本机已登录的 CLI 使用，默认只提供编辑上下文和有限波形数值。转写文本由用户主动选择是否纳入会话。Infer Runtime 使用独立 Wave 授权执行音频模型操作。原始音频保留在本机。

生成旁白、音效、环境声或短配乐时，可在生成对话框选择本地模型或 OpenAI Sound。后者仅提交本次生成的文字和参数，使用 Codex 订阅额度。旁白可选择公开合成音色。试听并保留后，原始 48 kHz 双声道 WAV、配套续写数据和模型回执随便携式工程保存。

当前开发构建使用相邻的 `../infer-runtime` 工作区提供 `infer.audio.editing@20261224.1` 和 `infer.audio.sound-subscription@20261224.1` SDK。在该契约正式发布后，需要将 Cargo 依赖固定到已发布的 Git 修订版本，才能从独立 Wave 检出复现完整构建。

在已安装 Qt 6、FFmpeg、Rust 与 CMake 的 macOS 开发环境中：

```sh
./scripts/build_and_promote_debug.sh
./scripts/run_debug.sh
```

## English

Wave is a local, non-destructive audio editor derived from Echo's independent editor. It includes single-source processing, multitrack arrangement, restoration, effects, audition, versioned projects and multiformat delivery.

Wave owns its application settings and project workspaces. It saves portable `.wave` files and reads legacy `.echo` projects. Original source bytes are immutable. Vox integration adds explicitly reviewed voice material to the timeline through overlay, replacement and ripple insertion.

### Editing workspace

- **Waveform and spectrum.** Exact time selections, non-destructive trim, mute, segment gain, fades, spectral repair and click removal.
- **Effects and mixing.** Parametric EQ, compression, spatial effects, limiting, loudness analysis and multitrack editing. The arrangement supports 32 tracks and 8 buses, with ordered high-pass, EQ, compression and reverb inserts, grouped track outputs and post-fader sends. Copy, cut, paste at the playhead, split, crossfade, gain automation and markers are available in the arrangement.
- **Recording.** Select an audio input, monitor level, pause or resume, audition the take and keep it as a project source or place it in the selected track.
- **AI editing conversation.** A native side panel discovers models and effort options from Codex or Gemini. It receives editing context, parameters and bounded waveform evidence, proposes reviewable edits, and can open native analysis, generation, audio repair and export workflows. Accepted edit groups have one undo entry; saved conversations travel with the project.
- **Independent Infer Runtime consumer.** Local transcription and alignment, narration, SFX and short background music generation, along with neural noise reduction (DeepFilterNet3), speech restoration (NemotronLabs RE-USE) and vocal/accompaniment separation (Mel-Band RoFormer).

Model processing uses a selected source interval or a single timeline clip, up to 60 seconds, prepared as a 48 kHz stereo WAV. Candidates retain the prepared selection's sample-frame count; audition them, retain them as new sources, or replace the exact interval in the timeline. Separation can place vocals back in the original track and the aligned accompaniment on a new track. Source disclosure and verified processing evidence are saved in the project. Audition is part of the workflow.

The conversation uses the signed-in local Codex or Gemini CLI and receives bounded editing context. Existing transcription text is included only when explicitly enabled. Original audio and local model processing remain in Wave and Infer Runtime.

The generation dialog offers local models and OpenAI Sound for narration, effects, ambience and short instrumental beds. Sound sends the requested text and settings through the Wave-authorized Runtime and uses the signed-in Codex subscription allowance. Narration offers a public synthetic voice catalog. After audition and acceptance, the portable project stores the original 48 kHz stereo WAV, its private continuation data and the generation receipt.

The current development build uses the `infer.audio.editing@20261224.1` and `infer.audio.sound-subscription@20261224.1` SDK contracts in the adjacent `../infer-runtime` checkout. Once the contract is published, the Cargo dependency must be pinned to its published Git revision for a complete standalone checkout build.

The inherited engine remains under the original MIT [license](LICENSE), with [third-party notices](THIRD_PARTY_NOTICES.md). The committed source baseline is Echo `4b12b55b12cb02dcd88c8ca443335ab4d8532c5a`. Wave builds from this repository; no Echo checkout is required.

See [ROADMAP.md](ROADMAP.md) for the editor and handoff contracts.
