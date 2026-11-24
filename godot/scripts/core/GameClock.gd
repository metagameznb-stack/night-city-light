# core/GameClock.gd — deterministic in-game time (static, functional state).
# State is a Dictionary {"secs": int} = total game-seconds since day 1 00:00.
# Advancing time is pure addition, so offscreen / out-of-range advance is trivially
# consistent (§3.3, §4.1). All constants are tunables (balance, P1).
const SECONDS_PER_MINUTE := 10
const MINUTES_PER_HOUR := 60
const HOURS_PER_DAY := 24

static func create(day: int = 1, hour: int = 8, minute: int = 0) -> Dictionary:
	var mins := ((day - 1) * HOURS_PER_DAY + hour) * MINUTES_PER_HOUR + minute
	return {"secs": mins * SECONDS_PER_MINUTE}

static func advance(state: Dictionary, n: int) -> Dictionary:
	state["secs"] += n
	return state

static func _total_minutes(state: Dictionary) -> int:
	return state["secs"] / SECONDS_PER_MINUTE

static func get_day(state: Dictionary) -> int:
	return _total_minutes(state) / (HOURS_PER_DAY * MINUTES_PER_HOUR) + 1

static func get_hour(state: Dictionary) -> int:
	return (_total_minutes(state) / MINUTES_PER_HOUR) % HOURS_PER_DAY

static func get_minute(state: Dictionary) -> int:
	return (_total_minutes(state) % MINUTES_PER_HOUR)

# [0,1) fraction through the day.
static func time_of_day(state: Dictionary) -> float:
	var total := get_hour(state) * MINUTES_PER_HOUR + get_minute(state)
	return float(total) / float(HOURS_PER_DAY * MINUTES_PER_HOUR)

# Simple daytime band (07:00–19:00).
static func is_daytime(state: Dictionary) -> bool:
	var h := get_hour(state)
	return h >= 7 and h < 19
