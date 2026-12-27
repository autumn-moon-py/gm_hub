# GM Hub

GM Hub 是面向 TRPG 主持人的 Windows 桌面主控台：主持端编辑场景并控制播放，玩家端可通过独立输出窗口或 Cueboard 会话台实时看到最终画面。

## 核心能力

- 双窗口架构
  主窗口（主持编辑）+ 输出窗口（玩家展示），通过 `sync_render` 实时同步。

- 场景编辑
  支持图片/文字/分组图层，支持拖拽排序、编组解组、变换、对齐分布等；文字图层有自己的图层名，未显式命名时 UI 预览文本内容。

- 图层树交互
  - UI 不显示 root 节点（项目逻辑仍保留 root）。
  - 支持多选、编组/解组、拖拽改顺序、右键重命名/添加/删除等操作。
  - `Ctrl+Z` 撤销，`Del` 删除选中，`Ctrl+S` 立即保存。

- 自动保存
  - 项目改动、备注更新、网页图层同步与白板场景同步会在去抖 2 秒后自动写盘，关闭应用前也会尝试落盘。
  - 仍支持保存、另存为、清空。

- 音频控制
  - 背景音乐区可直接导入 MP3，支持播放列表切换。
  - 双播放器等功率交叉淡化循环，淡化时长按曲目 BPM 的 4 拍计算（识别失败回退 2.4 秒）。
  - 自动分析 BPM 与首尾静音，结果随项目保存。
  - 事件压低：掷骰或收到 QQ 骰娘消息时 BGM 在 150ms 内降到 50%，保持 2 秒后恢复。
  - 安静间歇：每 45 分钟实际播放时间触发一次，8 秒淡出、静默 25 秒、8 秒淡入；可在 BGM 控制栏关闭。
  - 音频分析依赖 `audio_decoder`（Windows Media Foundation 解码）。

- 骰子系统
  - 常规表达式投骰（如 `2d6+1`）、命运骰（默认 4 颗，`+1/0/-1`，支持加值）、狩魂检定（d20 + nD4 对挑战值）。
  - 主持区显示详细计算，玩家输出区仅显示结果摘要。
  - QQ 骰娘接入：连接本机 NapCat WebSocket（`ws://127.0.0.1:3001`），在骰子区填写监听群号并开启“展示骰娘消息”后，骰娘回复进入骰子区消息流并同步到输出窗口。

- 会话台（在线房间）
  - 主窗口“会话台”对话框只保留“服务地址”和“房间号”；房间号可手动填写或随机生成，新建房间通过 `POST /api/rooms` 完成，凭证保存在本机 `%APPDATA%\gm_hub\room.json`。
  - 画面变化后自动发布，也可手动发布；发布前只上传新增素材，素材缓存在 `room.json` 的 `uploadedAssets`（25 天）。
  - 网页备注输入框与 gm_hub 备注区双向同步，房间备注由房间服务持久化。
  - 网页剧情图层操作会同步回本地项目与 `.gmh` 源文件；本地已重命名的文字图层不会被网页通用名覆盖。
  - BGM 曲目清单随舞台快照同步到网页端（名称、标签、源文件名、已知 hash、当前曲目、循环与音量）；`audio:state` 同步播放状态供玩家端跟随。
  - 白板场景保存在项目文件 `whiteboard` 字段：网页上传/编辑白板后自动写回并保存；房间没有白板时会把本地白板推回房间。
  - 仅本地修改内容/上传新内容；主持人连接在房间内统一显示为“主持人”。
  - 主持人桌面端（CueboardHost）仅在会话台新建房间成功或发布画面成功后按需拉起；应用启动时不再自动启动。

- 项目文件
  - 默认扩展名 `.gmh`，兼容 `.json`；项目模型包含图层树、画布、BGM、UI 状态、备注与白板场景。

## 目录概览

- `lib/src/store/`：项目状态核心（`ProjectStore` 及各类 ops，自动保存、远程图层/白板同步）
- `lib/src/service/`：外部服务接入（NapCat QQ 骰娘、BPM/静音分析、会话台房间与素材上传）
- `lib/src/ui/`：主窗口 UI、图层树、舞台、骰子、音频
- `lib/src/controller/`：主控逻辑与输出同步调度
- `lib/src/output*`：输出窗口渲染与同步解析
- `lib/src/model/`：项目模型（含 `whiteboard` 字段）
- `windows/runner/`：Windows 原生宿主入口
- `scripts/`：构建脚本与 `ai-debug-smoke.ps1`
- `tool/`：本地 Gateway CLI / MCP 入口

## 运行（Windows）

```powershell
fvm flutter pub get
fvm flutter run -d windows
```

启动时直接打开项目文件：

```powershell
fvm flutter run -d windows -- --project=D:\path\to\your_project.gmh
```

> 已打包/调试 exe 不支持 Dart 热重载；修改 Dart 代码后需重新 `fvm flutter build windows --debug` 并重启进程。

## 打包安装包（EXE，默认中文 + `.gmh` 关联）

项目使用 `inno_bundle` + Inno Setup：

- 输出目录：`build/windows/x64/installer/Release`
- 输出文件名示例：`GMHub-x86_64-1.0.0+1-Installer.exe`
- 后缀关联：`.gmh`（安装后双击可拉起程序）
- 安装器默认语言：简体中文

一键打包：

```powershell
.\build_exe.bat
```

环境要求：已安装 Inno Setup 6（可找到 `ISCC.exe`）；缺少简体中文语言文件时优先使用 `scripts/Languages/ChineseSimplified.isl`。

## AI 调试（MCP / CLI）

应用内置本地 Gateway（`127.0.0.1:45873`），把项目、图层、变换、骰子、音频、房间与截图暴露为 HTTP 接口；`tool/` 下两个 Dart 入口，无第三方运行时依赖，靠 `fvm dart` 启动。使用前需先启动应用。

```powershell
# CLI：列出全部能力
fvm dart tool/gmhub_cli.dart list
# 读全量状态
fvm dart tool/gmhub_cli.dart state --full --pretty
# 建图层并改变换
fvm dart tool/gmhub_cli.dart call layer.addText --text "雨夜" --parentId group_1
fvm dart tool/gmhub_cli.dart call transform.set --id text_1 --x 300 --y 200 --rotationDegrees 12
# 截图
fvm dart tool/gmhub_cli.dart shot stage
# MCP：打印客户端配置片段
fvm dart tool/gmhub_cli.dart mcp-config
```

房间相关：`GET /v1/room` 返回 `server / roomId / status / rev / online / message / gmUrl / playerUrl`（token 默认脱敏）；`room.config` 支持 `server / roomId / gmToken / playerToken`；`room.connect` / `room.disconnect` / `room.publish` 控制会话台连接与发布。

## 代码分析（Windows）

推荐：

```powershell
fvm flutter analyze --no-pub
```

优先使用项目 FVM 的 Flutter/Dart 环境，避免系统版本不一致导致误报。
