extends Node3D
var t := 0.0
func _ready() -> void:
    var env := Environment.new()
    env.background_mode = Environment.BG_SKY
    var sky := Sky.new()
    var sm := ProceduralSkyMaterial.new()
    sm.sky_top_color = Color(0.15,0.38,0.72); sm.sky_horizon_color = Color(0.82,0.88,0.94)
    sm.ground_bottom_color = Color(0.6,0.65,0.72); sm.ground_horizon_color = Color(0.82,0.88,0.94)
    sky.sky_material = sm; env.sky = sky
    env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
    env.tonemap_mode = Environment.TONE_MAPPER_ACES
    var we := WorldEnvironment.new(); we.environment = env; add_child(we)
    var cam := Camera3D.new(); cam.position = Vector3(0,1.6,4); add_child(cam); cam.current = true
    var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-38,32,0); sun.light_energy=1.5; sun.shadow_enabled=true; add_child(sun)
    var ground := MeshInstance3D.new(); var pm := PlaneMesh.new(); pm.size=Vector2(40,40); ground.mesh=pm
    var mat := StandardMaterial3D.new(); mat.albedo_color=Color(0.9,0.93,0.97); mat.roughness=0.75; ground.material_override=mat; add_child(ground)
    var box := MeshInstance3D.new(); var bm := BoxMesh.new(); bm.size=Vector3(1,1,1); box.mesh=bm; box.position=Vector3(0,0.5,0)
    var bmat := StandardMaterial3D.new(); bmat.albedo_color=Color(0.95,0.35,0.12); bmat.roughness=0.4; box.material_override=bmat; add_child(box)
    $Label.text = "Alpine Snowboard — 渲染测试"
func _process(delta: float) -> void:
    t += delta
    if t > 2.0:
        await RenderingServer.frame_post_draw
        var img := get_viewport().get_texture().get_image()
        img.save_png("res://screenshots/smoke.png")
        print("SMOKE_OK ", img.get_size(), " renderer=", RenderingServer.get_current_rendering_method(), " adapter=", RenderingServer.get_video_adapter_name())
        get_tree().quit()
