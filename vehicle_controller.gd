extends RigidBody3D
class_name ChanderGari

const WHEEL_KEYS: Array[String] = ["-1 0", "-1 1", "1 0", "1 1"]
const WHEEL_PART_PREFIXES: Array[String] = ["Tire sidewall ring ", "Tire ", "Alloy rim ", "Wheel hub "]
const GEAR_RATIOS: Array[float] = [3.55, 2.15, 1.48, 1.12, 0.86]
const FINAL_DRIVE := 3.85
const REVERSE_RATIO := 3.4
const IDLE_RPM := 800.0
const SHIFT_UP_RPM := 4300.0
const SHIFT_DOWN_RPM := 1650.0
const REDLINE := 5100.0
const SUSPENSION_REST := 0.26
const SUSPENSION_TRAVEL := 0.16
const SPRING_RATE := 34000.0
const DAMPER_RATE := 4200.0
const WHEEL_MU := 1.15
const CORNERING := 14000.0

var current_speed: float = 0.0
var gear: int = 0
var engine_rpm: float = IDLE_RPM
var steer_angle: float = 0.0
var wheels_on_ground: int = 0
var first_person_enabled: bool = false
var first_person_camera: Camera3D
var third_person_camera: Camera3D
var initial_transform: Transform3D
var wheel_radius: float = 0.34

var _mounts: Array[Vector3] = []
var _front: Array[bool] = []
var _driven: Array[bool] = []
var _steer_pivots: Array[Node3D] = []
var _spin_pivots: Array[Node3D] = []
var _spin_angle: Array[float] = []
var _compression: Array[float] = []
var _throttle: float = 0.0
var _reverse: float = 0.0
var _brake: float = 0.0
var _steer_input: float = 0.0
var _shift_wait: float = 0.0
var _reset_requested: bool = false
var _steering_wheel: Node3D
var _steering_wheel_rest: Basis
var _ready_for_forces: bool = false

func _ready() -> void:
	mass = 1120.0
	gravity_scale = 1.0
	can_sleep = false
	continuous_cd = true
	linear_damp = 0.04
	angular_damp = 1.6
	contact_monitor = false
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, 0.55, 0.05)
	collision_layer = 2
	collision_mask = 1
	call_deferred("_ensure_physics_initialized")


func _ensure_physics_initialized() -> void:
	if not _ready_for_forces:
		bind_body(null)


func capture_spawn_transform() -> void:
	initial_transform = global_transform


func set_camera_mode(use_first_person: bool) -> void:
	first_person_enabled = use_first_person
	if is_instance_valid(first_person_camera):
		first_person_camera.current = use_first_person
	if is_instance_valid(third_person_camera):
		third_person_camera.current = not use_first_person


func reset_vehicle() -> void:
	_reset_requested = true


func bind_body(model: Node3D) -> void:
	_mounts.clear()
	_front.clear()
	_driven.clear()
	_steer_pivots.clear()
	_spin_pivots.clear()
	_spin_angle.clear()
	_compression.clear()

	var grouped: Dictionary = {}
	if model != null:
		_collect_wheel_parts(model, grouped)

	for key in WHEEL_KEYS:
		if not grouped.has(key):
			continue
		var parts: Array = grouped[key]
		var center := Vector3.ZERO
		var radius := 0.34
		var counted := 0
		for part in parts:
			if part is MeshInstance3D and str(part.name).begins_with("Tire "):
				var mesh_node := part as MeshInstance3D
				if mesh_node.mesh != null:
					var bounds: AABB = mesh_node.global_transform * mesh_node.mesh.get_aabb()
					center += bounds.get_center()
					radius = maxf(bounds.size.x, maxf(bounds.size.y, bounds.size.z)) * 0.5
					counted += 1
		if counted == 0:
			for part in parts:
				if part is Node3D:
					center += (part as Node3D).global_position
					counted += 1
		if counted == 0:
			continue

		center /= float(counted)
		var local_center := to_local(center)
		var steer_pivot := Node3D.new()
		steer_pivot.name = "Steer_%s" % key.replace(" ", "_")
		add_child(steer_pivot)
		steer_pivot.global_transform = Transform3D(global_basis, center)
		var spin_pivot := Node3D.new()
		spin_pivot.name = "Spin"
		steer_pivot.add_child(spin_pivot)
		for part in parts:
			if part is Node3D:
				(part as Node3D).reparent(spin_pivot, true)

		_mounts.append(local_center + Vector3.UP * SUSPENSION_REST)
		_front.append(local_center.z < 0.0)
		_driven.append(local_center.z >= 0.0)
		_steer_pivots.append(steer_pivot)
		_spin_pivots.append(spin_pivot)
		_spin_angle.append(0.0)
		_compression.append(0.0)
		wheel_radius = radius

	_steering_wheel = _find_named(model, "Steering wheel") if model != null else null
	if _steering_wheel != null:
		if _steering_wheel.position.x < -0.05:
			_steering_wheel.position.x = -_steering_wheel.position.x
		_steering_wheel_rest = _steering_wheel.transform.basis

	# main.gd supplies a chassis collider. Build one from the model only when none exists.
	if model != null and get_node_or_null("VehicleCollision") == null and get_node_or_null("Chassis") == null:
		_build_chassis_shape(model)
	if _mounts.is_empty():
		_install_fallback_wheels()

	center_of_mass = Vector3(0.0, wheel_radius + 0.28, 0.0)
	_ready_for_forces = true


func place_driver_camera(camera: Camera3D) -> void:
	if _mounts.is_empty():
		camera.position = Vector3(0.46, 1.55, -0.15)
		return
	var right := -1000.0
	var front := 1000.0
	var back := -1000.0
	var mount_y := 0.0
	for mount in _mounts:
		right = maxf(right, mount.x)
		front = minf(front, mount.z)
		back = maxf(back, mount.z)
		mount_y += mount.y
	mount_y /= float(_mounts.size())
	camera.position = Vector3(right * 0.55, mount_y + 0.72, lerpf(front, back, 0.42))
	camera.rotation = Vector3(0.0, 0.0, 0.0)


func lowest_tire_y() -> float:
	if _mounts.is_empty():
		return -wheel_radius
	var lowest := 1000.0
	for i in range(_mounts.size()):
		var tire_bottom := _mounts[i].y - SUSPENSION_REST - wheel_radius
		lowest = minf(lowest, tire_bottom)
	return lowest


func _physics_process(delta: float) -> void:
	if Input.is_action_just_pressed("camera_toggle"):
		set_camera_mode(not first_person_enabled)
	if Input.is_action_just_pressed("reset_vehicle"):
		reset_vehicle()
	_throttle = Input.get_action_strength("accelerate")
	_reverse = Input.get_action_strength("reverse")
	_brake = Input.get_action_strength("brake")
	_steer_input = Input.get_action_strength("steer_left") - Input.get_action_strength("steer_right")
	var speed_scale := 1.0 / (1.0 + absf(current_speed) * 0.055)
	var target := _steer_input * deg_to_rad(32.0) * speed_scale
	steer_angle = move_toward(steer_angle, target, deg_to_rad(70.0) * delta)
	_shift_wait = maxf(0.0, _shift_wait - delta)
	_update_wheel_visuals(delta)
	if global_position.y < -100.0:
		reset_vehicle()


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if not _ready_for_forces or _mounts.is_empty():
		return
	if _reset_requested:
		_reset_requested = false
		state.transform = initial_transform
		state.linear_velocity = Vector3.ZERO
		state.angular_velocity = Vector3.ZERO
		current_speed = 0.0
		gear = 0
		engine_rpm = IDLE_RPM
		return

	var step := state.step
	var basis := state.transform.basis
	var up := basis.y.normalized()
	var ground_forward := (-basis.z).slide(Vector3.UP)
	var ground_velocity := state.linear_velocity.slide(Vector3.UP)
	current_speed = ground_velocity.dot(ground_forward.normalized()) if ground_forward.length_squared() > 0.0001 else 0.0
	_update_gearbox(step)

	var space := state.get_space_state()
	wheels_on_ground = 0
	var ray_length := SUSPENSION_REST + SUSPENSION_TRAVEL + wheel_radius + 0.35
	var drive_total := _drive_force()
	var driven_count := 0
	for driven in _driven:
		if driven:
			driven_count += 1
	if driven_count == 0:
		driven_count = 1
	var drive_each := drive_total / float(driven_count)

	for i in range(_mounts.size()):
		var mount: Vector3 = _mounts[i]
		var origin: Vector3 = state.transform * mount
		var query := PhysicsRayQueryParameters3D.create(origin, origin - up * ray_length)
		query.collision_mask = 1
		query.exclude = [get_rid()]
		var hit: Dictionary = space.intersect_ray(query)
		if hit.is_empty():
			_compression[i] = 0.0
			continue
		var distance: float = origin.distance_to(hit.position)
		var length := distance - wheel_radius
		var compression := clampf(SUSPENSION_REST - length, 0.0, SUSPENSION_TRAVEL + 0.05)
		if length > SUSPENSION_REST + SUSPENSION_TRAVEL:
			_compression[i] = 0.0
			continue
		var point_velocity: Vector3 = state.get_velocity_at_local_position(mount)
		var suspension_velocity := point_velocity.dot(up)
		var spring_force := SPRING_RATE * compression - DAMPER_RATE * suspension_velocity
		if spring_force > 0.0:
			state.apply_force(up * minf(spring_force, 90000.0), basis * mount)
		_compression[i] = compression
		wheels_on_ground += 1
		var normal_load := maxf(spring_force, 0.0)
		var wheel_steer := steer_angle if _front[i] else 0.0
		var wheel_forward := (-basis.z).rotated(up, wheel_steer).normalized()
		var wheel_right := wheel_forward.cross(up).normalized()
		var lateral_velocity := point_velocity.dot(wheel_right)
		var long_velocity := point_velocity.dot(wheel_forward)
		var max_friction := WHEEL_MU * maxf(normal_load, 400.0)
		var lateral := clampf(-lateral_velocity * CORNERING, -max_friction, max_friction)
		var remaining := sqrt(maxf(0.0, max_friction * max_friction - lateral * lateral))
		var longitudinal := 0.0
		if _driven[i]:
			longitudinal += drive_each
		longitudinal += -long_velocity * 140.0
		if _brake > 0.05:
			longitudinal += -signf(long_velocity if absf(long_velocity) > 0.2 else current_speed) * _brake * 7000.0
		longitudinal = clampf(longitudinal, -remaining, remaining)
		state.apply_force(wheel_forward * longitudinal + wheel_right * lateral, basis * mount)

	var upright := up.dot(Vector3.UP)
	if upright < 0.45:
		var recover: Vector3 = up.cross(Vector3.UP)
		state.apply_torque(recover * 6500.0)
	if wheels_on_ground >= 2 and absf(current_speed) < 0.25 and _throttle < 0.05 and _reverse < 0.05:
		var stopped := state.linear_velocity
		stopped.x *= 0.2
		stopped.z *= 0.2
		state.linear_velocity = stopped
		state.angular_velocity *= 0.4


func _update_gearbox(delta: float) -> void:
	if _reverse > 0.2 and current_speed < 1.2 and _throttle < 0.2:
		gear = -1
	elif _throttle > 0.2 and current_speed > -0.4:
		if gear < 0:
			gear = 0
	var ratio := REVERSE_RATIO
	if gear >= 0:
		ratio = GEAR_RATIOS[gear]
	var wheel_omega := absf(current_speed) / maxf(wheel_radius, 0.2)
	engine_rpm = clampf(wheel_omega * ratio * FINAL_DRIVE * 60.0 / TAU, IDLE_RPM, REDLINE)
	if _shift_wait > 0.0 or gear < 0:
		return
	if gear < GEAR_RATIOS.size() - 1 and engine_rpm > SHIFT_UP_RPM and _throttle > 0.45 and current_speed > 2.0:
		gear += 1
		_shift_wait = 0.55
	elif gear > 0 and engine_rpm < SHIFT_DOWN_RPM and current_speed > 1.0:
		gear -= 1
		_shift_wait = 0.45


func _drive_force() -> float:
	var ratio := REVERSE_RATIO if gear < 0 else GEAR_RATIOS[gear]
	var torque := _engine_torque(engine_rpm)
	if gear < 0:
		if _reverse < 0.05 or _brake > 0.2:
			return 0.0
		return -torque * ratio * FINAL_DRIVE / wheel_radius * _reverse
	if _brake > 0.2:
		return 0.0
	if _throttle < 0.05:
		return -signf(current_speed) * 700.0
	if current_speed > 34.0:
		return 0.0
	return torque * ratio * FINAL_DRIVE / wheel_radius * _throttle


func _engine_torque(rpm: float) -> float:
	var span := clampf((rpm - 700.0) / 4200.0, 0.0, 1.0)
	return lerpf(175.0, 255.0, sin(span * PI))


func _update_wheel_visuals(delta: float) -> void:
	for i in range(_spin_pivots.size()):
		var rolling := current_speed / maxf(wheel_radius, 0.2)
		_spin_angle[i] -= rolling * delta
		var steer := steer_angle if _front[i] else 0.0
		_steer_pivots[i].rotation = Vector3(0.0, steer, 0.0)
		_spin_pivots[i].rotation = Vector3(_spin_angle[i], 0.0, 0.0)
		var drop := SUSPENSION_REST - _compression[i]
		_steer_pivots[i].position = _mounts[i] - Vector3.UP * drop
	if _steering_wheel != null:
		_steering_wheel.transform.basis = _steering_wheel_rest * Basis(Vector3(0.0, 0.0, 1.0), -steer_angle * 3.0)


func _build_chassis_shape(model: Node3D) -> void:
	var bounds := AABB()
	var started := false
	var stack: Array[Node] = [model]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		for child in node.get_children():
			stack.append(child)
		if not (node is MeshInstance3D):
			continue
		if _is_wheel_name(str(node.name)) or str(node.name).begins_with("Rear spare"):
			continue
		var mesh_node := node as MeshInstance3D
		if mesh_node.mesh == null:
			continue
		var world_bounds: AABB = mesh_node.global_transform * mesh_node.mesh.get_aabb()
		var local_bounds := AABB(to_local(world_bounds.position), Vector3.ZERO)
		local_bounds = local_bounds.expand(to_local(world_bounds.position + world_bounds.size))
		if not started:
			bounds = local_bounds
			started = true
		else:
			bounds = bounds.merge(local_bounds)
	var shape := CollisionShape3D.new()
	shape.name = "Chassis"
	var box := BoxShape3D.new()
	if not started:
		box.size = Vector3(1.7, 0.7, 3.2)
		shape.position = Vector3(0.0, 0.9, 0.0)
	else:
		var size := bounds.size
		size.x = clampf(size.x * 0.72, 1.1, 2.0)
		size.y = clampf(size.y * 0.42, 0.45, 1.1)
		size.z = clampf(size.z * 0.62, 2.2, 4.2)
		box.size = size
		shape.position = bounds.get_center()
		shape.position.y = maxf(shape.position.y, wheel_radius + 0.35)
	shape.shape = box
	var material := PhysicsMaterial.new()
	material.friction = 0.35
	material.bounce = 0.0
	add_child(shape)
	physics_material_override = material


func _install_fallback_wheels() -> void:
	wheel_radius = 0.36
	var points: Array[Vector3] = [
		Vector3(0.72, 0.62, -1.25),
		Vector3(-0.72, 0.62, -1.25),
		Vector3(0.72, 0.62, 1.25),
		Vector3(-0.72, 0.62, 1.25)
	]
	for i in range(points.size()):
		var center: Vector3 = points[i] - Vector3.UP * SUSPENSION_REST
		var steer_pivot := Node3D.new()
		add_child(steer_pivot)
		steer_pivot.position = center
		var spin_pivot := Node3D.new()
		steer_pivot.add_child(spin_pivot)
		var mesh := CylinderMesh.new()
		mesh.top_radius = wheel_radius
		mesh.bottom_radius = wheel_radius
		mesh.height = 0.22
		var visual := MeshInstance3D.new()
		visual.mesh = mesh
		visual.rotation_degrees = Vector3(0.0, 0.0, 90.0)
		spin_pivot.add_child(visual)
		_mounts.append(points[i])
		_front.append(i < 2)
		_driven.append(i >= 2)
		_steer_pivots.append(steer_pivot)
		_spin_pivots.append(spin_pivot)
		_spin_angle.append(0.0)
		_compression.append(0.0)


func _collect_wheel_parts(node: Node, grouped: Dictionary) -> void:
	for child in node.get_children():
		_collect_wheel_parts(child, grouped)
	var part_name := str(node.name)
	for prefix in WHEEL_PART_PREFIXES:
		if part_name.begins_with(prefix):
			var key := part_name.substr(prefix.length())
			if not grouped.has(key):
				grouped[key] = []
			(grouped[key] as Array).append(node)
			return


func _find_named(node: Node, target: String) -> Node3D:
	if str(node.name) == target and node is Node3D:
		return node as Node3D
	for child in node.get_children():
		var found := _find_named(child, target)
		if found != null:
			return found
	return null


func _is_wheel_name(part_name: String) -> bool:
	for prefix in WHEEL_PART_PREFIXES:
		if part_name.begins_with(prefix):
			return true
	return part_name == "Steering wheel"


func signf(value: float) -> float:
	if value > 0.0:
		return 1.0
	if value < 0.0:
		return -1.0
	return 0.0
