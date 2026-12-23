# Wave — 独立音频编辑器设计

Wave 由 Echo 的独立编辑与 Sound Assembly 实现拆出，编辑工程归 Wave，Echo 继续负责用户的声音记忆、收藏和理解。起点是 Echo 提交 `4b12b55b12cb02dcd88c8ca443335ab4d8532c5a` 的源代码，沿用原有非破坏性处理、CXX ABI、Rust/C++ DSP、Catalog 和工程合同。原许可证与第三方声明随源码保留。后续共享引擎的改进通过明确的版本同步或独立共享核心进行，不能依赖另一仓库的本地工作树。

## 产品与数据边界

- Wave 默认启动独立编辑。每个窗口有自己的私有 Catalog、缓存和项目素材，不打开 Echo 记忆库，不启动 Library worker、自动扫描、转写或语义索引。
- Wave 的应用标识、偏好、最近工程、恢复工作区和配音任务目录独立。保存使用 `.wave` 扩展名，继续使用已验证的 portable project 格式。旧 `.echo` 工程可以打开，首次保存要求另存为 `.wave`，不改写旧工程。
- 单源 Original 不可变。AdjustmentGraph 固定源时间意图，SoundAssembly 固定编排时间、源 AssetId 与调整 revision。显式采纳的新素材存放在工程拥有的媒体目录。导出保留来源声明。
- Echo 通过显式选择的音频副本打开 Wave，Wave 导出文件后由 Echo 显式导入；两边不共享数据库，不自动替换已收藏版本。

## Vox 补充配音

Wave 的多轨编辑入口可以创建文本配音请求，选择轨、片段、编排时间和操作。请求由 Wave 生成 UUID，绑定已保存 SoundAssembly revision id 和 canonical document BLAKE3。原请求字节及 hash 记录在工程自身 Catalog 的 `wave_vox_dubbing_v1` 元数据。私有任务目录位于 Wave 的独立编辑数据目录旁，以 UUID 隔离，关闭或保存重开后仍可查询同一 Mac 上的结果。已采纳素材及回执随 `.wave` 保存；待采纳结果依赖同一 Mac 的 Wave 私有任务目录。

Vox 只接收显式提供的文本及目标时间。双方通过原子发布的 `request.json`、`voice.wav`、`result.json` 交接，Schema 名保持 `echo.vox-dubbing-request/1`、`vox.echo-dubbing-result/1`。确认前核对媒体实际 PCM16/帧数/通道数/取样率、字节数、BLAKE3、来源声明、请求身份和已保存目标。Vox 的外部生成声明与确切 take、项目版本、请求及结果 hash 随源身份持久保存且不能清除；不冒充 Wave 直接验证过的模型执行回执。候选独立试听；不根据 Vox 进程退出自动采用。接受时再次核对 revision 和 exact result identity，在同一 Catalog 事务登记私有素材、追加编排 revision、附加来源及请求回执；原音频不改写。任务目录的进程锁及取消/采用标记防止旧工程副本重复采用。取消不声称中止外部模型。

- 叠加在起始位置增加一条独立轨道，其他轨保持原样；显示实际候选时长。参考结束不限制叠加音频长度，工程上限仍有效。
- 替换选定轨或显式指定片段仅在固定范围内裁开并保留两侧，其他轨与后续时间不移位；实际 PCM 帧时长不得超过预算，短候选保留空隙。
- 插入从锚点拆分横跨的片段，并将所有轨道的后段移位实际候选毫秒时长；标记和命名区间随编排内容迁移。三种操作保留原 clip gain envelope、source revision、混音属性和幸存外缘淡化。
- 每次在既有工程采用进入原有一次 Undo。Undo 恢复时间轴，已导入的素材和不可重复采用的回执仍保留。
- `--vox-clip /absolute/result.json` 接收 Vox 独立片段，打开候选预览，用户确认后在新工程创建声源和编排，或从已有工程显式选定轨道、模式与范围。独立片段的 request_blake3 为 null，相同结果在同一工程只采用一次。

## 验证

沿用 Echo 的格式化、完整中文消息合同、真实 Rust/CXX/Qt consumer 验证与外部构建目录。所有配音 QA 使用独立合成素材及隔离的工程和任务目录，可复验的 API、应用启动及实际跨进程联动分别记录。
