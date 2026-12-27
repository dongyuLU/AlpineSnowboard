# 构建与运行说明（Alpine Snowboard）

## 1. 直接运行（玩家）

推荐运行目录：`build/windows/`。

1. 进入 `build/windows/`。
2. 双击 `AlpineSnowboard.exe`（或上一级的 `启动 Alpine Snowboard.bat`）。
3. 首次启动会生成 `%APPDATA%\Godot\app_userdata\Alpine Snowboard\alpine_snowboard.cfg` 保存画质/音量设置；无需安装、无需联网、无需账号。

系统前提：Windows 10 / 11 64 位，支持 Vulkan 的独立显卡或较新的核显。游戏为单文件 Embedded-PCK 导出，不需要单独携带 `.pck`；`build/windows/使用说明.txt` 为随附的玩家快速说明。

## 2. 工程结构

```
AlpineSnowboard/
├─ project.godot              Godot 4.5.2 工程配置（Forward+）
├─ export_presets.cfg         Windows Desktop 导出预设（embedded PCK）
├─ src/
│  ├─ main.gd / main.tscn     主控制器：世界、玩家、相机、UI、音频、暂停、设置
│  ├─ world/                  world.gd、terrain.gd、forest.gd、lifts.gd、decor.gd、props.gd
│  ├─ player/                 snowboarder.gd、camera_rig.gd、rider_model.gd、snow_tracks.gd
│  ├─ audio/audio_manager.gd  动态混音、循环环境音与事件音
│  ├─ ui/game_ui.gd           自绘 HUD、暂停菜单、画质/音量/返回山顶/退出
│  └─ shaders/                地形、天空、雪痕等着色器
├─ data/                      高度场、雪道标签、地形掩码、远山高度、世界/植被/缆车数据
├─ assets/                    textures/、audio/、fonts/、icons/
├─ tools/                     世界/贴图/音频/地图生成脚本
├─ tests/                     自动化验收测试脚本
├─ docs/                      trail_map.png 等文档图
├─ screenshots/               实际运行截图与测试记录
├─ build/windows/             Windows 可执行程序
├─ README.md                  项目说明与验收结果
├─ BUILD.md                   本文件
└─ THIRD_PARTY_NOTICES.md     字体/引擎许可说明
```

## 3. 编辑 / 运行工程

需要 **Godot 4.5.2-stable（标准版，非 .NET）**。本仓库开发时使用的可执行文件位于 `_tools/Godot_v4.5.2-stable_win64_console.exe`（不随最终发布包强制携带，可自行从 godotengine.org 下载同版本）。

```powershell
# 在工程目录下运行（必须为 Vulkan Forward+ 窗口，不能 --headless 渲染画面）
& .\_tools\Godot_v4.5.2-stable_win64_console.exe --path . --resolution 1600x900

# 或在编辑器中打开
& .\_tools\Godot_v4.5.2-stable_win64.exe --path . --editor
```

主场景：`res://src/main.tscn`。首次打开会导入贴图/字体；命令行可先执行 `--headless --path . --import`。

## 4. 重新生成资源（可选）

所有核心资源均已生成并保存在仓库中；重新生成是确定性的，种子固定。

环境：Python 3.11+、`numpy`、`scipy`、`Pillow`（开发时使用 Python 3.14 / numpy 2.5 / scipy 1.18 / Pillow 13）。

```powershell
# 4×4km 高度场、12 条雪道、3 条缆车、村庄/设施/雪道指示、森林 16,500 棵、岩石、雪道地图
python tools/generate_world.py

# 23 张 1024×1024 程序化 PBR 贴图
python tools/gen_textures.py

# 22 个 WAV 音效（约 18MB）
python tools/gen_audio.py

# 应用图标
python tools/make_icon.py
```

生成完成后执行 `--headless --import`。注意：`generate_world.py` 会同时更新 `data/` 与 `docs/trail_map.png`。

## 5. 自动化测试

测试均直接运行真实游戏主场景（`src/main.tscn`），不是 mock：

```powershell
$godot = ".\_tools\Godot_v4.5.2-stable_win64_console.exe"

# 核心滑行手感冒烟（W 加速 / A 压刃 / S 刹停 / 停稳后 W 重新出发）
& $godot --path . --resolution 1600x900 res://tests/test_smoke.tscn

# 三条缆车：自动上椅 → 实际沿钢索移动 → 自动下椅 + 过塔架事件
& $godot --path . --resolution 1600x900 res://tests/test_lifts.tscn

# 12 条雪道自动驾驶（仅 W/A/S/D）实际滑完全程
& $godot --path . --resolution 1600x900 res://tests/test_trails.tscn

# 连续两次完整循环：峰顶 → 6 号道 → 4 号道 → 主缆车 → 峰顶
& $godot --path . --resolution 1600x900 res://tests/test_loop.tscn

# 碰撞/防护网/受困自动恢复、暂停、画质、音量、音频加载
& $godot --path . --resolution 1600x900 res://tests/test_robustness.tscn

# 画质档位与性能采样（建议 1920×1080 下运行）
& $godot --path . --resolution 1920x1080 res://tests/test_quality_perf.tscn

# 极速、转弯半径、制动距离量化
& $godot --path . --resolution 1600x900 res://tests/test_physics.tscn

# 重拍 README 展示图（约 35 秒；会覆盖 screenshots/final_*.png 等）
& $godot --path . --resolution 1600x900 --quit-after 8000 res://tests/hero_shots.tscn
```

`--quit-after` 可用于防止脚本异常时窗口常驻，例如 `--quit-after 30000`。

## 6. 导出 Windows 可执行程序

需要同版本的 Windows 导出模板（`windows_release_x86_64.exe` 等），Godot 会在 `%APPDATA%\Godot\export_templates\4.5.2.stable\` 查找，或在编辑器的“管理导出模板”中安装。

```powershell
New-Item -ItemType Directory -Force build\windows | Out-Null
& .\_tools\Godot_v4.5.2-stable_win64_console.exe --headless --path . `
  --export-release "Windows Desktop" "build/windows/AlpineSnowboard.exe"
```

导出后：

- `build/windows/AlpineSnowboard.exe`（内嵌 PCK；可直接复制到其他 Windows 机器）
- 本交付的 `build/windows/` 另含 `使用说明.txt`；根目录 `启动 Alpine Snowboard.bat` 可直接启动导出程序。
- 本工程 `export_presets.cfg` 排除了 `tests/`、`tools/`、`docs/`、`screenshots/`、`_tools/`、`build/`，并通过 `include_filter` 显式保留 `data/*.bin`、`data/*.json`、`data/terrain_mask.png`、音频原始 WAV、字体、图标。

本次交付另打包了：

- `build/AlpineSnowboard-win64.zip` — 玩家便携包（exe、启动脚本、使用说明、README、第三方便携声明、雪道图、5 张展示图）。
- `build/AlpineSnowboard-source.zip` — 完整工程源码与资源（不包含 `_tools/` 编辑器二进制、`build/`、`.godot/` 导入缓存）。

重新打包可在项目根目录执行（PowerShell）：

```powershell
# 玩家包
$stage = "build\_stage\AlpineSnowboard"
New-Item -ItemType Directory -Force "$stage\docs", "$stage\screenshots" | Out-Null
Copy-Item "build\windows\AlpineSnowboard.exe" "$stage\AlpineSnowboard.exe"
Copy-Item "build\windows\使用说明.txt" "$stage\使用说明.txt"
Copy-Item README.md, THIRD_PARTY_NOTICES.md $stage
Copy-Item docs\trail_map.png "$stage\docs\trail_map.png"
Copy-Item screenshots\final_summit.png, screenshots\final_forest.png, screenshots\final_lift_ride.png, screenshots\final_base.png, screenshots\final_pause.png "$stage\screenshots"
Compress-Archive -Path "$stage\*" -DestinationPath "build\AlpineSnowboard-win64.zip" -Force

# 源码包
robocopy . "build\_stage\source\AlpineSnowboard" /E /XD _tools build .godot
Compress-Archive -Path "build\_stage\source\AlpineSnowboard\*" -DestinationPath "build\AlpineSnowboard-source.zip" -Force
Remove-Item "build\_stage" -Recurse -Force
```

## 7. 运行配置与画质

- 默认窗口 1600×900，可用窗口边框缩放；`F11` 切换全屏。
- 画质档位：`低`（3D 缩放 0.8、关闭 MSAA、阴影 150m、远景树/岩石距离缩短）、`中`（0.92、MSAA 2x、240m）、`高`（1.0、MSAA 4x、360m，默认）、`极高`（1.0、MSAA 4x、520m、最大 LOD 范围）。
- 档位在暂停菜单中切换并自动保存；`alpine_snowboard.cfg` 同时保存主音量。

## 8. 已知边界

- 物理为针对单板滑行体验调校的固定步长运动学/受力模型（重力沿坡分量、摩擦、空气阻力、压刃抓地、侧滑、速度相关转弯半径、横向制动），并非对雪板/人体刚体的全物理模拟；不包含跳跃/空中技巧，这是需求所限。
- 音频为数学合成；不同声卡/耳机的实际听感可能不同，本环境未能进行人工主观听音，仅做了波形、频谱、响度与混音余量分析。
- 在本机 RTX 5060 Laptop / 1600×900 / 高画质下实测帧率见 README；其他硬件需按实际性能选择档位。
- 尚未在实体 Windows 10 机器上逐项回归；开发环境为 Windows 11 风格桌面 + Vulkan Forward+。可执行程序不依赖编辑器或外部服务器。
