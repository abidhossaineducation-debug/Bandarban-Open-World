extends Node3D

const VehicleScript = preload("res://scripts/vehicle_controller.gd")
const TERRAIN_SHADER = preload("res://assets/shaders/terrain.gdshader")

const WORLD_HALF_SIZE := 270.0
const TERRAIN_GRID := 168
const ROAD_WIDTH := 8.0
const ROAD_SHOULDER := 7.0
const MAX_GRADE := 0.14
const TREE_TARGET := 620
const GRASS_TARGET := 6200

var terrain_noise := FastNoiseLite.new()
var ridge_noise := FastNoiseLite.new()
var detail_noise := FastNoiseLite.new()
var road_samples: Array[Vector3] = []
var road_length_m: float = 0.0
var road_max_grade: float = 0.0
var vehicle: ChanderGari
var hud_speed_label: Label
var hud_camera_label: Label
var hud_height_label: Label
var world_rng := RandomNumberGenerator.new()

func _ready() -> void:
	_setup_input()
	_setup_noise()
	_setup_environment()
	road_samples = _trace_graded_road()
	_build_terrain()
	_build_road_mesh()
	_build_road_markings()
	_build_guardrails()
    _build_forest()
    _build_rocks_and_shrubs()
    _build_landmarks()
    _place_static_vehicles()
	_build_safety_catch_floor()
	_spawn_vehicle()
	_build_hud()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	print("WORLD road_points=%d road_length_m=%.1f max_grade=%.3f" % [road_samples.size(), road_length_m, road_max_grade])

func _process(_delta: float) -> void:
    if is_instance_valid(vehicle) and is_instance_valid(hud_speed_label):
		hud_speed_label.text = "%03d km/h" % int(round(absf(vehicle.current_speed) * 3.6))
		var gear_name := "R" if vehicle.gear < 0 else str(vehicle.gear + 1)
		hud_camera_label.text = ("CABIN VIEW" if vehicle.first_person_enabled else "CHASE VIEW") + "   GEAR %s   %d rpm" % [gear_name, int(vehicle.engine_rpm)]
		hud_height_label.text = "ELEVATION  %dm    WHEELS %d/4" % [int(round(vehicle.global_position.y)), vehicle.wheels_on_ground]

func _setup_input() -> void:
    _add_key_action("accelerate", KEY_W)
    _add_key_action("reverse", KEY_S)
    _add_key_action("steer_left", KEY_A)
    _add_key_action("steer_right", KEY_D)
    _add_key_action("brake", KEY_SPACE)
    _add_key_action("camera_toggle", KEY_C)
    _add_key_action("reset_vehicle", KEY_R)
    _add_key_action("accelerate", KEY_UP)
    _add_key_action("reverse", KEY_DOWN)
    _add_key_action("steer_left", KEY_LEFT)
    _add_key_action("steer_right", KEY_RIGHT)

func _add_key_action(action_name: String, keycode: int) -> void:
    if not InputMap.has_action(action_name):
        InputMap.add_action(action_name)
    var event := InputEventKey.new()
    event.physical_keycode = keycode
    if not InputMap.action_has_event(action_name, event):
        InputMap.action_add_event(action_name, event)

func _setup_noise() -> void:
    terrain_noise.seed = 43127
    terrain_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
    terrain_noise.frequency = 0.0064
    terrain_noise.fractal_octaves = 5
    terrain_noise.fractal_gain = 0.48
    terrain_noise.fractal_lacunarity = 2.05
    ridge_noise.seed = 9271
    ridge_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
    ridge_noise.frequency = 0.018
    ridge_noise.fractal_octaves = 4
    ridge_noise.fractal_gain = 0.52
    detail_noise.seed = 3179
    detail_noise.noise_type = FastNoiseLite.TYPE_PERLIN
    detail_noise.frequency = 0.065
    detail_noise.fractal_octaves = 2

func _natural_height(x: float, z: float) -> float:
	var broad := terrain_noise.get_noise_2d(x, z) * 24.0
	var ridge := (1.0 - absf(ridge_noise.get_noise_2d(x, z))) * 10.5
	var fine := detail_noise.get_noise_2d(x, z) * 1.7
	var distant := sin(x * 0.008 + z * 0.004) * 3.4 + cos(z * 0.011 - x * 0.003) * 2.0
	return broad + ridge + fine + distant - 4.0

func _height_at(x: float, z: float) -> float:
	if road_samples.is_empty():
		return _natural_height(x, z)
	return _surface_height(x, z)

func _closest_road(x: float, z: float) -> Vector2:
	var best_distance := 100000.0
	var best_height := 0.0
	var point := Vector2(x, z)
	for i in range(road_samples.size() - 1):
		var a := Vector2(road_samples[i].x, road_samples[i].z)
		var b := Vector2(road_samples[i + 1].x, road_samples[i + 1].z)
		var span := b - a
		var length_sq := span.length_squared()
		var t := 0.0 if length_sq < 0.0001 else clampf((point - a).dot(span) / length_sq, 0.0, 1.0)
		var closest := a + span * t
		var distance := point.distance_to(closest)
		if distance < best_distance:
			best_distance = distance
			best_height = lerpf(road_samples[i].y, road_samples[i + 1].y, t)
	return Vector2(best_distance, best_height)

func _surface_height(x: float, z: float) -> float:
	var natural := _natural_height(x, z)
	var road := _closest_road(x, z)
	var asphalt_edge := ROAD_WIDTH * 0.5
	if road.x >= asphalt_edge + ROAD_SHOULDER:
		return natural
	if road.x <= asphalt_edge:
		return road.y
	var blend := (road.x - asphalt_edge) / ROAD_SHOULDER
	var smooth := blend * blend * (3.0 - 2.0 * blend)
	return lerpf(road.y, natural, smooth)

func _setup_environment() -> void:
    var world_environment := WorldEnvironment.new()
    var environment := Environment.new()
    var sky := Sky.new()
    var sky_material := ProceduralSkyMaterial.new()
    sky_material.sky_top_color = Color(0.11, 0.25, 0.39)
    sky_material.sky_horizon_color = Color(0.66, 0.75, 0.76)
    sky_material.sky_curve = 0.22
    sky_material.ground_bottom_color = Color(0.075, 0.095, 0.075)
    sky_material.ground_horizon_color = Color(0.39, 0.48, 0.42)
    sky_material.sun_angle_max = 25.0
    sky.sky_material = sky_material
    environment.background_mode = Environment.BG_SKY
    environment.sky = sky
    environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
    environment.ambient_light_energy = 0.72
    environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
    environment.adjustment_enabled = true
    environment.adjustment_brightness = 1.0
    environment.adjustment_contrast = 1.06
    environment.adjustment_saturation = 1.12
    environment.fog_enabled = true
    environment.fog_light_color = Color(0.60, 0.70, 0.67)
    environment.fog_density = 0.00125
    environment.fog_sky_affect = 0.85
    world_environment.environment = environment
    add_child(world_environment)

    var sun := DirectionalLight3D.new()
    sun.name = "AfternoonSun"
    sun.rotation_degrees = Vector3(-47.0, -34.0, 0.0)
    sun.light_energy = 1.35
    sun.light_color = Color(1.0, 0.91, 0.77)
    sun.shadow_enabled = true
    sun.directional_shadow_max_distance = 145.0
    sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
    sun.light_angular_distance = 0.35
    add_child(sun)

func _build_terrain() -> void:
    var surface := SurfaceTool.new()
    surface.begin(Mesh.PRIMITIVE_TRIANGLES)
    var step := (WORLD_HALF_SIZE * 2.0) / float(TERRAIN_GRID)
    for z in range(TERRAIN_GRID):
        for x in range(TERRAIN_GRID):
            var x0 := -WORLD_HALF_SIZE + float(x) * step
            var z0 := -WORLD_HALF_SIZE + float(z) * step
            var p00 := Vector3(x0, _height_at(x0, z0), z0)
            var p10 := Vector3(x0 + step, _height_at(x0 + step, z0), z0)
            var p01 := Vector3(x0, _height_at(x0, z0 + step), z0 + step)
            var p11 := Vector3(x0 + step, _height_at(x0 + step, z0 + step), z0 + step)
            _add_terrain_vertex(surface, p00)
            _add_terrain_vertex(surface, p01)
            _add_terrain_vertex(surface, p10)
            _add_terrain_vertex(surface, p10)
            _add_terrain_vertex(surface, p01)
            _add_terrain_vertex(surface, p11)
    # Index shared terrain vertices before generating normals so slopes shade smoothly.
    surface.index()
    surface.generate_normals()
    var terrain_mesh := surface.commit()

    var terrain_material := ShaderMaterial.new()
    terrain_material.shader = TERRAIN_SHADER
    terrain_material.set_shader_parameter("grass_albedo", load("res://assets/textures/forest_floor_albedo_2k.png"))
    terrain_material.set_shader_parameter("soil_albedo", load("res://assets/textures/mountain_soil_albedo_2k.png"))
    terrain_material.set_shader_parameter("rock_albedo", load("res://assets/textures/cliff_rock_albedo_2k.png"))
    terrain_material.set_shader_parameter("grass_normal", load("res://assets/textures/forest_floor_normal_2k.png"))
    terrain_material.set_shader_parameter("soil_normal", load("res://assets/textures/mountain_soil_normal_2k.png"))
    terrain_material.set_shader_parameter("rock_normal", load("res://assets/textures/cliff_rock_normal_2k.png"))
    terrain_material.set_shader_parameter("grass_roughness", load("res://assets/textures/forest_floor_roughness_2k.png"))
    terrain_material.set_shader_parameter("soil_roughness", load("res://assets/textures/mountain_soil_roughness_2k.png"))
    terrain_material.set_shader_parameter("rock_roughness", load("res://assets/textures/cliff_rock_roughness_2k.png"))
    terrain_material.set_shader_parameter("texture_scale", 0.060)
    terrain_mesh.surface_set_material(0, terrain_material)

    var terrain_instance := MeshInstance3D.new()
    terrain_instance.name = "ProceduralBandarbanTerrain"
    terrain_instance.mesh = terrain_mesh
    terrain_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
    add_child(terrain_instance)

    var terrain_body := StaticBody3D.new()
    terrain_body.name = "TerrainCollision"
    terrain_body.collision_layer = 1
    terrain_body.collision_mask = 1
    var terrain_collision := CollisionShape3D.new()
    terrain_collision.shape = terrain_mesh.create_trimesh_shape()
    terrain_body.add_child(terrain_collision)
    add_child(terrain_body)

func _add_terrain_vertex(surface: SurfaceTool, point: Vector3) -> void:
    var rock_weight := smoothstep(18.0, 34.0, point.y)
    var soil_weight := 0.20 + smoothstep(8.0, 23.0, point.y) * 0.28
    var grass_weight := maxf(0.0, 1.0 - rock_weight - soil_weight)
    var total := maxf(0.001, rock_weight + soil_weight + grass_weight)
    surface.set_color(Color(rock_weight / total, soil_weight / total, grass_weight / total, 1.0))
    surface.set_uv(Vector2(point.x, point.z))
    surface.add_vertex(point)

func _build_road() -> Array[Vector3]:
    var controls: Array[Vector3] = [
        Vector3(-205, 0, 175), Vector3(-170, 0, 125), Vector3(-145, 0, 65),
        Vector3(-105, 0, 20), Vector3(-55, 0, -12), Vector3(0, 0, -42),
        Vector3(52, 0, -92), Vector3(104, 0, -143), Vector3(157, 0, -183),
        Vector3(205, 0, -150), Vector3(185, 0, -92), Vector3(142, 0, -34),
        Vector3(91, 0, 20), Vector3(45, 0, 78), Vector3(-8, 0, 128),
        Vector3(-72, 0, 172), Vector3(-130, 0, 205), Vector3(-185, 0, 220)
    ]
    var points: Array[Vector3] = []
    for i in range(controls.size() - 1):
        var p0: Vector3 = controls[maxi(i - 1, 0)]
        var p1: Vector3 = controls[i]
        var p2: Vector3 = controls[i + 1]
        var p3: Vector3 = controls[mini(i + 2, controls.size() - 1)]
        for j in range(14):
            var t := float(j) / 14.0
            var t2 := t * t
            var t3 := t2 * t
            var px := 0.5 * ((2.0 * p1.x) + (-p0.x + p2.x) * t + (2.0*p0.x - 5.0*p1.x + 4.0*p2.x - p3.x) * t2 + (-p0.x + 3.0*p1.x - 3.0*p2.x + p3.x) * t3)
            var pz := 0.5 * ((2.0 * p1.z) + (-p0.z + p2.z) * t + (2.0*p0.z - 5.0*p1.z + 4.0*p2.z - p3.z) * t2 + (-p0.z + 3.0*p1.z - 3.0*p2.z + p3.z) * t3)
            points.append(Vector3(px, _height_at(px, pz) + 0.28, pz))
    var last: Vector3 = controls[controls.size() - 1]
    points.append(Vector3(last.x, _height_at(last.x, last.z) + 0.28, last.z))

    var road_surface := SurfaceTool.new()
    road_surface.begin(Mesh.PRIMITIVE_TRIANGLES)
    for i in range(points.size() - 1):
        var a: Vector3 = points[i]
        var b: Vector3 = points[i + 1]
        var forward := (b - a).normalized()
        var side := forward.cross(Vector3.UP).normalized()
        var left_a := a - side * ROAD_WIDTH * 0.5
        var right_a := a + side * ROAD_WIDTH * 0.5
        var left_b := b - side * ROAD_WIDTH * 0.5
        var right_b := b + side * ROAD_WIDTH * 0.5
        var u0 := float(i) * 0.42
        var u1 := float(i + 1) * 0.42
        road_surface.set_uv(Vector2(0.0, u0)); road_surface.add_vertex(left_a)
        road_surface.set_uv(Vector2(1.0, u0)); road_surface.add_vertex(right_a)
        road_surface.set_uv(Vector2(0.0, u1)); road_surface.add_vertex(left_b)
        road_surface.set_uv(Vector2(1.0, u0)); road_surface.add_vertex(right_a)
        road_surface.set_uv(Vector2(1.0, u1)); road_surface.add_vertex(right_b)
        road_surface.set_uv(Vector2(0.0, u1)); road_surface.add_vertex(left_b)
    road_surface.generate_normals()
    var road_mesh := road_surface.commit()
    var road_material := StandardMaterial3D.new()
    road_material.albedo_texture = load("res://assets/textures/asphalt_albedo_2k.png")
    road_material.roughness = 0.92
    road_material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
    road_mesh.surface_set_material(0, road_material)

    var road_instance := MeshInstance3D.new()
    road_instance.name = "WindingMountainAsphalt"
    road_instance.mesh = road_mesh
    road_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
    add_child(road_instance)

    var road_body := StaticBody3D.new()
    road_body.name = "RoadCollision"
    road_body.collision_layer = 1
    road_body.collision_mask = 1
    var road_collision := CollisionShape3D.new()
    road_collision.shape = road_mesh.create_trimesh_shape()
    road_body.add_child(road_collision)
    add_child(road_body)
    return points

func _build_road_markings() -> void:
    var paint := StandardMaterial3D.new()
    paint.albedo_color = Color(0.93, 0.82, 0.49)
    paint.roughness = 0.68
    var dash_mesh := BoxMesh.new()
    dash_mesh.size = Vector3(0.14, 0.035, 3.2)
    for i in range(0, road_samples.size() - 3, 6):
        var a: Vector3 = road_samples[i]
        var b: Vector3 = road_samples[i + 2]
        var dash := MeshInstance3D.new()
        dash.mesh = dash_mesh
        dash.material_override = paint
        dash.position = (a + b) * 0.5 + Vector3.UP * 0.028
        dash.look_at(dash.position + (b - a).normalized(), Vector3.UP)
        add_child(dash)

func _build_guardrails() -> void:
    var steel := StandardMaterial3D.new()
    steel.albedo_color = Color(0.31, 0.36, 0.35)
    steel.metallic = 0.72
    steel.roughness = 0.42
    var post_mesh := BoxMesh.new()
    post_mesh.size = Vector3(0.12, 0.92, 0.12)
    var rail_mesh := BoxMesh.new()
    rail_mesh.size = Vector3(0.12, 0.16, 4.8)
    for i in range(8, road_samples.size() - 8, 8):
        var a: Vector3 = road_samples[i]
        var b: Vector3 = road_samples[i + 3]
        var forward := (b - a).normalized()
        var side := forward.cross(Vector3.UP).normalized()
        for side_sign in [-1.0, 1.0]:
            var p: Vector3 = (a + b) * 0.5 + side * (ROAD_WIDTH * 0.5 + 0.8) * float(side_sign)
            if _height_at(p.x, p.z) < -9.0:
                continue
            var post := MeshInstance3D.new()
            post.mesh = post_mesh
            post.material_override = steel
            post.position = Vector3(p.x, p.y + 0.43, p.z)
            add_child(post)
            var rail := MeshInstance3D.new()
            rail.mesh = rail_mesh
            rail.material_override = steel
            rail.position = Vector3(p.x, p.y + 0.86, p.z)
            rail.look_at(rail.position + forward, Vector3.UP)
            add_child(rail)

func _create_grass_mesh() -> Mesh:
    var st := SurfaceTool.new()
    st.begin(Mesh.PRIMITIVE_TRIANGLES)
    var greens := [Color(0.17,0.30,0.10), Color(0.24,0.36,0.12), Color(0.31,0.39,0.15), Color(0.13,0.25,0.09)]
    for blade in range(7):
        var angle := float(blade) * TAU / 7.0
        var dx := cos(angle) * 0.19
        var dz := sin(angle) * 0.19
        var bend := Vector3(dx * 0.45, 0.55 + float(blade % 3) * 0.13, dz * 0.45)
        var base_a := Vector3(-dx * 0.20, 0.0, -dz * 0.20)
        var base_b := Vector3(dx * 0.20, 0.0, dz * 0.20)
        var tip := Vector3(dx, bend.y, dz)
        var c: Color = greens[blade % greens.size()]
        st.set_color(c); st.add_vertex(base_a)
        st.set_color(c); st.add_vertex(base_b)
        st.set_color(c.lightened(0.12)); st.add_vertex(tip)
        st.set_color(c); st.add_vertex(base_b)
        st.set_color(c); st.add_vertex(base_a)
        st.set_color(c.lightened(0.12)); st.add_vertex(tip)
    st.generate_normals()
    return st.commit()

func _build_forest() -> void:
    world_rng.seed = 789123
    var tree_positions: Array[Vector3] = []
    for attempt in range(3200):
        if tree_positions.size() >= TREE_TARGET:
            break
        var x := world_rng.randf_range(-WORLD_HALF_SIZE + 9.0, WORLD_HALF_SIZE - 9.0)
        var z := world_rng.randf_range(-WORLD_HALF_SIZE + 9.0, WORLD_HALF_SIZE - 9.0)
        if _distance_to_road(x, z) < 12.0:
            continue
        var h := _height_at(x, z)
        if h > 29.0 and world_rng.randf() < 0.7:
            continue
        tree_positions.append(Vector3(x, h, z))

    var trunk_mesh := CylinderMesh.new()
    trunk_mesh.top_radius = 0.12
    trunk_mesh.bottom_radius = 0.28
    trunk_mesh.height = 4.6
    trunk_mesh.radial_segments = 8
    var trunk_mat := StandardMaterial3D.new()
    trunk_mat.albedo_color = Color(0.20, 0.115, 0.065)
    trunk_mat.roughness = 1.0
    trunk_mesh.material = trunk_mat
    _add_multimesh("ForestTreeTrunks", trunk_mesh, tree_positions, Vector3(1.0, 2.3, 1.0), 0.82, 1.28, true)

    # Several subtly different leaf-green clusters make each canopy less spherical and uniform.
    var crown_colors := [Color(0.075, 0.19, 0.075), Color(0.105, 0.235, 0.105), Color(0.145, 0.27, 0.105)]
    for cluster in range(6):
        var crown_mesh := SphereMesh.new()
        crown_mesh.radius = 1.0
        crown_mesh.height = 2.0
        crown_mesh.radial_segments = 16
        crown_mesh.rings = 10
        var crown_mat := StandardMaterial3D.new()
        crown_mat.albedo_color = crown_colors[cluster % crown_colors.size()]
        crown_mat.roughness = 1.0
        crown_mesh.material = crown_mat
        var crown_positions: Array[Vector3] = []
        for p in tree_positions:
            var ring_angle := float(cluster) * TAU / 6.0
            var ring_radius := 0.35 if cluster < 4 else 0.12
            crown_positions.append(p + Vector3(
                cos(ring_angle) * ring_radius + world_rng.randf_range(-0.24, 0.24),
                3.25 + float(cluster % 3) * 0.58 + world_rng.randf_range(-0.18, 0.18),
                sin(ring_angle) * ring_radius + world_rng.randf_range(-0.24, 0.24)
            ))
        var crown_scale := Vector3(1.20, 0.88, 1.20) if cluster < 4 else Vector3(1.05, 0.78, 1.05)
        _add_multimesh("BroadleafCanopy_%d" % cluster, crown_mesh, crown_positions, crown_scale, 0.78, 1.20, true)

    var grass_mesh := _create_grass_mesh()
    var grass_mat := StandardMaterial3D.new()
    grass_mat.vertex_color_use_as_albedo = true
    grass_mat.roughness = 0.96
    grass_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
    grass_mesh.surface_set_material(0, grass_mat)
    var grass_positions: Array[Vector3] = []
    for attempt in range(26000):
        if grass_positions.size() >= GRASS_TARGET:
            break
        var x := world_rng.randf_range(-WORLD_HALF_SIZE + 3.0, WORLD_HALF_SIZE - 3.0)
        var z := world_rng.randf_range(-WORLD_HALF_SIZE + 3.0, WORLD_HALF_SIZE - 3.0)
        if _distance_to_road(x, z) < 7.0:
            continue
        var h := _height_at(x, z)
        if h > 32.0:
            continue
        grass_positions.append(Vector3(x, h + 0.04, z))
    _add_multimesh("GroundGrassTufts", grass_mesh, grass_positions, Vector3(1.0, 1.0, 1.0), 0.55, 1.6, false)

func _add_multimesh(node_name: String, mesh: Mesh, positions: Array[Vector3], base_scale: Vector3, min_random: float, max_random: float, shadows: bool) -> void:
    if positions.is_empty():
        return
    var mm := MultiMesh.new()
    mm.transform_format = MultiMesh.TRANSFORM_3D
    mm.mesh = mesh
    mm.instance_count = positions.size()
    for i in range(positions.size()):
        var p: Vector3 = positions[i]
        var s := world_rng.randf_range(min_random, max_random)
        var yaw := world_rng.randf_range(0.0, TAU)
        var basis := Basis.from_scale(base_scale * s).rotated(Vector3.UP, yaw)
        mm.set_instance_transform(i, Transform3D(basis, p))
    var node := MultiMeshInstance3D.new()
    node.name = node_name
    node.multimesh = mm
    node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
    add_child(node)

func _build_rocks_and_shrubs() -> void:
    world_rng.seed = 24881
    var rock_mesh := SphereMesh.new()
    rock_mesh.radius = 1.0
    rock_mesh.height = 2.0
    rock_mesh.radial_segments = 8
    rock_mesh.rings = 5
    var rock_mat := StandardMaterial3D.new()
    rock_mat.albedo_color = Color(0.28, 0.30, 0.27)
    rock_mat.roughness = 0.96
    rock_mesh.material = rock_mat
    var rocks: Array[Vector3] = []
    for attempt in range(500):
        if rocks.size() >= 150:
            break
        var x := world_rng.randf_range(-WORLD_HALF_SIZE + 5.0, WORLD_HALF_SIZE - 5.0)
        var z := world_rng.randf_range(-WORLD_HALF_SIZE + 5.0, WORLD_HALF_SIZE - 5.0)
        if _distance_to_road(x,z) < 9.0:
            continue
        if _height_at(x,z) < 16.0:
            continue
        rocks.append(Vector3(x, _height_at(x,z) + 0.18, z))
    _add_multimesh("WeatheredMountainBoulders", rock_mesh, rocks, Vector3(1.0, 0.68, 1.2), 0.45, 2.1, true)

    var bush_mesh := SphereMesh.new()
    bush_mesh.radius = 1.0
    bush_mesh.height = 1.7
    bush_mesh.radial_segments = 9
    bush_mesh.rings = 5
    var bush_mat := StandardMaterial3D.new()
    bush_mat.albedo_color = Color(0.12, 0.22, 0.09)
    bush_mat.roughness = 1.0
    bush_mesh.material = bush_mat
    var bushes: Array[Vector3] = []
    for attempt in range(1600):
        if bushes.size() >= 260:
            break
        var x := world_rng.randf_range(-WORLD_HALF_SIZE + 6.0, WORLD_HALF_SIZE - 6.0)
        var z := world_rng.randf_range(-WORLD_HALF_SIZE + 6.0, WORLD_HALF_SIZE - 6.0)
        if _distance_to_road(x,z) < 9.0:
            continue
        bushes.append(Vector3(x, _height_at(x,z) + 0.45, z))
    _add_multimesh("UnderstoryShrubs", bush_mesh, bushes, Vector3(1.2,0.9,1.1), 0.65,1.45,false)

func _build_landmarks() -> void:
    var hut_scene := load("res://assets/props/roadside_shelter.glb") as PackedScene
    if hut_scene:
        var hut_positions := [Vector3(-94.0,0.0,3.0), Vector3(78.0,0.0,-111.0), Vector3(-72.0,0.0,172.0)]
        for i in range(hut_positions.size()):
            var p: Vector3 = hut_positions[i]
            var hut := hut_scene.instantiate() as Node3D
            hut.name = "HillRoadTeaStop_%d" % (i + 1)
            add_child(hut)
            hut.position = Vector3(p.x, _height_at(p.x,p.z), p.z)
            hut.rotation.y = float(i) * 1.15
            hut.scale = Vector3.ONE * (0.72 if i == 1 else 0.85)

    # A timber viewpoint deck with benches at a broad curve.
    var deck_mat := StandardMaterial3D.new()
    deck_mat.albedo_color = Color(0.31,0.22,0.14)
    deck_mat.roughness = 0.93
    var deck := MeshInstance3D.new()
    var deck_mesh := BoxMesh.new()
    deck_mesh.size = Vector3(8.0,0.28,4.0)
    deck.mesh = deck_mesh
    deck.material_override = deck_mat
    deck.position = Vector3(128.0,_height_at(128.0,-24.0)+0.95,-24.0)
    add_child(deck)
    for x in [-3.1,3.1]:
        var rail := MeshInstance3D.new()
        var rail_mesh := BoxMesh.new()
        rail_mesh.size = Vector3(0.15,1.05,0.15)
        rail.mesh = rail_mesh
        rail.material_override = deck_mat
        rail.position = deck.position + Vector3(x,0.65,1.65)
        add_child(rail)


func _place_static_vehicles() -> void:
    _place_showcase_vehicle("res://assets/vehicles/local_bus.glb", "HillRouteLocalBus", Vector3(-102.0,0.0,36.0), Vector3(3.0,3.65,8.7), 0.0)
    _place_showcase_vehicle("res://assets/vehicles/mountain_cargo_truck.glb", "MountainCargoTruck", Vector3(118.0,0.0,-128.0), Vector3(3.05,2.85,7.0), -0.4)
    _place_showcase_vehicle("res://assets/vehicles/motorcycle_road.glb", "RoadsideMotorcycle", Vector3(-212.0,0.0,132.0), Vector3(1.2,2.15,3.6), 0.7)

func _place_showcase_vehicle(resource_path: String, node_name: String, map_position: Vector3, collision_size: Vector3, yaw: float) -> void:
    var packed := load(resource_path) as PackedScene
    if packed == null:
        return
    var body := StaticBody3D.new()
    body.name = node_name
    body.collision_layer = 1
    body.collision_mask = 1
    add_child(body)
    body.position = Vector3(map_position.x, _height_at(map_position.x,map_position.z) + 0.04, map_position.z)
    body.rotation.y = yaw
    var shape := CollisionShape3D.new()
    var box := BoxShape3D.new()
    box.size = collision_size
    shape.shape = box
    shape.position.y = collision_size.y * 0.5
    body.add_child(shape)
    var model := packed.instantiate() as Node3D
    model.name = "Model"
    body.add_child(model)

func _build_safety_catch_floor() -> void:
    # This hidden catch floor prevents a dropped player from falling forever if a collider is edited later.
    var safety_body := StaticBody3D.new()
    safety_body.name = "HiddenRecoveryFloor"
    var shape := CollisionShape3D.new()
    var box := BoxShape3D.new()
    box.size = Vector3(1400.0,1.0,1400.0)
    shape.shape = box
    shape.position.y = -38.0
    safety_body.add_child(shape)
    add_child(safety_body)

func _spawn_vehicle() -> void:
    vehicle = VehicleScript.new() as ArcadeVehicleController
    vehicle.name = "PlayerChanderGari"
    vehicle.collision_layer = 2
    vehicle.collision_mask = 1
    add_child(vehicle)

    var start_index := 8
    var start_point: Vector3 = road_samples[start_index]
    var forward := (road_samples[start_index + 1] - road_samples[start_index]).normalized()
    vehicle.global_position = start_point + Vector3.UP * 1.35
    vehicle.look_at(vehicle.global_position + forward, Vector3.UP)

    var collision := CollisionShape3D.new()
    collision.name = "VehicleCollision"
    var shape := BoxShape3D.new()
    shape.size = Vector3(2.30, 2.65, 4.75)
    collision.shape = shape
    collision.position = Vector3(0.0,1.34,0.0)
    vehicle.add_child(collision)

    var vehicle_scene := load("res://assets/vehicles/chander_gari.glb") as PackedScene
    if vehicle_scene:
        var visual := vehicle_scene.instantiate() as Node3D
        visual.name = "DetailedChanderGariModel"
        vehicle.add_child(visual)

    var third_arm := SpringArm3D.new()
    third_arm.spring_length = 8.4
    third_arm.margin = 0.35
    third_arm.position = Vector3(0.0,2.85,0.85)
    third_arm.collision_mask = 1
    vehicle.add_child(third_arm)
    var third_camera := Camera3D.new()
    third_camera.fov = 70.0
    third_camera.position = Vector3.ZERO
    third_arm.add_child(third_camera)

    var first_camera := Camera3D.new()
    first_camera.name = "DriverCamera"
    first_camera.position = Vector3(-0.42,1.78,-0.73)
    first_camera.fov = 78.0
    vehicle.add_child(first_camera)
    vehicle.first_person_camera = first_camera
    vehicle.third_person_camera = third_camera
    vehicle.set_camera_mode(false)
    vehicle.capture_spawn_transform()

func _snap_vehicle_to_surface() -> void:
    if not is_instance_valid(vehicle):
        return
    await get_tree().physics_frame
    var from := vehicle.global_position + Vector3.UP * 8.0
    var to := vehicle.global_position + Vector3.DOWN * 28.0
    var query := PhysicsRayQueryParameters3D.create(from,to)
    query.collision_mask = 1
    query.exclude = [vehicle.get_rid()]
    var hit := get_world_3d().direct_space_state.intersect_ray(query)
    if not hit.is_empty():
        vehicle.global_position = hit.position + Vector3.UP * 0.025
        vehicle.velocity = Vector3.ZERO
    vehicle.capture_spawn_transform()

func _distance_to_road(x: float, z: float) -> float:
    var best := 100000.0
    for point in road_samples:
        var d := Vector2(x - point.x, z - point.z).length()
        if d < best:
            best = d
    return best

func _build_hud() -> void:
    var layer := CanvasLayer.new()
    layer.layer = 5
    add_child(layer)
    var title := Label.new()
    title.text = "BANDARBAN  /  HILL ROAD EXPEDITION"
    title.position = Vector2(28,22)
    title.add_theme_font_size_override("font_size",17)
    title.add_theme_color_override("font_color",Color(0.96,0.96,0.89))
    title.add_theme_color_override("font_shadow_color",Color(0,0,0,0.85))
    title.add_theme_constant_override("shadow_offset_x",2)
    title.add_theme_constant_override("shadow_offset_y",2)
    layer.add_child(title)
    hud_speed_label = Label.new()
    hud_speed_label.text = "000 km/h"
    hud_speed_label.position = Vector2(28,52)
    hud_speed_label.add_theme_font_size_override("font_size",29)
    hud_speed_label.add_theme_color_override("font_color",Color(1.0,0.87,0.60))
    layer.add_child(hud_speed_label)
    hud_camera_label = Label.new()
    hud_camera_label.text = "CHASE VIEW"
    hud_camera_label.position = Vector2(30,94)
    hud_camera_label.add_theme_font_size_override("font_size",13)
    hud_camera_label.add_theme_color_override("font_color",Color(0.83,0.89,0.83))
    layer.add_child(hud_camera_label)
    hud_height_label = Label.new()
    hud_height_label.text = "ELEVATION"
    hud_height_label.position = Vector2(30,115)
    hud_height_label.add_theme_font_size_override("font_size",12)
    hud_height_label.add_theme_color_override("font_color",Color(0.76,0.83,0.77))
    layer.add_child(hud_height_label)
    var controls := Label.new()
    controls.text = "WASD / ARROWS  DRIVE     SPACE  BRAKE     C  CAMERA     R  RESET"
    controls.anchor_left = 0.0
    controls.anchor_top = 1.0
    controls.anchor_bottom = 1.0
    controls.position = Vector2(28,-43)
    controls.add_theme_font_size_override("font_size",13)
    controls.add_theme_color_override("font_color",Color(0.93,0.94,0.88))
    layer.add_child(controls)
