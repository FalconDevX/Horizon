class_name AutopilotController
extends RefCounted

# A small feedback autopilot: approach the requested radius, match circular
# velocity, then coast. No maneuver queues and no apsis timing state machine.
enum Mode { OFF, APPROACH, MATCH_ORBIT, ORBIT_HOLD, FAILED }

const VELOCITY_TOLERANCE := 1.5
const HOLD_RADIAL_SPEED := 3.0
const HOLD_SPEED_ERROR := 4.0
const MAX_APPROACH_SPEED := 260.0
const ALIGN_FULL_THROTTLE := 0.08
const ALIGN_CUT_THROTTLE := 0.42

var ship: SurveyShip = null
var target_planet: ProcPlanet = null
var frame: OrbitalFrame = null
var orbit_state: OrbitState = null

# Compatibility fields used by existing HUD and trajectory code.
var current_plan: AutopilotPlan = null
var executor: AutopilotExecutor = null

var mode: Mode = Mode.OFF
var active := false
var desired_heading := 0.0
var desired_throttle := 0.0
var telemetry: Dictionary = {}
var _orbit_direction := 1.0


func _init(p_ship: SurveyShip) -> void:
	ship = p_ship
	executor = AutopilotExecutor.new()
	frame = OrbitalFrame.new()


func engage(target: ProcPlanet) -> void:
	if target == null or not is_instance_valid(ship):
		cancel()
		return
	target_planet = target
	frame = OrbitalFrame.new(target, ship.universe)
	var rel_pos := frame.relative_position(ship.global_position)
	var rel_vel := frame.relative_velocity(ship.velocity)
	var angular_momentum := rel_pos.cross(rel_vel)
	if absf(angular_momentum) > 1.0:
		_orbit_direction = signf(angular_momentum)
	else:
		_orbit_direction = signf(target.orbit_speed) if not is_zero_approx(target.orbit_speed) else 1.0
	active = true
	mode = Mode.APPROACH
	current_plan = null
	executor.cancel()
	desired_throttle = 0.0
	_update_telemetry("PODEJSCIE", 0.0)


func cancel() -> void:
	active = false
	mode = Mode.OFF
	target_planet = null
	desired_throttle = 0.0
	current_plan = null
	if executor:
		executor.cancel()
	_update_telemetry("OFF", 0.0)


func tick(_dt: float) -> void:
	if not active or not is_instance_valid(ship) or not is_instance_valid(target_planet):
		cancel()
		return
	if ship.fuel <= 0.0 or ControlModel.main_acceleration(ship) <= 0.0:
		mode = Mode.FAILED
		desired_throttle = 0.0
		_update_telemetry("BRAK PALIWA", 0.0)
		return

	frame.update(ship.universe)
	var rel_pos := frame.relative_position(ship.global_position)
	var rel_vel := frame.relative_velocity(ship.velocity)
	var radius := maxf(rel_pos.length(), frame.body_radius + 1.0)
	var radial := rel_pos / radius
	if radial.is_zero_approx():
		radial = Vector2.RIGHT
	var tangent := radial.orthogonal() * _orbit_direction
	var target_altitude := ship.get_target_orbit_altitude(target_planet)
	var target_radius := frame.body_radius + target_altitude
	var radius_error := radius - target_radius
	var radial_speed := rel_vel.dot(radial)
	var tangential_speed := rel_vel.dot(tangent)
	var circular_speed := OrbitalPhysics.circular_speed(frame.mu, target_radius)

	orbit_state = OrbitalPhysics.calculate_state(rel_pos, rel_vel, frame.mu, frame.body_radius)

	var safe_radius := frame.body_radius + target_planet.lowest_orbit_altitude()
	var desired_rel_velocity := Vector2.ZERO
	if radius < safe_radius and radial_speed < 35.0:
		mode = Mode.MATCH_ORBIT
		desired_rel_velocity = radial * 55.0 + tangent * minf(circular_speed, maxf(tangential_speed, 0.0))
	else:
		var near_orbit := absf(radius_error) < maxf(target_radius * 0.22, 3500.0)
		if near_orbit:
			mode = Mode.MATCH_ORBIT
			var desired_radial := clampf(-radius_error * 0.018, -65.0, 65.0)
			desired_rel_velocity = radial * desired_radial + tangent * circular_speed
		else:
			mode = Mode.APPROACH
			var accel := ControlModel.main_acceleration(ship)
			var approach_speed := minf(MAX_APPROACH_SPEED, sqrt(2.0 * accel * absf(radius_error)) * 0.72)
			var desired_radial := -signf(radius_error) * approach_speed
			var orbit_blend := 1.0 - smoothstep(target_radius * 0.35, target_radius * 2.5, absf(radius_error))
			desired_rel_velocity = radial * desired_radial + tangent * circular_speed * orbit_blend

	var velocity_error := desired_rel_velocity - rel_vel
	var speed_error := velocity_error.length()
	var radius_tolerance := maxf(250.0, target_altitude * 0.05)
	var periapsis_error := absf(orbit_state.periapsis_radius - target_radius)
	var apoapsis_error := absf(orbit_state.apoapsis_radius - target_radius)
	var orbit_is_stable := (
		orbit_state.is_bound
		and periapsis_error <= radius_tolerance
		and apoapsis_error <= radius_tolerance
		and orbit_state.eccentricity <= 0.015
		and absf(radial_speed) <= HOLD_RADIAL_SPEED
		and absf(tangential_speed - circular_speed) <= HOLD_SPEED_ERROR
	)

	if orbit_is_stable:
		mode = Mode.ORBIT_HOLD
		desired_throttle = 0.0
		desired_heading = tangent.angle()
		_update_telemetry("ORBITA GOTOWA", speed_error)
		return

	if speed_error > VELOCITY_TOLERANCE:
		desired_heading = velocity_error.angle()
	var heading_error := absf(angle_difference(ship.rotation, desired_heading))
	var alignment := 1.0 - smoothstep(ALIGN_FULL_THROTTLE, ALIGN_CUT_THROTTLE, heading_error)
	var accel := maxf(ControlModel.main_acceleration(ship), 0.1)
	var requested_throttle := clampf(speed_error / (accel * 2.5), 0.12, 1.0) if speed_error > VELOCITY_TOLERANCE else 0.0
	desired_throttle = requested_throttle * alignment

	var phase := "PODEJSCIE" if mode == Mode.APPROACH else "WEJSCIE NA ORBITE"
	_update_telemetry(phase, speed_error)


func _update_telemetry(phase_text: String, remaining_speed: float) -> void:
	telemetry = {
		"active": active,
		"phase": phase_text,
		"state": phase_text,
		"target": target_planet,
		"reference_body": frame.body if frame else null,
		"remaining_delta_v": remaining_speed,
		"total_remaining_delta_v": remaining_speed,
		"maneuver_label": phase_text,
		"orbit_state": orbit_state,
		"desired_heading": desired_heading,
		"desired_throttle": desired_throttle,
		"failure_reason": "Brak paliwa" if mode == Mode.FAILED else "",
	}
