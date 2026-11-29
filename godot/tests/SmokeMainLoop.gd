extends MainLoop
# Headless test orchestrator. Runs DetTest / ClockTest / PersistTest (each a
# static verify() called on the loaded script resource), writes a RESULT block
# to /tmp/ncl_test_result.txt, and prints it. Driven with:
#   godot --headless --path <proj> --script res://tests/SmokeMainLoop.gd --quit-after 1
# (--quit-after 1 forces a clean exit; MainLoop._process's own `return false`
# does not terminate this build's headless teardown.)

var _done := false

func _flush(text: String) -> void:
	var f = FileAccess.open("/tmp/ncl_test_result.txt", FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()

func _process(_delta: float) -> bool:
	if _done:
		return false
	_done = true

	var suite := ["DetTest", "ClockTest", "PersistTest", "TopologyTest", "BuildingsTest", "UtilitiesTest", "NPCsTest", "NavTest", "AwarenessTest", "CombatTest", "M9Test", "HacksTest", "CrimeTest", "FactionStrategyTest", "EconomyTest",	"VehiclesTest", "PropertyTest",	"QuestsTest", "NarrativeTest", "OrgGoalsTest",	"RendererTest", "VisibilityTest", "UIStateTest",	"IntegrationTest", "PlayerTest", "GameLoopTest", "BalanceTest", "SeedTest", "VarietyTest"]
	var total_pass := 0
	var total_fail := 0
	var block := ""

	for name in suite:
		var t = load("res://tests/%s.gd" % name)
		var r = t.verify()
		total_pass += r["passed"]
		total_fail += r["failed"]
		block += "\n=== %s ===\n" % name
		for d in r["details"]:
			block += "  " + d + "\n"

	var final := "\n=============================\nRESULT: %d passed, %d failed\n" % [total_pass, total_fail]
	var report := block + final
	_flush(report)
	print(report)
	return false
