class_name TrajectorySimulator
extends RefCounted


# Simulates the trajectory of a ship starting from initial_pos and initial_vel,
# executing planned maneuvers from AutopilotPlan in the specified universe.
static func simulate_plan(
	initial_pos: Vector2,
	initial_vel: Vector2,
	target: ProcPlanet,
	plan: AutopilotPlan,
	universe: Universe,
	max_points: int = 240,
	hull_r: float = 5.0
) -> Dictionary:
	var result := {
		"points": PackedVector2Array(),
		"status": "horizon",
		"orbit_center": target.global_position if is_instance_valid(target) else Vector2.ZERO
	}
	if not is_instance_valid(target) or not is_instance_valid(universe):
		return result

	var pts := PackedVector2Array()
	var sim_p := initial_pos
	var sim_v := initial_vel
	pts.append(sim_p)

	# Copy upcoming maneuvers
	var maneuvers: Array[Maneuver] = []
	if plan != null and not plan.is_empty():
		for i in range(plan.current_index, plan.maneuvers.size()):
			var m_copy := Maneuver.new()
			var src: Maneuver = plan.maneuvers[i]
			m_copy.reference_body = src.reference_body if is_instance_valid(src.reference_body) else target
			m_copy.trigger_type = src.trigger_type
			m_copy.direction = src.direction
			m_copy.delta_v = src.delta_v
			m_copy.remaining_delta_v = src.remaining_delta_v
			m_copy.label = src.label
			maneuvers.append(m_copy)

	var sim_t := 0.0
	var last_save_p := sim_p
	var last_save_dir := sim_v.normalized() if sim_v.length_squared() > 0.001 else Vector2.RIGHT

	var status_str := "horizon"
	var prev_rel_dot := 0.0
	var has_prev_dot := false

	for i in 1200:
		var nearest := universe.nearest_at_time(sim_p, sim_t)
		var nearest_pose := nearest.predicted_state(sim_t) if nearest else {}
		var nearest_pos: Vector2 = nearest_pose.get("position", Vector2.ZERO)
		var nearest_vel: Vector2 = nearest_pose.get("velocity", Vector2.ZERO)
		var rel_near := sim_p - nearest_pos
		var rel_near_v := sim_v - nearest_vel
		var local_r := maxf(rel_near.length(), 1.0)
		var local_speed := maxf(rel_near_v.length(), 1.0)
		var dt := clampf(local_r / local_speed * 0.04, 0.5, 40.0)

		if nearest == null or local_r > universe.soi_radius(nearest) * 0.85:
			dt = clampf(sim_p.length() / maxf(sim_v.length(), 1.0) * 0.02, 10.0, 120.0)

		# Check maneuver execution
		var cur_body: ProcPlanet = nearest if nearest else target
		var cur_pose := cur_body.predicted_state(sim_t)
		var cur_pos: Vector2 = cur_pose["position"]
		var cur_vel: Vector2 = cur_pose["velocity"]
		var rel_p := sim_p - cur_pos
		var rel_v := sim_v - cur_vel
		var cur_dot := rel_p.dot(rel_v)

		if not maneuvers.is_empty():
			var m := maneuvers[0]
			var should_fire := false

			if m.trigger_type == Maneuver.TriggerType.IMMEDIATE:
				should_fire = true
			elif m.trigger_type == Maneuver.TriggerType.PERIAPSIS and has_prev_dot:
				# Crossing periapsis: radial velocity was <= 0 and becomes >= 0
				if prev_rel_dot <= 0.0 and cur_dot >= 0.0:
					should_fire = true
			elif m.trigger_type == Maneuver.TriggerType.APOAPSIS and has_prev_dot:
				# Crossing apoapsis: radial velocity was >= 0 and becomes <= 0
				if prev_rel_dot >= 0.0 and cur_dot <= 0.0:
					should_fire = true

			if should_fire:
				var frame := OrbitalFrame.new(cur_body, universe)
				frame.center_position = cur_pos
				frame.center_velocity = cur_vel
				var burn_dir := Vector2.ZERO
				match m.direction:
					Maneuver.Direction.RETROGRADE:
						burn_dir = frame.retrograde(rel_p, rel_v)
					Maneuver.Direction.RADIAL_OUT:
						burn_dir = frame.radial_out(rel_p)
					Maneuver.Direction.RADIAL_IN:
						burn_dir = frame.radial_in(rel_p)
					_:
						burn_dir = frame.prograde(rel_p, rel_v)

				sim_v += burn_dir * m.remaining_delta_v
				maneuvers.pop_front()
				has_prev_dot = false
			else:
				prev_rel_dot = cur_dot
				has_prev_dot = true
		else:
			prev_rel_dot = cur_dot
			has_prev_dot = true

		# Integrate motion
		var prev_p := sim_p
		var accel := universe.gravity_at_time(sim_p, sim_t)
		var next_v := sim_v + accel * dt
		var next_p := sim_p + (sim_v + next_v) * (0.5 * dt)
		var next_t := sim_t + dt

		var hit := universe.collision_along_time(prev_p, next_p, sim_t, next_t, hull_r)
		if bool(hit.get("hit", false)):
			status_str = "collision"
			pts.append(next_p)
			break

		sim_p = next_p
		sim_v = next_v
		sim_t = next_t

		# Record trajectory sample points
		var cur_dir := sim_v.normalized()
		var save_dist := maxf(120.0, local_r * 0.012)
		if cur_dir.dot(last_save_dir) < 0.997 or sim_p.distance_squared_to(last_save_p) > save_dist * save_dist:
			pts.append(sim_p)
			last_save_p = sim_p
			last_save_dir = cur_dir
			if pts.size() >= max_points:
				break

		# Check if target orbit is established
		if maneuvers.is_empty():
			var target_pose_final := target.predicted_state(sim_t)
			var target_pos_final: Vector2 = target_pose_final["position"]
			var target_vel_final: Vector2 = target_pose_final["velocity"]
			var rel_tgt := sim_p - target_pos_final
			var rel_tgt_v := sim_v - target_vel_final
			var el := OrbitalPhysics.elements(rel_tgt, rel_tgt_v, target.mu)
			var target_rad := target.radius + (target.lowest_orbit_altitude() * 1.35)
			if bool(el.get("bound", false)) and float(el.get("e", 1.0)) < 0.05:
				if absf(float(el.get("pe", 0.0)) - target_rad) < target_rad * 0.1:
					status_str = "ok"

	pts.append(sim_p)
	result["points"] = pts
	result["status"] = status_str
	return result
