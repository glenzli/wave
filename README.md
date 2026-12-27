# Wave

**简体中文** · [English](README.en.md)

Wave 是一款 macOS 上的非破坏性音频编辑器。可以用波形和频谱修整一段声音，也可以把对白、音效和配乐编排到多轨，再通过效果链、发送和总线完成混音。`.wave` 工程可携带素材与编辑状态，旧的 `.echo` 工程可以打开后另存。

[GitHub 发布页](https://github.com/glenzli/wave/releases) · [工程与音频处理设计](ROADMAP.md)

![Wave 的多轨时间轴，右侧混音器显示对白轨的高通、压缩、总线输出和发送](docs/screenshots/multitrack.png)

## 编辑与混音

- **波形与频谱**支持时间选区、裁剪、静音、片段增益、淡入淡出、频谱修复和去点击。
- **多轨编排**支持最多 32 轨、8 条总线和 1024 个片段，可分割、交叉淡化、添加标记和编辑音量包络。按住 Shift 拖动标尺或输入起止时间，即可建立用于循环试听、命名标记和混音导出的时间选区。
- **混音**支持轨道与总线插入高通、均衡、压缩和混响，以及推子后发送。试听与导出共用混音引擎，支持导出 WAV、FLAC、MP3 和 AAC。
- **录音**可选输入设备、监看电平和暂停录音，试听后可保留为素材或放到所选轨道。

![Wave 的单音波形编辑器，左侧是素材，右侧是裁切、淡化和增益参数](docs/screenshots/waveform.png)

## AI 辅助

右侧会话使用本机已登录的 Codex 或 Gemini CLI。可以让它根据当前素材、选区和编排提出编辑建议，在 Wave 内审阅和采用，再一次撤销整组编辑。外部 Codex 也可通过 MCP 提交待审阅的编排操作。会话默认接收有限的编辑上下文和波形数值，转写文本按需纳入。

连接本机兼容的 Infer Runtime 并授权 Wave 后，可以使用转写、语音修复、降噪、人声分离、旁白和音效生成。选区处理候选可以试听、保留为新素材或放回原时间位置。OpenAI Sound 是生成对话框里的可选来源，使用单独授权的 Codex 订阅，仅提交本次生成的文本与参数。Vox 配音可以在确认后叠加、替换或插入到多轨时间轴。

## 试用与从源码构建

首个预发布版面向 Apple Silicon 上的 macOS 26 或更新版本。签名状态与下载文件列在[发布说明](https://github.com/glenzli/wave/releases)。核心编辑、混音和导出在 Wave 内运行。使用可选 AI 功能时，再配置对应的本机工具与授权。

源码构建需要 macOS 命令行开发工具、Rust 1.96 或更新版本、Qt 6.11、FFmpeg、CMake、Ninja 和 `pkg-config`。

```sh
./scripts/build_and_promote_debug.sh
./scripts/run_debug.sh
```

Wave 源码内包含固定版本的 [Infer Runtime Rust 客户端](vendor/infer-runtime/README.md)，运行时连接用户本机的服务。

## 许可

Wave 继承 Echo 的 MIT 许可。参见 [LICENSE](LICENSE) 和[第三方声明](THIRD_PARTY_NOTICES.md)。
