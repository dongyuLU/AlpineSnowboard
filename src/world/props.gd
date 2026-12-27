class_name AlpineProps
extends RefCounted
## Alpine Snowboard — procedural alpine resort architecture & props.
##
## World conventions: 1 unit = 1 m, +Y up, front faces -Z. Every prop's local
## origin sits on the ground at the centre of its footprint. All geometry is
## batched into a single ArrayMesh (one surface per material) to keep draw calls
## and node counts low; warm windows are emissive; sign text uses Label3D with
## Noto Sans SC / Barlow Condensed and is NEVER double-sided (so it can't mirror).
##
## Public API:
##   AlpineProps.build(kind, options := {}) -> Node3D
##   AlpineProps.build_village(options := {}) -> Node3D
##   AlpineProps.build_station_sign(lift_name := "GIPFELBAHN", is_top := true, accent := null, subtitle := "") -> Node3D
##   AlpineProps.build_ground(options := {}) -> MeshInstance3D   (snow stage, optional helper)
##   AlpineProps.list_kinds() -> PackedStringArray
##   AlpineProps.kind_exists(kind) -> bool
##
## Kinds: chalet, restaurant, service_center, station, snow_cannon, snow_fence,
##        signpost, piste_marker, summit_cross, arch, village, lift_chair, railing.
##
## Returned nodes carry meta: "kind", "tri_count", "front" ("-Z"); station and
## lift_chair also expose "lift_name", "is_top", "grip_offset" helpers.

const FRONT := "-Z"
const TEX_DIR := "res://assets/textures/"
const FONT_CJK := "res://assets/fonts/NotoSansSC-Variable.ttf"
const FONT_LATIN := "res://assets/fonts/BarlowCondensed-SemiBold.ttf"

const PALETTE := {
    "blue": Color("#2f8cff"),
    "red": Color("#e5483d"),
    "black": Color("#151b23"),
    "green": Color("#2fa66a"),
    "orange": Color("#ef7d25"),
    "yellow": Color("#f2c23a"),
    "white": Color("#f5f2ea"),
    "teal": Color("#1e8f92"),
}

const KIND_LIST: Array[String] = [
    "chalet", "restaurant", "service_center", "station", "snow_cannon",
    "snow_fence", "signpost", "piste_marker", "summit_cross", "arch",
    "village", "lift_chair", "railing",
]

# ---------------------------------------------------------------------------
#  Caches (shared between all props / all buildings)
# ---------------------------------------------------------------------------
static var _mat_cache: Dictionary = {}
static var _tex_cache: Dictionary = {}
static var _proc_cache: Dictionary = {}
static var _proc_norm_cache: Dictionary = {}
static var _font_cache: Dictionary = {}

# ---------------------------------------------------------------------------
#  Batch: accumulates triangles per material key, commits one merged mesh
# ---------------------------------------------------------------------------
class Batch:
    var surfaces: Dictionary = {}
    var tris: int = 0

    func tool(key: String) -> SurfaceTool:
        var t: SurfaceTool = surfaces.get(key)
        if t == null:
            t = SurfaceTool.new()
            t.begin(Mesh.PRIMITIVE_TRIANGLES)
            surfaces[key] = t
        return t

    func commit(root: Node3D, cast_shadow: bool = true, node_name: String = "MergedMesh") -> MeshInstance3D:
        if surfaces.is_empty():
            return null
        var mesh := ArrayMesh.new()
        mesh.resource_name = node_name
        for key in surfaces.keys():
            var st: SurfaceTool = surfaces[key]
            # NOTE: keep meshes non-indexed; indexing+generate_tangents() produced
            # corrupted diagonal triangles with duplicate-vertex dedup in 4.5.2.
            var arr: Array = st.commit_to_arrays()
            if arr.is_empty():
                continue
            var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
            if verts.is_empty():
                continue
            var idx: int = mesh.get_surface_count()
            mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
            mesh.surface_set_material(idx, AlpineProps._material(str(key)))
        var mi := MeshInstance3D.new()
        mi.name = node_name
        mi.mesh = mesh
        if cast_shadow:
            mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
        else:
            mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
        mi.extra_cull_margin = 1.5
        root.add_child(mi)
        return mi


# ===========================================================================
#  PUBLIC API
# ===========================================================================
static func list_kinds() -> PackedStringArray:
    return PackedStringArray(KIND_LIST)


static func kind_exists(kind: String) -> bool:
    return KIND_LIST.has(kind.strip_edges().to_lower())


## Releases the shared material / texture / font caches. Call when tearing
## down a scene (useful before quitting so the renderer shuts down cleanly).
static func clear_caches() -> void:
    _mat_cache.clear()
    _tex_cache.clear()
    _proc_cache.clear()
    _proc_norm_cache.clear()
    _font_cache.clear()


static func build(kind: String, options: Dictionary = {}) -> Node3D:
    var k: String = kind.strip_edges().to_lower()
    match k:
        "chalet", "house", "cabin":
            return _build_chalet(options)
        "restaurant", "inn", "gipfelstube":
            return _build_restaurant(options)
        "service_center", "service", "servicecentre", "ski_service":
            return _build_service_center(options)
        "station", "lift_station", "gondola_station":
            return _build_station(options)
        "snow_cannon", "snowgun", "snow_gun", "cannon":
            return _build_snow_cannon(options)
        "snow_fence", "fence", "safety_fence":
            return _build_snow_fence(options)
        "signpost", "sign_post", "trail_sign":
            return _build_signpost(options)
        "piste_marker", "marker", "boundary_marker":
            return _build_piste_marker(options)
        "summit_cross", "cross", "gipfelkreuz":
            return _build_summit_cross(options)
        "arch", "entrance_arch", "boarding_arch":
            return _build_arch(options)
        "village", "hamlet":
            return build_village(options)
        "lift_chair", "chairlift_chair", "chair":
            return _build_lift_chair(options)
        "railing", "platform_railing":
            return _build_railing(options)
        "snow_ground", "ground":
            return build_ground(options)
    push_warning("AlpineProps.build: unknown kind '%s' — falling back to 'chalet'" % kind)
    return _build_chalet(options)


## Snow stage helper: gently undulating snow sheet centred on origin (top at y=0).
## Used by tests and handy for isolated showcases; the main world normally uses
## its own terrain. options: size (Vector2), grid (int), mounds (float), seed (int).
static func build_ground(options: Dictionary = {}) -> MeshInstance3D:
    var size: Vector2 = options.get("size", Vector2(120.0, 90.0))
    var grid: int = int(options.get("grid", 44))
    var mound_amp: float = float(options.get("mounds", 0.0))
    var rng := RandomNumberGenerator.new()
    rng.seed = int(options.get("seed", 17))
    var nx: int = maxi(grid, 2)
    var nz: int = maxi(int(round(grid * size.y / maxf(size.x, 0.001))), 2)
    var verts := PackedVector3Array()
    var norms := PackedVector3Array()
    var uvs := PackedVector2Array()
    var idx := PackedInt32Array()
    var hmap := PackedFloat32Array()
    hmap.resize((nx + 1) * (nz + 1))
    for iz in range(nz + 1):
        for ix in range(nx + 1):
            var x: float = (float(ix) / nx - 0.5) * size.x
            var z: float = (float(iz) / nz - 0.5) * size.y
            var h: float = 0.0
            if mound_amp > 0.0:
                # low rolling drifts; flatten strongly in the central stage area
                var r: float = Vector2(x / (size.x * 0.5), z / (size.y * 0.5)).length()
                var falloff: float = smoothstep(0.35, 1.0, r)
                h = falloff * mound_amp * (0.55 + 0.45 * sin(x * 0.115 + 0.7) * cos(z * 0.093 - 0.4))
                h += falloff * (rng.randf() - 0.5) * mound_amp * 0.18
            hmap[iz * (nx + 1) + ix] = h
            verts.append(Vector3(x, h, z))
            uvs.append(Vector2(x, z))
    for iz in range(nz + 1):
        for ix in range(nx + 1):
            var hl: float = hmap[iz * (nx + 1) + maxi(ix - 1, 0)]
            var hr: float = hmap[iz * (nx + 1) + mini(ix + 1, nx)]
            var hd: float = hmap[maxi(iz - 1, 0) * (nx + 1) + ix]
            var hu: float = hmap[mini(iz + 1, nz) * (nx + 1) + ix]
            var dx: float = (hr - hl) / (2.0 * size.x / nx)
            var dz: float = (hu - hd) / (2.0 * size.y / nz)
            norms.append(Vector3(-dx, 1.0, -dz).normalized())
    for iz in range(nz):
        for ix in range(nx):
            var a: int = iz * (nx + 1) + ix
            var b: int = a + 1
            var c: int = a + (nx + 1)
            var d: int = c + 1
            # front faces in Godot are clockwise -> cross must point opposite to normal (+Y)
            idx.append_array([a, b, c, b, d, c])
    var arrays: Array = []
    arrays.resize(Mesh.ARRAY_MAX)
    arrays[Mesh.ARRAY_VERTEX] = verts
    arrays[Mesh.ARRAY_NORMAL] = norms
    arrays[Mesh.ARRAY_TEX_UV] = uvs
    arrays[Mesh.ARRAY_INDEX] = idx
    var mesh := ArrayMesh.new()
    mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
    mesh.surface_set_material(0, _material("snow"))
    var mi := MeshInstance3D.new()
    mi.name = "SnowGround"
    mi.mesh = mesh
    mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
    return mi


# ===========================================================================
#  Materials & textures
# ===========================================================================
static func _load_external_tex(file_name: String) -> Texture2D:
    if _tex_cache.has(file_name):
        return _tex_cache[file_name]
    var t: Texture2D = null
    var path: String = TEX_DIR + file_name
    if FileAccess.file_exists(path):
        if FileAccess.file_exists(path + ".import") and ResourceLoader.exists(path):
            var res: Variant = load(path)
            if res is Texture2D:
                t = res
        if t == null:
            var abs_path: String = ProjectSettings.globalize_path(path)
            var img: Image = Image.load_from_file(abs_path)
            if img != null:
                if img.is_compressed():
                    img.decompress()
                if not img.has_mipmaps():
                    img.generate_mipmaps()
                t = ImageTexture.create_from_image(img)
    _tex_cache[file_name] = t
    return t


static func _material(key: String) -> Material:
    if _mat_cache.has(key):
        return _mat_cache[key]
    var m: StandardMaterial3D = null
    if key.begins_with("paint:"):
        var pc: Color = Color.from_string(key.substr(6), Color(0.8, 0.8, 0.8))
        m = StandardMaterial3D.new()
        m.albedo_color = pc
        m.roughness = 0.52
        m.metallic = 0.05
        m.metallic_specular = 0.45
    elif key.begins_with("net:"):
        var nc: Color = Color.from_string(key.substr(4), Color("#ef7d25"))
        m = StandardMaterial3D.new()
        m.albedo_color = nc
        m.albedo_texture = _proc_net_texture()
        m.roughness = 0.72
        m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
        m.cull_mode = BaseMaterial3D.CULL_DISABLED
        m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
        m.uv1_scale = Vector3(1.0 / 0.30, 1.0 / 0.30, 1.0)
    elif key.begins_with("piste:"):
        var cc: Color = Color.from_string(key.substr(6), Color("#ef7d25"))
        m = StandardMaterial3D.new()
        m.albedo_color = cc
        m.roughness = 0.36
        m.metallic = 0.05
        m.rim_enabled = true
        m.rim = 0.2
    else:
        m = _named_material(key)
    m.resource_name = key
    _mat_cache[key] = m
    return m


static func _named_material(key: String) -> StandardMaterial3D:
    var m := StandardMaterial3D.new()
    match key:
        "wood":
            _tex_mat(m, "wood_albedo.png", "wood_normal.png", "wood", Color(0.30, 0.205, 0.135), Color(0.94, 0.88, 0.82), 2.4, 0.80, 0.85)
        "wood_light":
            _tex_mat(m, "wood_albedo.png", "wood_normal.png", "wood", Color(0.50, 0.36, 0.225), Color(1.22, 1.08, 0.90), 2.4, 0.74, 0.7)
        "wood_dark":
            _tex_mat(m, "wood_albedo.png", "wood_normal.png", "wood", Color(0.115, 0.078, 0.052), Color(0.52, 0.45, 0.40), 2.4, 0.82, 0.9)
        "plaster":
            _tex_mat(m, "plaster_albedo.png", "plaster_normal.png", "plaster", Color(0.86, 0.815, 0.725), Color(1.0, 0.965, 0.90), 2.6, 0.93, 0.45)
        "plaster_warm":
            _tex_mat(m, "plaster_albedo.png", "plaster_normal.png", "plaster", Color(0.82, 0.74, 0.61), Color(0.96, 0.89, 0.79), 2.6, 0.93, 0.45)
        "stone":
            _tex_mat(m, "rock_albedo.png", "rock_normal.png", "stone", Color(0.40, 0.395, 0.38), Color(0.82, 0.82, 0.83), 2.0, 0.90, 0.9)
        "stone_dark":
            _tex_mat(m, "rock_albedo.png", "rock_normal.png", "stone", Color(0.24, 0.245, 0.25), Color(0.50, 0.52, 0.56), 1.8, 0.90, 0.95)
        "roof":
            _tex_mat(m, "roof_albedo.png", "roof_normal.png", "roof", Color(0.185, 0.155, 0.13), Color(0.90, 0.89, 0.88), 2.0, 0.86, 0.9)
        "snow":
            _tex_mat(m, "snow_albedo.png", "snow_normal.png", "snow", Color(0.905, 0.935, 0.985), Color(0.985, 0.99, 1.0), 2.8, 0.82, 0.4)
        "snow_fresh":
            _tex_mat(m, "snow_albedo.png", "snow_normal.png", "snow", Color(0.925, 0.95, 0.995), Color(1.0, 1.0, 1.0), 2.2, 0.78, 0.35)
        "concrete":
            m.albedo_color = Color(0.56, 0.56, 0.545)
            m.roughness = 0.9
            m.albedo_texture = _proc_detail_tex("plaster")
            m.uv1_scale = Vector3(1.0 / 2.2, 1.0 / 2.2, 1.0)
        "metal_dark":
            m.albedo_color = Color(0.105, 0.115, 0.13)
            m.metallic = 0.72
            m.roughness = 0.44
        "metal_steel":
            m.albedo_color = Color(0.50, 0.53, 0.57)
            m.metallic = 0.85
            m.roughness = 0.34
        "metal_galv":
            m.albedo_color = Color(0.66, 0.69, 0.72)
            m.metallic = 0.78
            m.roughness = 0.42
        "steel_blue":
            m.albedo_color = Color(0.20, 0.26, 0.32)
            m.metallic = 0.7
            m.roughness = 0.46
        "roof_metal":
            m.albedo_color = Color(0.105, 0.13, 0.16)
            m.metallic = 0.55
            m.roughness = 0.42
        "brass":
            m.albedo_color = Color(0.76, 0.55, 0.22)
            m.metallic = 0.92
            m.roughness = 0.28
        "iron":
            m.albedo_color = Color(0.065, 0.062, 0.06)
            m.metallic = 0.6
            m.roughness = 0.55
        "cream":
            m.albedo_color = Color(0.83, 0.79, 0.68)
            m.roughness = 0.55
            m.albedo_texture = _proc_detail_tex("wood")
            m.uv1_scale = Vector3(1.0 / 1.4, 1.0 / 1.4, 1.0)
        "black":
            m.albedo_color = Color(0.035, 0.037, 0.042)
            m.roughness = 0.6
        "rubber":
            m.albedo_color = Color(0.03, 0.031, 0.034)
            m.roughness = 0.86
        "cushion":
            m.albedo_color = Color(0.055, 0.075, 0.095)
            m.roughness = 0.78
            m.albedo_texture = _proc_detail_tex("plaster")
            m.uv1_scale = Vector3(1.0 / 0.6, 1.0 / 0.6, 1.0)
        "shutter":
            m.albedo_color = Color(0.052, 0.118, 0.086)
            m.roughness = 0.60
            m.albedo_texture = _proc_detail_tex("wood")
            m.normal_enabled = true
            m.normal_texture = _proc_normal_tex("wood")
            m.normal_scale = 0.55
            m.uv1_scale = Vector3(1.0 / 1.2, 1.0 / 1.2, 1.0)
        "shutter_red":
            m.albedo_color = Color(0.31, 0.072, 0.050)
            m.roughness = 0.60
            m.albedo_texture = _proc_detail_tex("wood")
            m.normal_enabled = true
            m.normal_texture = _proc_normal_tex("wood")
            m.normal_scale = 0.55
            m.uv1_scale = Vector3(1.0 / 1.2, 1.0 / 1.2, 1.0)
        "window_warm":
            m.albedo_color = Color(0.95, 0.68, 0.38)
            m.roughness = 0.28
            m.emission_enabled = true
            m.emission = Color(1.0, 0.63, 0.30)
            m.emission_energy_multiplier = 2.3
            m.rim_enabled = true
            m.rim = 0.15
        "window_amber":
            m.albedo_color = Color(0.95, 0.6, 0.3)
            m.roughness = 0.3
            m.emission_enabled = true
            m.emission = Color(1.0, 0.52, 0.2)
            m.emission_energy_multiplier = 1.8
        "window_dim":
            m.albedo_color = Color(0.72, 0.52, 0.32)
            m.roughness = 0.25
            m.emission_enabled = true
            m.emission = Color(1.0, 0.62, 0.32)
            m.emission_energy_multiplier = 0.85
        "window_dark":
            m.albedo_color = Color(0.035, 0.05, 0.065)
            m.roughness = 0.08
            m.metallic = 0.55
            m.metallic_specular = 0.7
        "lantern_glass":
            m.albedo_color = Color(1.0, 0.78, 0.45)
            m.roughness = 0.2
            m.emission_enabled = true
            m.emission = Color(1.0, 0.68, 0.32)
            m.emission_energy_multiplier = 4.2
        "reflector":
            m.albedo_color = Color(0.93, 0.94, 0.92)
            m.roughness = 0.22
            m.emission_enabled = true
            m.emission = Color(0.85, 0.9, 1.0)
            m.emission_energy_multiplier = 0.28
            m.rim_enabled = true
            m.rim = 0.3
        "ice":
            m.albedo_color = Color(0.76, 0.87, 0.95)
            m.roughness = 0.12
            m.metallic = 0.1
            m.emission_enabled = true
            m.emission = Color(0.55, 0.72, 0.9)
            m.emission_energy_multiplier = 0.16
            m.rim_enabled = true
            m.rim = 0.5
        "trail_blue":
            m.albedo_color = PALETTE["blue"]
            m.roughness = 0.46
            m.albedo_texture = _proc_detail_tex("wood")
            m.uv1_scale = Vector3(1.0 / 1.2, 1.0 / 1.2, 1.0)
        "trail_red":
            m.albedo_color = PALETTE["red"]
            m.roughness = 0.46
            m.albedo_texture = _proc_detail_tex("wood")
            m.uv1_scale = Vector3(1.0 / 1.2, 1.0 / 1.2, 1.0)
        "trail_black":
            m.albedo_color = PALETTE["black"]
            m.roughness = 0.44
            m.albedo_texture = _proc_detail_tex("wood")
            m.uv1_scale = Vector3(1.0 / 1.2, 1.0 / 1.2, 1.0)
        "trail_green":
            m.albedo_color = PALETTE["green"]
            m.roughness = 0.46
        "trail_orange":
            m.albedo_color = PALETTE["orange"]
            m.roughness = 0.46
        "cannon_yellow":
            m.albedo_color = Color(0.93, 0.64, 0.10)
            m.roughness = 0.38
            m.metallic = 0.22
            m.clearcoat_enabled = true
            m.clearcoat = 0.35
            m.clearcoat_roughness = 0.3
        "cannon_steel":
            m.albedo_color = Color(0.33, 0.35, 0.37)
            m.metallic = 0.7
            m.roughness = 0.42
        "cannon_dark":
            m.albedo_color = Color(0.09, 0.095, 0.105)
            m.metallic = 0.45
            m.roughness = 0.5
        "orange_paint":
            m.albedo_color = Color(0.92, 0.36, 0.075)
            m.roughness = 0.45
            m.metallic = 0.08
        "hazard":
            m.albedo_color = Color(0.94, 0.74, 0.1)
            m.roughness = 0.55
        "safety_tread":
            m.albedo_color = Color(0.78, 0.63, 0.13)
            m.roughness = 0.62
            m.albedo_texture = _proc_detail_tex("plaster")
            m.uv1_scale = Vector3(3.0, 3.0, 1.0)
        "foliage":
            m.albedo_color = Color(0.032, 0.075, 0.047)
            m.roughness = 0.93
            m.albedo_texture = _proc_detail_tex("plaster")
            m.uv1_scale = Vector3(1.5, 1.5, 1.0)
        _:
            m.albedo_color = Color(0.5, 0.5, 0.5)
            m.roughness = 0.7
    return m


static func _tex_mat(m: StandardMaterial3D, albedo_file: String, normal_file: String, proc_kind: String, fallback_color: Color, ext_tint: Color, tile: float, roughness: float, normal_scale: float) -> void:
    var at: Texture2D = _load_external_tex(albedo_file)
    var nt: Texture2D = _load_external_tex(normal_file)
    if at != null:
        m.albedo_texture = at
        m.albedo_color = ext_tint
        if nt != null:
            m.normal_enabled = true
            m.normal_texture = nt
            m.normal_scale = normal_scale
    else:
        var pt: Texture2D = _proc_detail_tex(proc_kind)
        m.albedo_texture = pt
        m.albedo_color = fallback_color
        var pn: Texture2D = _proc_normal_tex(proc_kind)
        if pn != null:
            m.normal_enabled = true
            m.normal_texture = pn
            m.normal_scale = normal_scale * 0.85
    m.roughness = roughness
    m.metallic = 0.0
    m.metallic_specular = 0.42
    m.uv1_scale = Vector3(1.0 / tile, 1.0 / tile, 1.0)
    m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC


static func _proc_detail_tex(kind: String) -> Texture2D:
    if _proc_cache.has(kind):
        return _proc_cache[kind]
    var size: int = 256
    var img := Image.create(size, size, false, Image.FORMAT_RGB8)
    var noise := FastNoiseLite.new()
    noise.seed = 4821 + kind.hash()
    noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
    var rng := RandomNumberGenerator.new()
    rng.seed = 9931 + kind.hash()
    match kind:
        "wood":
            # vertical boards (8 across => 8 planks per 2.4 m tile) with stretched grain
            noise.frequency = 1.0
            for y in range(size):
                for x in range(size):
                    var plank: int = x / 32
                    var px: float = float(x % 32)
                    var pseed: float = float((plank * 577 + 31) % 97) / 97.0
                    var grain: float = 0.5 + 0.5 * sin(px * 0.55 + noise.get_noise_2d(x * 0.16, y * 0.035) * 5.0 + pseed * 6.0)
                    var fine: float = noise.get_noise_2d(x * 0.9, y * 0.07 + pseed * 90.0)
                    var v: float = 0.70 + 0.20 * grain + 0.10 * fine + (pseed - 0.5) * 0.14
                    if px < 2.6 or px > 29.6:
                        v *= 0.42 + 0.15 * rng.randf()
                    elif px < 5.0:
                        v *= 0.86
                    img.set_pixel(x, y, Color(clampf(v, 0.25, 1.0), clampf(v, 0.25, 1.0), clampf(v * 0.96, 0.25, 1.0)))
        "plaster":
            noise.frequency = 0.011
            for y in range(size):
                for x in range(size):
                    var n1: float = noise.get_noise_2d(x, y)
                    var n2: float = noise.get_noise_2d(x * 3.0 + 500.0, y * 3.0)
                    var v: float = 0.93 + n1 * 0.055 + n2 * 0.03 + (rng.randf() - 0.5) * 0.02
                    img.set_pixel(x, y, Color(clampf(v, 0.8, 1.0), clampf(v, 0.8, 1.0), clampf(v, 0.8, 1.0)))
        "roof":
            # overlapping slate / shingle rows
            noise.frequency = 0.02
            for y in range(size):
                var row: int = y / 32
                var ry: float = float(y % 32)
                for x in range(size):
                    var off: int = 23 if row % 2 == 1 else 0
                    var sx: int = (x + off) % 48
                    var col_id: int = int((x + off) / 48) + row * 7
                    var tone: float = float((col_id * 131 + 17) % 53) / 53.0
                    var v: float = 0.66 + tone * 0.26 + noise.get_noise_2d(x, y) * 0.12 - (ry / 32.0) * 0.12
                    if ry < 2.5 or sx < 2.0:
                        v *= 0.42
                    elif ry > 28.0:
                        v *= 0.82
                    v += (rng.randf() - 0.5) * 0.05
                    img.set_pixel(x, y, Color(clampf(v, 0.2, 1.0), clampf(v, 0.2, 1.0), clampf(v, 0.2, 1.0)))
        "stone":
            # irregular coursed ashlar blocks + mortar joints
            noise.frequency = 0.025
            var row_h: int = 42
            for y in range(size):
                var row: int = y / row_h
                var ry: float = float(y % row_h)
                var shift: int = (row * 53 + 13) % 78
                for x in range(size):
                    var xx: int = (x + shift) % size
                    var bw: int = 78 if row % 2 == 0 else 64
                    var bx: int = xx % bw
                    var b_id: int = xx / bw + row * 5
                    var bt: float = float((b_id * 97 + 29) % 71) / 71.0
                    var v: float = 0.64 + bt * 0.24 + noise.get_noise_2d(x * 0.8, y * 1.4) * 0.16 + noise.get_noise_2d(x * 2.5, y * 2.5) * 0.07
                    var joint: bool = ry < 3.5 or ry > row_h - 3.5 or bx < 3.5 or bx > bw - 3.5
                    if joint:
                        v = 0.22 + 0.1 * rng.randf()
                    elif ry < 7.0 or bx < 7.0:
                        v *= 1.08
                    img.set_pixel(x, y, Color(clampf(v, 0.12, 1.0), clampf(v, 0.12, 1.0), clampf(v * 0.98, 0.12, 1.0)))
        "snow":
            noise.frequency = 0.04
            for y in range(size):
                for x in range(size):
                    var n: float = noise.get_noise_2d(x, y)
                    var n2: float = noise.get_noise_2d(x * 4.0, y * 4.0)
                    var v: float = 0.925 + n * 0.045 + n2 * 0.028 + (rng.randf() - 0.5) * 0.018
                    if rng.randf() > 0.992:
                        v = 1.0
                    img.set_pixel(x, y, Color(clampf(v, 0.82, 1.0), clampf(v, 0.82, 1.0), clampf(v, 0.86, 1.0)))
        _:
            img.fill(Color(0.85, 0.85, 0.85))
    img.generate_mipmaps()
    var tex: ImageTexture = ImageTexture.create_from_image(img)
    _proc_cache[kind] = tex
    return tex


static func _proc_normal_tex(kind: String) -> Texture2D:
    if _proc_norm_cache.has(kind):
        return _proc_norm_cache[kind]
    if not _proc_cache.has(kind):
        return null
    var src: Image = (_proc_cache[kind] as ImageTexture).get_image()
    if src == null:
        return null
    if src.is_compressed():
        src.decompress()
    var size_x: int = src.get_width()
    var size_y: int = src.get_height()
    var out := Image.create(size_x, size_y, false, Image.FORMAT_RGB8)
    var strength: float = 2.0
    match kind:
        "stone": strength = 3.4
        "roof": strength = 2.8
        "wood": strength = 2.0
        "plaster": strength = 1.1
        "snow": strength = 0.9
    for y in range(size_y):
        var yu: int = (y - 1 + size_y) % size_y
        var yd: int = (y + 1) % size_y
        for x in range(size_x):
            var xl: int = (x - 1 + size_x) % size_x
            var xr: int = (x + 1) % size_x
            var hl: float = src.get_pixel(xl, y).r
            var hr: float = src.get_pixel(xr, y).r
            var hu: float = src.get_pixel(x, yu).r
            var hd: float = src.get_pixel(x, yd).r
            var nx: float = -(hr - hl) * strength
            var ny: float = (hd - hu) * strength
            var nz: float = 1.0
            var inv: float = 1.0 / sqrt(nx * nx + ny * ny + nz * nz)
            out.set_pixel(x, y, Color(nx * inv * 0.5 + 0.5, ny * inv * 0.5 + 0.5, nz * inv * 0.5 + 0.5))
    out.generate_mipmaps()
    var tex: ImageTexture = ImageTexture.create_from_image(out)
    _proc_norm_cache[kind] = tex
    return tex


static func _proc_net_texture() -> Texture2D:
    if _proc_cache.has("__net"):
        return _proc_cache["__net"]
    var size: int = 64
    var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
    for y in range(size):
        for x in range(size):
            var a: int = (x + y) % 16
            var b: int = (x - y + 64) % 16
            var on: bool = a < 3 or b < 3
            var shade: float = 0.92 + 0.08 * sin(float(x + y) * 0.7)
            img.set_pixel(x, y, Color(shade, shade, shade, 1.0 if on else 0.0))
    img.generate_mipmaps()
    var tex: ImageTexture = ImageTexture.create_from_image(img)
    _proc_cache["__net"] = tex
    return tex


# ===========================================================================
#  Fonts & Label3D helpers
# ===========================================================================
static func _get_font(kind: String = "cjk") -> Font:
    if _font_cache.has(kind):
        return _font_cache[kind]
    var base: Font = null
    var path: String = FONT_LATIN if kind == "latin" else FONT_CJK
    if ResourceLoader.exists(path):
        var res: Variant = load(path)
        if res is Font:
            base = res
    if base == null:
        var ff := FontFile.new()
        var global_path: String = ProjectSettings.globalize_path(path)
        if FileAccess.file_exists(global_path):
            var err: int = ff.load_dynamic_font(global_path)
            if err == OK:
                base = ff
    if base == null and kind == "latin":
        return _get_font("cjk")
    if base == null:
        base = ThemeDB.fallback_font
    var out: Font = base
    if kind == "cjk_bold":
        var fv := FontVariation.new()
        fv.base_font = _get_font("cjk")
        fv.variation_embolden = 0.55
        out = fv
    _font_cache[kind] = out
    return out


## Adds a Label3D whose front is the -Z side of `xf` (xf.basis rotates the text
## plane; xf.origin is the text centre). Label3D's default front is +Z, so the
## node is turned by PI around Y; double_sided is forced off so text never
## mirrors when viewed from behind.
## opts: font ("cjk"|"cjk_bold"|"latin"), px (raster px), outline, outline_color,
##       line_spacing, no_depth, align ("center"|"left"|"right"), width (m)
static func _label(parent: Node3D, text: String, xf: Transform3D, em: float, color: Color, opts: Dictionary = {}) -> Label3D:
    var l := Label3D.new()
    var fk: String = str(opts.get("font", "cjk"))
    l.name = "Label"
    l.text = text
    l.font = _get_font(fk)
    var px: int = int(opts.get("px", 64 if fk == "latin" else 60))
    l.font_size = px
    l.pixel_size = em / float(px)
    l.modulate = color
    l.outline_size = int(opts.get("outline", 0))
    l.outline_modulate = opts.get("outline_color", Color(0, 0, 0, 0.0))
    l.double_sided = false
    l.shaded = bool(opts.get("shaded", false))
    l.no_depth_test = bool(opts.get("no_depth", false))
    l.alpha_cut = Label3D.ALPHA_CUT_DISABLED
    l.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
    l.billboard = BaseMaterial3D.BILLBOARD_DISABLED
    l.autowrap_mode = TextServer.AUTOWRAP_OFF
    l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    l.line_spacing = float(opts.get("line_spacing", 0.0))
    l.render_priority = 1
    var flipped := Transform3D(Basis(Vector3.UP, PI), Vector3.ZERO)
    l.transform = xf * flipped
    parent.add_child(l)
    return l


static func _xf_flat(pos: Vector3, yaw: float = 0.0) -> Transform3D:
    return Transform3D(Basis(Vector3.UP, yaw), pos)


static func _xf(pos: Vector3, yaw_deg: float = 0.0, tilt_deg: float = 0.0, roll_deg: float = 0.0) -> Transform3D:
    var b := Basis(Vector3.UP, deg_to_rad(yaw_deg))
    if tilt_deg != 0.0:
        b = b * Basis(Vector3.RIGHT, deg_to_rad(tilt_deg))
    if roll_deg != 0.0:
        b = b * Basis(Vector3.BACK, deg_to_rad(roll_deg))
    return Transform3D(b, pos)


# ===========================================================================
#  Colour / option helpers
# ===========================================================================
static func _col(v: Variant, fallback: Color = Color("#ef7d25")) -> Color:
    if v is Color:
        return v
    if v is String:
        var s: String = str(v).strip_edges().to_lower()
        if PALETTE.has(s):
            return PALETTE[s]
        return Color.from_string(s, fallback)
    return fallback


static func _has_cjk(text: String) -> bool:
    for i in range(text.length()):
        var cp: int = text.unicode_at(i)
        if (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFF00 and cp <= 0xFFEF):
            return true
    return false


static func _paint_key(c: Color) -> String:
    return "paint:" + c.to_html(false)


static func _paint_col(b: Batch, key: String, center: Vector3, size: Vector3, basis: Basis = Basis.IDENTITY) -> void:
    _box(b, key, center, size, basis)


static func _trail_key(v: Variant) -> String:
    if v is String:
        var s: String = str(v).strip_edges().to_lower()
        if ["blue", "red", "black", "green", "orange", "white", "yellow"].has(s):
            return "trail_" + s
    var c: Color = _col(v, PALETTE["blue"])
    return _paint_key(c)


static func _add_omni(root: Node3D, pos: Vector3, color: Color = Color(1.0, 0.64, 0.34), energy: float = 1.0, rng: float = 6.0) -> OmniLight3D:
    var l := OmniLight3D.new()
    l.name = "WarmLight"
    l.position = pos
    l.light_color = color
    l.light_energy = energy
    l.omni_range = rng
    l.omni_attenuation = 1.4
    l.shadow_enabled = false
    l.light_specular = 0.35
    l.light_volumetric_fog_energy = 0.4
    root.add_child(l)
    return l


# ===========================================================================
#  Low-level geometry helpers (all coordinates in metres)
# ===========================================================================
static func _tri(b: Batch, key: String, p0: Vector3, p1: Vector3, p2: Vector3, n0: Vector3, n1: Vector3, n2: Vector3, uv0: Vector2, uv1: Vector2, uv2: Vector2) -> void:
    var cr: Vector3 = (p1 - p0).cross(p2 - p0)
    var avg: Vector3 = n0 + n1 + n2
    # Godot front faces are clockwise: cross must point opposite the normal.
    if cr.dot(avg) > 0.0:
        var tp: Vector3 = p1
        p1 = p2
        p2 = tp
        var tn: Vector3 = n1
        n1 = n2
        n2 = tn
        var tuv: Vector2 = uv1
        uv1 = uv2
        uv2 = tuv
    var st: SurfaceTool = b.tool(key)
    st.set_normal(n0)
    st.set_uv(uv0)
    st.add_vertex(p0)
    st.set_normal(n1)
    st.set_uv(uv1)
    st.add_vertex(p1)
    st.set_normal(n2)
    st.set_uv(uv2)
    st.add_vertex(p2)
    b.tris += 1


static func _quad(b: Batch, key: String, p: Array, n: Array, uv: Array) -> void:
    var cr: Vector3 = (p[1] - p[0]).cross(p[2] - p[0])
    var avg: Vector3 = n[0] + n[1] + n[2] + n[3]
    var order: Array = [0, 1, 2, 0, 2, 3]
    if cr.dot(avg) > 0.0:
        order = [0, 3, 2, 0, 2, 1]
    var st: SurfaceTool = b.tool(key)
    for k in order:
        var i: int = int(k)
        st.set_normal(n[i])
        st.set_uv(uv[i])
        st.add_vertex(p[i])
    b.tris += 2


static func _box_face(b: Batch, key: String, center: Vector3, basis: Basis, n_local: Vector3, offset: Vector3, u_axis: Vector3, v_axis: Vector3, hu: float, hv: float) -> void:
    # perimeter order: (-,-) -> (-,+) -> (+,+) -> (+,-)
    var corners: Array = [[-1.0, -1.0], [-1.0, 1.0], [1.0, 1.0], [1.0, -1.0]]
    var ps: Array = []
    var ns: Array = []
    var uvs: Array = []
    for pair in corners:
        var su: float = float(pair[0])
        var sv: float = float(pair[1])
        var local: Vector3 = offset + u_axis * (su * hu) + v_axis * (sv * hv)
        ps.append(center + basis * local)
        ns.append((basis * n_local).normalized())
        uvs.append(Vector2(su * hu, sv * hv))
    _quad(b, key, ps, ns, uvs)


static func _box(b: Batch, key: String, center: Vector3, size: Vector3, basis: Basis = Basis.IDENTITY) -> void:
    var hx: float = size.x * 0.5
    var hy: float = size.y * 0.5
    var hz: float = size.z * 0.5
    _box_face(b, key, center, basis, Vector3(1, 0, 0), Vector3(hx, 0, 0), Vector3(0, 0, 1), Vector3(0, 1, 0), hz, hy)
    _box_face(b, key, center, basis, Vector3(-1, 0, 0), Vector3(-hx, 0, 0), Vector3(0, 0, 1), Vector3(0, 1, 0), hz, hy)
    _box_face(b, key, center, basis, Vector3(0, 1, 0), Vector3(0, hy, 0), Vector3(1, 0, 0), Vector3(0, 0, 1), hx, hz)
    _box_face(b, key, center, basis, Vector3(0, -1, 0), Vector3(0, -hy, 0), Vector3(1, 0, 0), Vector3(0, 0, 1), hx, hz)
    _box_face(b, key, center, basis, Vector3(0, 0, 1), Vector3(0, 0, hz), Vector3(1, 0, 0), Vector3(0, 1, 0), hx, hy)
    _box_face(b, key, center, basis, Vector3(0, 0, -1), Vector3(0, 0, -hz), Vector3(1, 0, 0), Vector3(0, 1, 0), hx, hy)


static func _lbox(b: Batch, key: String, xf: Transform3D, c: Vector3, s: Vector3, rot_deg: Vector3 = Vector3.ZERO) -> void:
    var lb: Basis = Basis.IDENTITY
    if rot_deg != Vector3.ZERO:
        lb = Basis.from_euler(Vector3(deg_to_rad(rot_deg.x), deg_to_rad(rot_deg.y), deg_to_rad(rot_deg.z)))
    _box(b, key, xf * c, s, xf.basis * lb)


static func _beam(b: Batch, key: String, a: Vector3, c: Vector3, w: float, h: float) -> void:
    var d: Vector3 = c - a
    var length: float = d.length()
    if length < 0.0001:
        return
    var z_axis: Vector3 = d / length
    var ref: Vector3 = Vector3.UP
    if absf(z_axis.dot(ref)) > 0.94:
        ref = Vector3(0, 0, 1)
    var x_axis: Vector3 = ref.cross(z_axis).normalized()
    var y_axis: Vector3 = z_axis.cross(x_axis).normalized()
    _box(b, key, (a + c) * 0.5, Vector3(w, h, length), Basis(x_axis, y_axis, z_axis))


static func _beam_xf(b: Batch, key: String, xf: Transform3D, a: Vector3, c: Vector3, w: float, h: float) -> void:
    _beam(b, key, xf * a, xf * c, w, h)


static func _cyl(b: Batch, key: String, a: Vector3, c: Vector3, r0: float, r1: float, segs: int = 10, caps: bool = true) -> void:
    var d: Vector3 = c - a
    var h: float = d.length()
    if h < 0.00001:
        return
    var axis: Vector3 = d / h
    var u: Vector3
    if absf(axis.y) < 0.95:
        u = Vector3.UP.cross(axis).normalized()
    else:
        u = Vector3.RIGHT.cross(axis)
        if u.length() < 0.01:
            u = Vector3.RIGHT
        u = u.normalized()
    var v: Vector3 = axis.cross(u).normalized()
    var r_avg: float = maxf((r0 + r1) * 0.5, 0.001)
    var circ: float = TAU * r_avg
    var slope: Vector3 = axis * (r0 - r1)
    var segs_i: int = maxi(segs, 3)
    for i in range(segs_i):
        var t0: float = TAU * float(i) / float(segs_i)
        var t1: float = TAU * float(i + 1) / float(segs_i)
        var rad0: Vector3 = u * cos(t0) + v * sin(t0)
        var rad1: Vector3 = u * cos(t1) + v * sin(t1)
        var na: Vector3 = (rad0 * h + slope).normalized()
        var nb: Vector3 = (rad1 * h + slope).normalized()
        var pa0: Vector3 = a + rad0 * r0
        var pa1: Vector3 = a + rad1 * r0
        var pc0: Vector3 = c + rad0 * r1
        var pc1: Vector3 = c + rad1 * r1
        var u0: float = circ * float(i) / float(segs_i)
        var u1: float = circ * float(i + 1) / float(segs_i)
        _quad(b, key, [pa0, pa1, pc1, pc0], [na, nb, nb, na], [Vector2(u0, 0.0), Vector2(u1, 0.0), Vector2(u1, h), Vector2(u0, h)])
    if caps:
        for end_i in range(2):
            var ctr: Vector3 = a if end_i == 0 else c
            var rr: float = r0 if end_i == 0 else r1
            if rr < 0.0005:
                continue
            var nn: Vector3 = -axis if end_i == 0 else axis
            for i in range(segs_i):
                var t0: float = TAU * float(i) / float(segs_i)
                var t1: float = TAU * float(i + 1) / float(segs_i)
                var p_i: Vector3 = ctr + (u * cos(t0) + v * sin(t0)) * rr
                var p_j: Vector3 = ctr + (u * cos(t1) + v * sin(t1)) * rr
                _tri(b, key, ctr, p_i, p_j, nn, nn, nn, Vector2(0, 0), Vector2(cos(t0) * rr, sin(t0) * rr), Vector2(cos(t1) * rr, sin(t1) * rr))


static func _lcyl(b: Batch, key: String, xf: Transform3D, a: Vector3, c: Vector3, r0: float, r1: float, segs: int = 10, caps: bool = true) -> void:
    _cyl(b, key, xf * a, xf * c, r0, r1, segs, caps)


static func _ellipsoid(b: Batch, key: String, center: Vector3, radii: Vector3, segs: int = 12, rings: int = 6, basis: Basis = Basis.IDENTITY, uv_scale: float = 1.0) -> void:
    var segs_i: int = maxi(segs, 4)
    var rings_i: int = maxi(rings, 2)
    var grid: Array = []
    for i in range(rings_i + 1):
        var phi: float = -PI * 0.5 + PI * float(i) / float(rings_i)
        var row: Array = []
        for j in range(segs_i + 1):
            var th: float = TAU * float(j) / float(segs_i)
            var dir := Vector3(cos(phi) * cos(th), sin(phi), cos(phi) * sin(th))
            var lp := Vector3(dir.x * radii.x, dir.y * radii.y, dir.z * radii.z)
            var ln := Vector3(dir.x / maxf(radii.x, 0.001), dir.y / maxf(radii.y, 0.001), dir.z / maxf(radii.z, 0.001)).normalized()
            row.append([center + basis * lp, (basis * ln).normalized(), Vector2(th * radii.x * uv_scale, (phi + PI * 0.5) * radii.y * uv_scale)])
        grid.append(row)
    for i in range(rings_i):
        for j in range(segs_i):
            var q00: Array = grid[i][j]
            var q01: Array = grid[i][j + 1]
            var q10: Array = grid[i + 1][j]
            var q11: Array = grid[i + 1][j + 1]
            if i == 0:
                _tri(b, key, q00[0], q10[0], q11[0], q00[1], q10[1], q11[1], q00[2], q10[2], q11[2])
            elif i == rings_i - 1:
                _tri(b, key, q00[0], q10[0], q01[0], q00[1], q10[1], q01[1], q00[2], q10[2], q01[2])
            else:
                _quad(b, key, [q00[0], q01[0], q11[0], q10[0]], [q00[1], q01[1], q11[1], q10[1]], [q00[2], q01[2], q11[2], q10[2]])


static func _lellipsoid(b: Batch, key: String, xf: Transform3D, c: Vector3, radii: Vector3, segs: int = 12, rings: int = 6) -> void:
    _ellipsoid(b, key, xf * c, radii, segs, rings, xf.basis)


static func _torus(b: Batch, key: String, center: Vector3, axis: Vector3, big_r: float, small_r: float, segs: int = 20, sides: int = 8) -> void:
    var ax: Vector3 = axis.normalized()
    var u: Vector3
    if absf(ax.y) < 0.95:
        u = Vector3.UP.cross(ax).normalized()
    else:
        u = Vector3.RIGHT
    var v: Vector3 = ax.cross(u).normalized()
    var s_n: int = maxi(segs, 6)
    var s_s: int = maxi(sides, 4)
    for i in range(s_n):
        var a0: float = TAU * float(i) / float(s_n)
        var a1: float = TAU * float(i + 1) / float(s_n)
        var e0: Vector3 = u * cos(a0) + v * sin(a0)
        var e1: Vector3 = u * cos(a1) + v * sin(a1)
        for j in range(s_s):
            var b0: float = TAU * float(j) / float(s_s)
            var b1: float = TAU * float(j + 1) / float(s_s)
            var n00: Vector3 = e0 * cos(b0) + ax * sin(b0)
            var n01: Vector3 = e0 * cos(b1) + ax * sin(b1)
            var n10: Vector3 = e1 * cos(b0) + ax * sin(b0)
            var n11: Vector3 = e1 * cos(b1) + ax * sin(b1)
            var p00: Vector3 = center + e0 * (big_r + small_r * cos(b0)) + ax * (small_r * sin(b0))
            var p01: Vector3 = center + e0 * (big_r + small_r * cos(b1)) + ax * (small_r * sin(b1))
            var p10: Vector3 = center + e1 * (big_r + small_r * cos(b0)) + ax * (small_r * sin(b0))
            var p11: Vector3 = center + e1 * (big_r + small_r * cos(b1)) + ax * (small_r * sin(b1))
            _quad(b, key, [p00, p01, p11, p10], [n00, n01, n11, n10], [Vector2(a0 * big_r, b0 * small_r), Vector2(a0 * big_r, b1 * small_r), Vector2(a1 * big_r, b1 * small_r), Vector2(a1 * big_r, b0 * small_r)])


## Extrudes a convex-ish 2D polygon (XY plane) into a board. Front face normal is
## local -Z (so it faces the prop front at yaw 0). `outline` is automatically
## oriented; UVs are metric.
static func _extrude_poly(b: Batch, key: String, outline_in: PackedVector2Array, thick: float, xf: Transform3D, edge_key: String = "") -> void:
    var outline: PackedVector2Array = outline_in.duplicate()
    var n: int = outline.size()
    if n < 3:
        return
    var area: float = 0.0
    for i in range(n):
        var p: Vector2 = outline[i]
        var q: Vector2 = outline[(i + 1) % n]
        area += p.x * q.y - q.x * p.y
    if area < 0.0:
        outline.reverse()
    var ek: String = key if edge_key == "" else edge_key
    var fz: float = -thick * 0.5
    var bz: float = thick * 0.5
    var xb: Basis = xf.basis
    var bpos: Vector3 = xf.origin
    var nf: Vector3 = (xb * Vector3(0, 0, -1)).normalized()
    var nb: Vector3 = (xb * Vector3(0, 0, 1)).normalized()
    for i in range(1, n - 1):
        var a2: Vector2 = outline[0]
        var c2: Vector2 = outline[i]
        var d2: Vector2 = outline[i + 1]
        _tri(b, key, bpos + xb * Vector3(a2.x, a2.y, fz), bpos + xb * Vector3(c2.x, c2.y, fz), bpos + xb * Vector3(d2.x, d2.y, fz), nf, nf, nf, Vector2(a2.x, -a2.y), Vector2(c2.x, -c2.y), Vector2(d2.x, -d2.y))
        _tri(b, ek, bpos + xb * Vector3(a2.x, a2.y, bz), bpos + xb * Vector3(c2.x, c2.y, bz), bpos + xb * Vector3(d2.x, d2.y, bz), nb, nb, nb, Vector2(a2.x, -a2.y), Vector2(c2.x, -c2.y), Vector2(d2.x, -d2.y))
    for i in range(n):
        var p2: Vector2 = outline[i]
        var q2: Vector2 = outline[(i + 1) % n]
        var e: Vector2 = q2 - p2
        if e.length() < 0.00001:
            continue
        var out2: Vector2 = Vector2(e.y, -e.x).normalized()
        var nside: Vector3 = (xb * Vector3(out2.x, out2.y, 0.0)).normalized()
        var pf: Vector3 = bpos + xb * Vector3(p2.x, p2.y, fz)
        var qf: Vector3 = bpos + xb * Vector3(q2.x, q2.y, fz)
        var qb: Vector3 = bpos + xb * Vector3(q2.x, q2.y, bz)
        var pb: Vector3 = bpos + xb * Vector3(p2.x, p2.y, bz)
        _quad(b, ek, [pf, qf, qb, pb], [nside, nside, nside, nside], [Vector2(0, 0), Vector2(e.length(), 0), Vector2(e.length(), thick), Vector2(0, thick)])


## Small helper to add snow: an oriented squashed ellipsoid.
static func _snow_patch(b: Batch, center: Vector3, radii: Vector3, segs: int = 8, rings: int = 3, yaw_deg: float = 0.0) -> void:
    var basis := Basis(Vector3.UP, deg_to_rad(yaw_deg))
    _ellipsoid(b, "snow", center, radii, segs, rings, basis)


## Snow drift at base of walls / posts.
static func _drift(b: Batch, center: Vector3, sx: float, sy: float, sz: float, yaw_deg: float = 0.0) -> void:
    _ellipsoid(b, "snow", center, Vector3(sx, sy, sz), 10, 4, Basis(Vector3.UP, deg_to_rad(yaw_deg)))


## Small hanging icicle (tapered cone pointing down).
static func _icicle(b: Batch, top: Vector3, length: float, r: float = 0.035) -> void:
    _cyl(b, "ice", top, top + Vector3(0, -length, 0), r, 0.004, 6, true)


## Soft, slightly bulging slab used for snow on railings, sills, beams.
static func _snow_strip(b: Batch, a: Vector3, c: Vector3, width: float, height: float = 0.07) -> void:
    var mid: Vector3 = (a + c) * 0.5
    var d: Vector3 = c - a
    var length: float = d.length()
    if length < 0.01:
        return
    var z_axis: Vector3 = d / length
    var x_axis: Vector3 = Vector3.UP.cross(z_axis)
    if x_axis.length() < 0.01:
        x_axis = Vector3.RIGHT
    x_axis = x_axis.normalized()
    _ellipsoid(b, "snow", mid, Vector3(width * 0.5, height, length * 0.5), 10, 5, Basis(x_axis, Vector3.UP, z_axis))


# ===========================================================================
#  Shared architectural elements
# ===========================================================================

## Multi-pane warm window on a facade.
## xf: facade frame; origin at window centre ON the wall surface, local -Z = outward.
## opts: pane ("window_warm"|"window_amber"|"window_dim"|"window_dark"), frame ("wood_dark"),
##       sash ("cream"), shutters (bool), shutter ("shutter"|"shutter_red"|"wood_light"),
##       flower_box (bool), snow (bool), cols (int), bars_h (int), sill (bool)
static func _add_window(b: Batch, xf: Transform3D, w: float, h: float, opts: Dictionary = {}) -> void:
    var frame_key: String = str(opts.get("frame", "wood_dark"))
    var sash_key: String = str(opts.get("sash", "cream"))
    var pane_key: String = str(opts.get("pane", "window_warm"))
    var has_shutters: bool = bool(opts.get("shutters", false))
    var shutter_key: String = str(opts.get("shutter", "shutter"))
    var has_box: bool = bool(opts.get("flower_box", false))
    var add_snow: bool = bool(opts.get("snow", true))
    var has_sill: bool = bool(opts.get("sill", true))
    var cols: int = maxi(int(opts.get("cols", 2)), 1)
    var bars_h: int = maxi(int(opts.get("bars_h", 1)), 0)
    var lite: bool = bool(opts.get("lite", false))
    # outer casing
    var fw: float = 0.115
    _lbox(b, frame_key, xf, Vector3(-(w * 0.5 + fw * 0.5), 0.0, -0.055), Vector3(fw, h + fw * 2.0, 0.15))
    _lbox(b, frame_key, xf, Vector3(w * 0.5 + fw * 0.5, 0.0, -0.055), Vector3(fw, h + fw * 2.0, 0.15))
    _lbox(b, frame_key, xf, Vector3(0.0, h * 0.5 + fw * 0.5, -0.055), Vector3(w + fw * 2.0 + 0.02, fw, 0.15))
    _lbox(b, frame_key, xf, Vector3(0.0, -(h * 0.5 + fw * 0.5), -0.055), Vector3(w + fw * 2.0 + 0.02, fw, 0.15))
    # glowing pane, slightly recessed
    _lbox(b, pane_key, xf, Vector3(0.0, 0.0, -0.018), Vector3(w - 0.02, h - 0.02, 0.03))
    # sash grid
    var mw: float = 0.055
    var mz: float = -0.055
    for ci in range(1, cols):
        var px: float = -w * 0.5 + w * float(ci) / float(cols)
        _lbox(b, sash_key, xf, Vector3(px, 0.0, mz), Vector3(mw, h, 0.055))
    for ri in range(1, bars_h + 1):
        var py: float = -h * 0.5 + h * float(ri) / float(bars_h + 1)
        _lbox(b, sash_key, xf, Vector3(0.0, py, mz), Vector3(w, mw, 0.055))
    # perimeter sash lip (thin inner bead)
    _lbox(b, sash_key, xf, Vector3(0.0, h * 0.5 - 0.03, mz), Vector3(w, 0.05, 0.05))
    _lbox(b, sash_key, xf, Vector3(0.0, -h * 0.5 + 0.03, mz), Vector3(w, 0.05, 0.05))
    # sill
    if has_sill:
        _lbox(b, "wood_light", xf, Vector3(0.0, -(h * 0.5 + fw + 0.045), -0.105), Vector3(w + fw * 2.0 + 0.26, 0.085, 0.30))
        if add_snow and not lite:
            _lellipsoid(b, "snow", xf, Vector3(0.0, -(h * 0.5 + fw - 0.01), -0.14), Vector3(w * 0.48 + 0.10, 0.055, 0.13), 10, 4)
    # shutters
    if has_shutters:
        var sw: float = w * 0.46
        var sh: float = h + 0.10
        for side in [-1.0, 1.0]:
            var sx: float = side * (w * 0.5 + fw + 0.05 + sw * 0.5)
            _lbox(b, shutter_key, xf, Vector3(sx, 0.0, -0.035), Vector3(sw, sh, 0.055))
            if not lite:
                # raised stiles + three louver battens + strap hinges
                for yy in [-sh * 0.36, 0.0, sh * 0.36]:
                    _lbox(b, shutter_key, xf, Vector3(sx, yy, -0.068), Vector3(sw - 0.09, 0.035, 0.02))
                _lbox(b, frame_key, xf, Vector3(sx - side * (sw * 0.5 - 0.05), 0.0, -0.064), Vector3(0.055, sh, 0.022))
                for hy in [-sh * 0.30, sh * 0.30]:
                    _lbox(b, "iron", xf, Vector3(side * (w * 0.5 + fw + 0.02), hy, -0.068), Vector3(0.075, 0.11, 0.02))
    # snow-covered window box
    if has_box:
        _lbox(b, "wood_dark", xf, Vector3(0.0, -(h * 0.5 + fw + 0.25), -0.16), Vector3(w * 0.92, 0.20, 0.22))
        _lbox(b, "wood_light", xf, Vector3(0.0, -(h * 0.5 + fw + 0.16), -0.245), Vector3(w * 0.92 + 0.04, 0.035, 0.05))
        _lellipsoid(b, "snow", xf, Vector3(0.0, -(h * 0.5 + fw + 0.12), -0.18), Vector3(w * 0.47, 0.105, 0.145), 10, 4)
    # snow resting on the top casing
    if add_snow and not bool(opts.get("no_top_snow", false)):
        _lellipsoid(b, "snow", xf, Vector3(0.0, h * 0.5 + fw + 0.025, -0.085), Vector3(w * 0.42, 0.045, 0.085), 10, 3)


## Heavy timber door with glowing transom, iron hinges & brass handle.
## xf: facade frame, origin at threshold centre on wall surface, local -Z outward.
static func _add_door(b: Batch, root: Node3D, xf: Transform3D, w: float, h: float, opts: Dictionary = {}) -> void:
    var frame_key: String = str(opts.get("frame", "wood_dark"))
    var leaf_key: String = str(opts.get("leaf", "wood"))
    var fw: float = 0.14
    # casing posts + lintel
    _lbox(b, frame_key, xf, Vector3(-(w * 0.5 + fw * 0.5), h * 0.5 + 0.07, -0.065), Vector3(fw, h + 0.14, 0.20))
    _lbox(b, frame_key, xf, Vector3(w * 0.5 + fw * 0.5, h * 0.5 + 0.07, -0.065), Vector3(fw, h + 0.14, 0.20))
    _lbox(b, frame_key, xf, Vector3(0.0, h + fw * 0.5 + 0.14, -0.075), Vector3(w + fw * 2.0 + 0.30, 0.17, 0.24))
    # leaf
    _lbox(b, leaf_key, xf, Vector3(0.0, h * 0.5, -0.03), Vector3(w, h, 0.075))
    # vertical planks grooves
    for gi in range(1, 4):
        _lbox(b, "wood_dark", xf, Vector3(-w * 0.5 + w * float(gi) / 4.0, h * 0.5, -0.072), Vector3(0.024, h - 0.12, 0.012))
    # two small glowing panes in the upper third
    var wy: float = h * 0.70
    for sx in [-1.0, 1.0]:
        _lbox(b, "window_warm", xf, Vector3(sx * w * 0.215, wy, -0.072), Vector3(w * 0.30, h * 0.19, 0.022))
        _lbox(b, "cream", xf, Vector3(sx * w * 0.215, wy, -0.086), Vector3(w * 0.035, h * 0.19, 0.02))
        _lbox(b, "cream", xf, Vector3(sx * w * 0.215, wy, -0.086), Vector3(w * 0.30, 0.035, 0.02))
        _lbox(b, "cream", xf, Vector3(sx * w * 0.215, wy + h * 0.095, -0.086), Vector3(w * 0.33, 0.04, 0.03))
        _lbox(b, "cream", xf, Vector3(sx * w * 0.215, wy - h * 0.095, -0.086), Vector3(w * 0.33, 0.04, 0.03))
    # iron strap hinges + kick plate + brass handle
    for hy in [h * 0.32, h * 0.72]:
        _lbox(b, "iron", xf, Vector3(-w * 0.5 + 0.15, hy, -0.075), Vector3(0.30, 0.055, 0.022))
        _lbox(b, "iron", xf, Vector3(-w * 0.5 + 0.035, hy, -0.078), Vector3(0.07, 0.14, 0.026))
    _lbox(b, "iron", xf, Vector3(0.0, 0.10, -0.075), Vector3(w * 0.86, 0.14, 0.02))
    _lbox(b, "brass", xf, Vector3(w * 0.5 - 0.14, h * 0.47, -0.086), Vector3(0.075, 0.20, 0.03))
    _lcyl(b, "brass", xf, Vector3(w * 0.5 - 0.14, h * 0.47 + 0.05, -0.10), Vector3(w * 0.5 - 0.26, h * 0.47 + 0.05, -0.115), 0.02, 0.02, 8, true)
    _lellipsoid(b, "brass", xf, Vector3(w * 0.5 - 0.27, h * 0.47 + 0.05, -0.118), Vector3(0.03, 0.03, 0.03), 8, 5)
    # snow on lintel
    _lellipsoid(b, "snow", xf, Vector3(0.0, h + fw + 0.235, -0.085), Vector3(w * 0.48 + 0.12, 0.055, 0.10), 12, 4)
    # house number plaque
    if opts.has("number"):
        _lbox(b, frame_key, xf, Vector3(-(w * 0.5 + fw + 0.27), h * 0.82, -0.035), Vector3(0.30, 0.24, 0.05))
        _label(root, str(opts["number"]), xf * Transform3D(Basis.IDENTITY, Vector3(-(w * 0.5 + fw + 0.27), h * 0.82, -0.068)), 0.115, Color(0.92, 0.85, 0.68), {"font": "latin", "px": 72})


## Wall lantern: black iron bracket with a warm glowing lantern.
## xf: facade frame; local position (x, y) on wall surface (z=0), lantern projects outward.
static func _add_lantern(b: Batch, xf: Transform3D, x: float, y: float, scale: float = 1.0) -> Vector3:
    var s: float = scale
    # wall plate + arm
    _lbox(b, "iron", xf, Vector3(x, y, -0.02), Vector3(0.13 * s, 0.22 * s, 0.045))
    _lbox(b, "iron", xf, Vector3(x, y + 0.07 * s, -0.15 * s), Vector3(0.045 * s, 0.045 * s, 0.30 * s))
    _lbox(b, "iron", xf, Vector3(x, y - 0.05 * s, -0.24 * s), Vector3(0.035 * s, 0.17 * s, 0.035 * s))
    # lantern body
    var lp: Vector3 = Vector3(x, y - 0.17 * s, -0.25 * s)
    _lbox(b, "lantern_glass", xf, lp, Vector3(0.125 * s, 0.20 * s, 0.125 * s))
    for ex in [-1.0, 1.0]:
        for ez in [-1.0, 1.0]:
            _lbox(b, "iron", xf, lp + Vector3(ex * 0.068 * s, 0.0, ez * 0.068 * s), Vector3(0.022 * s, 0.23 * s, 0.022 * s))
    _lbox(b, "iron", xf, lp + Vector3(0.0, 0.115 * s, 0.0), Vector3(0.19 * s, 0.035 * s, 0.19 * s))
    _lbox(b, "iron", xf, lp + Vector3(0.0, -0.12 * s, 0.0), Vector3(0.165 * s, 0.035 * s, 0.165 * s))
    _ellipsoid(b, "iron", xf * (lp + Vector3(0.0, 0.155 * s, 0.0)), Vector3(0.085 * s, 0.05 * s, 0.085 * s), 10, 4)
    _lellipsoid(b, "snow", xf, lp + Vector3(0.0, 0.18 * s, 0.0), Vector3(0.095 * s, 0.035 * s, 0.095 * s), 10, 4)
    return xf * (lp + Vector3(0.0, -0.05, 0.0))


## Standing snow-laden timber post with optional stone footing.
static func _post_with_snow(b: Batch, base: Vector3, height: float, w: float = 0.16, key: String = "wood_dark", cap: bool = true) -> void:
    _box(b, key, base + Vector3(0, height * 0.5, 0), Vector3(w, height, w))
    if cap:
        _drift(b, base + Vector3(0, height, 0), w * 0.95, w * 0.55, w * 0.95)


# ===========================================================================
#  PISTE MARKER — 1.8 m boundary pole with colour-coded bands & number plate
# ===========================================================================
static func _build_piste_marker(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "PisteMarker"
    var b := Batch.new()
    var h: float = clampf(float(options.get("height", 1.8)), 1.3, 2.6)
    var col: Color = _col(options.get("color", PALETTE["orange"]), PALETTE["orange"])
    if str(options.get("color", "")).to_lower() == "black":
        col = Color("#232a33")
    var ckey: String = "piste:" + col.to_html(false)
    var dark_key: String = "piste:1a1e24"
    var number: String = str(options.get("number", "3"))
    # snow skirt
    _drift(b, Vector3(0.02, 0.0, 0.0), 0.42, 0.12, 0.38)
    _drift(b, Vector3(0.24, 0.0, -0.14), 0.24, 0.085, 0.22)
    _drift(b, Vector3(-0.2, 0.0, 0.12), 0.22, 0.08, 0.2)
    # heavy rubber foot + steel collar
    _cyl(b, "rubber", Vector3(0, 0.02, 0), Vector3(0, 0.11, 0), 0.19, 0.15, 14, true)
    _cyl(b, "metal_dark", Vector3(0, 0.10, 0), Vector3(0, 0.24, 0), 0.082, 0.068, 12, true)
    _cyl(b, "metal_galv", Vector3(0, 0.22, 0), Vector3(0, 0.27, 0), 0.074, 0.066, 12, true)
    # pole segments
    var y0: float = 0.26
    var y1: float = h - 0.14
    _cyl(b, ckey, Vector3(0, y0, 0), Vector3(0, 0.44, 0), 0.054, 0.054, 12, false)
    _cyl(b, dark_key, Vector3(0, 0.44, 0), Vector3(0, 0.56, 0), 0.056, 0.056, 12, false)
    _cyl(b, ckey, Vector3(0, 0.56, 0), Vector3(0, 0.98, 0), 0.054, 0.054, 12, false)
    _cyl(b, dark_key, Vector3(0, 0.98, 0), Vector3(0, 1.10, 0), 0.056, 0.056, 12, false)
    _cyl(b, ckey, Vector3(0, 1.10, 0), Vector3(0, y1, 0), 0.054, 0.050, 12, false)
    # reflective bands
    var ry1: float = minf(1.42, y1 - 0.14)
    _cyl(b, "reflector", Vector3(0, ry1, 0), Vector3(0, ry1 + 0.10, 0), 0.058, 0.058, 12, true)
    _cyl(b, "reflector", Vector3(0, ry1 - 0.17, 0), Vector3(0, ry1 - 0.09, 0), 0.058, 0.058, 12, true)
    # top cap + snow
    _cyl(b, dark_key, Vector3(0, y1, 0), Vector3(0, h - 0.035, 0), 0.064, 0.064, 14, true)
    _ellipsoid(b, "rubber", Vector3(0, h - 0.035, 0), Vector3(0.066, 0.05, 0.066), 14, 6)
    _snow_patch(b, Vector3(0.01, h + 0.012, 0.0), Vector3(0.075, 0.042, 0.072), 12, 5)
    # number plate on the front
    var py: float = clampf(h * 0.64, 0.95, h - 0.38)
    _box(b, dark_key, Vector3(0.0, py, -0.062), Vector3(0.27, 0.34, 0.032))
    _box(b, "cream", Vector3(0.0, py + 0.155, -0.080), Vector3(0.29, 0.018, 0.012))
    _box(b, "cream", Vector3(0.0, py - 0.155, -0.080), Vector3(0.29, 0.018, 0.012))
    _box(b, "cream", Vector3(-0.135, py, -0.080), Vector3(0.018, 0.33, 0.012))
    _box(b, "cream", Vector3(0.135, py, -0.080), Vector3(0.018, 0.33, 0.012))
    # two bolts
    for sy in [-0.24, 0.24]:
        _cyl(b, "metal_galv", Vector3(0, py + sy, -0.055), Vector3(0, py + sy, -0.082), 0.022, 0.022, 8, true)
    if number != "":
        _label(root, number, _xf_flat(Vector3(0.0, py + 0.01, -0.086)), 0.185, Color(0.97, 0.86, 0.58), {"font": "latin", "px": 80, "outline": 3, "outline_color": Color(0.05, 0.06, 0.07, 0.7)})
    # little reflective side chevron strip near the top (front)
    _box(b, "reflector", Vector3(0.0, h - 0.30, -0.055), Vector3(0.13, 0.055, 0.015))
    b.commit(root)
    root.set_meta("kind", "piste_marker")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    return root


# ===========================================================================
#  SNOW FENCE — orange safety netting along X, timber posts, snow drifts
# ===========================================================================
static func _build_snow_fence(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "SnowFence"
    var b := Batch.new()
    var nb := Batch.new()
    var length: float = clampf(float(options.get("length", 8.0)), 2.0, 48.0)
    var height: float = clampf(float(options.get("height", 1.6)), 1.0, 2.2)
    var spacing: float = clampf(float(options.get("spacing", 2.4)), 1.2, 4.0)
    var col: Color = _col(options.get("color", PALETTE["orange"]), PALETTE["orange"])
    var pkey: String = _paint_key(col)
    var net_key: String = "net:" + col.to_html(false)
    var spans: int = maxi(int(ceil(length / spacing)), 1)
    var span_len: float = length / float(spans)
    var half: float = length * 0.5
    # posts
    for i in range(spans + 1):
        var x: float = -half + span_len * float(i)
        _cyl(b, "wood_dark", Vector3(x, 0.03, 0.0), Vector3(x, height + 0.10, 0.0), 0.062, 0.05, 9, true)
        _cyl(b, "metal_dark", Vector3(x, 0.0, 0.0), Vector3(x, 0.16, 0.0), 0.088, 0.074, 10, true)
        _cyl(b, pkey, Vector3(x, height - 0.16, 0.0), Vector3(x, height - 0.01, 0.0), 0.068, 0.064, 9, true)
        _cyl(b, "reflector", Vector3(x, height - 0.32, 0.0), Vector3(x, height - 0.24, 0.0), 0.063, 0.063, 9, true)
        _drift(b, Vector3(x, 0.012, 0.0), 0.28, 0.105, 0.24)
        _drift(b, Vector3(x, height + 0.125, 0.0), 0.10, 0.058, 0.10)
        # orange fastening straps
        _box(b, pkey, Vector3(x, height - 0.075, -0.012), Vector3(0.082, 0.062, 0.03))
        _box(b, pkey, Vector3(x, 0.19, -0.012), Vector3(0.082, 0.062, 0.03))
    # netting (alpha-blended separate mesh, no shadow casting)
    var y_bot: float = 0.15
    var y_top: float = height - 0.07
    var cols: int = 8
    for s_i in range(spans):
        var xa: float = -half + span_len * float(s_i) + 0.045
        var xb: float = -half + span_len * float(s_i + 1) - 0.045
        var pts_bot: Array = []
        var pts_mid: Array = []
        var pts_top: Array = []
        var uvs_bot: Array = []
        var uvs_mid: Array = []
        var uvs_top: Array = []
        for ci in range(cols + 1):
            var u: float = float(ci) / float(cols)
            var x: float = lerpf(xa, xb, u)
            var sag: float = sin(u * PI) * 0.075
            var yt: float = y_top - sag * 0.5
            var ym: float = lerpf(y_bot, y_top, 0.52) - sag * 1.0
            var yb: float = y_bot + sag * 0.16
            pts_bot.append(Vector3(x, yb, 0.0))
            pts_mid.append(Vector3(x, ym, 0.015))
            pts_top.append(Vector3(x, yt, 0.0))
            uvs_bot.append(Vector2(x, yb))
            uvs_mid.append(Vector2(x, ym))
            uvs_top.append(Vector2(x, yt))
            if ci > 0:
                var n1: Array = [Vector3(0, 0, -1), Vector3(0, 0, -1), Vector3(0, 0, -1), Vector3(0, 0, -1)]
                _quad(nb, net_key, [pts_bot[ci - 1], pts_bot[ci], pts_mid[ci], pts_mid[ci - 1]], n1, [uvs_bot[ci - 1], uvs_bot[ci], uvs_mid[ci], uvs_mid[ci - 1]])
                _quad(nb, net_key, [pts_mid[ci - 1], pts_mid[ci], pts_top[ci], pts_top[ci - 1]], n1, [uvs_mid[ci - 1], uvs_mid[ci], uvs_top[ci], uvs_top[ci - 1]])
                # orange webbing following the der sag
                _beam(b, pkey, Vector3(pts_top[ci - 1].x, pts_top[ci - 1].y + 0.015, 0.0), Vector3(pts_top[ci].x, pts_top[ci].y + 0.015, 0.0), 0.045, 0.06)
                _beam(b, pkey, Vector3(pts_bot[ci - 1].x, pts_bot[ci - 1].y + 0.01, 0.0), Vector3(pts_bot[ci].x, pts_bot[ci].y + 0.01, 0.0), 0.045, 0.06)
        # small snow lumps along the base to anchor the net visually
        for k in range(2):
            var sx: float = lerpf(xa, xb, 0.25 + 0.5 * float(k))
            _drift(b, Vector3(sx, 0.01, -0.02), span_len * 0.27, 0.10, 0.22)
    b.commit(root)
    var net_mi: MeshInstance3D = nb.commit(root, false, "NetMesh")
    if net_mi != null:
        net_mi.extra_cull_margin = 0.0
    root.set_meta("kind", "snow_fence")
    root.set_meta("tri_count", b.tris + nb.tris)
    root.set_meta("front", FRONT)
    root.set_meta("length", length)
    return root


# ===========================================================================
#  SIGNPOST — multi-direction trail sign with Chinese + German names
# ===========================================================================
static func _default_sign_items() -> Array:
    return [
        {"text": "2 全景雪道", "de": "PANORAMAWEG", "distance": "1.2 km", "color": "blue", "arrow": "←"},
        {"text": "4 森林雪道", "de": "WALDPISTE", "distance": "0.8 km", "color": "red", "arrow": "→"},
        {"text": "7 专家雪道", "de": "GIPFELABFAHRT", "distance": "2.4 km", "color": "black", "arrow": "←"},
        {"text": "1 山谷雪道", "de": "TALABFAHRT", "distance": "3.6 km", "color": "red", "arrow": "↑"},
    ]


static func _build_signpost(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "Signpost"
    var b := Batch.new()
    var items: Array = options.get("items", _default_sign_items())
    var title: String = str(options.get("title", "雪道指引"))
    var resort: String = str(options.get("resort", "ALPENBLICK"))
    var sub_de: String = str(options.get("subtitle_de", "PISTENLEITUNG"))
    var post_h: float = 3.72
    # footing / snow
    _box(b, "stone", Vector3(0.0, 0.13, 0.0), Vector3(0.56, 0.30, 0.56))
    _box(b, "stone_dark", Vector3(0.06, 0.26, -0.1), Vector3(0.42, 0.2, 0.44), Basis(Vector3.UP, 0.18))
    _drift(b, Vector3(-0.1, 0.0, 0.05), 0.62, 0.17, 0.55)
    _drift(b, Vector3(0.35, 0.0, 0.18), 0.28, 0.1, 0.26)
    _drift(b, Vector3(0.12, 0.0, -0.36), 0.3, 0.09, 0.22)
    # main post (slightly tapered look via a second plinth block)
    _box(b, "wood_dark", Vector3(0.0, 0.32 + (post_h - 0.32) * 0.5, 0.0), Vector3(0.155, post_h - 0.32, 0.155))
    _box(b, "wood_dark", Vector3(0.0, 0.52, 0.0), Vector3(0.205, 0.36, 0.205))
    _box(b, "iron", Vector3(0.0, 0.71, 0.0), Vector3(0.185, 0.045, 0.185))
    _box(b, "iron", Vector3(0.0, 1.22, 0.0), Vector3(0.175, 0.045, 0.175))
    # decorative carved rings on the post
    _box(b, "wood_light", Vector3(0.0, 1.34, 0.0), Vector3(0.18, 0.06, 0.18))
    # snow-capped post top
    _ellipsoid(b, "wood_dark", Vector3(0.0, post_h, 0.0), Vector3(0.115, 0.07, 0.115), 12, 5)
    _snow_patch(b, Vector3(0.01, post_h + 0.07, 0.0), Vector3(0.155, 0.085, 0.15), 12, 5)
    # title plate
    var ty: float = 3.34
    _box(b, "wood_dark", Vector3(0.0, ty, -0.118), Vector3(1.46, 0.46, 0.065))
    _box(b, "cream", Vector3(0.0, ty + 0.205, -0.154), Vector3(1.34, 0.018, 0.012))
    _box(b, "cream", Vector3(0.0, ty - 0.205, -0.154), Vector3(1.34, 0.018, 0.012))
    _box(b, "orange_paint", Vector3(0.0, ty + 0.238, -0.150), Vector3(1.46, 0.035, 0.03))
    _snow_patch(b, Vector3(0.1, ty + 0.265, -0.12), Vector3(0.52, 0.055, 0.085), 12, 4)
    _label(root, resort, _xf_flat(Vector3(0.0, ty + 0.122, -0.158)), 0.070, Color(0.93, 0.74, 0.40), {"font": "latin", "px": 64})
    _label(root, title, _xf_flat(Vector3(0.0, ty - 0.005, -0.158)), 0.175, Color(0.97, 0.95, 0.89), {"font": "cjk_bold", "px": 80})
    _label(root, sub_de, _xf_flat(Vector3(0.0, ty - 0.132, -0.158)), 0.062, Color(0.88, 0.84, 0.74), {"font": "latin", "px": 60})
    # arrow boards
    var n_items: int = mini(items.size(), 5)
    var heights: Array = [2.84, 2.37, 1.90, 1.43, 0.96]
    var default_yaws: Array = [-17.0, 20.0, -34.0, 31.0, -8.0]
    var board_h: float = 0.41
    var body_len: float = 1.56
    var tip_len: float = 0.25
    var thick: float = 0.058
    for i in range(n_items):
        var item: Dictionary = items[i]
        if not (item is Dictionary):
            continue
        var txt: String = str(item.get("text", "雪道"))
        var de: String = str(item.get("de", item.get("en", item.get("sub", ""))))
        var dist: String = str(item.get("distance", ""))
        var ckey: String = _trail_key(item.get("color", "blue"))
        var arrow: String = str(item.get("arrow", "right")).strip_edges().to_lower()
        var is_straight: bool = ["up", "↑", "straight", "forward", "ahead", "直行"].has(arrow)
        var dir: float = 1.0 if (arrow == "left" or arrow == "←") else -1.0
        var yaw: float = 0.0 if is_straight else float(item.get("yaw", default_yaws[i % default_yaws.size()]))
        var hy: float = heights[i % heights.size()]
        var bxf: Transform3D = Transform3D(Basis(Vector3.UP, deg_to_rad(yaw)), Vector3(0.0, hy, -0.123))
        # arrow-shaped painted board (uses local +X when arrow == left / -X when right)
        var poly: PackedVector2Array
        var s_body_len: float = 2.02 if is_straight else body_len
        if is_straight:
            # straight-ahead board: centred on the post, with a painted up-arrow
            poly = PackedVector2Array([
                Vector2(-s_body_len * 0.5, board_h * 0.5),
                Vector2(s_body_len * 0.5, board_h * 0.5),
                Vector2(s_body_len * 0.5, -board_h * 0.5),
                Vector2(-s_body_len * 0.5, -board_h * 0.5),
            ])
        else:
            poly = PackedVector2Array([
                Vector2(-0.105 * dir, board_h * 0.5),
                Vector2(body_len * dir, board_h * 0.5),
                Vector2((body_len + tip_len) * dir, 0.0),
                Vector2(body_len * dir, -board_h * 0.5),
                Vector2(-0.105 * dir, -board_h * 0.5),
            ])
        _extrude_poly(b, ckey, poly, thick, bxf, "wood_dark")
        # subtle rim lines (cream paint) on the face
        var face_z: float = -thick * 0.5 - 0.003
        var cx: float = 0.0 if is_straight else (body_len - 0.105) * 0.5 * dir
        var rim_len: float = s_body_len - 0.24
        _lbox(b, "cream", bxf, Vector3(cx, board_h * 0.5 - 0.035, face_z), Vector3(rim_len, 0.016, 0.008))
        _lbox(b, "cream", bxf, Vector3(cx, -board_h * 0.5 + 0.035, face_z), Vector3(rim_len, 0.016, 0.008))
        if is_straight:
            # painted cream up-arrow on the right side of the board
            var ax: float = 0.79
            _lbox(b, "cream", bxf, Vector3(ax, -0.055, face_z - 0.002), Vector3(0.072, 0.17, 0.008))
            _extrude_poly(b, "cream", PackedVector2Array([
                Vector2(ax - 0.115, 0.025), Vector2(ax + 0.115, 0.025), Vector2(ax, 0.165),
            ]), 0.008, bxf * Transform3D(Basis.IDENTITY, Vector3(0.0, 0.0, face_z - 0.003)))
        # mounting bolts
        for bx in [-0.052, 0.052]:
            var c1: Vector3 = bxf * Vector3(bx, 0.0, face_z + 0.004)
            var c2: Vector3 = bxf * Vector3(bx, 0.0, face_z - 0.028)
            _cyl(b, "metal_galv", c1, c2, 0.023, 0.023, 10, true)
            _cyl(b, "iron", c2, bxf * Vector3(bx, 0.0, face_z - 0.036), 0.012, 0.012, 8, true)
        # labels: Chinese name over German name + distance
        var tx: float = (-0.17 if is_straight else (body_len - 0.11) * 0.5 * dir)
        var txt_col: Color = Color(0.985, 0.975, 0.94)
        if ckey == "trail_black":
            txt_col = Color(1.0, 0.965, 0.86)
        var txf_main: Transform3D = bxf * Transform3D(Basis.IDENTITY, Vector3(tx, 0.068, face_z - 0.004))
        _label(root, txt, txf_main, 0.138, txt_col, {"font": "cjk_bold", "px": 72, "outline": 4, "outline_color": Color(0.02, 0.03, 0.04, 0.55)})
        var sub_line: String = de
        if dist != "":
            sub_line = (de + "  ·  " + dist) if de != "" else dist
        if sub_line != "":
            var txf_sub: Transform3D = bxf * Transform3D(Basis.IDENTITY, Vector3(tx, -0.074, face_z - 0.004))
            _label(root, sub_line, txf_sub, 0.082, Color(0.975, 0.955, 0.90, 0.96), {"font": "latin", "px": 64, "no_depth": false})
    # little orange/white trail blaze on the post below the boards
    if items.size() <= 4:
        _box(b, "orange_paint", Vector3(0.0, 0.94, -0.081), Vector3(0.17, 0.16, 0.02))
        _box(b, "cream", Vector3(0.0, 0.94, -0.086), Vector3(0.17, 0.05, 0.02))
    b.commit(root)
    root.set_meta("kind", "signpost")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    return root


# ===========================================================================
#  RAILING — modular platform safety railing along X
# ===========================================================================
static func _build_railing(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "Railing"
    var b := Batch.new()
    var length: float = clampf(float(options.get("length", 6.0)), 1.2, 30.0)
    var height: float = clampf(float(options.get("height", 1.05)), 0.8, 1.4)
    var accent: Color = _col(options.get("accent_color", PALETTE["orange"]), PALETTE["orange"])
    var akey: String = _paint_key(accent)
    var spacing: float = 1.7
    var spans: int = maxi(int(ceil(length / spacing)), 1)
    var seg: float = length / float(spans)
    for i in range(spans + 1):
        var x: float = -length * 0.5 + seg * float(i)
        _box(b, "metal_dark", Vector3(x, 0.06, 0.0), Vector3(0.20, 0.06, 0.20))
        _box(b, "metal_dark", Vector3(x, 0.16, 0.0), Vector3(0.085, 0.20, 0.085))
        _box(b, "wood_dark", Vector3(x, 0.16 + (height - 0.16) * 0.5, 0.0), Vector3(0.075, height - 0.16, 0.075))
        _box(b, akey, Vector3(x, height * 0.56, 0.0), Vector3(0.10, 0.085, 0.10))
        _drift(b, Vector3(x, height + 0.03, 0.0), 0.07, 0.045, 0.075)
        _drift(b, Vector3(x, 0.01, 0.0), 0.22, 0.075, 0.18)
    # top timber rail + accent mid rail + thin rods
    _box(b, "wood_light", Vector3(0.0, height, 0.0), Vector3(length + 0.10, 0.085, 0.115))
    _snow_strip(b, Vector3(-length * 0.5 + 0.05, height + 0.055, 0.0), Vector3(length * 0.5 - 0.05, height + 0.055, 0.0), 0.115, 0.055)
    _box(b, akey, Vector3(0.0, height * 0.58, -0.045), Vector3(length - 0.1, 0.055, 0.035))
    _box(b, "metal_dark", Vector3(0.0, 0.22, 0.0), Vector3(length - 0.1, 0.05, 0.05))
    for i in range(spans):
        var x0: float = -length * 0.5 + seg * float(i) + 0.10
        var x1: float = -length * 0.5 + seg * float(i + 1) - 0.10
        var posts: int = 4
        for k in range(posts):
            var px: float = lerpf(x0, x1, float(k + 1) / float(posts + 1))
            _box(b, "metal_dark", Vector3(px, 0.62, 0.0), Vector3(0.028, 0.72, 0.028))
    b.commit(root)
    root.set_meta("kind", "railing")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    return root


# ===========================================================================
#  SNOW CANNON — fan snow gun on a tripod with hose, valve stand & warning label
# ===========================================================================
static func _build_snow_cannon(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "SnowCannon"
    var b := Batch.new()
    var body_key: String = str(options.get("body_material", "cannon_yellow"))
    if not ["cannon_yellow", "orange_paint"].has(body_key):
        body_key = "cannon_yellow"
    # snow pad
    _drift(b, Vector3(0.05, 0.01, 0.05), 1.05, 0.15, 0.86)
    _drift(b, Vector3(-0.55, 0.0, -0.1), 0.48, 0.11, 0.42)
    _drift(b, Vector3(0.42, 0.0, 0.55), 0.5, 0.1, 0.42)
    # tripod: one rear leg, two front legs
    var collar := Vector3(0.0, 1.48, 0.0)
    var feet: Array = [Vector3(0.0, 0.05, 0.82), Vector3(-0.70, 0.05, -0.38), Vector3(0.70, 0.05, -0.38)]
    for fi in range(3):
        var foot: Vector3 = feet[fi]
        _cyl(b, "metal_dark", foot + Vector3(0, 0.0, 0), foot + Vector3(0, 0.07, 0), 0.14, 0.12, 12, true)
        _cyl(b, "orange_paint", foot + Vector3(0, 0.07, 0), foot + Vector3(0, 0.11, 0), 0.085, 0.075, 10, true)
        _cyl(b, "cannon_steel", foot + Vector3(0, 0.08, 0), collar, 0.048, 0.04, 10, true)
        _drift(b, foot + Vector3(0.06, 0.0, -0.05), 0.24, 0.085, 0.21)
        # hazard band on one leg
        if fi == 0:
            var hp: Vector3 = foot.lerp(collar, 0.28)
            _cyl(b, "hazard", hp, hp + (collar - foot).normalized() * 0.16, 0.052, 0.052, 10, true)
    # cross braces
    for pair in [[0, 1], [1, 2], [2, 0]]:
        var pa: Vector3 = (feet[pair[0]] as Vector3).lerp(collar, 0.46)
        var pb: Vector3 = (feet[pair[1]] as Vector3).lerp(collar, 0.46)
        _cyl(b, "cannon_steel", pa, pb, 0.024, 0.024, 8, true)
    # collar / neck / turret
    _cyl(b, "cannon_steel", collar + Vector3(0, -0.14, 0), collar + Vector3(0, 0.16, 0), 0.115, 0.13, 14, true)
    _cyl(b, "orange_paint", collar + Vector3(0, 0.16, 0), collar + Vector3(0, 0.25, 0), 0.125, 0.105, 14, true)
    _cyl(b, "cannon_steel", Vector3(0, 1.62, 0.03), Vector3(0, 2.08, -0.08), 0.085, 0.075, 12, true)
    _cyl(b, "metal_dark", Vector3(0.0, 1.87, -0.015), Vector3(0.0, 1.98, -0.035), 0.098, 0.098, 14, true)
    # pivot hub (axis X)
    var pivot := Vector3(0.0, 2.12, -0.10)
    _cyl(b, "metal_dark", pivot + Vector3(-0.20, 0, 0), pivot + Vector3(0.20, 0, 0), 0.155, 0.155, 16, true)
    for sx in [-1.0, 1.0]:
        _cyl(b, "orange_paint", pivot + Vector3(sx * 0.20, 0, 0), pivot + Vector3(sx * 0.245, 0, 0), 0.17, 0.15, 16, true)
        _cyl(b, "metal_galv", pivot + Vector3(sx * 0.245, 0, 0), pivot + Vector3(sx * 0.275, 0, 0), 0.075, 0.065, 12, true)
        # yoke plate from turret to trunnion
        _beam(b, "cannon_steel", Vector3(sx * 0.21, 1.98, -0.04), Vector3(sx * 0.21, 2.14, -0.11), 0.075, 0.12)
    # barrel orientation (elevated, pointing forward = -Z)
    var d := Vector3(0.0, 0.42, -1.0).normalized()
    var upv := Vector3(0.0, 1.0, 0.0)
    var side := d.cross(upv).normalized()  # roughly +X or -X
    var topv: Vector3 = side.cross(d).normalized()
    if topv.y < 0.0:
        topv = -topv
    var P: Vector3 = pivot + d * 0.12
    # fan shroud (rear)
    _cyl(b, "cannon_dark", P - d * 0.70, P - d * 0.36, 0.385, 0.40, 24, true)
    _torus(b, "metal_galv", P - d * 0.70, d, 0.365, 0.038, 22, 8)
    _cyl(b, "orange_paint", P - d * 0.42, P - d * 0.34, 0.405, 0.40, 24, true)
    _cyl(b, "cannon_dark", P - d * 0.34, P + d * 0.02, 0.395, 0.375, 24, false)
    # fan guard at the rear opening
    _cyl(b, "metal_dark", P - d * 0.735, P - d * 0.71, 0.09, 0.085, 12, true)
    for k in range(6):
        var ang: float = TAU * float(k) / 6.0
        var radial: Vector3 = side * cos(ang) + topv * sin(ang)
        _cyl(b, "metal_dark", P - d * 0.72 + radial * 0.07, P - d * 0.72 + radial * 0.36, 0.022, 0.018, 6, true)
    for k in range(3):
        var rr: float = 0.16 + 0.09 * float(k)
        _torus(b, "metal_dark", P - d * 0.725, d, rr, 0.018, 20, 6)
    # main yellow barrel
    _cyl(b, body_key, P + d * 0.02, P + d * 0.62, 0.345, 0.335, 24, false)
    _cyl(b, "cannon_dark", P + d * 0.62, P + d * 0.73, 0.352, 0.352, 24, true)
    _cyl(b, body_key, P + d * 0.73, P + d * 1.18, 0.33, 0.25, 24, false)
    _cyl(b, "cannon_dark", P + d * 1.18, P + d * 1.27, 0.275, 0.265, 24, true)
    _cyl(b, "orange_paint", P + d * 1.27, P + d * 1.43, 0.255, 0.25, 24, false)
    _cyl(b, "cannon_dark", P + d * 1.43, P + d * 1.46, 0.252, 0.252, 24, true)
    # nozzle cluster
    for k in range(8):
        var ang: float = TAU * float(k) / 8.0
        var radial: Vector3 = side * cos(ang) + topv * sin(ang)
        var n0: Vector3 = P + d * 1.44 + radial * 0.155
        _cyl(b, "brass", n0, n0 + d * 0.10, 0.036, 0.030, 8, true)
        _cyl(b, "metal_dark", n0 + d * 0.10, n0 + d * 0.125, 0.022, 0.024, 8, true)
    _cyl(b, "metal_dark", P + d * 1.44, P + d * 1.60, 0.085, 0.075, 14, true)
    _cyl(b, "brass", P + d * 1.60, P + d * 1.66, 0.062, 0.072, 14, true)
    # lifting handle on top of the barrel
    var hp0: Vector3 = P + d * 0.10 + topv * 0.34
    var hp1: Vector3 = P + d * 0.36 + topv * 0.34
    _cyl(b, "metal_galv", hp0, hp0 + topv * 0.15, 0.024, 0.024, 8, true)
    _cyl(b, "metal_galv", hp1, hp1 + topv * 0.15, 0.024, 0.024, 8, true)
    _cyl(b, "metal_galv", hp0 + topv * 0.15, hp1 + topv * 0.15, 0.026, 0.026, 8, true)
    # hazard band around barrel
    _cyl(b, "hazard", P + d * 0.82, P + d * 0.92, 0.322, 0.308, 24, true)
    _cyl(b, "cannon_dark", P + d * 0.86, P + d * 0.885, 0.327, 0.321, 24, true)
    # warning label plate on the top-left of the barrel
    var lab_c: Vector3 = P + d * 0.45 + topv * 0.345 - side * 0.0
    var lb := Basis(side, d, topv)  # local Z = topv... build simple plate on top
    var lob: Basis = Basis(-side.cross(d).normalized(), -d, topv).orthonormalized()
    # simpler: small dark plate on the yellow body top
    _box(b, "cream", lab_c, Vector3(0.36, 0.008, 0.22), lob)
    # hoses from barrel underside down to valve stand
    var m_base := Vector3(1.22, 0.0, 0.28)
    _hose(b, [P + d * 0.55 - topv * 0.30 + side * 0.10, Vector3(0.33, 1.55, -0.35), Vector3(0.72, 1.05, -0.06), Vector3(0.98, 0.56, 0.18), m_base + Vector3(-0.09, 0.46, 0.0)], 0.042)
    _hose(b, [P + d * 0.35 - topv * 0.31 - side * 0.10, Vector3(-0.28, 1.35, -0.28), Vector3(0.5, 0.75, 0.08), Vector3(1.05, 0.34, 0.25), m_base + Vector3(-0.11, 0.16, 0.04)], 0.036)
    # valve stand: orange post, manifold box, gauge, button
    _drift(b, m_base + Vector3(0.04, 0.02, 0.0), 0.46, 0.11, 0.38)
    _box(b, "metal_dark", m_base + Vector3(0, 0.045, 0), Vector3(0.46, 0.09, 0.36))
    _box(b, "orange_paint", m_base + Vector3(0, 0.45, 0), Vector3(0.075, 0.76, 0.075))
    _box(b, "cannon_steel", m_base + Vector3(0.0, 0.40, -0.02), Vector3(0.36, 0.28, 0.24))
    _box(b, "cannon_dark", m_base + Vector3(0.0, 0.63, -0.05), Vector3(0.28, 0.28, 0.16))
    # gauge (faces front)
    _cyl(b, "metal_dark", m_base + Vector3(-0.02, 0.65, -0.12), m_base + Vector3(-0.02, 0.65, -0.17), 0.085, 0.085, 18, true)
    _cyl(b, "cream", m_base + Vector3(-0.02, 0.65, -0.17), m_base + Vector3(-0.02, 0.65, -0.178), 0.070, 0.070, 18, true)
    _box(b, "trail_red", m_base + Vector3(0.065, 0.70, -0.03), Vector3(0.055, 0.075, 0.05))
    _box(b, "trail_green", m_base + Vector3(0.065, 0.60, -0.03), Vector3(0.055, 0.06, 0.05))
    _label(root, "ACHTUNG", _xf_flat(m_base + Vector3(0.0, 0.63, -0.137)), 0.052, Color(0.98, 0.88, 0.55), {"font": "latin", "px": 56})
    _label(root, "造雪机", _xf_flat(m_base + Vector3(0.0, 0.555, -0.137)), 0.056, Color(0.98, 0.88, 0.55), {"font": "cjk_bold", "px": 56})
    # snow resting on top of shroud & a few feet
    _snow_patch(b, P - d * 0.52 + topv * 0.39, Vector3(0.28, 0.055, 0.36), 12, 4)
    _snow_patch(b, P + d * 0.9 + topv * 0.33, Vector3(0.2, 0.04, 0.3), 12, 4)
    _icicle(b, P - d * 0.745 + Vector3(-0.26, 0.05, 0), 0.26, 0.028)
    _icicle(b, P - d * 0.745 + Vector3(0.29, 0.02, 0), 0.19, 0.024)
    b.commit(root)
    root.set_meta("kind", "snow_cannon")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    return root


## Smooth-ish rubber hose through a list of points.
static func _hose(b: Batch, pts: Array, r: float) -> void:
    for i in range(pts.size() - 1):
        var p0: Vector3 = pts[i]
        var p1: Vector3 = pts[i + 1]
        _cyl(b, "rubber", p0, p1, r, r, 9, true)
        if i > 0:
            _ellipsoid(b, "rubber", p0, Vector3(r, r, r), 9, 4)
    # steel coupling at both ends
    var a: Vector3 = pts[0]
    var c: Vector3 = pts[pts.size() - 1]
    _cyl(b, "metal_galv", a, a + (pts[1] - a).normalized() * 0.10, r * 1.22, r * 1.18, 10, true)
    _cyl(b, "metal_galv", c - (c - pts[pts.size() - 2]).normalized() * 0.10, c, r * 1.22, r * 1.18, 10, true)


# ===========================================================================
#  SUMMIT CROSS — 8 m timber cross with gold corona, cairn & bronze plaque
# ===========================================================================
static func _build_summit_cross(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "SummitCross"
    var b := Batch.new()
    var total_h: float = clampf(float(options.get("height", 8.0)), 5.0, 14.0)
    var cross_name: String = str(options.get("name", "ALPENKREUZ"))
    var elevation: String = str(options.get("elevation", "2 486 m ü. M."))
    var rng := RandomNumberGenerator.new()
    rng.seed = 7719
    # snow collar + drift
    _drift(b, Vector3(0, 0.04, 0.0), 2.0, 0.42, 1.75)
    _drift(b, Vector3(1.25, 0.0, 0.55), 0.85, 0.24, 0.75)
    _drift(b, Vector3(-1.15, 0.0, 0.7), 0.8, 0.22, 0.7)
    _drift(b, Vector3(-0.25, 0.0, -1.2), 1.05, 0.25, 0.55)
    # cairn: stacked, rotated gneiss blocks
    var base_layers: Array = [
        {"y": 0.26, "r": 0.92, "count": 6, "size": Vector2(0.78, 0.5), "h": 0.46},
        {"y": 0.66, "r": 0.68, "count": 5, "size": Vector2(0.64, 0.42), "h": 0.40},
        {"y": 1.02, "r": 0.46, "count": 4, "size": Vector2(0.52, 0.36), "h": 0.34},
        {"y": 1.30, "r": 0.28, "count": 3, "size": Vector2(0.42, 0.3), "h": 0.28},
    ]
    _box(b, "stone_dark", Vector3(0, 0.72, 0), Vector3(1.05, 1.25, 1.05))
    for li in range(base_layers.size()):
        var L: Dictionary = base_layers[li]
        var cnt: int = int(L["count"])
        for k in range(cnt):
            var ang: float = TAU * (float(k) + 0.35 * float(li)) / float(cnt) + rng.randf() * 0.25
            var rad: float = float(L["r"]) * (0.86 + rng.randf() * 0.22)
            var sz: Vector2 = L["size"]
            var sx: float = sz.x * (0.8 + rng.randf() * 0.42)
            var sd: float = sz.y * (0.8 + rng.randf() * 0.42)
            var hh: float = float(L["h"]) * (0.82 + rng.randf() * 0.36)
            var bx: float = cos(ang) * rad
            var bz: float = sin(ang) * rad
            var scl: float = 1.0 - 0.12 * float(li)
            var basis := Basis(Vector3.UP, ang + rng.randf() * 0.8) * Basis(Vector3.RIGHT, (rng.randf() - 0.5) * 0.24) * Basis(Vector3.BACK, (rng.randf() - 0.5) * 0.22)
            var key: String = "stone" if rng.randf() > 0.35 else "stone_dark"
            _box(b, key, Vector3(bx * scl, float(L["y"]) + rng.randf() * 0.08, bz * scl), Vector3(sx, hh, sd), basis)
            if rng.randf() > 0.55:
                _snow_patch(b, Vector3(bx * scl, float(L["y"]) + hh * 0.5 + 0.02, bz * scl), Vector3(sx * 0.38, 0.07, sd * 0.36), 10, 4, rng.randf() * 60.0)
    # snow dusting on the cairn
    _snow_patch(b, Vector3(0.0, 1.48, 0.02), Vector3(0.62, 0.16, 0.58), 14, 5)
    _snow_patch(b, Vector3(0.42, 1.18, -0.34), Vector3(0.35, 0.09, 0.28), 12, 4, 20.0)
    # steel shoe where the cross enters the cairn
    _box(b, "metal_dark", Vector3(0.0, 1.52, 0.0), Vector3(0.40, 0.30, 0.38))
    _box(b, "metal_galv", Vector3(0.0, 1.655, 0.0), Vector3(0.44, 0.035, 0.42))
    for sx in [-1.0, 1.0]:
        for sz in [-1.0, 1.0]:
            _cyl(b, "metal_galv", Vector3(sx * 0.16, 1.67, sz * 0.15), Vector3(sx * 0.16, 1.70, sz * 0.15), 0.035, 0.028, 8, true)
    # cross timbers
    var cross_bottom: float = 1.55
    var y_arm: float = cross_bottom + (total_h - cross_bottom) * 0.69
    var arm_len: float = clampf(total_h * 0.43, 2.2, 5.2)
    var beam_w: float = 0.27
    var beam_d: float = 0.23
    var vert_h: float = total_h - cross_bottom
    _box(b, "wood_dark", Vector3(0.0, cross_bottom + vert_h * 0.5, 0.0), Vector3(beam_w, vert_h, beam_d))
    _box(b, "wood_dark", Vector3(0.0, y_arm, 0.0), Vector3(arm_len, beam_w * 0.92, beam_d * 0.92))
    # subtle weathered accent strips on the front face of vertical beam
    for k in range(4):
        _box(b, "wood", Vector3(-0.075 + 0.05 * float(k), cross_bottom + vert_h * (0.18 + 0.17 * float(k)), -beam_d * 0.5 - 0.006), Vector3(0.022, vert_h * 0.12, 0.012))
    # iron straps around the arms & vertical
    for yy in [cross_bottom + 0.42, y_arm - 0.62, y_arm + 0.86, total_h - 0.42]:
        _box(b, "iron", Vector3(0.0, yy, 0.0), Vector3(beam_w + 0.035, 0.075, beam_d + 0.035))
    for sx in [-1.0, 1.0]:
        var ex: float = sx * (arm_len * 0.5 - 0.13)
        _box(b, "iron", Vector3(ex, y_arm, 0.0), Vector3(0.09, beam_w * 0.92 + 0.035, beam_d * 0.92 + 0.035))
        _box(b, "orange_paint", Vector3(sx * (arm_len * 0.5 - 0.31), y_arm, 0.0), Vector3(0.075, beam_w * 0.92 + 0.024, beam_d * 0.92 + 0.024))
    # gold corona ring + rays around the crossing on the front face
    var ring_z: float = -beam_d * 0.5 - 0.09
    _torus(b, "brass", Vector3(0.0, y_arm, ring_z), Vector3(0, 0, 1), 0.67, 0.036, 28, 8)
    _torus(b, "brass", Vector3(0.0, y_arm, ring_z - 0.01), Vector3(0, 0, 1), 0.50, 0.018, 24, 6)
    for k in range(12):
        var ang: float = TAU * float(k) / 12.0 + PI * 0.5
        var dir2 := Vector2(cos(ang), sin(ang))
        var r_in: float = 0.71
        var r_out: float = 0.94 if k % 3 == 0 else 0.84
        _cyl(b, "brass", Vector3(dir2.x * r_in, y_arm + dir2.y * r_in, ring_z), Vector3(dir2.x * r_out, y_arm + dir2.y * r_out, ring_z), 0.026, 0.004, 6, true)
    # gold finial + snow
    _ellipsoid(b, "brass", Vector3(0, total_h + 0.02, 0), Vector3(0.125, 0.15, 0.125), 14, 6)
    _cyl(b, "brass", Vector3(0, total_h - 0.28, 0), Vector3(0, total_h, 0), 0.16, 0.12, 12, true)
    _snow_patch(b, Vector3(0.06, total_h + 0.19, 0.03), Vector3(0.155, 0.1, 0.14), 12, 5)
    # snow resting on the arms
    for sx in [-1.0, 1.0]:
        for k in range(2):
            var px: float = sx * (0.42 + 0.62 * float(k))
            _snow_patch(b, Vector3(px, y_arm + beam_w * 0.46 + 0.035, -0.01), Vector3(0.38, 0.065, 0.125), 12, 5)
        _snow_patch(b, Vector3(sx * (arm_len * 0.5 - 0.06), y_arm + 0.12, 0.0), Vector3(0.13, 0.085, 0.14), 10, 4)
    _snow_patch(b, Vector3(0.02, y_arm + 0.36, 0.0), Vector3(0.20, 0.11, 0.16), 12, 5)
    # guy cables to ground anchors
    var anchor_y: float = 0.13
    for sx in [-1.0, 1.0]:
        var top: Vector3 = Vector3(sx * 0.13, y_arm + 0.75, 0.08)
        var anchor: Vector3 = Vector3(sx * 2.55, anchor_y, 0.72)
        _cyl(b, "metal_galv", top, anchor, 0.015, 0.015, 6, true)
        _cyl(b, "metal_dark", top + Vector3(0, -0.35, 0.02), top, 0.026, 0.026, 8, true)
        _box(b, "stone_dark", anchor + Vector3(0, 0.0, 0), Vector3(0.48, 0.26, 0.42), Basis(Vector3.UP, 0.3 * sx))
        _drift(b, anchor + Vector3(0.05, 0.06, 0.0), 0.38, 0.12, 0.33)
    # bronze plaque on the cairn front
    var plaque_pos := Vector3(0.0, 0.93, -0.90)
    var pxf: Transform3D = Transform3D(Basis(Vector3.UP, 0.0) * Basis(Vector3.RIGHT, deg_to_rad(-9.0)), plaque_pos)
    _lbox(b, "wood_dark", pxf, Vector3(0, 0, -0.02), Vector3(1.08, 0.52, 0.07))
    _lbox(b, "brass", pxf, Vector3(0, 0.235, -0.058), Vector3(0.98, 0.022, 0.012))
    _lbox(b, "brass", pxf, Vector3(0, -0.235, -0.058), Vector3(0.98, 0.022, 0.012))
    _lellipsoid(b, "snow", pxf, Vector3(0.1, 0.30, -0.02), Vector3(0.48, 0.065, 0.085), 12, 4)
    _label(root, cross_name, pxf * Transform3D(Basis.IDENTITY, Vector3(0.0, 0.085, -0.066)), 0.125, Color(0.95, 0.83, 0.55), {"font": "latin", "px": 80})
    _label(root, elevation, pxf * Transform3D(Basis.IDENTITY, Vector3(0.0, -0.075, -0.066)), 0.070, Color(0.94, 0.91, 0.82), {"font": "cjk", "px": 56})
    _label(root, "峰顶十字架", pxf * Transform3D(Basis.IDENTITY, Vector3(0.0, -0.175, -0.066)), 0.056, Color(0.86, 0.82, 0.72, 0.9), {"font": "cjk", "px": 48})
    b.commit(root)
    root.set_meta("kind", "summit_cross")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    return root


# ===========================================================================
#  ARCH — timber boarding gateway with gabled snow roof and warm lanterns
# ===========================================================================
static func _build_arch(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "BoardingArch"
    var b := Batch.new()
    var width: float = clampf(float(options.get("width", 4.8)), 3.6, 9.0)
    var title: String = str(options.get("title", "缆车乘坐区"))
    var subtitle: String = str(options.get("subtitle", "LIFT BOARDING"))
    var accent: Color = _col(options.get("accent_color", PALETTE["orange"]), PALETTE["orange"])
    var akey: String = _paint_key(accent)
    var half: float = width * 0.5
    var post_h: float = 3.02
    for sx in [-1.0, 1.0]:
        var x: float = sx * half
        # stone foot + snow
        _box(b, "stone", Vector3(x, 0.21, 0.0), Vector3(0.70, 0.42, 0.70))
        _box(b, "stone_dark", Vector3(x + sx * 0.04, 0.44, -0.06), Vector3(0.56, 0.12, 0.58))
        _drift(b, Vector3(x + sx * 0.1, 0.0, -0.05), 0.66, 0.16, 0.58)
        _drift(b, Vector3(x - sx * 0.3, 0.0, 0.24), 0.4, 0.11, 0.34)
        # main timber post
        _box(b, "wood_dark", Vector3(x, 0.48 + (post_h - 0.48) * 0.5, 0.0), Vector3(0.36, post_h - 0.48, 0.36))
        _box(b, "wood_light", Vector3(x, 0.52, 0.0), Vector3(0.46, 0.14, 0.46))
        _box(b, "wood_dark", Vector3(x, 2.94, 0.0), Vector3(0.48, 0.18, 0.46))
        _box(b, akey, Vector3(x, 1.06, 0.0), Vector3(0.39, 0.13, 0.39))
        _box(b, "iron", Vector3(x, 2.20, 0.0), Vector3(0.385, 0.05, 0.385))
        # carved front fluting (two shallow light strips)
        _box(b, "wood", Vector3(x - 0.09, 1.72, -0.186), Vector3(0.055, 0.86, 0.022))
        _box(b, "wood", Vector3(x + 0.09, 1.72, -0.186), Vector3(0.055, 0.86, 0.022))
        # knee braces to header
        _beam(b, "wood_dark", Vector3(x - sx * 0.28, 2.22, 0.0), Vector3(x - sx * 0.94, 2.98, 0.0), 0.13, 0.17)
        _beam(b, "wood_light", Vector3(x - sx * 0.32, 2.35, -0.10), Vector3(x - sx * 0.86, 2.97, -0.10), 0.045, 0.06)
    # header beam
    _box(b, "wood_dark", Vector3(0.0, 3.18, 0.0), Vector3(width + 1.05, 0.26, 0.32))
    _box(b, akey, Vector3(0.0, 3.085, -0.14), Vector3(width + 0.86, 0.075, 0.04))
    _box(b, "wood_light", Vector3(0.0, 3.315, 0.0), Vector3(width + 1.12, 0.07, 0.36))
    # sign board
    var sign_w: float = width - 0.55
    var sign_h: float = 0.86
    var sign_y: float = 3.67
    var sign_z: float = -0.125
    _box(b, "wood_dark", Vector3(0.0, sign_y, sign_z), Vector3(sign_w, sign_h, 0.12))
    _box(b, "wood", Vector3(0.0, sign_y, sign_z - 0.062), Vector3(sign_w - 0.24, sign_h - 0.22, 0.015))
    _box(b, akey, Vector3(0.0, sign_y + sign_h * 0.5 - 0.055, sign_z - 0.071), Vector3(sign_w - 0.06, 0.04, 0.016))
    _box(b, akey, Vector3(0.0, sign_y - sign_h * 0.5 + 0.055, sign_z - 0.071), Vector3(sign_w - 0.06, 0.04, 0.016))
    _box(b, "cream", Vector3(-sign_w * 0.5 + 0.075, sign_y, sign_z - 0.071), Vector3(0.022, sign_h - 0.12, 0.014))
    _box(b, "cream", Vector3(sign_w * 0.5 - 0.075, sign_y, sign_z - 0.071), Vector3(0.022, sign_h - 0.12, 0.014))
    _snow_patch(b, Vector3(0.12, sign_y + sign_h * 0.5 + 0.06, sign_z), Vector3(sign_w * 0.46, 0.06, 0.10), 14, 4)
    var title_em: float = clampf(0.335 + (width - 4.8) * 0.024, 0.335, 0.45)
    var sub_em: float = clampf(0.155 + (width - 4.8) * 0.010, 0.155, 0.20)
    _label(root, title, _xf_flat(Vector3(0.0, sign_y + 0.135, sign_z - 0.074)), title_em, Color(0.975, 0.955, 0.89), {"font": "cjk_bold", "px": 88, "outline": 4, "outline_color": Color(0.03, 0.035, 0.04, 0.6)})
    var sub_col: Color = Color(0.96, 0.82, 0.6)
    var sub_font: String = "cjk_bold" if _has_cjk(subtitle) else "latin"
    _label(root, subtitle, _xf_flat(Vector3(0.0, sign_y - 0.215, sign_z - 0.074)), sub_em, sub_col, {"font": sub_font, "px": 72})
    # small accent arrow triangles at the ends of the subtitle
    for sx in [-1.0, 1.0]:
        _box(b, akey, Vector3(sx * (sign_w * 0.5 - 0.25), sign_y - 0.215, sign_z - 0.072), Vector3(0.11, 0.035, 0.012))
    # mini gable snow roof (ridge along X)
    var roof_half: float = 0.78
    var roof_eave_y: float = 4.02
    var pitch: float = deg_to_rad(21.0)
    var rise: float = roof_half * tan(pitch)
    var ridge_y: float = roof_eave_y + rise
    var rw: float = width + 0.72
    for sz in [-1.0, 1.0]:
        # slope from ridge (z=0) to eave (z = sz*roof_half)
        var cntr := Vector3(0.0, (roof_eave_y + ridge_y) * 0.5, sz * roof_half * 0.5)
        var bs: Basis = Basis(Vector3.UP, PI if sz > 0.0 else 0.0) * Basis(Vector3.RIGHT, sz * -pitch)
        # local X = down-slope; for sz=-1 (front) down-slope = -Z: R_y(PI)*Rx(-pitch) -> local X stays +X! Use direct basis instead.
        var slope_len: float = sqrt(roof_half * roof_half + rise * rise)
        var x_axis := Vector3(1.0, 0.0, 0.0)
        var z_axis := Vector3(0.0, 0.0, sz)
        var y_axis: Vector3 = z_axis.cross(x_axis).normalized()
        # choose normal pointing up
        if sz < 0.0:
            z_axis = Vector3(0.0, 0.0, -1.0)
            y_axis = z_axis.cross(x_axis).normalized()  # (0,0,-1)x(1,0,0) = (0,-1,0) -> flip
            if y_axis.y < 0.0:
                z_axis = -z_axis
                y_axis = z_axis.cross(x_axis).normalized()
        # simpler & robust: construct with (x_axis, normal, cross)
        var nrm := Vector3(0.0, cos(pitch), sz * sin(pitch))
        var xb := Vector3(1.0, 0.0, 0.0)
        var zb: Vector3 = xb.cross(nrm).normalized()
        # make right-handed: x × y = z
        var bb := Basis(xb, nrm, zb)
        if bb.determinant() < 0.0:
            bb = Basis(xb, nrm, -zb)
        var slab_center: Vector3 = Vector3(0.0, ridge_y - rise * 0.5, sz * roof_half * 0.5) + nrm * 0.04
        _box(b, "roof_metal", slab_center, Vector3(rw, 0.10, slope_len + 0.08), bb)
        # snow slab
        var snow_center: Vector3 = slab_center + nrm * 0.14
        _box(b, "snow", snow_center, Vector3(rw + 0.08, 0.16, slope_len + 0.16), bb)
        _cyl(b, "snow", Vector3(-rw * 0.5, roof_eave_y + 0.10, sz * (roof_half + 0.03)), Vector3(rw * 0.5, roof_eave_y + 0.10, sz * (roof_half + 0.03)), 0.085, 0.085, 10, true)
        # bargeboards on the gable ends
        for sx in [-1.0, 1.0]:
            var bx: float = sx * (rw * 0.5 - 0.05)
            _beam(b, "wood_dark", Vector3(bx, roof_eave_y + 0.03, sz * (roof_half + 0.01)), Vector3(bx, ridge_y + 0.02, 0.0), 0.10, 0.17)
        # icicles along the eave
        for k in range(4):
            var ix: float = -rw * 0.5 + 0.55 + 0.55 * float(k) + (0.12 if sz > 0.0 else 0.0)
            _icicle(b, Vector3(ix, roof_eave_y + 0.01, sz * (roof_half + 0.02)), 0.22 + 0.1 * float((k * 3 + 1) % 3), 0.023)
    # snow ridge roll
    _cyl(b, "snow", Vector3(-rw * 0.5, ridge_y + 0.20, 0.0), Vector3(rw * 0.5, ridge_y + 0.20, 0.0), 0.13, 0.13, 12, true)
    _snow_patch(b, Vector3(-rw * 0.32, ridge_y + 0.26, 0.02), Vector3(0.38, 0.08, 0.17), 12, 4)
    _snow_patch(b, Vector3(rw * 0.22, ridge_y + 0.26, -0.02), Vector3(0.5, 0.09, 0.18), 12, 4)
    # roof support brackets from posts to roof (small rafters under the mini roof)
    for sx in [-1.0, 1.0]:
        _box(b, "wood_dark", Vector3(sx * (width * 0.5 - 0.32), 3.94, 0.12), Vector3(0.16, 0.24, 0.70))
        _box(b, "wood_dark", Vector3(sx * (width * 0.5 - 0.32), 3.94, -0.12), Vector3(0.16, 0.24, 0.70))
    # hanging lanterns under the header
    for sx in [-1.0, 1.0]:
        var lx: float = sx * (width * 0.5 - 0.72)
        _cyl(b, "iron", Vector3(lx, 3.05, -0.20), Vector3(lx, 2.84, -0.20), 0.018, 0.018, 6, true)
        _box(b, "iron", Vector3(lx, 2.80, -0.20), Vector3(0.15, 0.045, 0.15))
        _box(b, "lantern_glass", Vector3(lx, 2.665, -0.20), Vector3(0.125, 0.22, 0.125))
        for ex in [-1.0, 1.0]:
            for ez in [-1.0, 1.0]:
                _box(b, "iron", Vector3(lx + ex * 0.070, 2.665, -0.20 + ez * 0.070), Vector3(0.022, 0.25, 0.022))
        _box(b, "iron", Vector3(lx, 2.555, -0.20), Vector3(0.17, 0.035, 0.17))
        _lellipsoid(b, "snow", Transform3D.IDENTITY, Vector3(lx, 2.845, -0.20), Vector3(0.075, 0.035, 0.075), 10, 4)
    # snow piled against the posts
    _drift(b, Vector3(-half - 0.25, 0.0, -0.3), 0.5, 0.14, 0.45)
    _drift(b, Vector3(half + 0.3, 0.0, -0.2), 0.55, 0.14, 0.5)
    b.commit(root)
    if bool(options.get("lights", true)):
        for sx in [-1.0, 1.0]:
            _add_omni(root, Vector3(sx * (width * 0.5 - 0.72), 2.62, -0.38), Color(1.0, 0.66, 0.34), 0.85, 4.6)
    root.set_meta("kind", "arch")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    return root


# ===========================================================================
#  LIFT CHAIR — 3-seat chairlift carrier with hanger, grip, safety bar & snow
#  Origin = ground centre below the seat; grip sits at meta "grip_offset".
# ===========================================================================
static func _build_lift_chair(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "LiftChair"
    var b := Batch.new()
    var accent: Color = _col(options.get("accent_color", PALETTE["orange"]), PALETTE["orange"])
    var akey: String = _paint_key(accent)
    var cushion_key: String = str(options.get("cushion", "cushion"))
    var grip_pos := Vector3(0.0, 4.46, 0.08)
    # --- hanger assembly ---
    _box(b, "metal_dark", grip_pos, Vector3(0.46, 0.17, 0.24))
    _box(b, "metal_dark", grip_pos + Vector3(0.0, 0.11, 0.0), Vector3(0.30, 0.10, 0.34))
    _box(b, "orange_paint", grip_pos + Vector3(0.0, 0.02, -0.15), Vector3(0.30, 0.12, 0.08))
    _cyl(b, "metal_galv", grip_pos + Vector3(-0.25, 0.02, 0.0), grip_pos + Vector3(0.25, 0.02, 0.0), 0.045, 0.045, 10, true)
    # pipe: vertical then curved forward/down to the chair back
    var hanger_pts: Array = [
        grip_pos + Vector3(0.0, -0.10, 0.0),
        Vector3(0.0, 2.96, 0.09),
        Vector3(0.0, 2.52, 0.09),
        Vector3(0.0, 2.22, 0.19),
        Vector3(0.0, 2.02, 0.32),
        Vector3(0.0, 1.88, 0.36),
    ]
    for i in range(hanger_pts.size() - 1):
        _cyl(b, "metal_steel", hanger_pts[i], hanger_pts[i + 1], 0.062, 0.062, 12, true)
        if i > 0:
            _ellipsoid(b, "metal_steel", hanger_pts[i], Vector3(0.07, 0.07, 0.07), 12, 5)
    _cyl(b, akey, Vector3(0.0, 3.05, 0.09), Vector3(0.0, 3.20, 0.09), 0.075, 0.075, 12, true)
    _cyl(b, "reflector", Vector3(0.0, 3.26, 0.09), Vector3(0.0, 3.36, 0.09), 0.07, 0.07, 12, true)
    # yoke at hanger bottom
    _box(b, "metal_dark", Vector3(0.0, 1.90, 0.34), Vector3(0.34, 0.16, 0.14))
    _box(b, "metal_dark", Vector3(0.0, 1.86, 0.10), Vector3(0.12, 0.10, 0.62))
    # --- chair frame ---
    var seat_y: float = 1.30
    var chair_w: float = 1.78
    for sx in [-1.0, 1.0]:
        # side arm tubes: lower frame, front post, armrest
        _cyl(b, "metal_steel", Vector3(sx * 0.90, 1.16, 0.24), Vector3(sx * 0.90, 1.16, -0.34), 0.036, 0.036, 10, true)
        _cyl(b, "metal_steel", Vector3(sx * 0.90, 1.16, -0.30), Vector3(sx * 0.90, 1.72, -0.30), 0.034, 0.034, 10, true)
        _cyl(b, "metal_steel", Vector3(sx * 0.90, 1.72, -0.34), Vector3(sx * 0.90, 1.72, 0.30), 0.034, 0.034, 10, true)
        _cyl(b, "metal_steel", Vector3(sx * 0.90, 1.20, 0.28), Vector3(sx * 0.90, 1.82, 0.36), 0.034, 0.034, 10, true)
        # accent side panel
        _beam(b, akey, Vector3(sx * 0.93, 1.22, 0.25), Vector3(sx * 0.93, 1.74, 0.30), 0.055, 0.34)
        _cyl(b, "rubber", Vector3(sx * 0.94, 1.73, -0.30), Vector3(sx * 0.94, 1.73, 0.28), 0.042, 0.042, 10, true)
    # cross tubes under the seat
    _cyl(b, "metal_steel", Vector3(-0.92, 1.16, 0.24), Vector3(0.92, 1.16, 0.24), 0.036, 0.036, 10, true)
    _cyl(b, "metal_steel", Vector3(-0.92, 1.16, -0.32), Vector3(0.92, 1.16, -0.32), 0.036, 0.036, 10, true)
    _box(b, "metal_dark", Vector3(0.0, 1.19, 0.26), Vector3(1.80, 0.07, 0.09))
    # seat cushions (3 places)
    for ci in range(3):
        var cx: float = -0.55 + 0.55 * float(ci)
        # seat pan + cushion
        _box(b, "metal_dark", Vector3(cx, 1.22, -0.03), Vector3(0.48, 0.045, 0.58))
        _box(b, cushion_key, Vector3(cx, 1.30, -0.05), Vector3(0.47, 0.105, 0.52))
        _box(b, akey, Vector3(cx, 1.345, -0.315), Vector3(0.47, 0.02, 0.035))
        # backrest frame + cushion (leaning back ~10 deg)
        var bb := Basis(Vector3.RIGHT, deg_to_rad(10.0))
        _box(b, "metal_dark", Vector3(cx, 1.62, 0.335), Vector3(0.48, 0.60, 0.05), bb)
        _box(b, cushion_key, Vector3(cx, 1.62, 0.295), Vector3(0.47, 0.57, 0.10), bb)
        _box(b, akey, Vector3(cx, 1.925, 0.425), Vector3(0.47, 0.045, 0.10), bb)
    # backrest top rail & snow
    _box(b, "metal_steel", Vector3(0.0, 1.96, 0.44), Vector3(chair_w, 0.07, 0.09), Basis(Vector3.RIGHT, deg_to_rad(10.0)))
    # snow resting on the top of the backrest
    _snow_patch(b, Vector3(-0.58, 1.985, 0.40), Vector3(0.30, 0.045, 0.085), 12, 4)
    _snow_patch(b, Vector3(0.08, 1.995, 0.41), Vector3(0.36, 0.05, 0.09), 12, 4)
    _snow_patch(b, Vector3(0.61, 1.98, 0.39), Vector3(0.24, 0.04, 0.08), 12, 4)
    # snow patches on the seat front edges
    _snow_patch(b, Vector3(-0.46, 1.365, -0.265), Vector3(0.24, 0.035, 0.075), 12, 4)
    _snow_patch(b, Vector3(0.62, 1.36, -0.27), Vector3(0.20, 0.032, 0.07), 12, 4)
    # safety bar lowered with footrests
    _cyl(b, "metal_steel", Vector3(-0.93, 1.82, 0.20), Vector3(-0.78, 1.38, -0.56), 0.034, 0.034, 10, true)
    _cyl(b, "metal_steel", Vector3(0.93, 1.82, 0.20), Vector3(0.78, 1.38, -0.56), 0.034, 0.034, 10, true)
    _cyl(b, "metal_steel", Vector3(-0.78, 1.38, -0.56), Vector3(0.78, 1.38, -0.56), 0.036, 0.036, 10, true)
    _cyl(b, akey, Vector3(-0.36, 1.38, -0.56), Vector3(0.36, 1.38, -0.56), 0.046, 0.046, 10, true)
    _ellipsoid(b, "metal_dark", Vector3(-0.93, 1.82, 0.20), Vector3(0.055, 0.055, 0.055), 10, 4)
    _ellipsoid(b, "metal_dark", Vector3(0.93, 1.82, 0.20), Vector3(0.055, 0.055, 0.055), 10, 4)
    for sx in [-1.0, 1.0]:
        _box(b, "metal_dark", Vector3(sx * 0.36, 1.30, -0.60), Vector3(0.34, 0.035, 0.22), Basis(Vector3.RIGHT, deg_to_rad(-8.0)))
        _snow_patch(b, Vector3(sx * 0.36, 1.34, -0.64), Vector3(0.13, 0.03, 0.075), 10, 4)
    _drift(b, Vector3(0.0, 0.01, 0.0), 0.9, 0.06, 0.5)
    b.commit(root)
    root.set_meta("kind", "lift_chair")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    root.set_meta("grip_offset", grip_pos)
    root.set_meta("seat_height", 1.24)
    return root


# ===========================================================================
#  STATION SIGN — freestanding lift station name board (helper for main world)
# ===========================================================================
static func build_station_sign(lift_name: String = "GIPFELBAHN", is_top: bool = true, accent: Variant = null, subtitle: String = "") -> Node3D:
    var root := Node3D.new()
    root.name = "StationSign"
    var b := Batch.new()
    var ac: Color = _col(accent, PALETTE["orange"])
    var akey: String = _paint_key(ac)
    var sub: String = subtitle
    if sub == "":
        sub = "全景缆车 · PANORAMABAHN"
    var kind_line: String = "BERGSTATION  ·  山顶站" if is_top else "TALSTATION  ·  山脚站"
    var bw: float = 4.2
    var bh: float = 1.36
    var cy: float = 2.28
    # posts, feet & snow
    for sx in [-1.0, 1.0]:
        var px: float = sx * 1.72
        _box(b, "stone", Vector3(px, 0.17, 0.0), Vector3(0.56, 0.34, 0.56))
        _drift(b, Vector3(px + sx * 0.08, 0.0, 0.02), 0.52, 0.13, 0.44)
        _box(b, "wood_dark", Vector3(px, 0.34 + 1.42, 0.08), Vector3(0.17, 2.84, 0.17))
        _box(b, "wood_light", Vector3(px, 0.43, 0.08), Vector3(0.24, 0.12, 0.24))
        _box(b, "iron", Vector3(px, 2.96, 0.08), Vector3(0.21, 0.06, 0.21))
        _snow_patch(b, Vector3(px, 3.08, 0.08), Vector3(0.16, 0.08, 0.16), 12, 4)
    # board
    _box(b, "wood_dark", Vector3(0.0, cy, -0.02), Vector3(bw, bh, 0.16))
    _box(b, "wood", Vector3(0.0, cy, -0.105), Vector3(bw - 0.28, bh - 0.28, 0.02))
    _box(b, "cream", Vector3(0.0, cy + bh * 0.5 - 0.075, -0.118), Vector3(bw - 0.10, 0.028, 0.012))
    _box(b, "cream", Vector3(0.0, cy - bh * 0.5 + 0.145, -0.118), Vector3(bw - 0.10, 0.022, 0.012))
    _box(b, akey, Vector3(0.0, cy - bh * 0.5 + 0.065, -0.118), Vector3(bw - 0.10, 0.085, 0.022))
    _snow_patch(b, Vector3(0.25, cy + bh * 0.5 + 0.08, 0.0), Vector3(bw * 0.40, 0.09, 0.14), 14, 5)
    _snow_patch(b, Vector3(-0.9, cy + bh * 0.5 + 0.09, 0.04), Vector3(0.75, 0.085, 0.15), 12, 5)
    _label(root, lift_name, _xf_flat(Vector3(0.0, cy + 0.245, -0.124)), 0.47, Color(0.975, 0.955, 0.89), {"font": "latin", "px": 96, "outline": 5, "outline_color": Color(0.03, 0.04, 0.045, 0.55)})
    _label(root, sub, _xf_flat(Vector3(0.0, cy - 0.11, -0.124)), 0.155, Color(0.95, 0.88, 0.72), {"font": "cjk_bold", "px": 72})
    _label(root, kind_line, _xf_flat(Vector3(0.0, cy - 0.36, -0.124)), 0.105, Color(0.98, 0.84, 0.62), {"font": "cjk", "px": 60})
    b.commit(root)
    root.set_meta("kind", "station_sign")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    root.set_meta("lift_name", lift_name)
    root.set_meta("is_top", is_top)
    return root


# ===========================================================================
#  CHALET — two-storey Swiss chalet: stone plinth, warm plaster ground floor,
#  dark larch upper floor with jetty, carved balcony, snow-laden gable roof,
#  glowing windows, shutters, stone chimney and firewood.
#  Origin at ground centre, main gable + balcony + door face -Z.
# ===========================================================================
static func _build_chalet(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "Chalet"
    var b := Batch.new()
    var rng := RandomNumberGenerator.new()
    rng.seed = int(options.get("seed", 1207))
    var w: float = clampf(float(options.get("width", 9.0)), 6.2, 13.0)
    var d: float = clampf(float(options.get("depth", 7.0)), 5.2, 10.0)
    var sc: float = clampf(float(options.get("scale", 1.0)), 0.45, 2.5)
    var lite: bool = bool(options.get("lite", not bool(options.get("lights", true))))
    var shutter_key: String = "shutter"
    var shut_opt: Variant = options.get("shutter_color", "green")
    if shut_opt is Color:
        shutter_key = _paint_key(shut_opt)
    elif shut_opt is String:
        var sl: String = str(shut_opt).strip_edges().to_lower()
        if sl == "red":
            shutter_key = "shutter_red"
        elif sl == "green" or sl == "":
            shutter_key = "shutter"
        else:
            shutter_key = _paint_key(_col(shut_opt, PALETTE["green"]))
    var name_text: String = str(options.get("name", "CHALET ALPENRUH"))
    var number: String = str(options.get("number", "12"))
    var lights_on: bool = bool(options.get("lights", true))
    var pane_keys: Array = ["window_warm", "window_amber", "window_warm", "window_dim", "window_warm", "window_amber"]
    # ------------------------------------------------------------------ dims
    var plinth_h: float = 0.52
    var ground_h: float = 2.42
    var belt_y: float = plinth_h + ground_h          # 2.94
    var belt_h: float = 0.20
    var wood_base: float = belt_y + belt_h           # 3.14
    var wood_h: float = 2.10
    var wall_top: float = wood_base + wood_h         # 5.24
    var hw: float = w * 0.5
    var hd: float = d * 0.5
    var up_w: float = w + 0.30
    var up_d: float = d + 0.30
    var uhw: float = up_w * 0.5
    var uhd: float = up_d * 0.5
    var roof_half: float = hw + 0.86
    var roof_depth: float = d + 1.70
    var roof_thick: float = 0.20
    var pitch: float = deg_to_rad(27.0)
    var eave_y: float = wall_top - 0.14
    var rise: float = roof_half * tan(pitch)
    var ridge_top: float = eave_y + rise
    var gable_apex: float = ridge_top - roof_thick / cos(pitch) - 0.02

    # ---------------------------------------------------------- stone plinth
    _box(b, "stone_dark", Vector3(0, 0.055, 0), Vector3(w + 0.42, 0.13, d + 0.42))
    _box(b, "stone", Vector3(0, 0.10 + (plinth_h - 0.10) * 0.5, 0), Vector3(w + 0.28, plinth_h - 0.10, d + 0.28))
    for sx in [-1.0, 1.0]:
        for sz in [-1.0, 1.0]:
            _box(b, "stone_dark", Vector3(sx * (hw + 0.175), 0.30, sz * (hd + 0.175)), Vector3(0.25, 0.36, 0.25))
            _box(b, "stone", Vector3(sx * (hw + 0.18), 0.13, sz * (hd + 0.18)), Vector3(0.30, 0.18, 0.30))

    # -------------------------------------------------- ground floor plaster
    _box(b, "plaster", Vector3(0, plinth_h + ground_h * 0.5, 0), Vector3(w - 0.04, ground_h, d - 0.04))
    for sx in [-1.0, 1.0]:
        for sz in [-1.0, 1.0]:
            _box(b, "wood_dark", Vector3(sx * (hw - 0.035), plinth_h + ground_h * 0.5, sz * (hd - 0.035)), Vector3(0.20, ground_h, 0.20))
    _box(b, "wood_dark", Vector3(0, plinth_h + 0.06, 0), Vector3(w + 0.10, 0.12, d + 0.10))
    # exposed timber posts on the ground floor front corners & mid wall
    for sx in [-1.0, 1.0]:
        _box(b, "wood_dark", Vector3(sx * (hw - 0.34), plinth_h + ground_h * 0.5 + 0.05, -hd - 0.035), Vector3(0.14, ground_h - 0.10, 0.08))
        _box(b, "wood_light", Vector3(sx * (hw - 0.34), plinth_h + 0.28, -hd - 0.085), Vector3(0.17, 0.12, 0.05))
    # little carved brackets at the ground-floor corner posts
    for sx in [-1.0, 1.0]:
        _beam(b, "wood_dark", Vector3(sx * (hw - 0.34), 2.62, -hd - 0.06), Vector3(sx * (hw - 0.68), 2.86, -hd - 0.06), 0.10, 0.14)

    # ------------------------------------------------------- jetty belt beam
    _box(b, "wood_dark", Vector3(0, belt_y + belt_h * 0.5, 0), Vector3(w + 0.46, belt_h, d + 0.46))
    _box(b, "wood_light", Vector3(0, belt_y + belt_h + 0.035, 0), Vector3(w + 0.40, 0.07, d + 0.40))
    for sx in [-3.4, -1.7, 0.0, 1.7, 3.4]:
        var bx: float = clampf(sx, -(hw - 0.4) * 0.94, (hw - 0.4) * 0.94)
        _box(b, "wood_dark", Vector3(bx, belt_y - 0.055, -hd - 0.155), Vector3(0.14, 0.15, 0.22))
        _box(b, "wood_dark", Vector3(bx, belt_y - 0.055, hd + 0.155), Vector3(0.14, 0.15, 0.22))

    # ------------------------------------------------------- upper wood floor
    _box(b, "wood", Vector3(0, wood_base + wood_h * 0.5, 0), Vector3(up_w, wood_h, up_d))
    for sx in [-1.0, 1.0]:
        for sz in [-1.0, 1.0]:
            _box(b, "wood_dark", Vector3(sx * (uhw - 0.035), wood_base + wood_h * 0.5, sz * (uhd - 0.035)), Vector3(0.19, wood_h, 0.19))
    _box(b, "wood_dark", Vector3(0, wall_top - 0.065, 0), Vector3(up_w + 0.17, 0.19, up_d + 0.17))
    _box(b, "wood_dark", Vector3(0, wood_base + 0.06, 0), Vector3(up_w + 0.10, 0.11, up_d + 0.10))
    # structural studs: front (between windows) & sides
    for sx in [-1.0, 1.0]:
        _box(b, "wood_dark", Vector3(sx * (uhw - 0.06), wood_base + wood_h * 0.5, -uhd - 0.035), Vector3(0.16, wood_h - 0.12, 0.08))
        _box(b, "wood_dark", Vector3(sx * 1.13, wood_base + wood_h * 0.5, -uhd - 0.03), Vector3(0.095, wood_h - 0.12, 0.07))
        _box(b, "wood_dark", Vector3(sx * (uhw + 0.025), wood_base + wood_h * 0.5, -0.35), Vector3(0.075, wood_h - 0.12, 0.10))
        _box(b, "wood_dark", Vector3(sx * (uhw + 0.025), wood_base + wood_h * 0.5, 2.30), Vector3(0.075, wood_h - 0.12, 0.10))

    # --------------------------------------------------------------- roof
    for sx in [-1.0, 1.0]:
        var sinp: float = sin(pitch)
        var cosp: float = cos(pitch)
        var nrm := Vector3(sx * sinp, cosp, 0.0)
        var ds := Vector3(sx * cosp, -sinp, 0.0)
        var mid := Vector3(sx * roof_half * 0.5, eave_y + rise * 0.5, 0.0)
        var rb := Basis(ds, nrm, Vector3(0.0, 0.0, sx))
        var slope_len: float = sqrt(roof_half * roof_half + rise * rise) + 0.05
        _box(b, "roof", mid - nrm * (roof_thick * 0.5), Vector3(slope_len, roof_thick, roof_depth), rb)
        var snow_c: Vector3 = mid + nrm * (roof_thick * 0.5 + 0.13) + ds * 0.05
        _box(b, "snow", snow_c, Vector3(slope_len + 0.12, 0.26, roof_depth + 0.26), rb)
        var eave_pt: Vector3 = Vector3(sx * roof_half, eave_y, 0.0) + nrm * (roof_thick + 0.13) + ds * 0.10
        _cyl(b, "snow", Vector3(eave_pt.x, eave_pt.y, -roof_depth * 0.5 - 0.07), Vector3(eave_pt.x, eave_pt.y, roof_depth * 0.5 + 0.07), 0.155, 0.155, 12, true)
        # irregular snow pillows along the eave
        var pillow_n: int = 2 if lite else 3
        for k in range(pillow_n):
            var ez: float = -roof_depth * 0.5 + 0.75 + (roof_depth - 1.5) * float(k) / float(pillow_n - 1) + rng.randf_range(-0.25, 0.25)
            _snow_patch(b, Vector3(eave_pt.x + sx * 0.015, eave_pt.y + 0.025, ez), Vector3(0.17, 0.125, 0.42 + rng.randf() * 0.2), 10, 4)
        # icicles
        var ic_n: int = 4 if lite else 6
        for k in range(ic_n):
            var iz: float = -roof_depth * 0.5 + 0.45 + (roof_depth - 0.9) * float(k) / float(ic_n - 1) + rng.randf_range(-0.15, 0.15)
            var ilen: float = rng.randf_range(0.15, 0.62)
            _icicle(b, Vector3(eave_pt.x - sx * 0.02, eave_pt.y - 0.11, iz), ilen, rng.randf_range(0.024, 0.042))
        # bargeboards & snow trim at the gable ends
        for ez2 in [-roof_depth * 0.5 + 0.03, roof_depth * 0.5 - 0.03]:
            _beam(b, "wood_dark", Vector3(sx * roof_half, eave_y, ez2) + nrm * 0.10, Vector3(0.0, ridge_top, ez2) + nrm * 0.10, 0.13, 0.28)
        # eave fascia
        _box(b, "wood_dark", Vector3(sx * (roof_half - 0.015), eave_y - 0.075, 0.0), Vector3(0.095, 0.22, roof_depth + 0.04))
        # visible purlin ends under the front & back overhangs
        var under_slope: float = roof_thick / cosp
        for frac in [0.28, 0.58, 0.86]:
            var px: float = uhw * frac
            var uy: float = eave_y + (roof_half - px) * tan(pitch) - under_slope - 0.085
            _box(b, "wood_dark", Vector3(sx * px, uy, -(uhd + 0.38)), Vector3(0.15, 0.17, 0.86))
            _box(b, "wood_dark", Vector3(sx * px, uy, (uhd + 0.38)), Vector3(0.15, 0.17, 0.86))
            _box(b, "wood_light", Vector3(sx * px, uy, -(uhd + 0.82)), Vector3(0.17, 0.19, 0.045))
            _box(b, "wood_light", Vector3(sx * px, uy, (uhd + 0.82)), Vector3(0.17, 0.19, 0.045))
            # snow sitting on the purlin tips
            _snow_patch(b, Vector3(sx * px, uy + 0.10, -(uhd + 0.83)), Vector3(0.10, 0.045, 0.065), 8, 4)
    # ridge purlin + ridge snow roll + blobs
    var ridge_under: float = ridge_top - roof_thick / cos(pitch) - 0.09
    _box(b, "wood_dark", Vector3(0, ridge_under, -(uhd + 0.38)), Vector3(0.17, 0.19, 0.86))
    _box(b, "wood_dark", Vector3(0, ridge_under, (uhd + 0.38)), Vector3(0.17, 0.19, 0.86))
    _cyl(b, "snow", Vector3(0, ridge_top + 0.42, -roof_depth * 0.5 - 0.06), Vector3(0, ridge_top + 0.42, roof_depth * 0.5 + 0.06), 0.165, 0.165, 12, true)
    var ridge_n: int = 2 if lite else 3
    for k in range(ridge_n):
        var rz: float = -roof_depth * 0.5 + 0.9 + (roof_depth - 1.8) * float(k) / float(ridge_n - 1)
        _snow_patch(b, Vector3(rng.randf_range(-0.08, 0.08), ridge_top + 0.48, rz), Vector3(0.22, 0.105, 0.48), 10, 4)

    # ---------------------------------------------------------- gable walls
    var gf: float = -uhd - 0.006
    var gb: float = uhd + 0.006
    _tri(b, "wood", Vector3(-uhw, wall_top, gf), Vector3(uhw, wall_top, gf), Vector3(0.0, gable_apex, gf), Vector3(0, 0, -1), Vector3(0, 0, -1), Vector3(0, 0, -1), Vector2(-uhw, wall_top), Vector2(uhw, wall_top), Vector2(0.0, gable_apex))
    _tri(b, "wood", Vector3(-uhw, wall_top, gb), Vector3(uhw, wall_top, gb), Vector3(0.0, gable_apex, gb), Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1), Vector2(-uhw, wall_top), Vector2(uhw, wall_top), Vector2(0.0, gable_apex))
    # gable decorative timbers (front)
    for sx in [-1.0, 1.0]:
        var sxy: float = sx
        _beam(b, "wood_dark", Vector3(sxy * (uhw - 0.32), wall_top + 0.16, gf - 0.045), Vector3(sxy * 0.95, gable_apex - 0.36, gf - 0.045), 0.11, 0.16)
    _box(b, "wood_dark", Vector3(0, gable_apex - 0.16, gf - 0.045), Vector3(0.11, 0.72, 0.10))
    _box(b, "wood_dark", Vector3(0, wall_top + 0.67, gf - 0.045), Vector3(4.5 if w > 8.0 else 3.7, 0.13, 0.10))
    # snow on the gable shoulder
    _snow_patch(b, Vector3(0.0, gable_apex + 0.08, gf - 0.08), Vector3(0.55, 0.11, 0.16), 12, 5)
    # round gable window (front)
    var rw_y: float = wall_top + 1.14
    var rw_z: float = gf - 0.015
    _cyl(b, "wood_dark", Vector3(0, rw_y, rw_z + 0.02), Vector3(0, rw_y, rw_z - 0.115), 0.365, 0.345, 20, true)
    _cyl(b, "wood_light", Vector3(0, rw_y, rw_z - 0.10), Vector3(0, rw_y, rw_z - 0.16), 0.345, 0.30, 20, true)
    _cyl(b, "window_warm", Vector3(0, rw_y, rw_z - 0.148), Vector3(0, rw_y, rw_z - 0.166), 0.275, 0.275, 20, true)
    _box(b, "cream", Vector3(0, rw_y, rw_z - 0.174), Vector3(0.05, 0.55, 0.035))
    _box(b, "cream", Vector3(0, rw_y, rw_z - 0.174), Vector3(0.55, 0.05, 0.035))
    _torus(b, "wood_light", Vector3(0, rw_y, rw_z - 0.165), Vector3(0, 0, 1), 0.31, 0.028, 20, 6)
    _snow_patch(b, Vector3(0.02, rw_y + 0.385, rw_z - 0.05), Vector3(0.27, 0.055, 0.09), 12, 4)
    # carved name board on the gable base
    var nb_y: float = wall_top + 0.27
    _box(b, "wood_dark", Vector3(0, nb_y, gf - 0.10), Vector3(3.30, 0.38, 0.11))
    _box(b, "cream", Vector3(0, nb_y + 0.165, gf - 0.165), Vector3(3.06, 0.018, 0.012))
    _box(b, "cream", Vector3(0, nb_y - 0.165, gf - 0.165), Vector3(3.06, 0.018, 0.012))
    _box(b, "brass", Vector3(-1.47, nb_y, gf - 0.166), Vector3(0.045, 0.045, 0.02))
    _box(b, "brass", Vector3(1.47, nb_y, gf - 0.166), Vector3(0.045, 0.045, 0.02))
    _snow_patch(b, Vector3(0.25, nb_y + 0.215, gf - 0.10), Vector3(1.25, 0.05, 0.08), 12, 4)
    var has_cjk: bool = false
    for ch_i in range(name_text.length()):
        if name_text.unicode_at(ch_i) > 127:
            has_cjk = true
            break
    if has_cjk:
        _label(root, name_text, _xf_flat(Vector3(0.0, nb_y + 0.01, gf - 0.166)), 0.20, Color(0.93, 0.82, 0.58), {"font": "cjk_bold", "px": 80})
    else:
        _label(root, name_text, _xf_flat(Vector3(0.0, nb_y + 0.01, gf - 0.166)), 0.185, Color(0.93, 0.82, 0.58), {"font": "latin", "px": 80})

    # back gable: small window + timbers
    _box(b, "wood_dark", Vector3(0, gable_apex - 0.16, gb + 0.045), Vector3(0.11, 0.72, 0.10))
    _box(b, "wood_dark", Vector3(0, wall_top + 0.67, gb + 0.045), Vector3(4.5 if w > 8.0 else 3.7, 0.13, 0.10))
    var bwxf: Transform3D = _xf(Vector3(0.0, wall_top + 1.05, gb + 0.03), 180.0)
    _add_window(b, bwxf, 0.86, 0.86, {"pane": "window_amber", "frame": "wood_dark", "sash": "cream", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1})

    # ------------------------------------------------------- front door + steps
    var door_xf: Transform3D = _xf_flat(Vector3(0.0, plinth_h, -hd - 0.006))
    _add_door(b, root, door_xf, 0.98, 1.98, {"number": number, "frame": "wood_dark", "leaf": "wood"})
    # door canopy hood (small snow-covered pitched hood beneath the balcony)
    _box(b, "wood_dark", Vector3(0.0, plinth_h + 2.62, -hd - 0.22), Vector3(1.72, 0.10, 0.42))
    _snow_patch(b, Vector3(0.10, plinth_h + 2.72, -hd - 0.25), Vector3(0.72, 0.07, 0.20), 12, 4, 4.0)
    # stone steps
    _box(b, "stone", Vector3(0.0, 0.09, -hd - 0.43), Vector3(1.96, 0.18, 0.64))
    _box(b, "stone_dark", Vector3(0.0, 0.265, -hd - 0.26), Vector3(1.74, 0.17, 0.44))
    _box(b, "wood_dark", Vector3(0.0, plinth_h + 0.025, -hd - 0.15), Vector3(1.24, 0.055, 0.28))
    _snow_patch(b, Vector3(-0.78, 0.20, -hd - 0.58), Vector3(0.26, 0.065, 0.20), 12, 4)
    _snow_patch(b, Vector3(0.84, 0.19, -hd - 0.52), Vector3(0.22, 0.06, 0.19), 12, 4)
    _snow_patch(b, Vector3(0.58, 0.35, -hd - 0.24), Vector3(0.24, 0.05, 0.14), 12, 4)
    # wall lanterns beside the door
    for sx in [-1.0, 1.0]:
        _add_lantern(b, door_xf, sx * 1.10, 2.66, 0.90)

    # -------------------------------------------------------- ground windows
    var win_i: int = 0
    for sx in [-1.0, 1.0]:
        var xf: Transform3D = _xf_flat(Vector3(sx * 2.66, 1.80, -hd - 0.006))
        _add_window(b, xf, 1.28, 1.16, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": true, "shutter": shutter_key, "flower_box": not lite, "cols": 2, "bars_h": 1, "lite": lite})
        win_i += 1
    # side ground windows (one per side, toward the front)
    if not lite:
        for sx in [-1.0, 1.0]:
            var yaw: float = -90.0 if sx > 0.0 else 90.0
            var xf: Transform3D = _xf(Vector3(sx * (hw + 0.006), 1.80, -1.35), yaw)
            _add_window(b, xf, 0.96, 1.08, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": true, "shutter": shutter_key, "flower_box": false, "cols": 2, "bars_h": 1, "no_top_snow": true})
            win_i += 1
    # back ground windows
    if not lite:
        for sx in [-1.0, 1.0]:
            var xf: Transform3D = _xf(Vector3(sx * 2.30, 1.80, hd + 0.006), 180.0)
            _add_window(b, xf, 1.08, 1.06, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1, "no_top_snow": true})
            win_i += 1

    # ---------------------------------------------------------- upper windows
    for sx in [-1.0, 1.0]:
        var xf: Transform3D = _xf_flat(Vector3(sx * 2.68, 4.22, -uhd - 0.006))
        _add_window(b, xf, 1.24, 1.18, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": true, "shutter": shutter_key, "flower_box": not lite, "cols": 2, "bars_h": 1, "lite": lite})
        win_i += 1
    # side upper windows
    var side_upper_zs: Array = [-1.25] if lite else [-1.25, 1.55]
    for sx in [-1.0, 1.0]:
        var yaw: float = -90.0 if sx > 0.0 else 90.0
        for zc in side_upper_zs:
            var xf: Transform3D = _xf(Vector3(sx * (uhw + 0.006), 4.22, zc), yaw)
            _add_window(b, xf, 0.95, 1.06, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": true, "shutter": shutter_key, "flower_box": false, "cols": 2, "bars_h": 1, "lite": lite, "no_top_snow": true})
            win_i += 1
    # back upper windows
    if not lite:
        for sx in [-1.0, 1.0]:
            var xf: Transform3D = _xf(Vector3(sx * 2.35, 4.22, uhd + 0.006), 180.0)
            _add_window(b, xf, 1.06, 1.10, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1, "no_top_snow": true})
            win_i += 1

    # ------------------------------------------------------- timber balcony
    var bal_w: float = minf(w * 0.865, 8.4)
    var bal_half: float = bal_w * 0.5
    var deck_top: float = wood_base + 0.10
    var deck_depth: float = 1.22
    var deck_back: float = -uhd - 0.03
    var deck_front: float = deck_back - deck_depth
    var deck_cz: float = (deck_back + deck_front) * 0.5
    _box(b, "wood_light", Vector3(0, deck_top - 0.075, deck_cz), Vector3(bal_w, 0.15, deck_depth))
    _box(b, "wood_dark", Vector3(0, deck_top - 0.19, deck_front + 0.06), Vector3(bal_w + 0.12, 0.17, 0.13))
    for px in [-bal_half + 0.18, -bal_half * 0.55, 0.0, bal_half * 0.55, bal_half - 0.18]:
        _box(b, "wood_dark", Vector3(px, deck_top - 0.185, deck_cz - 0.02), Vector3(0.10, 0.13, deck_depth + 0.12))
        _beam(b, "wood_dark", Vector3(px, belt_y + 0.06, -hd - 0.06), Vector3(px, deck_top - 0.19, deck_front + 0.10), 0.13, 0.17)
        _beam(b, "wood_light", Vector3(px + 0.005, belt_y + 0.12, -hd - 0.10), Vector3(px + 0.005, deck_top - 0.22, deck_front + 0.13), 0.045, 0.06)
        # little snow caps where braces meet the deck
        _snow_patch(b, Vector3(px + 0.04, deck_top + 0.035, deck_front + 0.10), Vector3(0.22, 0.055, 0.15), 10, 4)
    # deck snow along the outer edge
    var deck_snow_n: int = 2 if lite else 4
    for k in range(deck_snow_n):
        var sx2: float = -bal_half + 0.65 + (bal_w - 1.3) * float(k) / float(deck_snow_n - 1)
        _snow_patch(b, Vector3(sx2 + rng.randf_range(-0.2, 0.2), deck_top + 0.02, deck_front + 0.10), Vector3(0.42 + rng.randf() * 0.24, 0.07, 0.18), 10, 4)
    # railing posts
    var rail_z: float = deck_front + 0.05
    var rail_top: float = deck_top + 0.96
    var post_xs: Array = [-bal_half + 0.05, -bal_half * 0.56, 0.0, bal_half * 0.56, bal_half - 0.05]
    for px in post_xs:
        _box(b, "wood_light", Vector3(px, deck_top + 0.48, rail_z), Vector3(0.10, 0.98, 0.10))
        _box(b, "wood_dark", Vector3(px, deck_top + 0.045, rail_z), Vector3(0.14, 0.09, 0.14))
        _snow_patch(b, Vector3(px, rail_top + 0.075, rail_z), Vector3(0.085, 0.05, 0.085), 10, 4)
    # top, mid, bottom rails
    _box(b, "wood_light", Vector3(0, rail_top, rail_z), Vector3(bal_w + 0.16, 0.095, 0.13))
    _box(b, "wood_dark", Vector3(0, deck_top + 0.42, rail_z), Vector3(bal_w, 0.05, 0.075))
    _box(b, "wood_dark", Vector3(0, deck_top + 0.16, rail_z), Vector3(bal_w, 0.055, 0.08))
    # balusters (flat sawn larch slats)
    var slat_n: int = int(floor((bal_w - 0.16) / 0.205))
    for k in range(slat_n + 1):
        var px2: float = -bal_half + 0.11 + (bal_w - 0.22) * float(k) / float(maxi(slat_n, 1))
        _box(b, "wood_light", Vector3(px2, deck_top + 0.56, rail_z + 0.006), Vector3(0.042, 0.79, 0.055))
    # top-rail snow (three pillows for a natural break)
    for k in range(3):
        var cxs: float = -bal_half + 0.14 + (bal_w - 0.28) * (float(k) + 0.5) / 3.0
        _snow_patch(b, Vector3(cxs, rail_top + 0.075, rail_z), Vector3((bal_w - 0.3) / 6.0 + 0.08, 0.058, 0.09), 10, 4)
    # side railings
    for sx in [-1.0, 1.0]:
        var sx_r: float = sx * (bal_half + 0.02)
        _box(b, "wood_light", Vector3(sx_r, rail_top, (rail_z + deck_back) * 0.5), Vector3(0.095, 0.09, deck_back - rail_z + 0.10))
        _box(b, "wood_dark", Vector3(sx_r, deck_top + 0.42, (rail_z + deck_back) * 0.5), Vector3(0.06, 0.05, deck_back - rail_z))
        _box(b, "wood_dark", Vector3(sx_r, deck_top + 0.16, (rail_z + deck_back) * 0.5), Vector3(0.06, 0.055, deck_back - rail_z))
        for k in range(5):
            var pz: float = rail_z + 0.16 + (deck_back - rail_z - 0.26) * float(k) / 4.0
            _box(b, "wood_light", Vector3(sx_r, deck_top + 0.56, pz), Vector3(0.05, 0.79, 0.042))
        _snow_patch(b, Vector3(sx_r, rail_top + 0.075, (rail_z + deck_back) * 0.5), Vector3(0.085, 0.055, (deck_back - rail_z) * 0.42), 10, 4)
    # a small snow drift on the deck corner and a pair of snow-covered planters
    _snow_patch(b, Vector3(-bal_half + 0.55, deck_top + 0.08, rail_z - 0.12), Vector3(0.42, 0.10, 0.22), 10, 4)
    _snow_patch(b, Vector3(bal_half - 0.5, deck_top + 0.06, rail_z - 0.15), Vector3(0.34, 0.085, 0.2), 10, 4)
    if not lite:
        for sx in [-1.0, 1.0]:
            var ppx: float = sx * (bal_half - 0.45)
            _box(b, "wood_dark", Vector3(ppx, deck_top + 0.17, rail_z + 0.28), Vector3(0.44, 0.33, 0.36))
            _snow_patch(b, Vector3(ppx, deck_top + 0.39, rail_z + 0.28), Vector3(0.28, 0.11, 0.24), 10, 4)
            # frozen fir sprigs poking from the snow
            for k in range(3):
                _cyl(b, "shutter", Vector3(ppx - 0.12 + 0.12 * float(k), deck_top + 0.42, rail_z + 0.28), Vector3(ppx - 0.16 + 0.16 * float(k), deck_top + 0.70 + 0.06 * float(k), rail_z + 0.28), 0.035, 0.004, 6, true)

    # ----------------------------------------------------------- stone chimney
    var chx: float = clampf(up_w * 0.17, 1.0, 1.9)
    var chz: float = d * 0.24
    var ch_top: float = ridge_top + 0.62
    var ch_base: float = 5.9
    _box(b, "stone", Vector3(chx, (ch_base + ch_top - 0.34) * 0.5, chz), Vector3(0.66, ch_top - 0.34 - ch_base, 0.62))
    _box(b, "stone_dark", Vector3(chx, ch_top - 0.30, chz), Vector3(0.80, 0.11, 0.76))
    _box(b, "stone_dark", Vector3(chx, ch_top - 0.07, chz), Vector3(0.88, 0.13, 0.84))
    _box(b, "metal_dark", Vector3(chx, ch_top - 0.37, chz), Vector3(0.73, 0.06, 0.69))
    _box(b, "stone_dark", Vector3(chx + 0.29, 7.15, chz - 0.24), Vector3(0.20, 0.30, 0.22))
    _box(b, "stone_dark", Vector3(chx - 0.30, 7.62, chz + 0.16), Vector3(0.18, 0.26, 0.24))
    _cyl(b, "metal_dark", Vector3(chx - 0.15, ch_top, chz), Vector3(chx - 0.15, ch_top + 0.13, chz), 0.095, 0.085, 12, true)
    _cyl(b, "metal_dark", Vector3(chx + 0.15, ch_top, chz), Vector3(chx + 0.15, ch_top + 0.09, chz), 0.085, 0.078, 12, true)
    _snow_patch(b, Vector3(chx, ch_top + 0.115, chz + 0.02), Vector3(0.43, 0.14, 0.39), 10, 4)
    _snow_patch(b, Vector3(chx + 0.22, ch_top + 0.17, chz - 0.12), Vector3(0.22, 0.09, 0.22), 10, 4)
    # roof snow collar around the chimney
    _snow_patch(b, Vector3(chx, 7.16, chz), Vector3(0.52, 0.13, 0.52), 10, 4)

    # ------------------------------------------------------------- firewood
    if not lite:
        var pile_x0: float = -hw - 0.02
        var pile_z0: float = 1.45
        for row in range(3):
            var cnt: int = 6 - row
            for k in range(cnt):
                var y: float = 0.60 + 0.155 * float(row)
                var zz: float = pile_z0 + 0.09 + 0.17 * float(k) + 0.085 * float(row)
                _cyl(b, "wood_light", Vector3(pile_x0 - 0.02, y, zz), Vector3(pile_x0 - 0.56, y, zz), 0.078, 0.078, 9, true)
                _cyl(b, "wood", Vector3(pile_x0 - 0.56, y, zz), Vector3(pile_x0 - 0.572, y, zz), 0.074, 0.072, 9, true)
        _snow_patch(b, Vector3(pile_x0 - 0.30, 1.02, pile_z0 + 0.58), Vector3(0.30, 0.08, 0.56), 10, 4)
        # timber rack posts
        for zz in [pile_z0 - 0.03, pile_z0 + 1.26]:
            _box(b, "wood_dark", Vector3(pile_x0 - 0.30, 0.55, zz), Vector3(0.09, 0.92, 0.09))
            _snow_patch(b, Vector3(pile_x0 - 0.30, 1.02, zz), Vector3(0.075, 0.04, 0.075), 8, 4)

    # ------------------------------------------------------------ snow apron
    _drift(b, Vector3(-hw * 0.62, 0.03, -hd - 0.32), 1.25, 0.25, 0.52)
    _drift(b, Vector3(hw * 0.68, 0.03, -hd - 0.30), 1.05, 0.23, 0.50)
    _drift(b, Vector3(-hw - 0.30, 0.03, -hd * 0.55), 0.48, 0.22, 0.85, 12.0)
    _drift(b, Vector3(hw + 0.34, 0.03, -hd * 0.35), 0.5, 0.23, 0.95, -10.0)
    _drift(b, Vector3(-hw - 0.18, 0.03, hd * 0.5), 0.42, 0.20, 0.9, 8.0)
    _drift(b, Vector3(hw + 0.25, 0.03, hd * 0.55), 0.45, 0.21, 0.85, -8.0)
    _drift(b, Vector3(-hw * 0.4, 0.03, hd + 0.32), 1.2, 0.24, 0.5)
    _drift(b, Vector3(hw * 0.5, 0.03, hd + 0.32), 1.1, 0.23, 0.48)
    _drift(b, Vector3(hw * 0.72, 0.02, -hd - 0.74), 0.55, 0.13, 0.34)
    _drift(b, Vector3(-hw * 0.74, 0.02, -hd - 0.72), 0.50, 0.12, 0.32)
    _drift(b, Vector3(0.72, 0.02, -hd - 0.72), 0.34, 0.09, 0.26)

    b.commit(root)
    if lights_on:
        _add_omni(root, Vector3(0.0, 2.42, -hd - 1.25), Color(1.0, 0.65, 0.35), 1.35, 7.2)
        _add_omni(root, Vector3(0.0, 4.35, -uhd - 1.45), Color(1.0, 0.67, 0.38), 0.55, 5.2)
    if sc != 1.0:
        root.scale = Vector3.ONE * sc
    root.set_meta("kind", "chalet")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    root.set_meta("width", w)
    root.set_meta("depth", d)
    root.set_meta("name", name_text)
    return root


# ===========================================================================
#  VILLAGE — a small hamlet of six individual chalets plus a chapel tower.
#  For distant resort backdrops; each house is a full AlpineProps chalet.
#  options: count (1..6), lights (false), seed, spread (1.0), chapel (true).
# ===========================================================================
static func build_village(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "Village"
    var count: int = clampi(int(options.get("count", 6)), 1, 6)
    var lights_on: bool = bool(options.get("lights", false))
    var spread: float = clampf(float(options.get("spread", 1.0)), 0.5, 2.0)
    var layouts: Array = [
        {"x": 0.2, "z": 1.2, "yaw": -2.0, "w": 9.2, "d": 7.1, "s": 1.03, "name": "CHALET EDELWEISS", "shutter": "green", "number": "12"},
        {"x": -12.6, "z": -0.8, "yaw": 11.0, "w": 7.8, "d": 6.3, "s": 0.94, "name": "HAUS ENZIAN", "shutter": "red", "number": "8"},
        {"x": 13.0, "z": -0.6, "yaw": -12.0, "w": 8.0, "d": 6.4, "s": 0.95, "name": "CHALET ALPENROSE", "shutter": "green", "number": "5"},
        {"x": -24.6, "z": 3.6, "yaw": 17.0, "w": 7.2, "d": 6.0, "s": 0.88, "name": "HAUS SILBERHORN", "shutter": "green", "number": "3"},
        {"x": 25.0, "z": 4.0, "yaw": -19.0, "w": 7.4, "d": 6.1, "s": 0.89, "name": "CHALET GAMSBLICK", "shutter": "red", "number": "7"},
        {"x": 7.0, "z": -11.0, "yaw": 7.0, "w": 8.0, "d": 6.4, "s": 0.92, "name": "HAUS LÄRCHE", "shutter": "green", "number": "9"},
    ]
    var total_tris: int = 0
    for i in range(count):
        var L: Dictionary = layouts[i]
        var house: Node3D = _build_chalet({
            "width": float(L["w"]), "depth": float(L["d"]), "scale": float(L["s"]),
            "name": str(L["name"]), "number": str(L["number"]), "shutter_color": str(L["shutter"]),
            "lights": lights_on, "seed": 1207 + i * 37, "lite": true,
        })
        house.name = "Chalet_%d" % (i + 1)
        house.position = Vector3(float(L["x"]) * spread, 0.0, float(L["z"]) * spread)
        house.rotation.y = deg_to_rad(float(L["yaw"]))
        root.add_child(house)
        total_tris += int(house.get_meta("tri_count", 0))
    # little chapel tower with a clock & snow-covered spire (skyline landmark)
    if bool(options.get("chapel", true)):
        var ch := Node3D.new()
        ch.name = "Chapel"
        ch.position = Vector3(3.2 * spread, 0.0, 10.6 * spread)
        var b := Batch.new()
        var tw: float = 3.4
        var th: float = 11.4
        _box(b, "stone", Vector3(0, 0.55, 0), Vector3(tw + 0.26, 1.1, tw + 0.26))
        _box(b, "plaster_warm", Vector3(0, 1.1 + (th - 1.1) * 0.5, 0), Vector3(tw, th - 1.1, tw))
        for sx in [-1.0, 1.0]:
            for sz in [-1.0, 1.0]:
                _box(b, "wood_dark", Vector3(sx * (tw * 0.5 - 0.02), 1.1 + (th - 1.1) * 0.5, sz * (tw * 0.5 - 0.02)), Vector3(0.20, th - 1.1, 0.20))
                _box(b, "stone_dark", Vector3(sx * (tw * 0.5 + 0.02), 0.62, sz * (tw * 0.5 + 0.02)), Vector3(0.30, 1.15, 0.30))
        _box(b, "wood_dark", Vector3(0, th - 0.10, 0), Vector3(tw + 0.34, 0.26, tw + 0.34))
        _box(b, "stone_dark", Vector3(0, th + 0.42, 0), Vector3(tw + 0.52, 0.16, tw + 0.52))
        _box(b, "wood", Vector3(0, th + 0.60, 0), Vector3(tw + 0.30, 0.20, tw + 0.30))
        # arched (pointed) openings: warm tall windows on four sides
        for face in range(4):
            var yaw: float = float(face) * 90.0
            var fx: Transform3D = _xf(Vector3(0.0, 0.0, 0.0), yaw)
            var fxf: Transform3D = fx * Transform3D(Basis.IDENTITY, Vector3(0.0, 5.2, -tw * 0.5 - 0.02))
            _lbox(b, "wood_dark", fxf, Vector3(0, 0.0, -0.03), Vector3(0.94, 2.3, 0.09))
            _lbox(b, "window_warm", fxf, Vector3(0, 0.0, -0.085), Vector3(0.70, 2.02, 0.035))
            _lbox(b, "cream", fxf, Vector3(0, 0.0, -0.11), Vector3(0.055, 2.02, 0.03))
            _lbox(b, "cream", fxf, Vector3(0, 0.22, -0.11), Vector3(0.70, 0.055, 0.03))
            _lbox(b, "wood_dark", fxf, Vector3(0, 1.16, -0.03), Vector3(1.04, 0.14, 0.12))
            # small warm slit window higher up
            _lbox(b, "window_dim", fxf, Vector3(0, 3.5, -0.055), Vector3(0.42, 1.05, 0.035))
        # clock face on the front & sides
        for face in range(2):
            var yaw2: float = 0.0 if face == 0 else -90.0
            var cxf: Transform3D = _xf(Vector3(0.0, 0.0, 0.0), yaw2) * Transform3D(Basis.IDENTITY, Vector3(0.0, th - 1.65, -tw * 0.5 - 0.04))
            _lcyl(b, "metal_dark", cxf, Vector3(0, 0, 0.02), Vector3(0, 0, -0.14), 0.74, 0.70, 28, true)
            _lcyl(b, "cream", cxf, Vector3(0, 0, -0.14), Vector3(0, 0, -0.17), 0.60, 0.60, 28, true)
            _lcyl(b, "brass", cxf, Vector3(0, 0, -0.17), Vector3(0, 0, -0.20), 0.11, 0.09, 14, true)
            for hi in range(4):
                var ha: float = TAU * float(hi) / 4.0
                var hp: Vector3 = Vector3(cos(ha), sin(ha), 0.0) * 0.44
                _lbox(b, "metal_dark", cxf, hp + Vector3(0, 0, -0.18), Vector3(0.055, 0.14, 0.025), Vector3(0, 0, rad_to_deg(ha) - 90.0))
            _lbox(b, "metal_dark", cxf, Vector3(0.14, 0.12, -0.21), Vector3(0.065, 0.48, 0.03), Vector3(0, 0, -35.0))
            _lbox(b, "metal_dark", cxf, Vector3(-0.02, 0.20, -0.22), Vector3(0.055, 0.40, 0.03), Vector3(0, 0, 15.0))
        # steeple: octagonal cone with snow layer and gilded cross
        _cyl(b, "roof_metal", Vector3(0, th + 0.68, 0), Vector3(0, th + 5.9, 0), tw * 0.62, 0.035, 8, true)
        _cyl(b, "snow", Vector3(0, th + 0.80, 0), Vector3(0, th + 5.66, 0), tw * 0.635, 0.065, 8, true)
        _snow_patch(b, Vector3(0.2, th + 1.02, -0.25), Vector3(0.95, 0.10, 0.95), 10, 4)
        _ellipsoid(b, "brass", Vector3(0, th + 5.92, 0), Vector3(0.16, 0.18, 0.16), 12, 5)
        _box(b, "brass", Vector3(0, th + 6.62, 0), Vector3(0.075, 1.18, 0.075))
        _box(b, "brass", Vector3(0, th + 6.82, 0), Vector3(0.60, 0.075, 0.075))
        _snow_patch(b, Vector3(0.08, th + 7.20, 0), Vector3(0.14, 0.07, 0.14), 8, 4)
        for sx in [-1.0, 1.0]:
            _drift(b, Vector3(sx * 2.2, 0.03, 0.1), 0.75, 0.2, 0.62)
        _drift(b, Vector3(0.35, 0.03, -1.95), 1.1, 0.2, 0.5)
        b.commit(ch)
        ch.set_meta("tri_count", b.tris)
        root.add_child(ch)
        total_tris += b.tris
    root.set_meta("kind", "village")
    root.set_meta("tri_count", total_tris)
    root.set_meta("front", FRONT)
    root.set_meta("houses", count)
    return root


# ===========================================================================
#  SERVICE CENTER — modern alpine ski service hub (stone + timber + glass),
#  tall sign tower, warm curtain-wall rental hall, cantilevered snow roof,
#  balcony, entry steps, ski rack and bench. ~20 x 11 x 12 m. Front = -Z.
#  options: name, name_cn, accent_color, lights, scale, seed.
# ===========================================================================
static func _build_service_center(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "ServiceCenter"
    var b := Batch.new()
    var rng := RandomNumberGenerator.new()
    rng.seed = int(options.get("seed", 8013))
    var name_text: String = str(options.get("name", "ALPINE SERVICE"))
    var name_cn: String = str(options.get("name_cn", "滑雪服务中心"))
    var accent: Color = _col(options.get("accent_color", PALETTE["orange"]), PALETTE["orange"])
    var akey: String = _paint_key(accent)
    var lights_on: bool = bool(options.get("lights", true))
    var sc: float = clampf(float(options.get("scale", 1.0)), 0.45, 2.2)
    var pane_keys: Array = ["window_warm", "window_amber", "window_warm", "window_dim", "window_warm", "window_amber"]
    var base_h: float = 0.85
    # building blocks
    var mx0: float = -9.4
    var mx1: float = 6.4
    var mz0: float = -4.2
    var mz1: float = 4.6
    var mcx: float = (mx0 + mx1) * 0.5
    var mcz: float = (mz0 + mz1) * 0.5
    var tx0: float = 4.0
    var tx1: float = 9.6
    var tz0: float = -4.7
    var tz1: float = 4.7
    var tcx: float = (tx0 + tx1) * 0.5
    var tcz: float = (tz0 + tz1) * 0.5
    var upper_y0: float = 4.2
    var upper_y1: float = 7.42
    var tower_top: float = 11.32

    # ------------------------------------------------------------- plinth
    _box(b, "stone_dark", Vector3(mcx, 0.10, mcz), Vector3(16.1, 0.20, 9.1))
    _box(b, "stone", Vector3(mcx, 0.20 + (base_h - 0.2) * 0.5, mcz), Vector3(15.9, base_h - 0.20, 8.94))
    _box(b, "stone_dark", Vector3(tcx, 0.10, tcz), Vector3(5.9, 0.20, 9.7))
    _box(b, "stone", Vector3(tcx, 0.20 + (base_h - 0.2) * 0.5, tcz), Vector3(5.72, base_h - 0.20, 9.52))
    # narrow horizontal reveal
    _box(b, "metal_dark", Vector3(mcx, base_h + 0.02, 0.15), Vector3(16.0, 0.06, 9.0))
    _box(b, "metal_dark", Vector3(tcx, base_h + 0.02, tcz), Vector3(5.8, 0.06, 9.56))

    # =================================================== MAIN BODY GROUND FLOOR
    # left stone volume with depot door + window
    _box(b, "stone", Vector3(-7.05, base_h + 1.68, 0.2), Vector3(4.72, 3.36, 8.8))
    _box(b, "stone_dark", Vector3(-9.38, base_h + 1.68, 0.2), Vector3(0.20, 3.36, 8.9))
    _box(b, "stone_dark", Vector3(-4.72, base_h + 1.68, 0.2), Vector3(0.18, 3.36, 8.86))
    # depot door (steel, dark) with timber frame + wall sign
    _box(b, "wood_dark", Vector3(-7.2, base_h + 1.33, -4.27), Vector3(2.08, 2.66, 0.14))
    _box(b, "metal_dark", Vector3(-7.2, base_h + 1.28, -4.355), Vector3(1.74, 2.48, 0.06))
    _box(b, "metal_steel", Vector3(-7.2, base_h + 1.28, -4.395), Vector3(1.58, 2.34, 0.035))
    _box(b, akey, Vector3(-7.2, base_h + 0.27, -4.42), Vector3(1.50, 0.16, 0.02))
    for k in range(4):
        _box(b, "metal_dark", Vector3(-7.2, base_h + 0.72 + 0.36 * float(k), -4.42), Vector3(1.30, 0.035, 0.022))
    _box(b, "metal_galv", Vector3(-6.65, base_h + 1.28, -4.45), Vector3(0.055, 0.36, 0.04))
    _box(b, "cannon_dark", Vector3(-7.2, base_h + 2.86, -4.345), Vector3(2.22, 0.34, 0.07))
    _label(root, "SKI DEPOT  ·  雪具维修", _xf_flat(Vector3(-7.2, base_h + 2.86, -4.39)), 0.125, Color(0.97, 0.89, 0.72), {"font": "cjk_bold", "px": 56})
    # window right of the depot door
    _add_window(b, _xf_flat(Vector3(-8.55, 2.32, -4.205)), 0.88, 1.10, {"pane": "window_amber", "frame": "metal_dark", "sash": "cream", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1, "no_top_snow": true, "snow": false, "sill": true})
    # small warm wall lamp over depot door
    _box(b, "iron", Vector3(-5.98, 2.42, -4.28), Vector3(0.12, 0.20, 0.10))
    _box(b, "lantern_glass", Vector3(-5.98, 2.40, -4.37), Vector3(0.12, 0.20, 0.10))
    _snow_patch(b, Vector3(-5.98, 2.55, -4.3), Vector3(0.10, 0.04, 0.10), 10, 4)

    # -------------------------------------------------- central glass curtain wall
    var gw_x0: float = -4.62
    var gw_x1: float = 3.82
    var gw_z: float = -4.20
    var gw_y0: float = 0.96
    var gw_y1: float = 3.98
    var mull_x: Array = [-4.62, -3.20, -1.78, -0.36, 1.06, 2.44, 3.82]
    for i in range(mull_x.size()):
        _box(b, "metal_dark", Vector3(float(mull_x[i]), (gw_y0 + gw_y1) * 0.5, gw_z - 0.05), Vector3(0.085, gw_y1 - gw_y0, 0.17))
    _box(b, "metal_dark", Vector3((gw_x0 + gw_x1) * 0.5, gw_y0, gw_z - 0.05), Vector3(gw_x1 - gw_x0 + 0.1, 0.09, 0.19))
    _box(b, "metal_dark", Vector3((gw_x0 + gw_x1) * 0.5, gw_y1, gw_z - 0.05), Vector3(gw_x1 - gw_x0 + 0.1, 0.10, 0.19))
    _box(b, "metal_dark", Vector3((gw_x0 + gw_x1) * 0.5, 3.26, gw_z - 0.045), Vector3(gw_x1 - gw_x0, 0.06, 0.16))
    _box(b, akey, Vector3(-0.36, 2.10, gw_z - 0.145), Vector3(0.045, 1.0, 0.03))
    for i in range(mull_x.size() - 1):
        var xa: float = float(mull_x[i]) + 0.05
        var xb: float = float(mull_x[i + 1]) - 0.05
        var xc: float = (xa + xb) * 0.5
        # transom lights (above 3.26) & main panes
        var pk: String = str(pane_keys[i % pane_keys.size()])
        _box(b, pk, Vector3(xc, 1.95, gw_z - 0.02), Vector3(xb - xa, 2.26, 0.035))
        _box(b, "window_warm" if i % 2 == 0 else "window_dim", Vector3(xc, 3.62, gw_z - 0.02), Vector3(xb - xa, 0.62, 0.035))
    # entry double doors (inside bays -1.78..-0.36 and -0.36..1.06): add stiles + handles
    for sx in [-1.0, 1.0]:
        var dx: float = -0.36 + sx * 0.70
        _box(b, "metal_dark", Vector3(-0.36 + sx * 1.36, 2.02, gw_z - 0.085), Vector3(0.085, 2.10, 0.08))
        _box(b, "metal_dark", Vector3(dx + sx * 0.60, 2.02, gw_z - 0.085), Vector3(0.075, 2.10, 0.08))
        _box(b, "metal_dark", Vector3(dx, 0.99, gw_z - 0.085), Vector3(1.20, 0.10, 0.08))
        _box(b, "metal_dark", Vector3(dx, 3.06, gw_z - 0.085), Vector3(1.20, 0.09, 0.08))
        _box(b, "brass", Vector3(-0.36 + sx * 0.17, 1.86, gw_z - 0.14), Vector3(0.045, 0.68, 0.045))
        _box(b, "brass", Vector3(-0.36 + sx * 0.17, 1.54, gw_z - 0.17), Vector3(0.045, 0.045, 0.12))
    # entrance canopy fascia with wayfinding labels
    _box(b, "metal_dark", Vector3(-0.40, 4.02, gw_z - 0.20), Vector3(9.2, 0.40, 0.30))
    _box(b, akey, Vector3(-0.40, 3.825, gw_z - 0.355), Vector3(9.0, 0.045, 0.02))
    _label(root, "雪具租赁  ·  RENTAL", _xf_flat(Vector3(-3.1, 4.03, gw_z - 0.36)), 0.150, Color(0.97, 0.94, 0.86), {"font": "cjk_bold", "px": 60})
    _label(root, "票务  ·  TICKETS", _xf_flat(Vector3(-0.36, 4.03, gw_z - 0.36)), 0.150, Color(0.97, 0.94, 0.86), {"font": "cjk_bold", "px": 60})
    _label(root, "寄存  ·  LOCKERS", _xf_flat(Vector3(2.42, 4.03, gw_z - 0.36)), 0.150, Color(0.97, 0.94, 0.86), {"font": "cjk_bold", "px": 60})
    for dxdiv in [-1.50, 1.20]:
        _box(b, "metal_galv", Vector3(dxdiv, 4.03, gw_z - 0.36), Vector3(0.022, 0.22, 0.014))
    # wide stone steps down from the glass hall
    for k in range(3):
        var top_y: float = base_h - 0.21 * float(k + 1) + 0.02
        var zc: float = -4.42 - 0.42 * float(k)
        _box(b, "concrete", Vector3(-0.40, top_y * 0.5, zc), Vector3(5.7 + 0.28 * float(k), top_y, 0.44))
        _box(b, "stone_dark", Vector3(-0.40, top_y - 0.045, zc - 0.02), Vector3(5.76 + 0.28 * float(k), 0.07, 0.46))
        _box(b, "safety_tread", Vector3(-0.40, top_y + 0.012, zc - 0.145), Vector3(5.4 + 0.28 * float(k), 0.014, 0.085))
    _snow_patch(b, Vector3(-2.85, 0.68, -4.52), Vector3(0.42, 0.075, 0.22), 10, 4)
    _snow_patch(b, Vector3(2.20, 0.66, -4.50), Vector3(0.36, 0.07, 0.21), 10, 4)
    _snow_patch(b, Vector3(-3.12, 0.18, -5.25), Vector3(0.4, 0.075, 0.24), 10, 4)
    _snow_patch(b, Vector3(2.40, 0.16, -5.25), Vector3(0.36, 0.07, 0.22), 10, 4)
    # steel + timber handrails beside the steps
    for sx in [-1.0, 1.0]:
        var hrx: float = -0.40 + sx * 3.12
        for k in range(2):
            _box(b, "metal_dark", Vector3(hrx, 0.60 + 0.20 * float(k), -4.55 - 0.52 * float(k)), Vector3(0.065, 1.10 + 0.36 * float(k), 0.065))
            _box(b, "metal_dark", Vector3(hrx, 0.12 + 0.22 * float(k), -4.55 - 0.52 * float(k)), Vector3(0.20, 0.06, 0.20))
        _beam(b, "wood_light", Vector3(hrx, 1.20, -4.42), Vector3(hrx, 0.74, -5.52), 0.085, 0.075)
        _snow_strip(b, Vector3(hrx, 1.26, -4.48), Vector3(hrx, 0.81, -5.50), 0.085, 0.045)
        _drift(b, Vector3(hrx, 0.03, -4.6), 0.28, 0.12, 0.45)

    # ====================================================== MAIN UPPER STOREY
    _box(b, "wood", Vector3(mcx, (upper_y0 + upper_y1) * 0.5, mcz), Vector3(mx1 - mx0 - 0.06, upper_y1 - upper_y0, mz1 - mz0 - 0.04))
    _box(b, "wood_dark", Vector3(mcx, upper_y1 - 0.06, mcz), Vector3(mx1 - mx0 + 0.10, 0.20, mz1 - mz0 + 0.14))
    _box(b, "wood_dark", Vector3(mcx, upper_y0 + 0.06, mcz), Vector3(mx1 - mx0 + 0.06, 0.13, mz1 - mz0 + 0.04))
    # upper ribbon windows (front)
    var up_win_xs: Array = [-7.85, -5.80, -3.75, -1.70, 0.35, 2.30]
    for i in range(up_win_xs.size()):
        var wx: float = float(up_win_xs[i])
        var wxf: Transform3D = _xf_flat(Vector3(wx, 5.86, mz0 - 0.036))
        _add_window(b, wxf, 1.58, 1.30, {"pane": pane_keys[i % pane_keys.size()], "frame": "metal_dark", "sash": "metal_dark", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 0, "no_top_snow": true, "snow": true, "sill": true})
    # vertical timber fins on upper facade
    for fx in [-8.82, -6.86, -4.80, -2.75, -0.70, 1.35, 3.30]:
        _box(b, "wood_light", Vector3(fx, 5.82, mz0 - 0.10), Vector3(0.085, 2.78, 0.17))
    _box(b, "wood_dark", Vector3(mcx, 7.06, mz0 - 0.08), Vector3(mx1 - mx0 - 0.1, 0.15, 0.12))
    # upper side windows (left end)
    var lsxf: Transform3D = _xf(Vector3(mx0 - 0.036, 5.86, 0.3), 90.0)
    _add_window(b, lsxf, 2.2, 1.26, {"pane": "window_warm", "frame": "metal_dark", "sash": "metal_dark", "shutters": false, "flower_box": false, "cols": 3, "bars_h": 0, "no_top_snow": true, "snow": true, "sill": true})
    # left ground side window + door (simpler)
    var lgxf: Transform3D = _xf(Vector3(mx0 - 0.04, 2.22, 0.3), 90.0)
    _add_window(b, lgxf, 1.5, 1.4, {"pane": "window_dim", "frame": "metal_dark", "sash": "cream", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1, "no_top_snow": true, "snow": false})
    # back windows
    for i in range(4):
        var bx: float = -7.2 + 3.2 * float(i)
        _add_window(b, _xf(Vector3(bx, 5.86, mz1 + 0.02), 180.0), 1.22, 1.24, {"pane": pane_keys[i % pane_keys.size()], "frame": "metal_dark", "sash": "metal_dark", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 0, "no_top_snow": true, "snow": false})
        _add_window(b, _xf(Vector3(bx, 2.25, mz1 + 0.02), 180.0), 1.30, 1.35, {"pane": "window_dim", "frame": "metal_dark", "sash": "cream", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1, "no_top_snow": true, "snow": false})

    # ----------------------------------------------------- cantilevered balcony
    var bal_y: float = upper_y0 + 0.10
    var bal_z0: float = mz0 - 1.18
    var bal_x0: float = -9.15
    var bal_x1: float = 4.05
    var bal_cx: float = (bal_x0 + bal_x1) * 0.5
    _box(b, "wood_light", Vector3(bal_cx, bal_y, (mz0 + bal_z0) * 0.5), Vector3(bal_x1 - bal_x0, 0.14, mz0 - bal_z0 + 0.04))
    _box(b, "wood_dark", Vector3(bal_cx, bal_y - 0.12, bal_z0 + 0.05), Vector3(bal_x1 - bal_x0 + 0.08, 0.16, 0.13))
    for k in range(8):
        _box(b, "wood_dark", Vector3(bal_x0 + 0.3 + (bal_x1 - bal_x0 - 0.6) * float(k) / 7.0, bal_y - 0.115, (mz0 + bal_z0) * 0.5), Vector3(0.10, 0.12, mz0 - bal_z0 + 0.06))
    # balcony support columns (steel + timber wrap) down to the ground
    for cx in [bal_x0 + 0.25, bal_x1 - 0.22]:
        _box(b, "stone_dark", Vector3(cx, 0.14, bal_z0 + 0.16), Vector3(0.46, 0.28, 0.46))
        _box(b, "metal_dark", Vector3(cx, 2.20, bal_z0 + 0.16), Vector3(0.16, 3.95, 0.16))
        _box(b, "wood_dark", Vector3(cx, 1.42, bal_z0 + 0.16), Vector3(0.25, 1.70, 0.25))
        _box(b, akey, Vector3(cx, 2.30, bal_z0 + 0.16), Vector3(0.28, 0.09, 0.28))
        _drift(b, Vector3(cx, 0.04, bal_z0 + 0.16), 0.42, 0.15, 0.38)
    # glass-railed balustrade with oak cap and steel posts
    var rr_z: float = bal_z0 + 0.04
    var rr_top: float = bal_y + 1.0
    var post_xs2: Array = [bal_x0 + 0.06, bal_x0 + 2.15, bal_x0 + 4.3, bal_x0 + 6.45, bal_x0 + 8.6, bal_x0 + 10.55, bal_x1 - 0.06]
    for px in post_xs2:
        _box(b, "metal_dark", Vector3(px, bal_y + 0.53, rr_z), Vector3(0.07, 1.0, 0.07))
        _box(b, "metal_steel", Vector3(px, bal_y + 0.05, rr_z), Vector3(0.15, 0.07, 0.15))
    _box(b, "wood_light", Vector3(bal_cx, rr_top, rr_z), Vector3(bal_x1 - bal_x0 + 0.06, 0.085, 0.13))
    _snow_strip(b, Vector3(bal_x0 + 0.15, rr_top + 0.065, rr_z), Vector3(bal_x1 - 0.15, rr_top + 0.065, rr_z), 0.115, 0.05)
    for k in range(post_xs2.size() - 1):
        var gxa: float = float(post_xs2[k]) + 0.06
        var gxb: float = float(post_xs2[k + 1]) - 0.06
        _box(b, "window_dark", Vector3((gxa + gxb) * 0.5, bal_y + 0.53, rr_z - 0.02), Vector3(gxb - gxa, 0.86, 0.026))
    # side balustrade at both ends
    for sx in [bal_x0 + 0.06, bal_x1 - 0.06]:
        _box(b, "wood_light", Vector3(sx, rr_top, (rr_z + mz0) * 0.5), Vector3(0.13, 0.085, mz0 - rr_z + 0.08))
        _snow_strip(b, Vector3(sx, rr_top + 0.065, rr_z + 0.12), Vector3(sx, rr_top + 0.065, mz0 - 0.10), 0.085, 0.045)
        _box(b, "window_dark", Vector3(sx, bal_y + 0.53, (rr_z + mz0) * 0.5), Vector3(0.026, 0.86, mz0 - rr_z - 0.10))

    # ------------------------------------------------------ main mono-pitch roof
    var low_x: float = -10.45
    var high_x: float = 4.72
    var low_y: float = 7.86
    var high_y: float = 10.22
    var slope_run: float = high_x - low_x
    var slope_rise: float = high_y - low_y
    var rpitch: float = atan(slope_rise / slope_run)
    var rsin: float = sin(rpitch)
    var rcos: float = cos(rpitch)
    var rnrm := Vector3(-rsin, rcos, 0.0)
    var rds := Vector3(-rcos, -rsin, 0.0)
    var rlen: float = sqrt(slope_run * slope_run + slope_rise * slope_rise) + 0.55
    var rmid := Vector3((low_x + high_x) * 0.5, (low_y + high_y) * 0.5, 0.0)
    var rcz: float = -0.12
    var rdepth: float = 11.5
    var rthick: float = 0.20
    var rrb: Basis = Basis(rds, rnrm, rds.cross(rnrm))
    _box(b, "roof_metal", Vector3(rmid.x, rmid.y, rcz) - rnrm * (rthick * 0.5), Vector3(rlen, rthick, rdepth), rrb)
    _box(b, "snow", Vector3(rmid.x, rmid.y, rcz) + rnrm * (rthick * 0.5 + 0.14) + rds * 0.06, Vector3(rlen + 0.14, 0.28, rdepth + 0.26), rrb)
    var eave_pt: Vector3 = Vector3(low_x, low_y, rcz) + rnrm * (rthick + 0.14) + rds * 0.10
    _cyl(b, "snow", Vector3(eave_pt.x, eave_pt.y, rcz - rdepth * 0.5 - 0.07), Vector3(eave_pt.x, eave_pt.y, rcz + rdepth * 0.5 + 0.07), 0.17, 0.17, 12, true)
    for k in range(6):
        var ez: float = rcz - rdepth * 0.5 + 1.0 + (rdepth - 2.0) * float(k) / 5.0 + rng.randf_range(-0.35, 0.35)
        _snow_patch(b, Vector3(eave_pt.x + 0.02, eave_pt.y + 0.03, ez), Vector3(0.2, 0.13, 0.62 + rng.randf() * 0.28), 12, 4)
    for k in range(12):
        var iz: float = rcz - rdepth * 0.5 + 0.5 + (rdepth - 1.0) * float(k) / 11.0 + rng.randf_range(-0.2, 0.2)
        _icicle(b, Vector3(eave_pt.x - 0.02, eave_pt.y - 0.11, iz), rng.randf_range(0.2, 0.7), rng.randf_range(0.028, 0.045))
    # fascia with accent line
    _box(b, "metal_dark", Vector3(low_x - 0.04, low_y - 0.10, rcz), Vector3(0.12, 0.28, rdepth + 0.04))
    _box(b, akey, Vector3(low_x - 0.105, low_y - 0.06, rcz), Vector3(0.03, 0.055, rdepth - 0.1))
    # roof side fascias (gable ends at front/back)
    for ez2 in [rcz - rdepth * 0.5, rcz + rdepth * 0.5]:
        _beam(b, "metal_dark", Vector3(low_x, low_y, ez2) + rnrm * 0.02, Vector3(high_x, high_y, ez2) + rnrm * 0.02, 0.14, 0.26)
    # exposed rafter tails under the front/back overhang
    for k in range(11):
        var rx: float = -9.9 + 1.35 * float(k)
        for sz in [-1.0, 1.0]:
            var z1: float = sz * (mz0 - 0.08) if sz < 0.0 else sz * (mz1 + 0.08)
            var z2: float = sz * (rdepth * 0.5 - 0.25) + rcz
            var ry: float = low_y + (rx - low_x) * (slope_rise / slope_run) - rthick / rcos - 0.11
            _beam(b, "wood_dark", Vector3(rx, ry, z1), Vector3(rx, ry - 0.02, z2), 0.11, 0.16)
            _snow_patch(b, Vector3(rx, ry + 0.095, z2 - sz * 0.05), Vector3(0.085, 0.04, 0.08), 8, 4)

    # ================================================================ TOWER
    _box(b, "stone", Vector3(tcx, base_h + 1.68, tcz), Vector3(5.6, 3.36, 9.4))
    _box(b, "wood", Vector3(tcx, 4.2 + (tower_top - 4.2) * 0.5, tcz), Vector3(tx1 - tx0, tower_top - 4.2, tz1 - tz0))
    _box(b, "stone_dark", Vector3(tx1 - 0.08, base_h + 1.68, tcz), Vector3(0.18, 3.36, 9.5))
    _box(b, "wood_dark", Vector3(tcx, tower_top - 0.08, tcz), Vector3(tx1 - tx0 + 0.14, 0.22, tz1 - tz0 + 0.14))
    # accent corner pilaster on the tower front-left
    _box(b, akey, Vector3(tx0 + 0.14, 7.75, tz0 - 0.05), Vector3(0.24, 6.95, 0.16))
    _box(b, "wood_dark", Vector3(tx0 + 0.14, 4.26, tz0 - 0.05), Vector3(0.28, 0.16, 0.20))
    # vertical cladding fins on the tower front (right of the sign)
    for k in range(5):
        _box(b, "wood_light", Vector3(tx1 - 0.22 - 0.34 * float(k), 5.15, tz0 - 0.10), Vector3(0.075, 1.55, 0.16))
        _box(b, "wood_light", Vector3(tx1 - 0.22 - 0.34 * float(k), 10.78, tz0 - 0.10), Vector3(0.075, 0.75, 0.16))
    # tall glowing stair slot on the tower front
    _box(b, "metal_dark", Vector3(4.66, 7.55, tz0 - 0.055), Vector3(0.66, 6.0, 0.13))
    _box(b, "window_warm", Vector3(4.66, 7.55, tz0 - 0.10), Vector3(0.47, 5.78, 0.04))
    for k in range(4):
        _box(b, "metal_dark", Vector3(4.66, 5.35 + 1.42 * float(k), tz0 - 0.13), Vector3(0.52, 0.065, 0.035))
    # tower ground glass bay
    var tg_x0: float = 4.72
    var tg_x1: float = 9.08
    var tg_z: float = -4.70
    for k in range(3):
        var gxa2: float = tg_x0 + 0.05 + (tg_x1 - tg_x0 - 0.1) * float(k) / 3.0 + 0.03
        var gxb2: float = tg_x0 + 0.05 + (tg_x1 - tg_x0 - 0.1) * float(k + 1) / 3.0 - 0.03
        _box(b, str(pane_keys[(k + 1) % pane_keys.size()]), Vector3((gxa2 + gxb2) * 0.5, 2.42, tg_z - 0.04), Vector3(gxb2 - gxa2, 2.86, 0.04))
    for k in range(4):
        _box(b, "metal_dark", Vector3(tg_x0 + (tg_x1 - tg_x0) * float(k) / 3.0, 2.42, tg_z - 0.07), Vector3(0.09, 2.96, 0.16))
    _box(b, "metal_dark", Vector3((tg_x0 + tg_x1) * 0.5, 0.98, tg_z - 0.07), Vector3(tg_x1 - tg_x0 + 0.06, 0.10, 0.17))
    _box(b, "metal_dark", Vector3((tg_x0 + tg_x1) * 0.5, 3.90, tg_z - 0.07), Vector3(tg_x1 - tg_x0 + 0.06, 0.12, 0.17))
    _box(b, "metal_dark", Vector3((tg_x0 + tg_x1) * 0.5, 3.25, tg_z - 0.055), Vector3(tg_x1 - tg_x0, 0.06, 0.15))
    _box(b, "metal_dark", Vector3(tcx, 4.16, tz0 - 0.15), Vector3(5.75, 0.36, 0.26))
    _label(root, "票务 · 信息  ·  TICKETS & INFO", _xf_flat(Vector3(tcx, 4.16, tz0 - 0.30)), 0.135, Color(0.97, 0.94, 0.86), {"font": "cjk_bold", "px": 56})
    # big landmark sign board on the tower
    var sgn_y: float = 9.04
    var sgn_w: float = 4.34
    var sgn_h: float = 2.40
    var sgn_z: float = tz0 - 0.18
    _box(b, "wood_dark", Vector3(7.02, sgn_y, sgn_z), Vector3(sgn_w, sgn_h, 0.18))
    _box(b, "cannon_dark", Vector3(7.02, sgn_y, sgn_z - 0.10), Vector3(sgn_w - 0.22, sgn_h - 0.22, 0.025))
    _box(b, akey, Vector3(7.02, sgn_y - sgn_h * 0.5 + 0.085, sgn_z - 0.12), Vector3(sgn_w - 0.10, 0.11, 0.028))
    _box(b, "cream", Vector3(7.02, sgn_y + sgn_h * 0.5 - 0.07, sgn_z - 0.115), Vector3(sgn_w - 0.10, 0.026, 0.016))
    _snow_patch(b, Vector3(7.2, sgn_y + sgn_h * 0.5 + 0.09, sgn_z + 0.02), Vector3(sgn_w * 0.44, 0.085, 0.14), 14, 5)
    _snow_patch(b, Vector3(6.1, sgn_y + sgn_h * 0.5 + 0.10, sgn_z + 0.04), Vector3(0.85, 0.08, 0.14), 12, 5)
    var parts: PackedStringArray = name_text.split(" ", false, 1)
    var ln1: String = parts[0] if parts.size() > 0 else "ALPINE"
    var ln2: String = parts[1] if parts.size() > 1 else "SERVICE"
    var nf1: String = "cjk_bold" if _has_cjk(ln1) else "latin"
    var nf2: String = "cjk_bold" if _has_cjk(ln2) else "latin"
    if parts.size() <= 1:
        _label(root, ln1, _xf_flat(Vector3(7.02, sgn_y + 0.62, sgn_z - 0.125)), 0.62 if nf1 == "latin" else 0.52, Color(0.985, 0.965, 0.90), {"font": nf1, "px": 104, "outline": 5, "outline_color": Color(0.02, 0.025, 0.03, 0.55)})
    else:
        _label(root, ln1, _xf_flat(Vector3(7.02, sgn_y + 0.73, sgn_z - 0.125)), 0.66, Color(0.985, 0.965, 0.90), {"font": nf1, "px": 104, "outline": 5, "outline_color": Color(0.02, 0.025, 0.03, 0.55)})
        _label(root, ln2, _xf_flat(Vector3(7.02, sgn_y + 0.05, sgn_z - 0.125)), 0.66, Color(0.985, 0.965, 0.90), {"font": nf2, "px": 104, "outline": 5, "outline_color": Color(0.02, 0.025, 0.03, 0.55)})
        _label(root, "SPORT  ·  VERLEIH  ·  KASSE", _xf_flat(Vector3(7.02, sgn_y + 1.015, sgn_z - 0.125)), 0.082, Color(0.96, 0.82, 0.56), {"font": "latin", "px": 56})
        _label(root, name_cn, _xf_flat(Vector3(7.02, sgn_y - 0.60, sgn_z - 0.125)), 0.285, Color(0.97, 0.88, 0.70), {"font": "cjk_bold", "px": 72})
    # tower side windows (+X and -X sides)
    for zc in [-2.4, 0.4, 2.9]:
        _add_window(b, _xf(Vector3(tx1 + 0.02, 7.4, zc), -90.0), 1.15, 1.5, {"pane": pane_keys[(int(zc * 2.0) + 20) % pane_keys.size()], "frame": "metal_dark", "sash": "metal_dark", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 0, "no_top_snow": true, "snow": true})
        _add_window(b, _xf(Vector3(tx0 - 0.02, 7.4, zc), 90.0), 1.05, 1.35, {"pane": "window_dim", "frame": "metal_dark", "sash": "metal_dark", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 0, "no_top_snow": true, "snow": true})
    for k in range(7):
        _box(b, "wood_light", Vector3(tx1 + 0.08, 7.6, -3.6 + 1.2 * float(k)), Vector3(0.15, 6.6, 0.085))
    # snow-covered tower roof (slight shed pitch) with deep overhang
    var tr_x0: float = 3.62
    var tr_x1: float = 10.32
    var tr_z0: float = -5.28
    var tr_z1: float = 5.28
    var tr_rp: float = deg_to_rad(4.0)
    var tmid := Vector3((tr_x0 + tr_x1) * 0.5, tower_top + 0.24 + 0.22, (tr_z0 + tr_z1) * 0.5)
    var tnrm := Vector3(sin(tr_rp), cos(tr_rp), 0.0)
    var tds := Vector3(cos(tr_rp), -sin(tr_rp), 0.0)
    var trb: Basis = Basis(tds, tnrm, tds.cross(tnrm))
    _box(b, "metal_dark", tmid, Vector3((tr_x1 - tr_x0) / cos(tr_rp), 0.20, tr_z1 - tr_z0), trb)
    _box(b, "snow", tmid + tnrm * 0.25, Vector3((tr_x1 - tr_x0) / cos(tr_rp) + 0.12, 0.28, tr_z1 - tr_z0 + 0.22), trb)
    var tr_eave: Vector3 = Vector3(tr_x1, tower_top + 0.46 - (tr_x1 - tr_x0) * tan(tr_rp), (tr_z0 + tr_z1) * 0.5) + tnrm * 0.27
    _box(b, "metal_dark", Vector3(tr_x1 + 0.02, tower_top - 0.05, (tr_z0 + tr_z1) * 0.5), Vector3(0.14, 0.38, tr_z1 - tr_z0 + 0.02))
    _box(b, akey, Vector3(tr_x1 + 0.065, tower_top - 0.08, (tr_z0 + tr_z1) * 0.5), Vector3(0.04, 0.075, tr_z1 - tr_z0 - 0.2))
    _box(b, "metal_dark", Vector3((tr_x0 + tr_x1) * 0.5, tower_top + 0.05, tr_z0 - 0.02), Vector3(tr_x1 - tr_x0 + 0.08, 0.24, 0.12))
    _cyl(b, "snow", Vector3(tr_x1 + 0.03, tr_eave.y, tr_z0 - 0.08), Vector3(tr_x1 + 0.03, tr_eave.y, tr_z1 + 0.08), 0.16, 0.16, 12, true)
    for k in range(4):
        var szz: float = tr_z0 + 1.0 + (tr_z1 - tr_z0 - 2.0) * float(k) / 3.0
        _snow_patch(b, Vector3(tr_x1 + 0.04, tr_eave.y + 0.03, szz), Vector3(0.18, 0.12, 0.62), 12, 4)
        _icicle(b, Vector3(tr_x1 + 0.02, tr_eave.y - 0.10, szz + 0.3), 0.42, 0.036)
        _icicle(b, Vector3(tr_x1 + 0.02, tr_eave.y - 0.10, szz - 0.34), 0.3, 0.03)

    # ================================================================ SKI RACK
    var rk_x: float = -6.25
    var rk_z: float = -5.42
    _box(b, "wood_dark", Vector3(rk_x - 0.88, 0.6, rk_z), Vector3(0.10, 1.2, 0.10))
    _box(b, "wood_dark", Vector3(rk_x + 0.88, 0.6, rk_z), Vector3(0.10, 1.2, 0.10))
    _box(b, "wood_light", Vector3(rk_x, 1.18, rk_z), Vector3(1.9, 0.085, 0.11))
    _box(b, "wood_dark", Vector3(rk_x, 0.38, rk_z), Vector3(1.86, 0.075, 0.09))
    _snow_patch(b, Vector3(rk_x - 0.2, 1.245, rk_z), Vector3(0.66, 0.05, 0.085), 12, 4)
    _snow_patch(b, Vector3(rk_x + 0.48, 1.24, rk_z + 0.02), Vector3(0.36, 0.045, 0.08), 10, 4)
    var ski_cols: Array = [PALETTE["red"], PALETTE["orange"], PALETTE["blue"], PALETTE["yellow"], PALETTE["teal"], Color("#e8e4d8")]
    var ski_ks: Array = []
    for c in ski_cols:
        var c2: Color = c
        ski_ks.append(_paint_key(c2))
    for k in range(6):
        var skx: float = rk_x - 0.64 + 0.165 * float(k)
        var tilt: float = deg_to_rad(-8.0 + 3.0 * float(k % 3))
        var lean: Basis = Basis(Vector3.BACK, deg_to_rad(-9.0 + 1.5 * float(k)))
        var bx: Basis = Basis(Vector3.UP, 0.10 * float(k - 2)) * lean
        _box(b, str(ski_ks[k]), Vector3(skx, 0.95, rk_z - 0.02), Vector3(0.085, 1.68, 0.028), bx)
        _box(b, "cannon_dark", Vector3(skx, 0.95, rk_z - 0.035), Vector3(0.085, 0.24, 0.045), bx)
        _box(b, "metal_dark", Vector3(skx, 1.36, rk_z - 0.06), Vector3(0.075, 0.16, 0.05), bx)
        _ellipsoid(b, str(ski_ks[k]), Vector3(skx, 1.82, rk_z - 0.02), Vector3(0.06, 0.10, 0.022), 10, 4)
    # two snowboards leaning in front
    for k in range(2):
        var sbx: float = rk_x + 0.58 + 0.26 * float(k)
        var sbcol: String = _paint_key(PALETTE["orange"] if k == 0 else PALETTE["teal"])
        var bsb: Basis = Basis(Vector3.BACK, deg_to_rad(-14.0 + 5.0 * float(k)))
        _box(b, sbcol, Vector3(sbx, 0.94, rk_z - 0.20), Vector3(0.29, 1.52, 0.032), bsb)
        _ellipsoid(b, sbcol, Vector3(sbx - 0.19 + 0.06 * float(k), 1.74, rk_z - 0.20), Vector3(0.155, 0.12, 0.022), 12, 4, bsb)
        _box(b, "cannon_dark", Vector3(sbx, 0.92, rk_z - 0.225), Vector3(0.20, 0.34, 0.035), bsb)
        _box(b, "cream", Vector3(sbx, 1.32, rk_z - 0.222), Vector3(0.06, 0.48, 0.012), bsb)
    _drift(b, Vector3(rk_x, 0.03, rk_z - 0.1), 1.35, 0.16, 0.42)
    _drift(b, Vector3(rk_x + 0.55, 0.04, rk_z - 0.35), 0.42, 0.12, 0.3)
    # small timber "SKI RACK" plate on the far post
    _box(b, "wood_dark", Vector3(rk_x - 1.12, 1.12, rk_z - 0.02), Vector3(0.42, 0.34, 0.055))
    _label(root, "SKI RACK", _xf_flat(Vector3(rk_x - 1.12, 1.12, rk_z - 0.055)), 0.070, Color(0.94, 0.86, 0.68), {"font": "latin", "px": 56})
    _box(b, "wood_dark", Vector3(rk_x - 1.12, 0.62, rk_z), Vector3(0.07, 0.62, 0.07))
    _snow_patch(b, Vector3(rk_x - 1.12, 1.305, rk_z - 0.02), Vector3(0.24, 0.045, 0.055), 10, 4)

    # ================================================================ BENCH
    var bnx: float = 8.0
    var bnz: float = -5.55
    for sx in [-0.72, 0.72]:
        _box(b, "metal_dark", Vector3(bnx + sx, 0.27, bnz), Vector3(0.11, 0.54, 0.52))
        _box(b, "metal_dark", Vector3(bnx + sx, 0.56, bnz + 0.22), Vector3(0.09, 0.62, 0.09))
    for k in range(3):
        _box(b, "wood_light", Vector3(bnx, 0.56, bnz - 0.18 + 0.18 * float(k)), Vector3(1.86, 0.065, 0.145))
    for k in range(2):
        _box(b, "wood_light", Vector3(bnx, 0.76 + 0.17 * float(k), bnz + 0.26), Vector3(1.86, 0.14, 0.06), Basis(Vector3.RIGHT, deg_to_rad(-9.0)))
    _snow_patch(b, Vector3(bnx - 0.25, 0.625, bnz - 0.04), Vector3(0.62, 0.06, 0.28), 12, 4)
    _snow_patch(b, Vector3(bnx + 0.42, 0.62, bnz + 0.08), Vector3(0.42, 0.05, 0.24), 10, 4)
    _snow_patch(b, Vector3(bnx, 1.035, bnz + 0.31), Vector3(0.72, 0.055, 0.085), 12, 4)
    _drift(b, Vector3(bnx, 0.02, bnz + 0.22), 1.1, 0.13, 0.45)

    # ------------------------------------------------------------- snow apron
    _drift(b, Vector3(-8.6, 0.03, -4.6), 1.0, 0.24, 0.55)
    _drift(b, Vector3(4.3, 0.03, -4.95), 0.85, 0.22, 0.5)
    _drift(b, Vector3(9.5, 0.03, -4.7), 0.5, 0.2, 0.7)
    _drift(b, Vector3(-9.7, 0.03, -2.0), 0.42, 0.19, 1.7)
    _drift(b, Vector3(-9.7, 0.03, 2.4), 0.4, 0.18, 1.5)
    _drift(b, Vector3(9.95, 0.03, 1.5), 0.42, 0.2, 1.7)
    _drift(b, Vector3(9.95, 0.03, -3.0), 0.42, 0.19, 1.2)
    _drift(b, Vector3(-7.2, 0.03, mz1 + 0.35), 1.6, 0.22, 0.55)
    _drift(b, Vector3(0.5, 0.03, mz1 + 0.35), 2.0, 0.2, 0.52)
    _drift(b, Vector3(7.0, 0.03, tz1 + 0.35), 1.6, 0.22, 0.55)
    _drift(b, Vector3(-5.7, 0.03, -5.2), 0.7, 0.14, 0.42)
    _drift(b, Vector3(3.55, 0.02, -5.6), 0.65, 0.12, 0.4)

    b.commit(root)
    if lights_on:
        _add_omni(root, Vector3(-0.4, 2.8, -6.0), Color(1.0, 0.67, 0.37), 1.5, 9.0)
        _add_omni(root, Vector3(-2.6, 5.2, -6.2), Color(1.0, 0.68, 0.4), 0.8, 7.0)
        _add_omni(root, Vector3(6.9, 2.7, -6.0), Color(1.0, 0.67, 0.37), 1.2, 8.5)
        _add_omni(root, Vector3(8.0, 4.8, -5.8), Color(1.0, 0.68, 0.4), 0.7, 6.5)
    if sc != 1.0:
        root.scale = Vector3.ONE * sc
    root.set_meta("kind", "service_center")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    root.set_meta("name", name_text)
    return root


# ===========================================================================
#  STATION — open lift terminal: steel/timber portal frames, covered gable roof,
#  bullwheels + cable loop, boarding platform, control booth, machinery room,
#  station name fascia and hanging direction signs. Lift lane runs along Z,
#  entrance / big station sign face -Z. options: lift_name, lift_subtitle /
#  lift_en, accent_color / accent, is_top, length (12..30), elevation,
#  kind_label, lights, include_chair.
# ===========================================================================
static func _build_station(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "LiftStation"
    var b := Batch.new()
    var lift_name: String = str(options.get("lift_name", "GIPFELBAHN"))
    var sub: String = str(options.get("lift_subtitle", options.get("lift_en", "全景缆车 · PANORAMABAHN")))
    var accent: Color = _col(options.get("accent_color", options.get("accent", PALETTE["orange"])), PALETTE["orange"])
    var akey: String = _paint_key(accent)
    var is_top: bool = bool(options.get("is_top", true))
    var length: float = clampf(float(options.get("length", 18.0)), 12.0, 30.0)
    var lights_on: bool = bool(options.get("lights", true))
    var elevation: String = str(options.get("elevation", "2 486 m"))
    var kind_label: String = str(options.get("kind_label", "BERGSTATION  ·  山顶站" if is_top else "TALSTATION  ·  山脚站"))
    var hl: float = length * 0.5
    var deck_y: float = 0.42
    var col_x: float = 4.92
    var col_top: float = 6.62
    var roof_half: float = 5.98
    var eave_y: float = 6.56
    var ridge_y: float = 8.84
    var tanp: float = (ridge_y - eave_y) / roof_half
    var pitch: float = atan(tanp)
    var roof_len: float = length + 1.56
    var pane_keys: Array = ["window_warm", "window_amber", "window_warm", "window_dim"]
    var rng := RandomNumberGenerator.new()
    rng.seed = 3141

    # ---------------------------------------------------------------- floor
    _box(b, "stone_dark", Vector3(0, 0.09, 0), Vector3(10.2, 0.18, length - 0.1))
    _box(b, "stone", Vector3(0, 0.25, 0), Vector3(9.85, 0.26, length - 0.35))
    _box(b, "concrete", Vector3(0, deck_y - 0.035, 0), Vector3(9.5, 0.07, length - 0.75))
    # boarding lane accent edges on the deck
    for sx in [-1.0, 1.0]:
        _box(b, "safety_tread", Vector3(sx * 2.42, deck_y + 0.008, -hl + 3.55), Vector3(0.10, 0.012, 6.3))
    # front apron & two stone steps down to the snow
    _box(b, "stone", Vector3(0, 0.20, -hl - 0.66), Vector3(8.8, 0.40, 1.32))
    _box(b, "concrete", Vector3(0, 0.405, -hl - 0.66), Vector3(8.5, 0.045, 1.22))
    _box(b, "stone_dark", Vector3(0, 0.10, -hl - 1.62), Vector3(7.6, 0.20, 0.60))
    _box(b, "concrete", Vector3(0, 0.205, -hl - 1.62), Vector3(7.4, 0.035, 0.52))
    _box(b, "stone_dark", Vector3(0, 0.30, -hl - 1.30), Vector3(7.2, 0.20, 0.34))
    _box(b, "concrete", Vector3(0, 0.40, -hl - 1.30), Vector3(7.0, 0.035, 0.30))
    _box(b, "safety_tread", Vector3(0, 0.438, -hl - 0.12), Vector3(6.4, 0.012, 0.10))
    _snow_patch(b, Vector3(-2.9, 0.26, -hl - 1.66), Vector3(0.85, 0.10, 0.26), 12, 4)
    _snow_patch(b, Vector3(3.11, 0.25, -hl - 1.6), Vector3(0.65, 0.09, 0.25), 12, 4)
    _snow_patch(b, Vector3(-3.55, 0.44, -hl - 1.2), Vector3(0.5, 0.07, 0.2), 10, 4)
    _snow_patch(b, Vector3(3.6, 0.43, -hl - 0.55), Vector3(0.55, 0.075, 0.3), 10, 4)

    # -------------------------------------------------------------- columns
    var col_zs: Array = [-hl + 0.42, -hl + length * 0.345, hl - length * 0.345, hl - 0.42]
    for sx in [-1.0, 1.0]:
        for zi in range(col_zs.size()):
            var z: float = col_zs[zi]
            var x: float = sx * col_x
            _box(b, "stone_dark", Vector3(x, 0.22, z), Vector3(0.64, 0.44, 0.64))
            _drift(b, Vector3(x + sx * 0.08, 0.04, z + 0.06), 0.48, 0.16, 0.42)
            # steel H-column core
            _box(b, "metal_dark", Vector3(x, 0.42 + (col_top - 0.42) * 0.5, z), Vector3(0.26, col_top - 0.42, 0.32))
            _box(b, "metal_steel", Vector3(x, col_top - 0.05, z), Vector3(0.34, 0.10, 0.40))
            # timber cladding on the lower 1.7 m
            _box(b, "wood_dark", Vector3(x, 1.34, z), Vector3(0.40, 1.66, 0.46))
            _box(b, "wood_light", Vector3(x, 0.54, z), Vector3(0.46, 0.14, 0.52))
            _box(b, "wood_dark", Vector3(x, 2.20, z), Vector3(0.44, 0.12, 0.50))
            _box(b, akey, Vector3(x, 1.26, z), Vector3(0.42, 0.11, 0.48))
            _box(b, "iron", Vector3(x, 2.72, z), Vector3(0.29, 0.055, 0.35))
            _box(b, "iron", Vector3(x, 4.20, z), Vector3(0.29, 0.055, 0.35))
            # small base bolt caps
            _ellipsoid(b, "metal_galv", Vector3(x, 2.78, z), Vector3(0.12, 0.07, 0.14), 10, 4)
    # front columns get wall lanterns facing the approach
    for sx in [-1.0, 1.0]:
        var lx: float = sx * (col_x - 0.26)
        var ly: float = 2.66
        var lz: float = -hl + 0.42 - 0.26
        _box(b, "iron", Vector3(lx, ly + 0.12, lz), Vector3(0.10, 0.08, 0.10))
        _box(b, "iron", Vector3(lx, ly + 0.06, lz), Vector3(0.20, 0.05, 0.20))
        _box(b, "lantern_glass", Vector3(lx, ly - 0.06, lz), Vector3(0.15, 0.24, 0.15))
        for ex in [-1.0, 1.0]:
            for ez in [-1.0, 1.0]:
                _box(b, "iron", Vector3(lx + ex * 0.082, ly - 0.06, lz + ez * 0.082), Vector3(0.025, 0.28, 0.025))
        _box(b, "iron", Vector3(lx, ly - 0.20, lz), Vector3(0.21, 0.04, 0.21))
        _snow_patch(b, Vector3(lx, ly + 0.155, lz), Vector3(0.10, 0.04, 0.10), 10, 4)

    # --------------------------------------------------------------- roof
    for sx in [-1.0, 1.0]:
        var sinp: float = sin(pitch)
        var cosp: float = cos(pitch)
        var nrm := Vector3(sx * sinp, cosp, 0.0)
        var ds := Vector3(sx * cosp, -sinp, 0.0)
        var mid := Vector3(sx * roof_half * 0.5, eave_y + (ridge_y - eave_y) * 0.5, 0.0)
        var rb := Basis(ds, nrm, Vector3(0.0, 0.0, sx))
        var slope_len: float = sqrt(roof_half * roof_half + pow(ridge_y - eave_y, 2.0)) + 0.06
        var rthick: float = 0.17
        _box(b, "roof_metal", mid - nrm * (rthick * 0.5), Vector3(slope_len, rthick, roof_len), rb)
        # standing-seam ribs on the metal roof edge (mostly hidden under snow)
        var snow_c: Vector3 = mid + nrm * (rthick * 0.5 + 0.14) + ds * 0.05
        _box(b, "snow", snow_c, Vector3(slope_len + 0.14, 0.28, roof_len + 0.26), rb)
        var eave_pt: Vector3 = Vector3(sx * roof_half, eave_y, 0.0) + nrm * (rthick + 0.13) + ds * 0.11
        _cyl(b, "snow", Vector3(eave_pt.x, eave_pt.y, -roof_len * 0.5 - 0.07), Vector3(eave_pt.x, eave_pt.y, roof_len * 0.5 + 0.07), 0.165, 0.165, 12, true)
        for k in range(5):
            var ez: float = -roof_len * 0.5 + 1.0 + (roof_len - 2.0) * float(k) / 4.0 + rng.randf_range(-0.3, 0.3)
            _snow_patch(b, Vector3(eave_pt.x + sx * 0.015, eave_pt.y + 0.03, ez), Vector3(0.18, 0.13, 0.52 + rng.randf() * 0.25), 12, 4)
        for k in range(12):
            var iz: float = -roof_len * 0.5 + 0.55 + (roof_len - 1.1) * float(k) / 11.0 + rng.randf_range(-0.2, 0.2)
            _icicle(b, Vector3(eave_pt.x - sx * 0.03, eave_pt.y - 0.10, iz), rng.randf_range(0.18, 0.68), rng.randf_range(0.026, 0.044))
        # eave fascia & gable bargeboards
        _box(b, "metal_dark", Vector3(sx * (roof_half - 0.01), eave_y - 0.10, 0.0), Vector3(0.12, 0.26, roof_len + 0.03))
        _box(b, akey, Vector3(sx * (roof_half - 0.01), eave_y - 0.065, 0.0), Vector3(0.13, 0.055, roof_len + 0.035))
        for ez2 in [-roof_len * 0.5 + 0.04, roof_len * 0.5 - 0.04]:
            _beam(b, "wood_dark", Vector3(sx * roof_half, eave_y, ez2) + nrm * 0.08, Vector3(0.0, ridge_y, ez2) + nrm * 0.08, 0.14, 0.30)
    _cyl(b, "snow", Vector3(0, ridge_y + 0.46, -roof_len * 0.5 - 0.06), Vector3(0, ridge_y + 0.46, roof_len * 0.5 + 0.06), 0.175, 0.175, 12, true)
    for k in range(5):
        var rz: float = -roof_len * 0.5 + 1.2 + (roof_len - 2.4) * float(k) / 4.0
        _snow_patch(b, Vector3(rng.randf_range(-0.1, 0.1), ridge_y + 0.53, rz), Vector3(0.24, 0.11, 0.62), 12, 4)

    # ----------------------------------------------------- steel gable trusses
    var truss_zs: Array = [-hl + 0.46, 0.0, hl - 0.46]
    for zi in range(truss_zs.size()):
        var tz: float = truss_zs[zi]
        var chord_y: float = col_top - 0.10
        _box(b, "metal_dark", Vector3(0, chord_y, tz), Vector3(9.86, 0.22, 0.24))
        _box(b, akey, Vector3(0, chord_y - 0.10, tz - 0.13), Vector3(5.2, 0.05, 0.03))
        for sx in [-1.0, 1.0]:
            var top_pt: Vector3 = Vector3(sx * 4.98, col_top + 0.02, tz)
            var ridge_pt: Vector3 = Vector3(0.0, ridge_y - 0.16, tz)
            _beam(b, "metal_dark", top_pt, ridge_pt, 0.18, 0.20)
            # web members
            _beam(b, "metal_dark", Vector3(sx * 2.46, chord_y, tz), Vector3(sx * 2.46, ridge_pt.y - 2.46 * tanp, tz), 0.11, 0.13)
            _beam(b, "metal_dark", Vector3(sx * 0.10, chord_y, tz), Vector3(sx * 2.46, ridge_pt.y - 2.46 * tanp, tz), 0.10, 0.12)
            # gusset plates
            _box(b, "metal_steel", Vector3(sx * 2.46, chord_y + 0.05, tz), Vector3(0.36, 0.40, 0.28))
            _box(b, akey, Vector3(sx * 4.70, chord_y + 0.05, tz), Vector3(0.16, 0.30, 0.27))
        _box(b, "metal_dark", Vector3(0.0, (chord_y + ridge_pt_y(ridge_y)) * 0.5, tz), Vector3(0.14, ridge_y - 0.18 - chord_y, 0.16))
        _box(b, "metal_steel", Vector3(0.0, chord_y + 0.04, tz), Vector3(0.40, 0.42, 0.28))
        _box(b, "metal_steel", Vector3(0.0, ridge_y - 0.22, tz), Vector3(0.34, 0.36, 0.28))

    # --------------------------------------------------- roof purlins & lights
    for px in [-4.55, -2.30, 0.0, 2.30, 4.55]:
        var uy: float = ridge_y - absf(px) * tanp - 0.17 / cos(pitch) - 0.13
        _box(b, "wood_dark", Vector3(px, uy, 0.0), Vector3(0.17, 0.20, roof_len - 0.15))
    # hanging warm pendants from the trusses
    var pendant_zs: Array = [-hl + 3.4, 1.4, hl - 3.6]
    for pz in pendant_zs:
        _cyl(b, "iron", Vector3(0, 8.03, pz), Vector3(0, 5.55, pz), 0.022, 0.022, 6, true)
        _cyl(b, "metal_dark", Vector3(0, 5.58, pz), Vector3(0, 5.36, pz), 0.10, 0.34, 16, true)
        _cyl(b, "iron", Vector3(0, 5.36, pz), Vector3(0, 5.31, pz), 0.35, 0.34, 16, true)
        _ellipsoid(b, "lantern_glass", Vector3(0, 5.24, pz), Vector3(0.11, 0.13, 0.11), 12, 5)

    # ----------------------------------------------------- gable front & back
    for side in [-1.0, 1.0]:
        var gz: float = side * (hl - 0.24)
        var base_y: float = eave_y - 0.20
        var apex_y: float = ridge_y - 0.40
        _tri(b, "wood", Vector3(-5.08, base_y, gz), Vector3(5.08, base_y, gz), Vector3(0.0, apex_y, gz), Vector3(0, 0, side), Vector3(0, 0, side), Vector3(0, 0, side), Vector2(-5.08, base_y), Vector2(5.08, base_y), Vector2(0.0, apex_y))
        # gable trim
        _box(b, "wood_dark", Vector3(0.0, base_y + 0.07, gz + side * 0.03), Vector3(10.0, 0.18, 0.10))
        if side < 0.0:
            # resort emblem: accent ring + 8-ray star on a dark disc
            var em_y: float = 7.43
            _cyl(b, "metal_dark", Vector3(0, em_y, gz - 0.03), Vector3(0, em_y, gz - 0.15), 0.66, 0.64, 28, true)
            _torus(b, akey, Vector3(0, em_y, gz - 0.16), Vector3(0, 0, 1), 0.58, 0.052, 28, 8)
            for k in range(8):
                var ang: float = TAU * float(k) / 8.0
                var rd := Vector2(cos(ang), sin(ang))
                _cyl(b, akey, Vector3(rd.x * 0.10, em_y + rd.y * 0.10, gz - 0.165), Vector3(rd.x * 0.46, em_y + rd.y * 0.46, gz - 0.165), 0.045, 0.012, 6, true)
            _ellipsoid(b, "brass", Vector3(0, em_y, gz - 0.17), Vector3(0.11, 0.11, 0.045), 14, 5)
            # small flanking diamond accents
            for sx in [-1.0, 1.0]:
                _box(b, "brass", Vector3(sx * 1.55, em_y, gz - 0.04), Vector3(0.17, 0.17, 0.06), Basis(Vector3.BACK, PI * 0.25))
            _snow_patch(b, Vector3(0.05, 8.16, gz - 0.09), Vector3(1.2, 0.09, 0.11), 12, 4)
        else:
            _cyl(b, "window_warm", Vector3(0, 7.38, gz + 0.03), Vector3(0, 7.38, gz + 0.09), 0.33, 0.33, 20, true)
            _torus(b, "wood_dark", Vector3(0, 7.38, gz + 0.10), Vector3(0, 0, 1), 0.36, 0.045, 20, 6)
        # snow on the gable shoulder
        _snow_patch(b, Vector3(0.15, apex_y + 0.06, gz), Vector3(0.85, 0.10, 0.15), 12, 4)
    # header beams at both portals
    for side in [-1.0, 1.0]:
        _box(b, "metal_dark", Vector3(0, col_top - 0.07, side * (hl - 0.46)), Vector3(10.1, 0.24, 0.28))
        _box(b, akey, Vector3(0, col_top - 0.20, side * (hl - 0.46) + side * 0.11), Vector3(5.6, 0.05, 0.05))

    # ------------------------------------------ main station name fascia sign
    var fb_w: float = 9.72
    var fb_h: float = 1.22
    var fb_y: float = 6.14
    var fb_z: float = -hl - 0.18
    _box(b, "wood_dark", Vector3(0, fb_y, fb_z), Vector3(fb_w, fb_h, 0.17))
    _box(b, "wood", Vector3(0, fb_y, fb_z - 0.095), Vector3(fb_w - 0.28, fb_h - 0.26, 0.02))
    _box(b, akey, Vector3(0, fb_y - fb_h * 0.5 + 0.075, fb_z - 0.112), Vector3(fb_w - 0.08, 0.085, 0.024))
    _box(b, "cream", Vector3(0, fb_y + fb_h * 0.5 - 0.07, fb_z - 0.112), Vector3(fb_w - 0.08, 0.026, 0.014))
    _box(b, "cream", Vector3(-fb_w * 0.5 + 0.07, fb_y, fb_z - 0.112), Vector3(0.024, fb_h - 0.13, 0.014))
    _box(b, "cream", Vector3(fb_w * 0.5 - 0.07, fb_y, fb_z - 0.112), Vector3(0.024, fb_h - 0.13, 0.014))
    _snow_patch(b, Vector3(0.3, fb_y + fb_h * 0.5 + 0.085, fb_z + 0.02), Vector3(fb_w * 0.455, 0.085, 0.13), 14, 5)
    _snow_patch(b, Vector3(-2.9, fb_y + fb_h * 0.5 + 0.09, fb_z + 0.04), Vector3(1.0, 0.08, 0.14), 12, 5)
    var name_font: String = "cjk_bold" if _has_cjk(lift_name) else "latin"
    _label(root, lift_name, _xf_flat(Vector3(0.0, fb_y + 0.185, fb_z - 0.115)), 0.54 if name_font == "latin" else 0.44, Color(0.985, 0.965, 0.90), {"font": name_font, "px": 104, "outline": 5, "outline_color": Color(0.025, 0.03, 0.035, 0.55)})
    _label(root, sub, _xf_flat(Vector3(0.0, fb_y - 0.205, fb_z - 0.115)), 0.155, Color(0.96, 0.89, 0.72), {"font": "cjk_bold", "px": 64})
    _label(root, kind_label + "   ·   " + elevation, _xf_flat(Vector3(0.0, fb_y - 0.395, fb_z - 0.115)), 0.090, Color(0.98, 0.83, 0.58), {"font": "cjk", "px": 56})
    # small flanking emblem dots on the fascia
    for sx in [-1.0, 1.0]:
        _cyl(b, akey, Vector3(sx * (fb_w * 0.5 - 0.36), fb_y + 0.16, fb_z - 0.11), Vector3(sx * (fb_w * 0.5 - 0.36), fb_y + 0.16, fb_z - 0.14), 0.10, 0.10, 16, true)

    # --------------------------------------- hanging direction signs (rafters)
    var hang_y: float = 5.02
    var hang_z: float = -hl + 0.08
    var hs_xs: Array = [-3.15, 3.15, 0.0]
    var hs_texts: Array = [
        ("出口  AUSSTIEG" if is_top else "入口  EINSTIEG"),
        ("售票处  KASSE" if is_top else "候车区  WARTEBEREICH"),
        ("请在此排队  BITTE HIER ANSTELLEN" if not is_top else "请沿指示牌离开  BITTE FOLGEN"),
    ]
    for hi in range(2):
        var hx: float = hs_xs[hi]
        var hw2: float = 2.5
        _box(b, "wood_dark", Vector3(hx, hang_y, hang_z), Vector3(hw2, 0.40, 0.07))
        _box(b, akey, Vector3(hx, hang_y + 0.165, hang_z - 0.045), Vector3(hw2 - 0.08, 0.045, 0.016))
        _box(b, "cream", Vector3(hx, hang_y - 0.165, hang_z - 0.045), Vector3(hw2 - 0.08, 0.016, 0.012))
        _label(root, str(hs_texts[hi]), _xf_flat(Vector3(hx, hang_y + 0.005, hang_z - 0.048)), 0.150, Color(0.97, 0.95, 0.89), {"font": "cjk_bold", "px": 64})
        for rx in [-hw2 * 0.5 + 0.3, hw2 * 0.5 - 0.3]:
            _cyl(b, "iron", Vector3(hx + rx, hang_y + 0.20, hang_z), Vector3(hx + rx, col_top - 0.16, hang_z), 0.022, 0.022, 6, true)
        _snow_patch(b, Vector3(hx + 0.2, hang_y + 0.235, hang_z), Vector3(0.8, 0.045, 0.085), 10, 4)

    # ------------------------------------------------------- boarding barriers
    for sx in [-1.0, 1.0]:
        var bx: float = sx * 4.52
        var z_a: float = -hl + 0.6
        var z_b: float = -hl + 6.05
        _box(b, "wood_light", Vector3(bx, 1.42, (z_a + z_b) * 0.5), Vector3(0.11, 0.09, z_b - z_a))
        _box(b, "metal_dark", Vector3(bx, 1.04, (z_a + z_b) * 0.5), Vector3(0.055, 0.055, z_b - z_a))
        _box(b, "metal_dark", Vector3(bx, 0.62, (z_a + z_b) * 0.5), Vector3(0.045, 0.045, z_b - z_a))
        _snow_strip(b, Vector3(bx, 1.50, z_a + 0.15), Vector3(bx, 1.50, z_b - 0.15), 0.11, 0.055)
        var n_posts: int = 5
        for k in range(n_posts):
            var pz2: float = lerpf(z_a + 0.1, z_b - 0.1, float(k) / float(n_posts - 1))
            _box(b, "metal_dark", Vector3(bx, 0.92, pz2), Vector3(0.09, 0.94, 0.09))
            _box(b, akey, Vector3(bx, 1.10, pz2), Vector3(0.105, 0.075, 0.105))
            _cyl(b, "metal_steel", Vector3(bx, 1.42, pz2), Vector3(bx, 1.42, pz2 + 0.002), 0.062, 0.062, 10, true)
            _drift(b, Vector3(bx, 0.06, pz2), 0.28, 0.11, 0.28)
        # vertical guard rods
        for k in range(int((z_b - z_a) / 0.30)):
            _box(b, "metal_dark", Vector3(bx, 0.80, z_a + 0.15 + 0.30 * float(k)), Vector3(0.025, 0.62, 0.025))

    # ------------------------------------------------------ control booth (left)
    var cb_x0: float = -4.95
    var cb_x1: float = -3.05
    var cb_z0: float = -hl + 1.45
    var cb_z1: float = -hl + 3.45
    var cb_cx: float = (cb_x0 + cb_x1) * 0.5
    var cb_cz: float = (cb_z0 + cb_z1) * 0.5
    _box(b, "wood_dark", Vector3(cb_cx, deck_y + 0.05, cb_cz), Vector3(cb_x1 - cb_x0, 0.10, cb_z1 - cb_z0))
    # steel frame & glass walls
    for cx in [cb_x0, cb_x1]:
        for cz in [cb_z0, cb_z1]:
            _box(b, "metal_dark", Vector3(cx, 1.82, cz), Vector3(0.10, 2.76, 0.10))
    _box(b, "metal_dark", Vector3(cb_cx, 3.18, cb_cz), Vector3(cb_x1 - cb_x0 + 0.18, 0.13, cb_z1 - cb_z0 + 0.18))
    _box(b, "wood_dark", Vector3(cb_cx, 3.36, cb_cz + 0.05), Vector3(cb_x1 - cb_x0 + 0.45, 0.15, cb_z1 - cb_z0 + 0.42))
    _snow_patch(b, Vector3(cb_cx, 3.47, cb_cz + 0.06), Vector3((cb_x1 - cb_x0) * 0.48, 0.08, (cb_z1 - cb_z0) * 0.46), 12, 5)
    # warm glass: front (-Z) and lane side (+X)
    var fxf: Transform3D = _xf_flat(Vector3(cb_cx, 2.18, cb_z0 - 0.01))
    _box(b, "window_warm", fxf * Vector3(0, 0, -0.035), Vector3(cb_x1 - cb_x0 - 0.22, 1.12, 0.035), fxf.basis)
    _box(b, "window_dim", fxf * Vector3(0, -0.86, -0.035), Vector3(cb_x1 - cb_x0 - 0.22, 0.62, 0.035), fxf.basis)
    _box(b, "metal_dark", Vector3(cb_cx, 1.56, cb_z0 - 0.035), Vector3(cb_x1 - cb_x0, 0.085, 0.09))
    _box(b, "metal_dark", Vector3(cb_x0 + 0.47, 2.2, cb_z0 - 0.035), Vector3(0.07, 2.3, 0.08))
    _box(b, "metal_dark", Vector3(cb_x1 - 0.47, 2.2, cb_z0 - 0.035), Vector3(0.07, 2.3, 0.08))
    _box(b, "metal_dark", Vector3(cb_cx + 0.10, 2.2, cb_z0 - 0.035), Vector3(0.065, 2.4, 0.08))
    # lane-side glass (+X)
    var lxf: Transform3D = _xf(Vector3(cb_x1 + 0.01, 2.18, cb_cz), -90.0)
    _box(b, "window_warm", lxf * Vector3(0, 0, -0.035), Vector3(cb_z1 - cb_z0 - 0.25, 1.12, 0.035), lxf.basis)
    _box(b, "window_dim", lxf * Vector3(0, -0.86, -0.035), Vector3(cb_z1 - cb_z0 - 0.25, 0.62, 0.035), lxf.basis)
    _box(b, "metal_dark", Vector3(cb_x1 + 0.035, 1.56, cb_cz), Vector3(0.09, 0.085, cb_z1 - cb_z0))
    # side wall toward outside (-X) is solid timber with a window
    var oxf: Transform3D = _xf(Vector3(cb_x0 - 0.01, 2.12, cb_cz), 90.0)
    _add_window(b, oxf, 1.10, 0.95, {"pane": "window_warm", "frame": "metal_dark", "sash": "metal_dark", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 0, "no_top_snow": true, "sill": false, "snow": false})
    # accent band + label
    _box(b, akey, Vector3(cb_cx, 3.245, cb_z0 - 0.08), Vector3(cb_x1 - cb_x0 + 0.2, 0.07, 0.035))
    _box(b, "metal_dark", Vector3(cb_cx, 3.00, cb_z0 - 0.07), Vector3(1.1, 0.24, 0.05))
    _label(root, "STEUERUNG · 控制室", _xf_flat(Vector3(cb_cx, 3.00, cb_z0 - 0.098)), 0.108, Color(0.97, 0.92, 0.8), {"font": "cjk_bold", "px": 56})
    # desk inside silhouette
    _box(b, "metal_dark", Vector3(cb_cx, 1.05, cb_z0 + 0.45), Vector3(1.4, 0.10, 0.55))

    # ---------------------------------------------------- machinery room (right)
    var mr_x0: float = 3.05
    var mr_x1: float = 5.04
    var mr_z0: float = -hl + 6.25
    var mr_z1: float = hl - 0.42
    var mr_cx: float = (mr_x0 + mr_x1) * 0.5
    var mr_cz: float = (mr_z0 + mr_z1) * 0.5
    var mr_h: float = 3.05
    var mr_cy: float = deck_y + mr_h * 0.5
    # walls: stone base + timber cladding
    _box(b, "stone_dark", Vector3(mr_cx, deck_y + 0.38, mr_cz), Vector3(mr_x1 - mr_x0, 0.76, mr_z1 - mr_z0))
    _box(b, "wood", Vector3(mr_cx, deck_y + 0.76 + (mr_h - 0.76) * 0.5, mr_cz), Vector3(mr_x1 - mr_x0, mr_h - 0.76, mr_z1 - mr_z0))
    # external & internal cladding battens
    for k in range(int((mr_z1 - mr_z0) / 0.46)):
        var bz: float = mr_z0 + 0.23 + 0.46 * float(k)
        _box(b, "wood_dark", Vector3(mr_x1 + 0.025, 2.25, bz), Vector3(0.055, 2.0, 0.075))
        _box(b, "wood_dark", Vector3(mr_x0 - 0.025, 2.25, bz), Vector3(0.055, 2.0, 0.075))
    _box(b, "wood_dark", Vector3(mr_cx, deck_y + mr_h - 0.06, mr_cz), Vector3(mr_x1 - mr_x0 + 0.18, 0.17, mr_z1 - mr_z0 + 0.16))
    _box(b, akey, Vector3(mr_x0 - 0.045, 1.78, mr_cz), Vector3(0.045, 0.11, mr_z1 - mr_z0 - 0.1))
    _box(b, akey, Vector3(mr_x1 + 0.045, 1.78, mr_cz), Vector3(0.045, 0.11, mr_z1 - mr_z0 - 0.1))
    # small flat roof on the room
    _box(b, "metal_dark", Vector3(mr_cx, deck_y + mr_h + 0.10, mr_cz), Vector3(mr_x1 - mr_x0 + 0.26, 0.14, mr_z1 - mr_z0 + 0.24))
    _snow_patch(b, Vector3(mr_cx - 0.35, deck_y + mr_h + 0.21, mr_cz + 1.2), Vector3(0.75, 0.075, 1.2), 12, 4)
    _snow_patch(b, Vector3(mr_cx + 0.3, deck_y + mr_h + 0.21, mr_cz - 1.4), Vector3(0.55, 0.07, 0.95), 12, 4)
    # roof vent boxes + duct
    _box(b, "metal_steel", Vector3(mr_cx, deck_y + mr_h + 0.33, mr_cz - 2.3), Vector3(0.62, 0.34, 0.7))
    _cyl(b, "metal_galv", Vector3(mr_cx - 0.1, deck_y + mr_h + 0.32, mr_cz + 0.8), Vector3(mr_cx - 0.1, deck_y + mr_h + 0.32, mr_cz + 2.8), 0.13, 0.13, 12, true)
    # front wall of the room (-Z): steel door, vent, warning plate
    var mf_z: float = mr_z0 - 0.075
    _box(b, "metal_dark", Vector3(mr_cx, 1.55, mf_z), Vector3(1.18, 2.16, 0.08))
    _box(b, "metal_steel", Vector3(mr_cx, 1.55, mf_z - 0.03), Vector3(1.04, 2.02, 0.045))
    _box(b, akey, Vector3(mr_cx, 0.66, mf_z - 0.06), Vector3(0.94, 0.20, 0.025))
    for k in range(4):
        _box(b, "metal_dark", Vector3(mr_cx, 1.10 + 0.34 * float(k), mf_z - 0.062), Vector3(0.88, 0.035, 0.022))
    _box(b, "metal_galv", Vector3(mr_cx - 0.38, 1.55, mf_z - 0.08), Vector3(0.055, 0.34, 0.035))
    _box(b, "metal_galv", Vector3(mr_cx + 0.40, 1.86, mf_z - 0.08), Vector3(0.14, 0.05, 0.04))
    _box(b, "cannon_dark", Vector3(mr_cx, 2.86, mf_z - 0.01), Vector3(1.62, 0.40, 0.05))
    _box(b, "hazard", Vector3(mr_cx, 3.01, mf_z - 0.045), Vector3(1.56, 0.035, 0.012))
    _label(root, "ANTRIEB  ·  机房", _xf_flat(Vector3(mr_cx, 2.90, mf_z - 0.04)), 0.118, Color(0.98, 0.86, 0.55), {"font": "cjk_bold", "px": 56})
    _label(root, "KEIN ZUTRITT  ·  禁止入内", _xf_flat(Vector3(mr_cx, 2.755, mf_z - 0.04)), 0.072, Color(0.95, 0.89, 0.77), {"font": "cjk", "px": 48})
    # lane-side inner wall (x = mr_x0): service door, louver vent, control panel
    var mxf: Transform3D = _xf(Vector3(mr_x0 - 0.07, deck_y, mr_cz), -90.0)
    _lbox(b, "metal_dark", mxf, Vector3(0.35, 1.48, -0.02), Vector3(0.94, 2.06, 0.08))
    _lbox(b, "metal_steel", mxf, Vector3(0.35, 1.48, -0.055), Vector3(0.80, 1.92, 0.045))
    _lbox(b, akey, mxf, Vector3(0.35, 0.63, -0.085), Vector3(0.74, 0.18, 0.025))
    _lbox(b, "metal_galv", mxf, Vector3(0.62, 1.48, -0.10), Vector3(0.05, 0.28, 0.035))
    # louver panel
    _lbox(b, "metal_dark", mxf, Vector3(-1.25, 2.10, -0.03), Vector3(1.1, 0.80, 0.06))
    for k in range(5):
        _lbox(b, "metal_galv", mxf, Vector3(-1.25, 1.80 + 0.15 * float(k), -0.07), Vector3(1.0, 0.055, 0.035), Vector3(-22, 0, 0))
    # warning plate on lane wall
    _lbox(b, "cannon_dark", mxf, Vector3(-0.35, 2.55, -0.03), Vector3(0.9, 0.30, 0.05))
    _label(root, "GEFAHR · 高压", mxf * Transform3D(Basis.IDENTITY, Vector3(-0.35, 2.55, -0.07)), 0.10, Color(0.98, 0.85, 0.5), {"font": "cjk_bold", "px": 52})
    # outside (+X) door & lamp
    var oxf2: Transform3D = _xf(Vector3(mr_x1 + 0.075, 0.75, mr_z0 + 3.2), -90.0 + 180.0)
    _lbox(b, "metal_dark", oxf2, Vector3(0.0, 0.95, -0.02), Vector3(1.0, 2.0, 0.08))
    _lbox(b, "metal_steel", oxf2, Vector3(0.0, 0.95, -0.055), Vector3(0.86, 1.86, 0.045))
    _lbox(b, akey, oxf2, Vector3(0.0, 0.14, -0.085), Vector3(0.8, 0.17, 0.025))
    _lbox(b, "metal_galv", oxf2, Vector3(0.32, 0.96, -0.10), Vector3(0.05, 0.27, 0.035))

    # ------------------------------------------------- rear side walls & windows
    var wall_z0: float = -hl + 6.15
    var wall_z1: float = hl - 0.42
    var wall_cz: float = (wall_z0 + wall_z1) * 0.5
    var wall_len: float = wall_z1 - wall_z0
    for sx in [-1.0, 1.0]:
        var wx: float = sx * 5.02
        _box(b, "stone_dark", Vector3(wx, deck_y + 0.42, wall_cz), Vector3(0.16, 0.84, wall_len))
        _box(b, "wood", Vector3(wx, deck_y + 0.84 + 2.55, wall_cz), Vector3(0.13, 5.10, wall_len))
        _box(b, "wood_dark", Vector3(wx, deck_y + 0.88, wall_cz), Vector3(0.20, 0.15, wall_len + 0.04))
        _box(b, "wood_dark", Vector3(wx, eave_y - 0.22, wall_cz), Vector3(0.20, 0.20, wall_len + 0.04))
        _box(b, akey, Vector3(wx + sx * 0.075, 1.75, wall_cz), Vector3(0.035, 0.11, wall_len - 0.2))
        # battens
        var nb: int = int(wall_len / 0.74) + 1
        for k in range(nb):
            var bz2: float = wall_z0 + 0.22 + 0.74 * float(k)
            _box(b, "wood_dark", Vector3(wx + sx * 0.075, 3.45, bz2), Vector3(0.06, 2.35, 0.085))
            _box(b, "wood_dark", Vector3(wx + sx * 0.075, 5.78, bz2), Vector3(0.06, 1.0, 0.085))
        # windows on the rear side walls
        var n_win: int = maxi(int(wall_len / 3.2), 2)
        for k in range(n_win):
            var wz: float = lerpf(wall_z0 + 1.6, wall_z1 - 1.2, float(k) / float(n_win - 1)) if n_win > 1 else wall_cz
            var wy: float = 3.62 if k % 2 == 0 else 3.62
            var yaw_s: float = -90.0 if sx > 0.0 else 90.0
            var wxf: Transform3D = _xf(Vector3(wx + sx * 0.075, wy, wz), yaw_s)
            _add_window(b, wxf, 1.30, 1.10, {"pane": pane_keys[(k + int(sx + 1.0)) % pane_keys.size()], "frame": "wood_dark", "sash": "cream", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1, "no_top_snow": true, "snow": true})
        # snow drift at wall base
        _drift(b, Vector3(wx + sx * 0.22, 0.05, wall_cz - 1.0), 0.42, 0.20, 2.0, 5.0 * sx)
        _drift(b, Vector3(wx + sx * 0.22, 0.05, wall_cz + 1.8), 0.40, 0.19, 1.6, -5.0 * sx)

    # ------------------------------------------------------- bullwheels & cable
    var wheel_zs: Array = [-hl + 3.9, hl - 3.55]
    var wy0: float = 2.64
    var wheel_r: float = 1.86
    for wi in range(2):
        var wz2: float = wheel_zs[wi]
        # shaft + bearing block
        _cyl(b, "metal_dark", Vector3(0, deck_y, wz2), Vector3(0, col_top - 0.2, wz2), 0.14, 0.13, 14, true)
        _box(b, "metal_steel", Vector3(0, deck_y + 0.35, wz2), Vector3(0.56, 0.38, 0.56))
        _box(b, "metal_dark", Vector3(0, 2.30, wz2), Vector3(0.46, 0.34, 0.46))
        _box(b, akey, Vector3(0, 2.45, wz2), Vector3(0.50, 0.08, 0.50))
        # wheel disc, hub, rim, spokes
        _cyl(b, "steel_blue", Vector3(0, wy0 - 0.10, wz2), Vector3(0, wy0 + 0.10, wz2), wheel_r - 0.10, wheel_r - 0.10, 36, true)
        _cyl(b, "metal_steel", Vector3(0, wy0 + 0.10, wz2), Vector3(0, wy0 + 0.15, wz2), 0.42, 0.36, 20, true)
        _cyl(b, "metal_dark", Vector3(0, wy0 + 0.15, wz2), Vector3(0, wy0 + 0.20, wz2), 0.24, 0.20, 16, true)
        _torus(b, "metal_galv", Vector3(0, wy0, wz2), Vector3.UP, wheel_r - 0.04, 0.085, 36, 8)
        _torus(b, "cannon_dark", Vector3(0, wy0, wz2), Vector3.UP, wheel_r - 0.16, 0.045, 36, 6)
        for k in range(8):
            var ang: float = TAU * float(k) / 8.0
            var rad := Vector3(cos(ang), 0, sin(ang))
            _beam(b, "metal_steel", Vector3(0, wy0 + 0.115, wz2) + rad * 0.38, Vector3(0, wy0 + 0.115, wz2) + rad * (wheel_r - 0.20), 0.09, 0.055)
            _cyl(b, "brass", Vector3(0, wy0 + 0.16, wz2) + rad * 0.28, Vector3(0, wy0 + 0.19, wz2) + rad * 0.28, 0.038, 0.038, 8, true)
        # cable ring riding on the rim
        _torus(b, "iron", Vector3(0, wy0 + 0.02, wz2), Vector3.UP, wheel_r + 0.01, 0.045, 36, 7)
        # sheave guard hoops
        for sx in [-1.0, 1.0]:
            _box(b, "metal_dark", Vector3(sx * 2.12, 2.12, wz2), Vector3(0.10, 0.86, 0.16))
            _beam(b, "metal_steel", Vector3(sx * 2.12, 2.55, wz2), Vector3(sx * 1.3, 3.15, wz2), 0.07, 0.08)
    # straight cable runs between the wheels
    for sx in [-1.0, 1.0]:
        _cyl(b, "iron", Vector3(sx * (wheel_r + 0.01), wy0 + 0.02, wheel_zs[0]), Vector3(sx * (wheel_r + 0.01), wy0 + 0.02, wheel_zs[1]), 0.04, 0.04, 8, true)
        # carrier rollers on hanger brackets
        var zr: float = wheel_zs[0] + 1.8
        while zr < wheel_zs[1] - 1.0:
            _cyl(b, "metal_dark", Vector3(sx * 2.42, 3.1, zr), Vector3(sx * 2.42, 2.90, zr), 0.045, 0.045, 8, true)
            _cyl(b, "metal_steel", Vector3(sx * 2.18, 2.80, zr), Vector3(sx * 2.66, 2.80, zr), 0.15, 0.15, 14, true)
            _cyl(b, "metal_steel", Vector3(sx * 2.22, 2.80, zr), Vector3(sx * 2.62, 2.80, zr), 0.17, 0.17, 14, true)
            zr += 2.4
    # a stationary drive unit beside the rear wheel
    _box(b, "steel_blue", Vector3(-2.35, deck_y + 0.55, wheel_zs[1] + 1.75), Vector3(1.1, 0.9, 1.35))
    _box(b, "metal_dark", Vector3(-2.35, deck_y + 1.04, wheel_zs[1] + 1.75), Vector3(0.9, 0.10, 1.1))
    _cyl(b, "cannon_dark", Vector3(-2.35, deck_y + 0.55, wheel_zs[1] + 1.0), Vector3(-2.35, deck_y + 0.55, wheel_zs[1] + 1.15), 0.30, 0.30, 16, true)
    _cyl(b, "metal_galv", Vector3(-2.35, deck_y + 0.55, wheel_zs[1] + 1.0), Vector3(-2.35, deck_y + 0.55, wheel_zs[1] + 1.06), 0.14, 0.14, 12, true)
    _box(b, akey, Vector3(-2.35, deck_y + 0.13, wheel_zs[1] + 1.75), Vector3(1.12, 0.16, 1.37))

    # --------------------------------------------------- snow at the exterior
    for sx in [-1.0, 1.0]:
        _drift(b, Vector3(sx * 5.35, 0.06, -hl + 0.3), 0.62, 0.22, 0.7)
        _drift(b, Vector3(sx * 5.35, 0.05, hl - 0.2), 0.6, 0.22, 0.8)
        _drift(b, Vector3(sx * 5.38, 0.04, -hl + 2.2), 0.36, 0.16, 0.75)
        _drift(b, Vector3(sx * 4.1, 0.025, -hl - 1.05), 0.5, 0.11, 0.36)
        _drift(b, Vector3(sx * 2.8, 0.02, -hl - 1.95), 0.7, 0.09, 0.28)
    _drift(b, Vector3(-5.2, 0.05, hl - 2.2), 0.6, 0.2, 1.5)
    _snow_patch(b, Vector3(3.05, 1.90, -hl + 4.2), Vector3(0.25, 0.12, 0.36), 10, 4)

    b.commit(root)
    if lights_on:
        _add_omni(root, Vector3(0.0, 4.9, -hl + 3.4), Color(1.0, 0.67, 0.36), 1.35, 9.5)
        _add_omni(root, Vector3(0.0, 4.9, 1.4), Color(1.0, 0.67, 0.36), 1.0, 8.5)
        _add_omni(root, Vector3(0.0, 4.9, hl - 3.6), Color(1.0, 0.67, 0.36), 1.0, 8.5)
        _add_omni(root, Vector3(0.0, 3.0, -hl - 1.4), Color(1.0, 0.66, 0.36), 0.7, 6.5)
    root.set_meta("kind", "station")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    root.set_meta("lift_name", lift_name)
    root.set_meta("is_top", is_top)
    root.set_meta("length", length)
    return root


static func ridge_pt_y(ridge_y: float) -> float:
    return ridge_y - 0.16


# ===========================================================================
#  RESTAURANT — grand mountain inn "GIPFELSTUBE": plaster + stone ground floor,
#  timber upper storey, central jettied gable bay with big sign & balcony,
#  snow-laden gable roofs, stone chimneys, and a raised timber terrace with
#  railings, snow-covered picnic tables and lantern posts.
#  options: name, subtitle, lights, scale, seed. Front = -Z, origin ground centre.
# ===========================================================================
static func _build_restaurant(options: Dictionary = {}) -> Node3D:
    var root := Node3D.new()
    root.name = "Restaurant"
    var b := Batch.new()
    var rng := RandomNumberGenerator.new()
    rng.seed = int(options.get("seed", 5521))
    var name_text: String = str(options.get("name", "GIPFELSTUBE"))
    var sub_text: String = str(options.get("subtitle", "山顶餐厅 · 全景露台"))
    var accent: Color = _col(options.get("accent_color", Color("#e08a3c")), Color("#e08a3c"))
    var akey: String = _paint_key(accent)
    var lights_on: bool = bool(options.get("lights", true))
    var sc: float = clampf(float(options.get("scale", 1.0)), 0.45, 2.2)
    var w: float = 18.0
    var d: float = 9.5
    var hw: float = 9.0
    var hd: float = 4.75
    var plinth_h: float = 0.62
    var ground_h: float = 2.95
    var belt_y: float = plinth_h + ground_h          # 3.57
    var belt_h: float = 0.20
    var wood_base: float = belt_y + belt_h           # 3.77
    var wood_h: float = 2.43
    var wall_top: float = wood_base + wood_h         # 6.20
    var up_w: float = 18.24
    var up_d: float = 9.74
    var uhw: float = 9.12
    var uhd: float = 4.87
    var roof_half: float = 5.96
    var pitch: float = deg_to_rad(29.0)
    var eave_y: float = wall_top - 0.16
    var rise: float = roof_half * tan(pitch)
    var ridge_top: float = eave_y + rise
    var roof_len: float = 20.3
    var roof_thick: float = 0.19
    var pane_keys: Array = ["window_warm", "window_amber", "window_warm", "window_dim", "window_warm"]
    var win_i: int = 0
    # ------------------------------------------------------------------ plinth
    _box(b, "stone_dark", Vector3(0, 0.09, 0), Vector3(w + 0.42, 0.18, d + 0.42))
    _box(b, "stone", Vector3(0, plinth_h * 0.5 + 0.055, 0), Vector3(w + 0.22, plinth_h - 0.06, d + 0.22))
    for sx in [-1.0, 1.0]:
        for sz in [-1.0, 1.0]:
            _box(b, "stone_dark", Vector3(sx * (hw + 0.12), 0.34, sz * (hd + 0.12)), Vector3(0.34, 0.46, 0.34))
    # -------------------------------------------------------------- ground floor
    _box(b, "plaster", Vector3(0, plinth_h + ground_h * 0.5, 0), Vector3(w - 0.04, ground_h, d - 0.04))
    for sx in [-1.0, 1.0]:
        for sz in [-1.0, 1.0]:
            _box(b, "wood_dark", Vector3(sx * (hw - 0.05), belt_y * 0.5 + plinth_h * 0.5, sz * (hd - 0.05)), Vector3(0.26, ground_h + 0.02, 0.26))
            _box(b, "stone_dark", Vector3(sx * (hw - 0.02), plinth_h + 0.28, sz * (hd - 0.02)), Vector3(0.42, 0.56, 0.42))
    _box(b, "wood_dark", Vector3(0, plinth_h + 0.07, 0), Vector3(w + 0.12, 0.14, d + 0.12))
    # belt beam supporting the jetty
    _box(b, "wood_dark", Vector3(0, belt_y + belt_h * 0.5, 0), Vector3(up_w + 0.20, belt_h, up_d + 0.20))
    _box(b, "wood_light", Vector3(0, wood_base + 0.035, 0), Vector3(up_w + 0.14, 0.07, up_d + 0.14))
    # corbels under belt
    for cx in [-8.5, -7.1, -4.8, -3.2, 3.2, 4.8, 7.1, 8.5]:
        _box(b, "wood_dark", Vector3(cx, belt_y - 0.06, -hd - 0.17), Vector3(0.17, 0.17, 0.26))
        _box(b, "wood_dark", Vector3(cx, belt_y - 0.06, hd + 0.17), Vector3(0.17, 0.17, 0.26))
    # ------------------------------------------------------------- upper timber
    _box(b, "wood", Vector3(0, wood_base + wood_h * 0.5, 0), Vector3(up_w, wood_h, up_d))
    for sx in [-1.0, 1.0]:
        for sz in [-1.0, 1.0]:
            _box(b, "wood_dark", Vector3(sx * (uhw - 0.05), wood_base + wood_h * 0.5, sz * (uhd - 0.05)), Vector3(0.26, wood_h, 0.26))
    _box(b, "wood_dark", Vector3(0, wall_top - 0.075, 0), Vector3(up_w + 0.20, 0.20, up_d + 0.20))
    _box(b, "wood_dark", Vector3(0, wood_base + 0.07, 0), Vector3(up_w + 0.12, 0.13, up_d + 0.12))
    # studs on the upper front flanking the bay
    for sx in [-1.0, 1.0]:
        for xabs in [4.05, 6.35, 8.72]:
            _box(b, "wood_dark", Vector3(sx * xabs, wood_base + wood_h * 0.5, -uhd - 0.035), Vector3(0.13, wood_h - 0.10, 0.09))
        _box(b, "wood_dark", Vector3(sx * 6.30, wood_base + 1.25, -uhd - 0.04), Vector3(4.56, 0.13, 0.09))
    # ------------------------------------------------------------------- roof
    for sz in [-1.0, 1.0]:
        var sinp: float = sin(pitch)
        var cosp: float = cos(pitch)
        var nrm := Vector3(0.0, cosp, sz * sinp)
        var ds := Vector3(0.0, -sinp, sz * cosp)
        var mid := Vector3(0.0, eave_y + rise * 0.5, sz * roof_half * 0.5)
        var rb: Basis = Basis(ds, nrm, Vector3(-sz, 0.0, 0.0))
        var slope_len: float = sqrt(roof_half * roof_half + rise * rise) + 0.05
        _box(b, "roof", mid - nrm * (roof_thick * 0.5), Vector3(slope_len, roof_thick, roof_len), rb)
        var snow_c: Vector3 = mid + nrm * (roof_thick * 0.5 + 0.14) + ds * 0.06
        _box(b, "snow", snow_c, Vector3(slope_len + 0.14, 0.28, roof_len + 0.28), rb)
        var eave_pt: Vector3 = Vector3(0.0, eave_y, sz * roof_half) + nrm * (roof_thick + 0.14) + ds * 0.11
        if sz < 0.0:
            # the central gable bay + sign project past the main eave: leave a gap
            # in the eave snow roll so it never covers the restaurant sign
            _cyl(b, "snow", Vector3(-roof_len * 0.5 - 0.08, eave_pt.y, eave_pt.z), Vector3(-4.5, eave_pt.y, eave_pt.z), 0.17, 0.17, 12, true)
            _cyl(b, "snow", Vector3(4.5, eave_pt.y, eave_pt.z), Vector3(roof_len * 0.5 + 0.08, eave_pt.y, eave_pt.z), 0.17, 0.17, 12, true)
        else:
            _cyl(b, "snow", Vector3(-roof_len * 0.5 - 0.08, eave_pt.y, eave_pt.z), Vector3(roof_len * 0.5 + 0.08, eave_pt.y, eave_pt.z), 0.17, 0.17, 12, true)
        for k in range(7):
            var ex: float = -roof_len * 0.5 + 1.2 + (roof_len - 2.4) * float(k) / 6.0 + rng.randf_range(-0.35, 0.35)
            if absf(ex) < 4.5:
                continue
            _snow_patch(b, Vector3(ex, eave_pt.y + 0.03, eave_pt.z + sz * 0.015), Vector3(0.62 + rng.randf() * 0.3, 0.135, 0.19), 12, 4)
        for k in range(15):
            var ix: float = -roof_len * 0.5 + 0.6 + (roof_len - 1.2) * float(k) / 14.0 + rng.randf_range(-0.25, 0.25)
            if sz < 0.0 and absf(ix) < 4.45:
                continue
            _icicle(b, Vector3(ix, eave_pt.y - 0.11, eave_pt.z - sz * 0.02), rng.randf_range(0.18, 0.72), rng.randf_range(0.027, 0.046))
        # eave fascia
        _box(b, "wood_dark", Vector3(0.0, eave_y - 0.10, sz * (roof_half - 0.02)), Vector3(roof_len + 0.04, 0.24, 0.10))
        # bargeboards at both gable ends
        for egg in [-roof_len * 0.5 + 0.035, roof_len * 0.5 - 0.035]:
            _beam(b, "wood_dark", Vector3(egg, eave_y, sz * roof_half) + nrm * 0.10, Vector3(egg, ridge_top, 0.0) + nrm * 0.10, 0.14, 0.30)
        # rafter tails under the front / back overhangs (flank areas)
        for k in range(11):
            var rx: float = -9.7 + 1.94 * float(k)
            if absf(rx) < 3.9:
                continue
            var rz1: float = sz * (uhd + 0.12)
            var rz2: float = sz * (roof_half - 0.08)
            var ry1: float = ridge_top - absf(rz1) * tan(pitch) - roof_thick / cos(pitch) - 0.11
            var ry2: float = ridge_top - absf(rz2) * tan(pitch) - roof_thick / cos(pitch) - 0.13
            _beam(b, "wood_dark", Vector3(rx, ry1, rz1), Vector3(rx, ry2, rz2), 0.12, 0.16)
    # ridge snow roll + cushions
    _cyl(b, "snow", Vector3(-roof_len * 0.5 - 0.06, ridge_top + 0.50, 0.0), Vector3(roof_len * 0.5 + 0.06, ridge_top + 0.50, 0.0), 0.19, 0.19, 12, true)
    for k in range(7):
        var rx2: float = -roof_len * 0.5 + 1.5 + (roof_len - 3.0) * float(k) / 6.0
        _snow_patch(b, Vector3(rx2, ridge_top + 0.58, rng.randf_range(-0.1, 0.1)), Vector3(0.7, 0.115, 0.26), 12, 4)
    # ------------------------------------------------------- main gable ends
    for sx in [-1.0, 1.0]:
        var gx: float = sx * (hw + 0.005)
        _tri(b, "wood", Vector3(gx, wall_top, -uhd), Vector3(gx, wall_top, uhd), Vector3(gx, ridge_top - 0.24, 0.0), Vector3(sx, 0, 0), Vector3(sx, 0, 0), Vector3(sx, 0, 0), Vector2(-uhd, wall_top), Vector2(uhd, wall_top), Vector2(0.0, ridge_top - 0.24))
        _box(b, "wood_dark", Vector3(gx + sx * 0.045, wall_top + 0.10, 0.0), Vector3(0.10, 0.19, 9.4))
        _box(b, "wood_dark", Vector3(gx + sx * 0.045, ridge_top - 0.42, 0.0), Vector3(0.10, 1.0, 0.14))
        for sz in [-1.0, 1.0]:
            _beam(b, "wood_dark", Vector3(gx + sx * 0.04, wall_top + 0.20, sz * 4.25), Vector3(gx + sx * 0.04, ridge_top - 0.62, sz * 0.55), 0.11, 0.17)
        # round gable windows on the ends
        var ry: float = wall_top + 1.22
        _cyl(b, "wood_dark", Vector3(gx + sx * 0.035, ry, 0.0), Vector3(gx + sx * 0.12, ry, 0.0), 0.42, 0.40, 20, true)
        _cyl(b, "window_warm", Vector3(gx + sx * 0.12, ry, 0.0), Vector3(gx + sx * 0.14, ry, 0.0), 0.325, 0.325, 20, true)
        _box(b, "cream", Vector3(gx + sx * 0.145, ry, 0.0), Vector3(0.045, 0.64, 0.045))
        _box(b, "cream", Vector3(gx + sx * 0.145, ry, 0.0), Vector3(0.045, 0.045, 0.64))
        _torus(b, "wood_light", Vector3(gx + sx * 0.13, ry, 0.0), Vector3(sx, 0, 0), 0.36, 0.035, 20, 6)
        # snow shoulder on the gable slope
        _snow_patch(b, Vector3(gx - sx * 0.0, ridge_top + 0.06, 0.0), Vector3(0.18, 0.11, 0.8), 12, 4)

    # ====================================================== central gable bay
    var bay_hw: float = 3.60
    var bay_front: float = -6.05
    var bay_back: float = -0.90
    var bay_zc: float = (bay_front + bay_back) * 0.5
    var bay_d: float = bay_back - bay_front
    # ground floor walls (plaster) + stone base
    _box(b, "stone", Vector3(0, 0.34, bay_zc), Vector3(bay_hw * 2.0 + 0.22, 0.68, bay_d + 0.2))
    _box(b, "plaster", Vector3(0, plinth_h + ground_h * 0.5, bay_zc), Vector3(bay_hw * 2.0, ground_h, bay_d))
    # upper bay timber walls; top follows the bay roof underside at |x|=3.6
    var bay_eave_y: float = 7.42
    var bay_ridge_y: float = 10.02
    var bay_roof_half: float = 4.08
    var bay_tanp: float = (bay_ridge_y - bay_eave_y) / bay_roof_half
    var bay_pitch: float = atan(bay_tanp)
    var bay_apex: float = bay_ridge_y - 0.20 / cos(bay_pitch) - 0.04
    _box(b, "wood", Vector3(0, wood_base + (bay_eave_y - wood_base) * 0.5, bay_zc), Vector3(bay_hw * 2.0, bay_eave_y - wood_base, bay_d))
    _box(b, "wood_dark", Vector3(0, belt_y + belt_h * 0.5, bay_zc), Vector3(bay_hw * 2.0 + 0.30, belt_h, bay_d + 0.26))
    _box(b, "wood_light", Vector3(0, wood_base + 0.035, bay_zc), Vector3(bay_hw * 2.0 + 0.24, 0.07, bay_d + 0.22))
    for sx in [-1.0, 1.0]:
        _box(b, "wood_dark", Vector3(sx * (bay_hw - 0.06), wood_base + (bay_eave_y - wood_base) * 0.5, bay_front - 0.035), Vector3(0.20, bay_eave_y - wood_base, 0.10))
        _box(b, "wood_dark", Vector3(sx * (bay_hw - 0.06), wood_base + (bay_eave_y - wood_base) * 0.5, bay_back + 0.03), Vector3(0.20, bay_eave_y - wood_base, 0.10))
        _box(b, "wood_dark", Vector3(sx * (bay_hw + 0.025), wood_base + (bay_eave_y - wood_base) * 0.5, bay_front + 0.10), Vector3(0.09, bay_eave_y - wood_base, 0.18))
        _box(b, "wood_dark", Vector3(sx * (bay_hw + 0.025), wood_base + (bay_eave_y - wood_base) * 0.5, bay_zc), Vector3(0.09, bay_eave_y - wood_base, 0.16))
        _box(b, "wood_dark", Vector3(sx * (bay_hw + 0.025), wood_base + (bay_eave_y - wood_base) * 0.5, bay_back - 0.10), Vector3(0.09, bay_eave_y - wood_base, 0.18))
    # bay gable front & back triangles
    _tri(b, "wood", Vector3(-bay_hw, bay_eave_y, bay_front - 0.006), Vector3(bay_hw, bay_eave_y, bay_front - 0.006), Vector3(0.0, bay_apex, bay_front - 0.006), Vector3(0, 0, -1), Vector3(0, 0, -1), Vector3(0, 0, -1), Vector2(-bay_hw, bay_eave_y), Vector2(bay_hw, bay_eave_y), Vector2(0.0, bay_apex))
    _tri(b, "wood", Vector3(-bay_hw, bay_eave_y, bay_back + 0.006), Vector3(bay_hw, bay_eave_y, bay_back + 0.006), Vector3(0.0, bay_apex, bay_back + 0.006), Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1), Vector2(-bay_hw, bay_eave_y), Vector2(bay_hw, bay_eave_y), Vector2(0.0, bay_apex))
    _box(b, "wood_dark", Vector3(0, bay_eave_y - 0.075, bay_front - 0.055), Vector3(bay_hw * 2.0 + 0.2, 0.22, 0.14))
    _box(b, "wood_dark", Vector3(0, bay_eave_y + 0.45, bay_front - 0.055), Vector3(4.2, 0.13, 0.10))
    for sx in [-1.0, 1.0]:
        _beam(b, "wood_dark", Vector3(sx * (bay_hw - 0.20), bay_eave_y + 0.08, bay_front - 0.05), Vector3(sx * 0.72, bay_apex - 0.32, bay_front - 0.05), 0.11, 0.17)
    _box(b, "wood_dark", Vector3(0, bay_apex - 0.23, bay_front - 0.05), Vector3(0.11, 0.82, 0.10))
    # bay roof (ridge along Z)
    var bay_rlen: float = bay_d + 1.45
    var bay_rzc: float = bay_zc - 0.22
    for sx in [-1.0, 1.0]:
        var sinp: float = sin(bay_pitch)
        var cosp: float = cos(bay_pitch)
        var nrm := Vector3(sx * sinp, cosp, 0.0)
        var ds := Vector3(sx * cosp, -sinp, 0.0)
        var mid := Vector3(sx * bay_roof_half * 0.5, bay_eave_y + (bay_ridge_y - bay_eave_y) * 0.5, bay_rzc)
        var rb: Basis = Basis(ds, nrm, Vector3(0.0, 0.0, sx))
        var slope_len: float = sqrt(bay_roof_half * bay_roof_half + pow(bay_ridge_y - bay_eave_y, 2.0)) + 0.06
        _box(b, "roof", mid - nrm * 0.085, Vector3(slope_len, 0.17, bay_rlen), rb)
        var snow_c: Vector3 = mid + nrm * (0.085 + 0.14) + ds * 0.05
        _box(b, "snow", snow_c, Vector3(slope_len + 0.14, 0.28, bay_rlen + 0.24), rb)
        var eave_pt: Vector3 = Vector3(sx * bay_roof_half, bay_eave_y, bay_rzc) + nrm * (0.17 + 0.14) + ds * 0.11
        _cyl(b, "snow", Vector3(eave_pt.x, eave_pt.y, bay_rzc - bay_rlen * 0.5 - 0.07), Vector3(eave_pt.x, eave_pt.y, bay_rzc + bay_rlen * 0.5 + 0.07), 0.16, 0.16, 12, true)
        for k in range(3):
            var ez: float = bay_rzc - bay_rlen * 0.5 + 0.9 + (bay_rlen - 1.8) * float(k) / 2.0 + rng.randf_range(-0.3, 0.3)
            _snow_patch(b, Vector3(eave_pt.x + sx * 0.015, eave_pt.y + 0.03, ez), Vector3(0.18, 0.125, 0.5 + rng.randf() * 0.2), 12, 4)
        for k in range(6):
            var iz: float = bay_rzc - bay_rlen * 0.5 + 0.45 + (bay_rlen - 0.9) * float(k) / 5.0 + rng.randf_range(-0.2, 0.2)
            _icicle(b, Vector3(eave_pt.x - sx * 0.02, eave_pt.y - 0.11, iz), rng.randf_range(0.2, 0.62), rng.randf_range(0.026, 0.042))
        _box(b, "wood_dark", Vector3(sx * (bay_roof_half - 0.015), bay_eave_y - 0.08, bay_rzc), Vector3(0.10, 0.24, bay_rlen + 0.02))
        for ez2 in [bay_rzc - bay_rlen * 0.5 + 0.035, bay_rzc + bay_rlen * 0.5 - 0.035]:
            _beam(b, "wood_dark", Vector3(sx * bay_roof_half, bay_eave_y, ez2) + nrm * 0.09, Vector3(0.0, bay_ridge_y, ez2) + nrm * 0.09, 0.13, 0.29)
    _cyl(b, "snow", Vector3(0, bay_ridge_y + 0.47, bay_rzc - bay_rlen * 0.5 - 0.05), Vector3(0, bay_ridge_y + 0.47, bay_rzc + bay_rlen * 0.5 + 0.05), 0.17, 0.17, 12, true)
    for k in range(3):
        _snow_patch(b, Vector3(rng.randf_range(-0.08, 0.08), bay_ridge_y + 0.54, bay_rzc - 1.8 + 1.8 * float(k)), Vector3(0.24, 0.11, 0.7), 12, 4)

    # ------------------------------------------- bay front: entry + windows + sign
    var bf: float = bay_front - 0.006
    # entry casing & doors
    var door_y0: float = 0.66
    var door_h: float = 2.42
    for sx in [-1.0, 1.0]:
        _box(b, "wood_dark", Vector3(sx * 1.34, door_y0 + door_h * 0.5 + 0.10, bf - 0.08), Vector3(0.20, door_h + 0.30, 0.24))
        # door leaves: timber stiles + warm glass
        var lx: float = sx * 0.62
        _box(b, "wood", Vector3(lx, door_y0 + door_h * 0.5, bf - 0.04), Vector3(1.02, door_h, 0.075))
        _box(b, "window_warm", Vector3(lx, door_y0 + door_h * 0.64, bf - 0.085), Vector3(0.68, door_h * 0.54, 0.022))
        _box(b, "cream", Vector3(lx, door_y0 + door_h * 0.64, bf - 0.10), Vector3(0.045, door_h * 0.54, 0.02))
        _box(b, "cream", Vector3(lx, door_y0 + door_h * 0.64, bf - 0.10), Vector3(0.68, 0.045, 0.02))
        _box(b, "wood_dark", Vector3(lx, door_y0 + door_h * 0.18, bf - 0.086), Vector3(0.86, door_h * 0.26, 0.03))
        _box(b, "brass", Vector3(sx * 0.16, door_y0 + 1.12, bf - 0.10), Vector3(0.045, 0.52, 0.045))
        _box(b, "iron", Vector3(lx, door_y0 + 0.13, bf - 0.086), Vector3(0.94, 0.16, 0.028))
    _box(b, "wood_dark", Vector3(0.0, door_y0 + door_h + 0.14, bf - 0.09), Vector3(3.08, 0.20, 0.28))
    # transom glass above the doors
    _box(b, "wood_dark", Vector3(0.0, door_y0 + door_h + 0.39, bf - 0.04), Vector3(2.72, 0.36, 0.10))
    _box(b, "window_warm", Vector3(0.0, door_y0 + door_h + 0.39, bf - 0.10), Vector3(2.52, 0.25, 0.03))
    for k in range(3):
        _box(b, "cream", Vector3(-0.63 + 0.63 * float(k), door_y0 + door_h + 0.39, bf - 0.12), Vector3(0.045, 0.25, 0.02))
    # sidelights either side of the entrance
    for sx in [-1.0, 1.0]:
        var sxf: Transform3D = _xf_flat(Vector3(sx * 2.45, 2.15, bf))
        _add_window(b, sxf, 1.28, 1.88, {"pane": "window_warm", "frame": "wood_dark", "sash": "cream", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1, "no_top_snow": true, "snow": false, "sill": true})
    # large lintel over the entry
    _box(b, "wood_dark", Vector3(0.0, 3.44, bf - 0.10), Vector3(7.10, 0.26, 0.30))
    _box(b, "wood_light", Vector3(0.0, 3.58, bf - 0.11), Vector3(7.16, 0.045, 0.32))
    _snow_patch(b, Vector3(-2.25, 3.63, bf - 0.22), Vector3(0.9, 0.07, 0.16), 12, 4)
    _snow_patch(b, Vector3(2.3, 3.635, bf - 0.22), Vector3(0.8, 0.07, 0.16), 12, 4)
    # upper bay windows
    for xx in [-2.18, 0.0, 2.18]:
        var uxf: Transform3D = _xf_flat(Vector3(xx, 5.10, bf))
        _add_window(b, uxf, 1.46, 1.48, {"pane": pane_keys[win_i % pane_keys.size()], "frame": "wood_dark", "sash": "cream", "shutters": false, "flower_box": false, "cols": 3 if xx == 0.0 else 2, "bars_h": 1, "no_top_snow": false, "snow": true, "sill": true})
        win_i += 1
    # bay side windows (facing ±X)
    for sx in [-1.0, 1.0]:
        var yaws: float = -90.0 if sx > 0.0 else 90.0
        for zc in [-4.15, -2.15]:
            var sxf2: Transform3D = _xf(Vector3(sx * (bay_hw + 0.07), 5.08, zc), yaws)
            _add_window(b, sxf2, 1.16, 1.24, {"pane": pane_keys[win_i % pane_keys.size()], "frame": "wood_dark", "sash": "cream", "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1, "no_top_snow": true, "snow": true, "sill": true})
            win_i += 1
    # big restaurant sign board on the bay
    var sgn_y: float = 6.73
    var sgn_w: float = 5.92
    var sgn_h: float = 1.04
    _box(b, "wood_dark", Vector3(0, sgn_y, bf - 0.12), Vector3(sgn_w, sgn_h, 0.15))
    _box(b, "wood", Vector3(0, sgn_y, bf - 0.205), Vector3(sgn_w - 0.24, sgn_h - 0.22, 0.018))
    _box(b, "cream", Vector3(0, sgn_y + sgn_h * 0.5 - 0.055, bf - 0.225), Vector3(sgn_w - 0.05, 0.03, 0.016))
    _box(b, "cream", Vector3(0, sgn_y - sgn_h * 0.5 + 0.055, bf - 0.225), Vector3(sgn_w - 0.05, 0.03, 0.016))
    _box(b, akey, Vector3(0, sgn_y - sgn_h * 0.5 + 0.065, bf - 0.235), Vector3(sgn_w - 0.16, 0.045, 0.018))
    for sx in [-1.0, 1.0]:
        _cyl(b, akey, Vector3(sx * (sgn_w * 0.5 - 0.22), sgn_y, bf - 0.23), Vector3(sx * (sgn_w * 0.5 - 0.22), sgn_y, bf - 0.26), 0.055, 0.055, 14, true)
    _snow_patch(b, Vector3(0.2, sgn_y + sgn_h * 0.5 + 0.075, bf - 0.10), Vector3(sgn_w * 0.44, 0.075, 0.13), 14, 5)
    var main_font: String = "cjk_bold" if _has_cjk(name_text) else "latin"
    _label(root, name_text, _xf_flat(Vector3(0.0, sgn_y + 0.150, bf - 0.238)), 0.52 if main_font == "latin" else 0.44, Color(0.985, 0.955, 0.86), {"font": main_font, "px": 112, "outline": 5, "outline_color": Color(0.03, 0.03, 0.03, 0.55)})
    _label(root, sub_text, _xf_flat(Vector3(0.0, sgn_y - 0.235, bf - 0.238)), 0.235, Color(1.0, 0.89, 0.68), {"font": "cjk_bold", "px": 80, "outline": 4, "outline_color": Color(0.04, 0.035, 0.03, 0.55)})
    # round gable window above the sign
    var rg_y: float = 8.30
    _cyl(b, "wood_dark", Vector3(0, rg_y, bf + 0.04), Vector3(0, rg_y, bf - 0.11), 0.48, 0.45, 22, true)
    _cyl(b, "window_warm", Vector3(0, rg_y, bf - 0.10), Vector3(0, rg_y, bf - 0.13), 0.36, 0.36, 22, true)
    _box(b, "cream", Vector3(0, rg_y, bf - 0.145), Vector3(0.05, 0.70, 0.035))
    _box(b, "cream", Vector3(0, rg_y, bf - 0.145), Vector3(0.70, 0.05, 0.035))
    _torus(b, "wood_light", Vector3(0, rg_y, bf - 0.13), Vector3(0, 0, 1), 0.40, 0.035, 22, 6)
    _snow_patch(b, Vector3(0.02, rg_y + 0.50, bf - 0.02), Vector3(0.34, 0.055, 0.085), 12, 4)
    # bay decorative diagonal timbers & snow shoulder
    _snow_patch(b, Vector3(0.1, bay_apex + 0.07, bay_front - 0.06), Vector3(0.72, 0.10, 0.15), 12, 4)

    # ---------------------------------------------------------- signature balcony
    var deck_top: float = 3.86
    var bal_w: float = 7.86
    var bhalf: float = bal_w * 0.5
    var bal_front: float = bay_front - 1.26
    var bal_cz: float = (bay_front + bal_front) * 0.5
    _box(b, "wood_light", Vector3(0, deck_top - 0.075, bal_cz), Vector3(bal_w, 0.15, bay_front - bal_front + 0.04))
    _box(b, "wood_dark", Vector3(0, deck_top - 0.19, bal_front + 0.06), Vector3(bal_w + 0.12, 0.17, 0.13))
    for px in [-bhalf + 0.20, -bhalf * 0.55, 0.0, bhalf * 0.55, bhalf - 0.20]:
        _box(b, "wood_dark", Vector3(px, deck_top - 0.185, bal_cz - 0.02), Vector3(0.11, 0.13, bay_front - bal_front + 0.10))
        _beam(b, "wood_dark", Vector3(px, belt_y - 0.02, bay_front - 0.06), Vector3(px, deck_top - 0.20, bal_front + 0.10), 0.13, 0.17)
    # balcony posts down to the terrace (porch posts) at the outer edge
    for sx in [-1.0, 1.0]:
        var ppx: float = sx * 3.28
        _box(b, "stone_dark", Vector3(ppx, 0.72, bal_front + 0.13), Vector3(0.46, 0.34, 0.46))
        _box(b, "wood_dark", Vector3(ppx, (0.85 + deck_top - 0.22) * 0.5, bal_front + 0.13), Vector3(0.21, deck_top - 0.22 - 0.85, 0.21))
        _box(b, akey, Vector3(ppx, 1.16, bal_front + 0.13), Vector3(0.245, 0.11, 0.245))
        _box(b, "wood_light", Vector3(ppx, 2.16, bal_front + 0.13), Vector3(0.25, 0.10, 0.25))
        _beam(b, "wood_dark", Vector3(ppx, 2.90, bal_front + 0.13), Vector3(ppx - sx * 0.62, deck_top - 0.20, bal_front + 0.13), 0.12, 0.15)
        _drift(b, Vector3(ppx, 0.57, bal_front + 0.13), 0.42, 0.11, 0.36)
        # warm lantern mounted on the porch post, facing the stairs
        var lxf2: Transform3D = _xf_flat(Vector3(ppx, 2.58, bal_front - 0.02))
        _box(b, "iron", lxf2 * Vector3(0, 0.16, -0.04), Vector3(0.10, 0.09, 0.10))
        _box(b, "iron", lxf2 * Vector3(0, 0.11, -0.11), Vector3(0.055, 0.05, 0.24))
        _box(b, "lantern_glass", lxf2 * Vector3(0, -0.06, -0.22), Vector3(0.15, 0.24, 0.15))
        for ex in [-1.0, 1.0]:
            for ez in [-1.0, 1.0]:
                _box(b, "iron", lxf2 * Vector3(ex * 0.082, -0.06, -0.22 + ez * 0.082), Vector3(0.024, 0.28, 0.024))
        _box(b, "iron", lxf2 * Vector3(0, -0.20, -0.22), Vector3(0.21, 0.04, 0.21))
        _snow_patch(b, lxf2 * Vector3(0, 0.19, -0.23), Vector3(0.10, 0.04, 0.10), 10, 4)
    # balcony railing
    var rail_z2: float = bal_front + 0.06
    var rail_top2: float = deck_top + 0.96
    for px in [-bhalf + 0.06, -bhalf * 0.56, 0.0, bhalf * 0.56, bhalf - 0.06]:
        _box(b, "wood_light", Vector3(px, deck_top + 0.48, rail_z2), Vector3(0.105, 0.98, 0.105))
        _snow_patch(b, Vector3(px, rail_top2 + 0.075, rail_z2), Vector3(0.09, 0.05, 0.09), 10, 4)
    _box(b, "wood_light", Vector3(0, rail_top2, rail_z2), Vector3(bal_w + 0.16, 0.10, 0.135))
    _box(b, "wood_dark", Vector3(0, deck_top + 0.42, rail_z2), Vector3(bal_w, 0.05, 0.075))
    _box(b, "wood_dark", Vector3(0, deck_top + 0.16, rail_z2), Vector3(bal_w, 0.055, 0.08))
    var slat_n2: int = int(floor((bal_w - 0.16) / 0.215))
    for k in range(slat_n2 + 1):
        _box(b, "wood_light", Vector3(-bhalf + 0.12 + (bal_w - 0.24) * float(k) / float(maxi(slat_n2, 1)), deck_top + 0.56, rail_z2 + 0.006), Vector3(0.044, 0.79, 0.055))
    for k in range(3):
        _snow_patch(b, Vector3(-bhalf + 0.15 + (bal_w - 0.3) * (float(k) + 0.5) / 3.0, rail_top2 + 0.075, rail_z2), Vector3((bal_w - 0.3) / 6.0 + 0.08, 0.06, 0.092), 12, 4)
    for sx in [-1.0, 1.0]:
        var sr: float = sx * (bhalf + 0.02)
        _box(b, "wood_light", Vector3(sr, rail_top2, (rail_z2 + bay_front) * 0.5), Vector3(0.10, 0.095, bay_front - rail_z2 + 0.08))
        _box(b, "wood_dark", Vector3(sr, deck_top + 0.42, (rail_z2 + bay_front) * 0.5), Vector3(0.06, 0.05, bay_front - rail_z2))
        for k in range(5):
            _box(b, "wood_light", Vector3(sr, deck_top + 0.56, rail_z2 + 0.16 + (bay_front - rail_z2 - 0.26) * float(k) / 4.0), Vector3(0.05, 0.79, 0.044))
        _snow_patch(b, Vector3(sr, rail_top2 + 0.075, (rail_z2 + bay_front) * 0.5), Vector3(0.09, 0.055, (bay_front - rail_z2) * 0.42), 10, 4)
    # snow on the balcony deck edge
    for k in range(5):
        _snow_patch(b, Vector3(-bhalf + 0.7 + (bal_w - 1.4) * float(k) / 4.0 + rng.randf_range(-0.18, 0.18), deck_top + 0.025, bal_front + 0.14), Vector3(0.46 + rng.randf() * 0.22, 0.07, 0.19), 12, 4)
    # small lanterns flanking the entrance door
    for sx in [-1.0, 1.0]:
        _add_lantern(b, _xf_flat(Vector3(sx * 1.72, 2.86, bf - 0.005)), 0.0, 0.0, 0.85)

    # ------------------------------------------------- main front flank windows
    for sx in [-1.0, 1.0]:
        for xabs in [5.15, 7.55]:
            var gxf: Transform3D = _xf_flat(Vector3(sx * xabs, 1.98, -hd - 0.006))
            _add_window(b, gxf, 1.52, 1.56, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": true, "shutter": "shutter", "flower_box": true, "cols": 2, "bars_h": 1})
            win_i += 1
            var uxf2: Transform3D = _xf_flat(Vector3(sx * xabs, 4.98, -uhd - 0.006))
            _add_window(b, uxf2, 1.34, 1.30, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": true, "shutter": "shutter", "flower_box": true, "cols": 2, "bars_h": 1})
            win_i += 1
    # side windows
    for sx in [-1.0, 1.0]:
        var yaws: float = -90.0 if sx > 0.0 else 90.0
        for zc in [-2.3, 1.9]:
            var gxf2: Transform3D = _xf(Vector3(sx * (hw + 0.006), 1.98, zc), yaws)
            _add_window(b, gxf2, 1.36, 1.52, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": true, "shutter": "shutter", "flower_box": false, "cols": 2, "bars_h": 1})
            win_i += 1
            var uxf3: Transform3D = _xf(Vector3(sx * (uhw + 0.006), 4.98, zc), yaws)
            _add_window(b, uxf3, 1.20, 1.26, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": true, "shutter": "shutter", "flower_box": false, "cols": 2, "bars_h": 1})
            win_i += 1
    # back windows (simpler, no shutters)
    for i in range(4):
        var bxc: float = -7.4 + 4.93 * float(i)
        var gxf3: Transform3D = _xf(Vector3(bxc, 1.98, hd + 0.006), 180.0)
        _add_window(b, gxf3, 1.40, 1.48, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1})
        win_i += 1
        var uxf4: Transform3D = _xf(Vector3(bxc, 4.98, uhd + 0.006), 180.0)
        _add_window(b, uxf4, 1.22, 1.24, {"pane": pane_keys[win_i % pane_keys.size()], "shutters": false, "flower_box": false, "cols": 2, "bars_h": 1})
        win_i += 1

    # ------------------------------------------------------------- chimneys
    var chx: float = 5.2
    var chz: float = 1.55
    _box(b, "stone", Vector3(chx, 8.60, chz), Vector3(0.94, 3.9, 0.86))
    _box(b, "stone_dark", Vector3(chx, 10.48, chz), Vector3(1.16, 0.16, 1.04))
    _box(b, "stone_dark", Vector3(chx, 10.74, chz), Vector3(1.28, 0.16, 1.16))
    _box(b, "metal_dark", Vector3(chx, 10.37, chz), Vector3(1.0, 0.08, 0.92))
    for fx in [-0.24, 0.24]:
        _cyl(b, "metal_dark", Vector3(chx + fx, 10.80, chz), Vector3(chx + fx, 11.04, chz), 0.115, 0.10, 12, true)
    _snow_patch(b, Vector3(chx, 10.93, chz + 0.03), Vector3(0.56, 0.17, 0.50), 14, 5)
    _snow_patch(b, Vector3(chx + 0.26, 11.00, chz - 0.14), Vector3(0.25, 0.11, 0.25), 10, 4)
    _snow_patch(b, Vector3(chx, 8.72, chz), Vector3(0.70, 0.16, 0.66), 14, 5)
    _box(b, "stone_dark", Vector3(chx + 0.43, 9.35, chz - 0.3), Vector3(0.20, 0.30, 0.22))
    # second chimney
    _box(b, "stone", Vector3(-6.4, 8.2, 0.8), Vector3(0.66, 3.15, 0.62))
    _box(b, "stone_dark", Vector3(-6.4, 9.83, 0.8), Vector3(0.86, 0.14, 0.82))
    _cyl(b, "metal_dark", Vector3(-6.4, 9.88, 0.8), Vector3(-6.4, 10.10, 0.8), 0.12, 0.10, 12, true)
    _snow_patch(b, Vector3(-6.4, 10.03, 0.83), Vector3(0.40, 0.13, 0.38), 14, 5)
    _snow_patch(b, Vector3(-6.4, 7.8, 0.8), Vector3(0.52, 0.13, 0.5), 14, 5)

    # -------------------------------------------------------------- terrace
    var ter_front: float = -9.56
    var ter_back: float = -hd - 0.05
    var ter_cz: float = (ter_front + ter_back) * 0.5
    var ter_d: float = ter_back - ter_front
    var ter_w: float = 19.4
    var ter_top: float = 0.55
    _box(b, "stone_dark", Vector3(0, 0.20, ter_cz), Vector3(ter_w, 0.40, ter_d))
    _box(b, "wood_light", Vector3(0, 0.49, ter_cz), Vector3(ter_w, 0.12, ter_d))
    _box(b, "wood_dark", Vector3(0, 0.39, ter_front - 0.02), Vector3(ter_w + 0.08, 0.22, 0.12))
    # terrace plank grooves (slim dark strips along Z, every 0.62m)
    for k in range(30):
        _box(b, "wood", Vector3(-9.3 + 0.64 * float(k), ter_top + 0.004, ter_cz), Vector3(0.018, 0.008, ter_d - 0.08))
    # stairs at the centre
    for k in range(3):
        var st_y: float = 0.42 - 0.14 * float(k)
        var st_z: float = ter_front - 0.19 - 0.36 * float(k)
        _box(b, "stone", Vector3(0, st_y * 0.5 + 0.0, st_z), Vector3(5.0, maxf(st_y, 0.14), 0.40))
        _box(b, "concrete", Vector3(0, st_y + 0.015, st_z), Vector3(4.92, 0.03, 0.34))
    _snow_patch(b, Vector3(-2.1, 0.33, ter_front - 0.22), Vector3(0.42, 0.06, 0.24), 10, 4)
    _snow_patch(b, Vector3(2.16, 0.33, ter_front - 0.24), Vector3(0.36, 0.06, 0.22), 10, 4)
    _snow_patch(b, Vector3(-2.28, 0.14, ter_front - 0.95), Vector3(0.42, 0.07, 0.24), 10, 4)
    # cheek walls + lantern bollards flanking the stairs
    for sx in [-1.0, 1.0]:
        _box(b, "stone", Vector3(sx * 2.86, 0.40, ter_front - 0.55), Vector3(0.52, 0.80, 1.30))
        _box(b, "stone_dark", Vector3(sx * 2.86, 0.83, ter_front - 0.55), Vector3(0.62, 0.10, 1.40))
        _snow_patch(b, Vector3(sx * 2.86, 0.92, ter_front - 0.58), Vector3(0.30, 0.08, 0.64), 12, 4)
        _box(b, "wood_dark", Vector3(sx * 2.86, 1.22, ter_front - 1.12), Vector3(0.26, 0.66, 0.26))
        _box(b, akey, Vector3(sx * 2.86, 1.38, ter_front - 1.12), Vector3(0.29, 0.08, 0.29))
        _box(b, "lantern_glass", Vector3(sx * 2.86, 1.68, ter_front - 1.12), Vector3(0.19, 0.24, 0.19))
        for ex in [-1.0, 1.0]:
            for ez in [-1.0, 1.0]:
                _box(b, "iron", Vector3(sx * 2.86 + ex * 0.105, 1.68, ter_front - 1.12 + ez * 0.105), Vector3(0.032, 0.30, 0.032))
        _box(b, "iron", Vector3(sx * 2.86, 1.86, ter_front - 1.12), Vector3(0.28, 0.055, 0.28))
        _box(b, "iron", Vector3(sx * 2.86, 1.53, ter_front - 1.12), Vector3(0.25, 0.05, 0.25))
        _ellipsoid(b, "iron", Vector3(sx * 2.86, 1.92, ter_front - 1.12), Vector3(0.14, 0.08, 0.14), 10, 4)
        _snow_patch(b, Vector3(sx * 2.86, 2.0, ter_front - 1.12), Vector3(0.16, 0.055, 0.16), 10, 4)
    # terrace railing (front with a central gap + both sides)
    var rail_y: float = ter_top + 1.0
    var rposts: Array = []
    for sx in [-1.0, 1.0]:
        var x_from: float = 3.16 if sx > 0.0 else -9.66
        var x_to: float = 9.66 if sx > 0.0 else -3.16
        var n_p: int = int(round((x_to - x_from) / 2.15))
        for k in range(n_p + 1):
            var px: float = lerpf(x_from, x_to, float(k) / float(n_p))
            _box(b, "wood_light", Vector3(px, ter_top + 0.48, ter_front + 0.04), Vector3(0.095, 0.98, 0.095))
            _box(b, "wood_dark", Vector3(px, ter_top + 0.05, ter_front + 0.04), Vector3(0.14, 0.10, 0.14))
            _snow_patch(b, Vector3(px, rail_y + 0.075, ter_front + 0.04), Vector3(0.085, 0.05, 0.085), 10, 4)
        _box(b, "wood_light", Vector3((x_from + x_to) * 0.5, rail_y, ter_front + 0.04), Vector3(x_to - x_from + 0.10, 0.095, 0.125))
        _box(b, "wood_dark", Vector3((x_from + x_to) * 0.5, ter_top + 0.42, ter_front + 0.04), Vector3(x_to - x_from, 0.05, 0.07))
        _box(b, "wood_dark", Vector3((x_from + x_to) * 0.5, ter_top + 0.16, ter_front + 0.04), Vector3(x_to - x_from, 0.055, 0.075))
        var n_s: int = int((x_to - x_from) / 0.235)
        for k in range(n_s + 1):
            _box(b, "wood_light", Vector3(x_from + 0.08 + (x_to - x_from - 0.16) * float(k) / float(maxi(n_s, 1)), ter_top + 0.56, ter_front + 0.05), Vector3(0.042, 0.79, 0.052))
        for k in range(3):
            _snow_patch(b, Vector3(x_from + 0.4 + (x_to - x_from - 0.8) * (float(k) + 0.5) / 3.0, rail_y + 0.075, ter_front + 0.04), Vector3((x_to - x_from - 0.9) / 6.0 + 0.05, 0.058, 0.09), 12, 4)
        # side railings
        var srx: float = sx * (ter_w * 0.5 - 0.02)
        _box(b, "wood_light", Vector3(srx, rail_y, (ter_front + ter_back) * 0.5), Vector3(0.095, 0.095, ter_d + 0.04))
        _box(b, "wood_dark", Vector3(srx, ter_top + 0.42, (ter_front + ter_back) * 0.5), Vector3(0.06, 0.05, ter_d))
        _box(b, "wood_dark", Vector3(srx, ter_top + 0.16, (ter_front + ter_back) * 0.5), Vector3(0.06, 0.055, ter_d))
        for k in range(2):
            _box(b, "wood_light", Vector3(srx, ter_top + 0.48, ter_front + 1.2 + 2.0 * float(k)), Vector3(0.095, 0.98, 0.095))
        for k in range(int(ter_d / 0.235)):
            _box(b, "wood_light", Vector3(srx, ter_top + 0.56, ter_front + 0.14 + 0.235 * float(k)), Vector3(0.052, 0.79, 0.042))
        for k in range(2):
            _snow_patch(b, Vector3(srx, rail_y + 0.075, ter_front + 1.15 + 1.9 * float(k)), Vector3(0.09, 0.058, 0.86), 12, 4)
    # snow along the terrace front edge & corners
    for k in range(5):
        _snow_patch(b, Vector3(-8.4 + 4.1 * float(k), ter_top + 0.02, ter_front + 0.16), Vector3(0.62, 0.07, 0.22), 12, 4)
    _drift(b, Vector3(-9.7, 0.02, ter_front - 0.3), 0.9, 0.20, 0.55)
    _drift(b, Vector3(9.75, 0.02, ter_front - 0.25), 0.9, 0.20, 0.55)
    _drift(b, Vector3(-8.2, 0.02, ter_front - 0.5), 1.2, 0.16, 0.4)
    _drift(b, Vector3(8.3, 0.02, ter_front - 0.45), 1.1, 0.16, 0.4)

    # -------------------------------------------------- picnic tables on terrace
    for tx in [-6.2, 6.2]:
        var tz: float = -7.35
        var tcy: float = ter_top
        # table top + benches
        _box(b, "wood_light", Vector3(tx, tcy + 0.80, tz), Vector3(2.05, 0.085, 0.86))
        _box(b, "wood_dark", Vector3(tx, tcy + 0.74, tz), Vector3(2.15, 0.06, 0.18))
        for sz in [-1.0, 1.0]:
            _box(b, "wood_light", Vector3(tx, tcy + 0.47, tz + sz * 0.72), Vector3(2.05, 0.07, 0.36))
            _box(b, "wood_dark", Vector3(tx, tcy + 0.25, tz + sz * 0.72), Vector3(2.0, 0.08, 0.10))
        for sx in [-1.0, 1.0]:
            # A-frame style legs
            _beam(b, "wood_dark", Vector3(tx + sx * 0.78, tcy + 0.04, tz - 0.86), Vector3(tx + sx * 0.78, tcy + 0.76, tz + 0.30), 0.10, 0.13)
            _beam(b, "wood_dark", Vector3(tx + sx * 0.78, tcy + 0.04, tz + 0.86), Vector3(tx + sx * 0.78, tcy + 0.76, tz - 0.30), 0.10, 0.13)
            _box(b, "wood_dark", Vector3(tx + sx * 0.78, tcy + 0.74, tz), Vector3(0.10, 0.10, 1.02))
            _box(b, akey, Vector3(tx + sx * 0.78, tcy + 0.36, tz), Vector3(0.105, 0.055, 0.14))
        # snow on the top & benches
        _snow_patch(b, Vector3(tx - 0.35, tcy + 0.875, tz + 0.02), Vector3(0.68, 0.065, 0.37), 14, 5)
        _snow_patch(b, Vector3(tx + 0.52, tcy + 0.865, tz - 0.04), Vector3(0.43, 0.055, 0.33), 12, 4)
        for sz in [-1.0, 1.0]:
            _snow_patch(b, Vector3(tx + 0.15 + sz * 0.25, tcy + 0.535, tz + sz * 0.72), Vector3(0.78, 0.055, 0.145), 12, 4)
        # snow drift at the feet
        _drift(b, Vector3(tx, tcy + 0.02, tz + 0.86), 1.15, 0.07, 0.22)

    # ------------------------------------------- exterior wall snow & drifts
    _drift(b, Vector3(-8.0, 0.02, -hd - 0.32), 1.15, 0.2, 0.5)
    _drift(b, Vector3(8.1, 0.02, -hd - 0.3), 1.1, 0.2, 0.5)
    _drift(b, Vector3(-9.34, 0.03, -1.8), 0.42, 0.18, 1.7)
    _drift(b, Vector3(9.34, 0.03, 1.4), 0.42, 0.18, 1.8)
    _drift(b, Vector3(-6.8, 0.03, hd + 0.36), 1.3, 0.22, 0.55)
    _drift(b, Vector3(6.4, 0.03, hd + 0.36), 1.35, 0.22, 0.55)
    _drift(b, Vector3(0.8, 0.03, hd + 0.36), 1.6, 0.2, 0.5)
    _drift(b, Vector3(-0.8, 0.03, -hd - 0.6), 1.2, 0.14, 0.42)

    b.commit(root)
    if lights_on:
        _add_omni(root, Vector3(0.0, 2.55, -7.55), Color(1.0, 0.66, 0.36), 1.5, 8.5)
        _add_omni(root, Vector3(-5.6, 2.5, -5.9), Color(1.0, 0.67, 0.38), 0.85, 6.5)
        _add_omni(root, Vector3(5.6, 2.5, -5.9), Color(1.0, 0.67, 0.38), 0.85, 6.5)
        _add_omni(root, Vector3(0.0, 2.4, -10.3), Color(1.0, 0.64, 0.34), 1.15, 7.0)
    if sc != 1.0:
        root.scale = Vector3.ONE * sc
    root.set_meta("kind", "restaurant")
    root.set_meta("tri_count", b.tris)
    root.set_meta("front", FRONT)
    root.set_meta("name", name_text)
    return root
