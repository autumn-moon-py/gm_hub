# AGENTS.md instructions for D:\project\flutter\gm_hub

## 项目规则
1. 当前项目是 Flutter Windows 桌面应用。
2. 默认不编写测试代码，也不创建 `test` 目录。
3. 默认不主动执行测试命令，例如 `flutter test`。
4. 默认不主动执行静态分析，例如 `flutter analyze`、`dart analyze`；仅在用户明确要求时执行。
5. 涉及源码读取时，先按 BOM 判断编码，再显式解码；新增和修改文件统一使用 UTF-8，优先 UTF-8 without BOM。
6. 默认不主动执行编译命令，例如 `flutter build`、`flutter run`；仅在用户明确要求时执行。
7. 已打包/调试 exe 不支持 Dart 热重载；需要验证 Dart 改动时应重新构建并重启 exe。
8. Flutter 相关命令统一使用 `fvm flutter` / `fvm dart`。

## 会话台双向同步约定

- 网页剧情图层通过房间广播回到 `RoomSession`，由 `ProjectStore.applyRemoteStageLayers` 写回本地项目：
  - 已有图片沿用本地 `asset`；缺失资源可按 hash 从 R2 下载；
  - 文字图层若本地已重命名，网页传来的空名/“文字”/“文本”等通用名不得覆盖本地名称；
  - 写回后通过 `_onProjectChanged()` 触发自动保存，应用远程图层期间不重新发布 stage。
- 白板场景保存在 `ProjectModel.whiteboard`，网页的 `whiteboard` / `whiteboard:update` 消息由 `RoomSession` 合并后调用 `ProjectStore.updateWhiteboard` 并交给自动保存；连接时若房间没有白板而本地存有白板，则通过 `whiteboard:publish` 回推。
- 发布阶段快照时 `RoomSession` 记录 `_lastPublishedLayersSignature`，用于忽略自己发布的回显，避免同步循环。
- 连接名统一为“主持人”；BGM 曲目清单随 `stage.audio` 同步。

## AI 调试通道（MCP / CLI）

应用内自带本地 Gateway（`127.0.0.1:45873`），把项目、图层、变换、骰子、音频、房间与截图暴露为 HTTP 接口；`tool/` 下两个 Dart 入口，无需第三方运行时。**使用前必须先启动应用**，否则连不上。

### 前置

1. 启动应用：`调试.bat`，或 `fvm flutter run -d windows --debug`。
2. 端口 `127.0.0.1:45873` 是 Gateway，随主窗口拉起；绑定失败会写进错误日志。
3. 判断应用是否已就绪：`fvm dart tool/gmhub_cli.dart health` 返回 `stage` 与 `pid`。

### CLI（推荐先用它摸清能力）

```powershell
fvm dart tool/gmhub_cli.dart list                  # 列出全部路由，先看有什么
fvm dart tool/gmhub_cli.dart capabilities          # 完整自描述
fvm dart tool/gmhub_cli.dart state --full --pretty # 项目 JSON + 运行时 + 窗口
fvm dart tool/gmhub_cli.dart call layer.addText --text "雨夜" --parentId group_1
fvm dart tool/gmhub_cli.dart shot stage            # 截图，返回 PNG 路径
fvm dart tool/gmhub_cli.dart events --limit 20     # 结构化事件日志
fvm dart tool/gmhub_cli.dart errors                # 最近异常
```

`call <action> --key value` 是通用写入口：value 会自动识别 bool、数字与 JSON 数组/对象。

### MCP

- 服务端：`fvm dart tool/gmhub_mcp.dart`（stdio JSON-RPC，53 个工具）。
- 配置片段：`fvm dart tool/gmhub_cli.dart mcp-config`，输出含 fvm 绝对路径与 cwd 的 JSON，粘到 MCP 客户端即可。
- 工具命名用下划线：`layer.addGroup` 对应 `layer_add_group`。

### 使用约定（务必遵守）

1. **成败看 stdout 的 `ok` 字段，不要依赖退出码**：本机 Dart 进程退出固定返回 `0xC0000005`，与代码无关。
2. 凭证默认脱敏（`gmUrl` / `playerUrl` 中的 token 输出为 `***`）；只有显式 `secrets=true` / `--secrets` 才返回原值，且不要把它写进日志或提交记录。
3. 写操作先改内存，并在 2 秒去抖后自动保存到当前项目路径；`project.save` / `project.saveAs` 仍可立即落盘，覆盖前可加 `backup=true` 生成 `.bak-<ts>`。
4. 破坏性操作需要 `confirm=true`（如 `project.clear`），缺参数会返回 `CONFIRM_REQUIRED`。
5. 对齐分两种：`transform.align` 是多选之间相对对齐（至少两个同父图层），单图层对齐画布用 `transform.alignToCanvas`。
6. 舞台截图只含图层内容、不含底色，判断整体观感要配合 `shot window`；子窗口截图暂不支持。
7. 排查问题时先看 `events` 与 `errors`（JSONL 落盘在 `.dart_tool/gmhub_diag/`），不要靠猜。

### 一键自检

`scripts/ai-debug-smoke.ps1` 会串起 11 步主链路（状态、建组、建文字、变换、对齐、撤销、保存、截图、事件），失败时打印首个断点。改动 Gateway、store 适配层或 MCP 后应跑一次。
