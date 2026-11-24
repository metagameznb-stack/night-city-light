# tests/ClockTest.gd — in-game time (static): initial, advance, rollover,
# daytime, monotonic, offscreen-advance consistency (§3.3, §4.1).
# Note: SECONDS_PER_MINUTE = 10, so +1 game-hour = 600 game-seconds.

static func verify() -> Dictionary:
	var passed := 0
	var failed := 0
	var details := []

	var gcld = load("res://scripts/core/GameClock.gd")

	var c = gcld.create(1, 8, 0)
	if gcld.get_day(c) == 1 and gcld.get_hour(c) == 8 and gcld.get_minute(c) == 0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: initial got " + str(gcld.get_day(c)) + " " + str(gcld.get_hour(c)) + ":" + str(gcld.get_minute(c)))

	gcld.advance(c, 600)
	if gcld.get_hour(c) == 9 and gcld.get_minute(c) == 0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: +1h got " + str(gcld.get_hour(c)) + ":" + str(gcld.get_minute(c)))

	var d = gcld.create(1, 23, 0)
	gcld.advance(d, 600)
	if gcld.get_day(d) == 2 and gcld.get_hour(d) == 0 and gcld.get_minute(d) == 0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: day rollover got day " + str(gcld.get_day(d)) + " " + str(gcld.get_hour(d)))

	var noon = gcld.create(1, 12, 0)
	if gcld.is_daytime(noon):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: noon is daytime")
	var night = gcld.create(1, 2, 0)
	if not gcld.is_daytime(night):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: 02:00 is not night")

	var m = gcld.create(1, 0, 0)
	var t0 = gcld.time_of_day(m)
	gcld.advance(m, 600)
	if gcld.time_of_day(m) > t0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: time_of_day not monotonic")

	var one = gcld.create(2, 0, 0)
	gcld.advance(one, 1200)
	var two = gcld.create(2, 0, 0)
	gcld.advance(two, 600)
	gcld.advance(two, 600)
	if gcld.get_day(one) == gcld.get_day(two) and gcld.get_hour(one) == gcld.get_hour(two):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: offscreen advance order-dependent got " + str(gcld.get_hour(one)) + " vs " + str(gcld.get_hour(two)))

	return {"passed": passed, "failed": failed, "details": details}
