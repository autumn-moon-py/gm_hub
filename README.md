# GM Hub

GM Hub 是一个面向 TRPG 主持人的 Windows 桌面主控台：  
主持端编辑场景并控制播放，玩家端通过独立输出窗口实时看到最终画面。

## 核心能力

- 双窗口架构  
  主窗口（主持编辑）+ 输出窗口（玩家展示），通过 `sync_render` 实时同步。

- 场景编辑  
  支持图片/文字/分组图层，支持拖拽排序、编组解组、变换、对齐分布等。

- 图层树交互（当前规则）
  - UI 不显示 root 节点（项目逻辑仍保留 root）。
  - 双击图层才选中；支持多选编组/解组入口。
  - 支持拖拽改顺序；右键菜单保留重命名、添加、删除等核心操作。

- 自动保存模型
  - 项目改动与备注更新会在去抖 2 秒后自动写盘，关闭应用前也会尝试落盘。
  - 仍支持 `保存`、`另存为项目`、`清空`；`Ctrl+S` 可立即保存，`Del` 删除选中。

- 音频控制
  - 背景音乐区可直接导入 MP3，支持播放列表切换。
  - 双播放器等功率交叉淡化循环，淡化时长按曲目 BPM 的 4 拍计算（识别失败回退 2.4 秒）。
  - 自动分析 BPM 与首尾静音：BPM 用于计算淡化，循环点锚定在最后一段有能量的音乐，避免循环时出现死寂；旧项目首次播放时自动补齐，结果随项目保存。
  - 事件压低：掷骰或收到 QQ 骰娘消息时，BGM 在 150ms 内降到 50%，保持 2 秒后恢复。
  - 安静间歇：每 45 分钟实际播放时间触发一次，8 秒淡出、静默 25 秒、8 秒淡入；可在 BGM 控制栏用月亮按钮关闭。
  - 音频分析依赖 `audio_decoder`（Windows Media Foundation 解码），不引入 FFmpeg。

- 骰子系统
  - 常规表达式投骰（如 `2d6+1`）。
  - 命运骰（默认 4 颗，`+1/0/-1`）支持“加值输入”。
  - 玩家输出区只显示命运骰总结果；主持区显示详细计算与 CoC 判定。
  - QQ 骰娘接入：启动即连接本机 NapCat WebSocket 服务（`ws://127.0.0.1:3001`）；
    在骰子区填写监听群号并打开“展示骰娘消息”后，骰娘回复会进入骰子区消息流，
    同时同步到玩家输出窗口。详见 `docs/QQ骰娘接入.md`。

- 会话台（在线房间）
  - 主窗口“会话台”对话框只保留“服务地址”和“房间号”两个输入框；服务地址同时用于接口、GM 页与玩家页。
  - 房间号支持手动填写，或点右侧随机按钮生成 20 位十六进制房间号；“新建房间”会向 `POST /api/rooms` 提交房间号（输入框仍是当前已有房间号时由服务端重新发号，格式非法或已存在的房间号会返回错误提示）。
  - GM / 玩家凭证由建房接口返回并保存在本机 `%APPDATA%\gm_hub\room.json`，界面不展示凭证输入。
  - 画面变化后默认自动发布，也可点“发布当前画面”手动触发；发布前只上传新增素材。
  - “GM 页”用系统默认浏览器打开主持页；“玩家页”把玩家链接复制到剪贴板。
  - 素材上传记录保存在 `room.json` 的 `uploadedAssets`（hash -> 上传时间毫秒），本地缓存 25 天；R2 桶 `cueboard-assets` 已关闭自动过期，房间素材与白板场景长期保留，旧版仅含 hash 列表的 `uploadedHashes` 会被忽略并重新上传。
  - 房间备注由房间服务持久化；网页备注输入框与 gm_hub 备注区双向同步，gm_hub 收到后自动更新本地备注并保存项目。

- 项目文件
  - 默认扩展名：`.gmh`
  - 兼容 `.json` 读写

## 目录概览

- `lib/src/store/`：项目状态核心（`ProjectStore` 及各类 ops）
- `lib/src/service/`：外部服务接入（NapCat QQ 骰娘消息、BPM 与首尾静音分析、会话台房间与素材上传）
- `lib/src/ui/`：主窗口 UI、图层树、舞台、骰子、音频
- `lib/src/controller/`：主控逻辑与输出同步调度
- `lib/src/output*`：输出窗口渲染与同步解析
- `windows/runner/`：Windows 原生宿主入口
- `.nexus-map/`：面向 AI/开发的项目知识库
  - `START.md`：最快入口
  - `INDEX.md`：完整索引
  - `overview/ architecture/ domains/ tasks/ risks/ evidence/ models/`：按摘要、架构、任务、风险、证据和机器模型分层组织

## 运行（Windows）

```bash
flutter pub get
flutter run -d windows
```

启动时直接打开项目文件：

```bash
flutter run -d windows -- --project=D:\path\to\your_project.gmh
```

## 打包安装包（EXE，默认中文 + `.gmh` 关联）

项目已切换为 `inno_bundle` + Inno Setup 的 EXE 安装包流程：

- 输出目录：`build/windows/x64/installer/Release`
- 输出文件名示例：`GMHub-x86_64-1.0.0+1-Installer.exe`
- 后缀关联：`.gmh`（安装后双击 `.gmh` 可拉起程序）
- 安装器默认语言：简体中文

### 一键打包（cmd）

```bash
.\build_exe.bat
```

### 环境要求

- 已安装 Inno Setup 6（需可找到 `ISCC.exe`）
- 若 Inno Setup 缺少简体中文语言文件，项目会优先使用：
  `scripts/Languages/ChineseSimplified.isl`

## AI 调试（MCP / CLI）

应用内置本地 Gateway（`127.0.0.1:45873`），把项目、图层、变换、骰子、音频、房间与截图暴露为 HTTP 接口；
`tool/` 下两个 Dart 入口，无第三方运行时依赖，靠 `fvm dart` 启动。
需要应用先启动（Gateway 随主窗口一起拉起）。

```bash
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

房间相关：`GET /v1/room` 返回 `server / roomId / status / rev / online / message / gmUrl / playerUrl`（URL 中 token 默认脱敏）；`room.config` 支持 `server / roomId / gmToken / playerToken`，服务地址同时作为 GM 页与玩家页地址。

设计、工具清单与进度见 `docs/MCP_CLI_PLAN.md`。

## 代码分析（Windows）

推荐：

```bash
flutter analyze --no-pub
```

说明：

- 优先使用 Flutter 内置 Dart 环境，避免系统 `dart` 版本不一致导致误报。
- 若分析长时间无输出，先检查残留 `flutter/dart` 进程后重试。
