# Third-Party Notices / 第三方资源声明

《Alpine Snowboard · 晶峰雪场》中的所有 3D 模型、地形、雪道、缆车、建筑、程序化贴图、音效、界面图形、地图与代码均由本项目自行创作或由项目内脚本生成，未使用第三方模型、图片、音乐或音效素材。

## 字体（SIL Open Font License 1.1）

- **Noto Sans SC** — © Google LLC / Adobe，SIL Open Font License 1.1。
  许可全文见 `assets/fonts/NotoSansSC-OFL.txt`；来源：Google Fonts (`google/fonts` 仓库，`ofl/notosanssc`)。
- **Barlow Condensed** — © The Barlow Project Authors，SIL Open Font License 1.1。
  许可全文见 `assets/fonts/BarlowCondensed-OFL.txt`；来源：Google Fonts (`google/fonts` 仓库，`ofl/barlowcondensed`)。

## 游戏引擎与运行时

- **Godot Engine 4.5.2-stable** — © Juan Linietsky, Ariel Manzur and contributors，MIT License。
  https://godotengine.org/license — 游戏通过 Godot Engine 官方 Windows 导出模板构建；Godot 的 MIT 许可要求随分发保留版权与许可声明。Godot 引擎源码与许可全文见 https://github.com/godotengine/godot/blob/4.5.2-stable/LICENSE.txt
- **Vulkan / 显卡驱动** — 由用户系统提供，不随本项目分发。

## 开发期工具（不随游戏分发）

- Python 3、NumPy、SciPy、Pillow：用于离线生成高度场、贴图、音频以及测试分析。
- Godot Engine 4.5.2 编辑器与 Windows 导出模板：用于运行测试与打包。

## 说明

- 所有音频均为 `tools/gen_audio.py` 通过数学合成生成的原创音效，不含第三方采样或受版权保护的音乐；游戏不播放背景音乐。
- 所有贴图均为 `tools/gen_textures.py` 程序化生成的原创素材。
- `docs/trail_map.png`、`screenshots/` 内画面均由本项目运行时或本项目脚本产生。
