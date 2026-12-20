extends Control
## A battle you can watch: two lines of little soldiers facing each other,
## falling as the fight goes on, with each side's strength under them.
## Reads the sim every frame; the battle's maths is in war.gd.

const Look := preload("res://scripts/ui/look.gd")
const War := preload("res://scripts/sim/war.gd")

const MAX_FIGURES := 20
const ROWS := 4

var region_idx := 0
var _t := 0.0
var _shown := Vector2(-1, -1)   ## figures drawn last frame (attacker, defender)
var _falls: Array = []          ## {pos, t}


func _ready() -> void:
	custom_minimum_size = Vector2(0, 132)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _process(delta: float) -> void:
	_t += delta
	for f in _falls.duplicate():
		f.t += delta
		if f.t > 0.6:
			_falls.erase(f)
	queue_redraw()


func _draw() -> void:
	var sim = Game.sim
	var f: Dictionary = War.fight_at(sim, region_idx)
	draw_rect(Rect2(Vector2.ZERO, size), Color("#1d2a1c"))
	for i in 40:   # a scrubby field
		var x := fmod(i * 37.0, size.x)
		var y := fmod(i * 53.0, size.y - 24.0) + 4.0
		draw_rect(Rect2(Vector2(x, y).floor(), Vector2(1, 1)), Color("#2c3d29"))
	if f.is_empty():
		return
	var st: Dictionary = War.fight_state(sim, f)
	var unit := maxf(1.0, ceilf(maxf(f.pa0, f.pd0 / f.mult) / MAX_FIGURES))
	var na := ceili(st.att / unit - 1e-6)
	var nd := ceili(st.def / unit - 1e-6)
	var att_col: Color = Look.OWNER_COLORS.get(f.att, Look.DIM)
	var def_col: Color = Look.OWNER_COLORS.get(f.def, Look.DIM)
	var mid := size.x * 0.5
	var surge := 0.0
	match f.order_att:
		"charge": surge = 10.0
		"hold": surge = -10.0
	# Attackers on the left facing right, defenders on the right facing left.
	var front_a := mid - 16.0 + surge
	var front_d := mid + 16.0 + (-10.0 if f.order_def == "charge" else 10.0 if f.order_def == "hold" else 0.0)
	var pos_a := _formation(na, front_a, -1.0)
	var pos_d := _formation(nd, front_d, 1.0)
	if _shown.x >= 0.0:
		for i in range(na, int(_shown.x)):
			_falls.append({"pos": _formation(int(_shown.x), front_a, -1.0)[i], "t": 0.0})
		for i in range(nd, int(_shown.y)):
			_falls.append({"pos": _formation(int(_shown.y), front_d, 1.0)[i], "t": 0.0})
	_shown = Vector2(na, nd)
	var step := int(_t * 5.0)
	for i in pos_a.size():
		_figure(pos_a[i] + Vector2(1.0 if (step + i) % 2 == 0 else 0.0, 0), att_col, 1, step + i)
	for i in pos_d.size():
		_figure(pos_d[i] - Vector2(1.0 if (step + i) % 2 == 0 else 0.0, 0), def_col, -1, step + i)
	for fl in _falls:
		var a: float = 1.0 - fl.t / 0.6
		draw_rect(Rect2(fl.pos.floor() + Vector2(-3, -8), Vector2(6, 6)), Color(0.9, 0.2, 0.15, a))
	# The clash in the middle.
	for i in 6:
		var ang := _t * 7.0 + i * 1.05
		var r := 3.0 + fmod(_t * 25.0 + i * 3.0, 9.0)
		draw_rect(Rect2((Vector2(mid, 58) + Vector2(cos(ang), sin(ang) * 3.0) * r).floor(), Vector2(2, 2)),
			Color("#ffe08a") if i % 2 == 0 else Color.WHITE)
	# Strength bars.
	var font := get_theme_default_font()
	var bw := mid - 12.0
	var y := size.y - 18.0
	_bar(Rect2(6, y, bw, 5), st.att_morale, att_col, false)
	_bar(Rect2(mid + 6, y, bw, 5), st.def_morale, def_col, true)
	var la := "%s  %s" % [f.att.split(" ")[0].to_upper(), Look.num(st.att)]
	var ld := "%s  %s" % [Look.num(st.def), f.def.split(" ")[0].to_upper()]
	draw_string(font, Vector2(6, y + 13), la, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, att_col.lightened(0.4))
	var wd := font.get_string_size(ld, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE).x
	draw_string(font, Vector2(size.x - 6 - wd, y + 13), ld, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, def_col.lightened(0.4))
	var secs := int(maxf(0.0, f.ends_at - sim.hours) * 3600.0)
	var clock := "%d:%02d" % [secs / 60, secs % 60]
	var cw := font.get_string_size(clock, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE).x
	draw_string(font, Vector2(mid - cw * 0.5, 10), clock, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, Look.TEXT)


## Where `n` figures stand: columns of ROWS, the front column at `front`,
## stacking back in the direction `back` (-1 left, +1 right).
func _formation(n: int, front: float, back: float) -> Array:
	var out: Array = []
	for i in n:
		var col := i / ROWS
		var row := i % ROWS
		out.append(Vector2(front + back * col * 13.0 + (6.0 if row % 2 == 1 else 0.0) * back, 34.0 + row * 20.0))
	return out


func _figure(at: Vector2, col: Color, facing: int, frame: int) -> void:
	var k := 2.0
	var p := at.floor() + Vector2(-1, -6) * k
	var px := func(x: float, y: float, w: float, h: float, c: Color):
		draw_rect(Rect2(p + Vector2(x, y) * k, Vector2(w, h) * k), c)
	px.call(-1, -1, 5, 8, Color(0, 0, 0, 0.5))
	px.call(0, 0, 3, 1, col.lightened(0.25))
	px.call(1, 1, 1, 1, Color("#e8c9a0"))
	px.call(0, 2, 3, 2, col)
	var spear_x := 3.0 if facing > 0 else -1.0
	var thrust := 1.0 if frame % 3 == 0 else 0.0
	px.call(spear_x + thrust * facing, 1, 1, 3, Color("#c8c8c8"))
	if frame % 2 == 0:
		px.call(0, 4, 1, 2, Color("#2a2a2a"))
		px.call(2, 4, 1, 2, Color("#2a2a2a"))
	else:
		px.call(1, 4, 1, 2, Color("#2a2a2a"))


func _bar(r: Rect2, share: float, col: Color, from_right: bool) -> void:
	draw_rect(r, Color(0, 0, 0, 0.6))
	var w := r.size.x * clampf(share, 0.0, 1.0)
	var x := r.position.x + (r.size.x - w if from_right else 0.0)
	draw_rect(Rect2(Vector2(x, r.position.y), Vector2(w, r.size.y)), col)
