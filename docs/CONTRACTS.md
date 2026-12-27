# Alpine Snowboard — 模块接口约定（开发协作）

世界约定：1 unit = 1 m；+X 向东，+Y 向上，+Z 向南（山脚方向）。玩家默认从北侧山顶向南滑下。
角色/模型局部坐标：+Y 向上，**-Z 为前进方向**，+X 为角色右侧。节点 `rotation.y = yaw`。

所有源码 UTF-8 无 BOM。不要修改 `project.godot`、`src/main.gd`、`data/world.json`、`data/lifts.json` 等主负责人文件。
运行 Godot 5.2 控制台版：`E:\DSH\AlpineSnowboard\_tools\Godot_v4.5.2-stable_win64_console.exe`。

## 1. 角色模型 `src/player/rider_model.gd`
`class_name RiderModel extends Node3D`

- 正常滑雪模式：节点原点 = 单板底面中心与雪面的接触点；板头朝 -Z；板长约 1.54 m，宽 0.29 m；人物约 1.78 m 高，比例自然写实。
- 乘坐缆车模式：节点原点 = 吊椅座面中心；`seated=true` 时人物坐在原点，腿前屈、单板悬挂脚下。
- 外观：现代滑雪服（深青色/墨绿外壳 + 暖橙色拉链/肩部细节）、炭灰雪裤、深色头盔、雪镜（暖色反光镜片）、手套、雪靴、固定器、单板（深色木纹/炭黑板底或板面 + 奶油色/橙色图案）。不使用卡通/低多边形玩具感；使用平滑倒角、圆润分段、PBR 材质与细节。
- 公共变量（主控制器每帧写入，模型自己的 `_process` 负责平滑与骨骼/部件动画）：
  - `lean: float`：-1 左倾 .. +1 右倾（+1 表示右转/D，身体和板向右侧压低）
  - `crouch: float`：0 站立 .. 1 深度下压（W 加速时）
  - `brake: float`：0..1 横板刹车姿态
  - `speed_factor: float`：0..1（0 静止，1 高速）
  - `steer: float`：-1 左 .. +1 右
  - `seated: bool`：是否坐在缆车上
  - `airborne: bool`（保留，恒 false 即可）
  - `recovering: bool`（可选，撞障碍短暂失衡；不强制实现）
- `_process(delta)` 内部平滑并驱动动画：滑行、屈膝、加速下压、左右倾斜压刃、横板刹车、静止等待、缆车坐姿（轻微摆腿/身体随吊椅晃动可接受）。不要依赖外部动画文件或主场景。
- 所有几何/材质必须由脚本程序化创建（可读取 `res://assets/textures/` 中已有贴图；若文件不存在须有回退）。不能引用尚不存在的节点/资源。
- 自测：`tests/test_rider.tscn` 独立的带灯光、地台场景，能通过 `--path` 运行，至少用代码保存一张 `screenshots/rider_test.png` 并退出；测试自己的脚本零报错。

## 2. 界面 `src/ui/game_ui.gd`
`class_name GameUI extends CanvasLayer`

- 全简体中文；透明、克制、现代高山度假村风格。字体：`res://assets/fonts/NotoSansSC-Variable.ttf`、`BarlowCondensed-SemiBold.ttf`。配色：雪白、冰蓝、深岩灰，少量暖橙点缀；难度色：蓝 `#2f8cff`、红 `#e5483d`、黑 `#141a22`。
- 信号：`resume_requested`、`restart_requested`、`quit_requested`、`quality_changed(level: int)`、`volume_changed(value: float)`。
- 公共方法：
  - `set_hud(data: Dictionary)`：键：`speed_kmh: float`、`altitude: float`、`trail_name: String`、`trail_number: int`、`trail_en: String`、`difficulty: String`（"初级"/"中级"/"高级"）、`difficulty_key: String`（"blue"/"red"/"black"）、`on_trail: bool`、`lift_name: String`、`mode: String`（"ski"/"lift_wait"/"lift_ride"/"recover"）、`hint: String`、`hint_visible: bool`、`fps: int`、`auto_recover_text: String`。
  - `set_paused(paused: bool)`：显示/隐藏暂停菜单。
  - `show_intro(title: String, subtitle: String)`：启动时自动淡出的小型标题卡（不拦截输入）。
  - `notify(text: String, seconds: float = 2.5)`：顶部/中央轻量提示。
  - `get_quality() -> int`（0低/1中/2高/3极高，默认2）、`get_volume() -> float`（0..1，默认0.8）。
  - `apply_settings(quality: int, volume: float)`。
- HUD 只保留必要信息：左上雪道名+编号+难度+海拔；右下大号速度 km/h；极简底栏提示（W/S/A/D）；右上小号 FPS（可低调）；顶部临时通知。不要积分/排名/任务/金币/成就/血条等。
- 暂停菜单（ESC 由主控制器处理唤起；UI 按钮自己发信号）：标题 ALPINE SNOWBOARD / 已暂停；按钮：继续游戏、返回山顶、画质设置（低/中/高/极高 分段选择）、音量设置（滑块）、退出游戏；另附四键操作说明。暂停时鼠标可见；恢复时由主控制器隐藏鼠标。暂停层 `process_mode = Node.PROCESS_MODE_ALWAYS`。
- 自测：`tests/test_ui.tscn` 独立展示正常 HUD + 暂停菜单，保存 `screenshots/ui_test.png` / `screenshots/ui_pause_test.png`，零报错。不要使用外部图片素材；可用自绘、矢量/字符、样式盒。

## 3. 程序化音效 `src/audio/audio_manager.gd` + `tools/gen_audio.py`
`class_name AudioManager extends Node`

- 生成并播放 100% 自制 WAV 素材到 `assets/audio/`。无背景音乐。
- 公共方法：
  - `set_volume(v: float)`（0..1 主音量，实时生效）
  - `set_quality(level: int)`（低/中/高/极高；低档可关闭部分叠加层）
  - `update_state(s: Dictionary)`：键 `speed_mps: float`、`braking: float 0..1`、`carving: float 0..1`、`offpiste: float 0..1`、`grounded: bool`、`altitude: float`、`mode: String`（"ski"/"lift_wait"/"lift_ride"/"recover"）、`lift_name: String`、`in_forest: float 0..1`、`near_lift: float 0..1`。每帧调用。
  - `on_lift_event(kind: String)`：`"tower"`（经过塔架滑轮）、`"board"`（上椅）、`"arrive"`（到站）、`"motor_start"`。
  - `play_ui(kind: String = "click")`。
- 动态混音：雪面滑行声随速度/压刃/野雪变化；横板刹车明显切雪/刮雪；风声随速度与海拔增强；森林环境声；山顶风；缆车电机/钢索/过塔架滑轮；过塔架事件由游戏主控调用。
- `tools/gen_audio.py` 用 numpy/scipy 合成（噪声整形、滤波、包络、颗粒、低频等），输出无爆音、响度合适的 16-bit 44.1 kHz 立体声 WAV；循环素材首尾交叉淡化或无缝。附 `tools/gen_audio.py` 可重复运行。
- 不修改主项目配置；`tests/test_audio.gd` 可以 headless 运行验证资源存在、可加载、AudioManager 正常更新并退出。

## 4. 程序化贴图 `tools/gen_textures.py` → `assets/textures/`
生成可无缝平铺的 PBR 贴图（1024×1024 PNG，除说明外）：
- `snow_albedo.png`、`snow_normal.png`、`snow_roughness.png`：细粒自然积雪/风蚀雪面；albedo 近白偏冷（230–250），normal 细微起伏，roughness 高（0.7–0.95 灰度）。
- `snow_groomed_albedo.png`、`snow_groomed_normal.png`：压雪车灯芯绒条纹（corduroy），条纹沿 V 方向（即贴图竖向/世界 Z 方向），横向重复约 36–48 条沟槽；albedo 略冷白，normal 沟槽清晰但克制。
- `rock_albedo.png`、`rock_normal.png`、`rock_roughness.png`：阿尔卑斯灰蓝色片麻岩/花岗岩，带层理、裂隙、矿物色差，不要像砖块/噪点；可无缝。
- `bark_albedo.png`、`bark_normal.png`：深棕灰云杉树皮纵向裂纹。
- `wood_albedo.png`、`wood_normal.png`：风化高山木屋深色落叶松木板（竖向板缝、木纹、节疤）。
- `plaster_albedo.png`、`plaster_normal.png`：暖白/米灰色灰泥墙，细微污渍与颗粒。
- `roof_albedo.png`、`roof_normal.png`：深色木瓦/石板屋顶（可有薄雪斑块）。
- `gondola_metal_albedo.png`（可选）或纯色材质即可。
- 额外可选：`trail_map` 由主负责人生成，不要覆盖。
要求：真实自然、低饱和、照片感而非卡通；各贴图颜色/粗糙度需能配合 Forward+ PBR 材质；提交生成脚本和 contact sheet `screenshots/textures_contact_sheet.png`（由脚本产出或另写小脚本），自己检查缩略图。

## 5. 场景设施 `src/world/props.gd`
`class_name AlpineProps`（静态/实例构造器均可，必须能被主世界调用；Node3D 局部原点在建筑基础地面中心，正面朝 -Z，+Y 向上）：
- 建议接口（可用 `static func build(kind: String, options: Dictionary = {}) -> Node3D`）：
  - `"chalet"`：欧式木屋（暖白灰泥底层 + 深色木板上层 + 双坡覆雪屋顶 + 木阳台 + 发光窗户 + 烟囱；尺寸约 9×7×7 m，可 options.scale）
  - `"restaurant"`：山顶餐厅/山间木屋（更大，带露台、暖窗；约 20×12×10 m）
  - `"service_center"`：山脚滑雪服务中心（现代阿尔卑斯木石+玻璃风格，约 20×10×12 m）
  - `"station"`：缆车上下站站房（可参数化 `length`、`lift_name`、`accent_color`、`is_top`；有覆雪屋顶、开放进站口、木梁、设备间、站名牌；约 16–24 m 长）
  - `"snow_cannon"`：造雪机（立柱/三脚架+炮筒，约 3m 高，带橙色/黄色细节）
  - `"snow_fence"`：橙色安全防护网，可参数化 `length`（沿 X 轴延伸，自动分跨立柱，约 1.6m 高）
  - `"signpost"`：多方向雪道指示牌（参数 `title`、`items: Array[{text,color,arrow,distance}]`；真实木柱+彩色箭头牌；用 Label3D 或 SubViewport 显示中文；不依赖外部字体文件缺失，字体用 `res://assets/fonts/NotoSansSC-Variable.ttf`）
  - `"piste_marker"`：雪道边界标杆（橙/黑相间或按难度颜色，约 1.8m，带反光条）
  - `"summit_cross"`：山顶十字架/峰顶标（约 8m 高）可选项
  - `"arch"`：缆车乘坐区入口拱门（可选）
  - `"village"`：远处小镇房屋组合（可选；主负责人也可自行放置 chalet）
- 材质建议读取 `assets/textures/` 的 `wood_*`, `plaster_*`, `roof_*`（如果不存在需有安全回退；主负责人会先生成 / 或这些贴图由贴图组并行产出，也可以仅用程序化颜色）。
- 造型要写实、有层次、有屋顶积雪、木梁/栏杆/窗框/暖色窗光等细节；避免纸盒感。性能和三角形数适中（每个 chalet < 15k tris）。
- 自测场景 `tests/test_props.tscn` 展示所有类型并保存 `screenshots/props_test.png`，零报错。
