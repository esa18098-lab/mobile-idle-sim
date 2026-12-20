extends SceneTree
## Renders the campaign screens to PNGs (needs a display; use xvfb-run).
##   xvfb-run -a -s "-screen 0 720x1280x24" godot --path . --rendering-driver opengl3 --script res://tools/campaign_shots.gd -- /tmp/cshots

const War := preload("res://scripts/sim/war.gd")

var _main: Node
var Game: Node
var _frame := 0
var _dir := "/tmp/cshots"
var _steps: Array = []


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		_dir = args[0]
	DirAccess.make_dir_recursive_absolute(_dir)
	_main = load("res://scenes/main.tscn").instantiate()
	root.add_child(_main)
	_steps = [
		["start", func(): pass],
		["selected", func(): _main.view.map_view.select(1)],
		["send", func():
			var target: int = Game.sim.neighbours(1).filter(func(n): return not Game.sim.owns(n))[0]
			_main.open_send_sheet(1, target)],
		["marching", func():
			_main._sheet_box.get_node("go").pressed.emit()
			Game.advance_seconds(40)],
		["battle_sheet", func():
			Game.advance_seconds(60)
			_main._process(1.0)],
		["battle_later", func():
			Game.advance_seconds(40)],
		["charge", func():
			_main._sheet_box.find_child("order_charge", true, false).pressed.emit()
			_main._sheet_box.find_child("reserves", true, false).pressed.emit()],
		["after", func():
			Game.advance_seconds(240)
			_main._process(1.0)],
		["map_after", func():
			_main.close_sheet()
			Game.advance_seconds(200)],
		["counter", func():
			# leave the new region thin: Kharn comes for it
			var mine: int = 0
			for r in Game.sim.regions:
				if r.owner == "You" and r.index != 1:
					mine = r.index
			if mine > 0:
				Game.cmd_send(mine, 1, maxi(1, floori(War.stack(Game.sim, mine)) - 1))
			Game.sim.ai["Kharn Clans"].next_attack_at = 0.0
			for i in 20:
				Game.advance_seconds(15)
				if Game.sim.marches.any(func(m): return m.owner != "You"):
					break],
	]


func _process(_d: float) -> bool:
	if Game == null:
		Game = root.get_node_or_null("Game")
		Game.persist = false
		Game.new_game(1)
		_main.show_planet()
	_frame += 1
	var i := _frame / 6
	if _frame % 6 == 1 and i < _steps.size():
		_steps[i][1].call()
	elif _frame % 6 == 5 and i < _steps.size():
		var path := "%s/%02d_%s.png" % [_dir, i, _steps[i][0]]
		root.get_texture().get_image().save_png(path)
	elif i >= _steps.size():
		print("shots in ", _dir)
		quit()
	return false
