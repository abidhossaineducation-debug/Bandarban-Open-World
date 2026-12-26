extends SceneTree

func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/main.tscn")
	var world := packed.instantiate()
	get_root().add_child(world)
	call_deferred("_audit", world)


func _audit(world: Node) -> void:
	var terrain_body := world.get_node_or_null("TerrainCollision") as StaticBody3D
	var road_body := world.get_node_or_null("RoadCollision") as StaticBody3D
	_report_shape("terrain", terrain_body)
	_report_shape("road", road_body)
	var vehicle := world.get_node_or_null("PlayerChanderGari")
	if vehicle:
		print("SPAWN pos=", vehicle.global_position, " basis_y=", vehicle.global_transform.basis.y)
		var model := vehicle.get_node_or_null("DetailedChanderGariModel")
		if model:
			_dump_nodes(model, 0, 2)
	var asphalt := load("res://assets/textures/asphalt_albedo_2k.png")
	print("ASPHALT load type=", asphalt, " null=", asphalt == null)
	var model: Node = vehicle.get_node_or_null("DetailedChanderGariModel") if vehicle != null else null
	if model:
		var world_node := model.get_node_or_null("world")
		if world_node:
			var shown := 0
			for child in world_node.get_children():
				if shown < 25:
					print("PART ", child.name)
				shown += 1
			print("PART_COUNT ", shown)
	_measure_road(world)
	await _drive(world)
	quit(0)


func _measure_road(world: Node) -> void:
	var space: PhysicsDirectSpaceState3D = world.get_world_3d().direct_space_state
	var road := world.get_node_or_null("WindingMountainAsphalt") as MeshInstance3D
	if road == null or road.mesh == null:
		print("ROAD_MESH missing")
		return
	var arrays: Array = road.mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var above := 0
	var below := 0
	var worst := 0.0
	var samples := 0
	var step := maxi(1, verts.size() / 80)
	for i in range(0, verts.size(), step):
		var p: Vector3 = verts[i]
		var query := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 30.0, p + Vector3.DOWN * 30.0)
		query.collision_mask = 1
		var hit: Dictionary = space.intersect_ray(query)
		if hit.is_empty():
			continue
		var gap: float = p.y - hit.position.y
		samples += 1
		if gap > 0.05:
			above += 1
		elif gap < -0.05:
			below += 1
		worst = minf(worst, gap)
	print("ROAD_VS_HIT samples=", samples, " road_above=", above, " road_below=", below, " worst_gap=", worst)


func _drive(world: Node) -> void:
	var vehicle := world.get_node_or_null("PlayerChanderGari")
	if vehicle == null:
		print("NO_VEHICLE")
		return
	var start: Vector3 = vehicle.global_position
	Input.action_press("accelerate")
	for _i in 600:
		await physics_frame
	var end: Vector3 = vehicle.global_position
	print("DRIVE start=", start, " end=", end, " moved=", start.distance_to(end), " y=", end.y)
	print("DRIVE speed_var=", vehicle.current_speed, " linear_velocity=", vehicle.linear_velocity)


func _report_shape(label: String, body: StaticBody3D) -> void:
	if body == null:
		print(label, " MISSING")
		return
	var shape_node := body.get_child(0) as CollisionShape3D
	var shape := shape_node.shape
	if shape is ConcavePolygonShape3D:
		var faces: PackedVector3Array = (shape as ConcavePolygonShape3D).data
		var down := 0
		var up := 0
		var flat := 0
		var i := 0
		while i + 2 < faces.size():
			var n := (faces[i + 1] - faces[i]).cross(faces[i + 2] - faces[i])
			if n.y < -0.0001:
				down += 1
			elif n.y > 0.0001:
				up += 1
			else:
				flat += 1
			i += 3
		print(label, " triangles=", faces.size() / 3, " up=", up, " down=", down, " flat=", flat, " backface=", (shape as ConcavePolygonShape3D).backface_collision)
	else:
		print(label, " shape=", shape)


func _dump_nodes(node: Node, depth: int, limit: int) -> void:
	if depth > limit:
		return
	print("NODE ", "  ".repeat(depth), node.name, " ", node.get_class())
	if node.get_child_count() > 40 and depth > 0:
		print("NODE children=", node.get_child_count())
		return
	for child in node.get_children():
		_dump_nodes(child, depth + 1, limit)
