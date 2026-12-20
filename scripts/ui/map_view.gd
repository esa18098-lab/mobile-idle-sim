extends Control
## The planet as a pixel map: territories with terrain textures, your land
## bright and theirs shaded in their colours, borders, names and garrisons.
## Battles draw a marching arrow from your region into theirs; raids come the
## other way in red; captured regions flash. Tap a territory to open it.

const Look := preload("res://scripts/ui/look.gd")
const Sim := preload("res://scripts/sim/sim.gd")
const War := preload("res://scripts/sim/war.gd")

signal region_tapped(region_idx: int)
signal send_requested(from: int, to: int)   ## campaign: tap or drag from your region into a neighbour
signal battle_tapped(region_idx: int)

const CELL := 6            ## screen pixels per map cell
const TILE := 24           ## terrain pattern size (tileable)
const SEA := Color("#14304a")
const SEA_LIGHT := Color("#22476a")
const LAKE := Color("#2b5f8a")
const LAKE_LIGHT := Color("#4a83b0")
const RIVER := Color("#3f86c0")
const RIVER_LIGHT := Color("#8cc3e6")
const FOAM := Color("#cfe3ea")
const TREE_DARK := Color("#1f3d22")
const TREE_LIGHT := Color("#4f8a46")
const LINE := Color("#0d1015")
const WAVE_SECONDS := 1.1
const TINT := 0.68         ## how strongly land takes its owner's colour

var _tex: ImageTexture
var _owner_key := ""
var _map_seed := -1
var _patterns := {}        ## "terrain|owner" -> Image
var _waves: Array = []    ## capture waves: {region, old, t, dist, far}
var _seen_events := 0
var _t := 0.0
var selected := 0          ## campaign: your region whose soldiers you're about to send
var _outline: PackedVector2Array = []   ## selected region's edge cells (pairs: from, to)
var _press_region := 0
var _drag_pos := Vector2(-1, -1)
var _pops: Array = []      ## production pop-ups: {pos, text, col, t}
var _pop_due := {}         ## region -> seconds until its next pop-up
const POP_EVERY := 6.0
const POP_SECONDS := 1.6


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	custom_minimum_size = Vector2(Sim.MapGen.W * CELL, Sim.MapGen.H * CELL)
	_seen_events = Game.sim.events.size()
	rebuild()


## Redraws the map image if the map or anyone's borders changed.
func rebuild() -> void:
	var sim = Game.sim
	var key := ",".join(sim.regions.map(func(r): return r.owner))
	if _tex != null and key == _owner_key and sim.map_seed == _map_seed:
		queue_redraw()
		return
	_owner_key = key
	_map_seed = sim.map_seed
	_tex = ImageTexture.create_from_image(_render(sim))
	queue_redraw()


func _process(delta: float) -> void:
	_t += delta
	var sim = Game.sim
	if _seen_events > sim.events.size():
		_seen_events = 0
	while _seen_events < sim.events.size():
		var e: Dictionary = sim.events[_seen_events]
		_seen_events += 1
		if e.kind in ["captured", "annexed", "raid_lost"] and e.region > 0:
			_start_wave(sim, e)
	for w in _waves.duplicate():
		w.t += delta
		if w.t >= WAVE_SECONDS:
			_waves.erase(w)
	if sim.campaign:
		_tick_pops(sim, delta)
	if sim.campaign or not sim.battles.is_empty() or not sim.npc_raids.is_empty() or not _waves.is_empty() or not sim.annexes.is_empty():
		queue_redraw()   # the campaign map always has something moving


func refresh_live() -> void:
	rebuild()


# =============================================================================
# The map image
# =============================================================================

func _origin() -> Vector2:
	var map_px := Vector2(Sim.MapGen.W * CELL, Sim.MapGen.H * CELL)
	return ((size - map_px) * 0.5).floor()


func _render(sim) -> Image:
	var W: int = sim.map.w
	var H: int = sim.map.h
	var cells: PackedInt32Array = sim.map.cells
	var img := Image.create(W * CELL, H * CELL, false, Image.FORMAT_RGBA8)
	var sea := _pattern("sea", "")
	var lake := _pattern("lake", "")
	var water: PackedByteArray = sim.map.get("water", PackedByteArray())
	for y in H:
		for x in W:
			var r: int = cells[y * W + x]
			var src: Image = sea
			if r == 0 and not water.is_empty() and water[y * W + x] == Sim.MapGen.LAKE:
				src = lake
			elif r != 0:
				var reg: Dictionary = sim.region(r)
				src = _pattern(reg.terrain, reg.owner)
			img.blit_rect(src, Rect2i((x * CELL) % TILE, (y * CELL) % TILE, CELL, CELL), Vector2i(x * CELL, y * CELL))
	_draw_rivers(sim, img)
	_draw_trees(sim, img)
	# Borders and shoreline, drawn on each cell's own side of the edge.
	for y in H:
		for x in W:
			var r: int = cells[y * W + x]
			if r == 0:
				continue
			var mine: Color = _owner_color(sim, r)
			var px := x * CELL
			var py := y * CELL
			for d in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
				var nx: int = x + d.x
				var ny: int = y + d.y
				var other := 0 if nx < 0 or ny < 0 or nx >= W or ny >= H else cells[ny * W + nx]
				if other == r:
					continue
				var col: Color
				if other == 0:
					var oi: int = ny * W + nx if not (nx < 0 or ny < 0 or nx >= W or ny >= H) else -1
					var is_lake: bool = oi >= 0 and not water.is_empty() and water[oi] == Sim.MapGen.LAKE
					col = LAKE_LIGHT if is_lake else FOAM
				elif sim.region(other).owner != sim.region(r).owner:
					col = mine.darkened(0.35)   # a frontier: each side shows its owner's colour, strong
				elif d.x < 0 or d.y < 0:
					col = LINE          # same owner: one thin dark line between regions
				else:
					continue
				var rect: Rect2i
				match d:
					Vector2i(-1, 0): rect = Rect2i(px, py, 1, CELL)
					Vector2i(1, 0): rect = Rect2i(px + CELL - 1, py, 1, CELL)
					Vector2i(0, -1): rect = Rect2i(px, py, CELL, 1)
					_: rect = Rect2i(px, py + CELL - 1, CELL, 1)
				img.fill_rect(rect, col)
	return img


## Rivers: a 2-pixel channel from each river cell's middle to the cell it
## flows into (down to the sea or a lake at the mouth).
func _draw_rivers(sim, img: Image) -> void:
	var river: PackedByteArray = sim.map.get("river", PackedByteArray())
	var flow: PackedInt32Array = sim.map.get("flow", PackedInt32Array())
	if river.is_empty() or flow.is_empty():
		return
	var W: int = sim.map.w
	var half := CELL / 2 - 1
	for i in river.size():
		if river[i] == 0:
			continue
		var c := Vector2i((i % W) * CELL + half, (i / W) * CELL + half)
		img.fill_rect(Rect2i(c, Vector2i(2, 2)), RIVER)
		var j: int = flow[i]
		if j >= 0:
			var d := Vector2i(j % W - i % W, j / W - i / W)
			var a: Vector2i = c
			var b: Vector2i = c + d * CELL
			img.fill_rect(Rect2i(Vector2i(mini(a.x, b.x), mini(a.y, b.y)), Vector2i(absi(b.x - a.x) + 2, absi(b.y - a.y) + 2)), RIVER)
		img.set_pixelv(c, RIVER_LIGHT)


## Little pixel trees in wet ground.
func _draw_trees(sim, img: Image) -> void:
	var trees: PackedByteArray = sim.map.get("trees", PackedByteArray())
	if trees.is_empty():
		return
	var W: int = sim.map.w
	for i in trees.size():
		if trees[i] == 0:
			continue
		var x := (i % W) * CELL + 1 + (i * 7) % 2
		var y := (i / W) * CELL + 1
		var own: Color = Look.OWNER_COLORS.get(sim.region(sim.map.cells[i]).owner, Look.DIM)
		var dark := TREE_DARK.lerp(own, 0.3).darkened(0.25)
		var light := TREE_LIGHT.lerp(own, TINT * 0.8)
		img.fill_rect(Rect2i(x, y + 1, 3, 2), dark)
		img.fill_rect(Rect2i(x + 1, y, 1, 1), light)
		img.set_pixel(x, y + 1, light)
		img.set_pixel(x + 1, y + 3, Color("#3a2a1a"))


func _owner_color(sim, r: int) -> Color:
	return Look.OWNER_COLORS.get(sim.region(r).owner, Look.LINE)


## A tileable 24×24 texture for a terrain, tinted for who holds it.
func _pattern(terrain: String, owner: String) -> Image:
	var key := terrain + "|" + owner
	if _patterns.has(key):
		return _patterns[key]
	var img := Image.create(TILE, TILE, false, Image.FORMAT_RGBA8)
	var base: Color = SEA if terrain == "sea" else (LAKE if terrain == "lake" else Look.TERRAIN_COLORS.get(terrain, Look.PANEL))
	for y in TILE:
		for x in TILE:
			var h := ((x * 73856093) ^ (y * 19349663) ^ (x * y * 83492791)) & 1023
			var c := base
			match terrain:
				"sea":
					if y % 6 == 2 and (x + y) % 12 < 3:
						c = SEA_LIGHT
				"lake":
					if y % 8 == 3 and (x * 2 + y) % 16 < 3:
						c = LAKE_LIGHT
				"Desert":
					var wave := int(round(sin((x + (y / 6) * 5) * 0.52) * 1.5))
					if (y + wave) % 6 == 0:
						c = base.lightened(0.18)
					elif (y + wave) % 6 == 1:
						c = base.darkened(0.12)
				"Plains":
					if h % 17 == 0:
						c = base.lightened(0.25)
					elif h % 23 == 0:
						c = base.darkened(0.15)
				"Forest":
					var tx := (x + (y / 6) % 2 * 3) % 6
					var ty := y % 6
					if tx >= 1 and tx <= 3 and ty >= 1 and ty <= 3:
						c = base.darkened(0.3) if ty > 1 else base.lightened(0.15)
				"Hills":
					if y % 6 == 3 and (x + y / 6 * 4) % 8 < 4:
						c = base.lightened(0.22)
					elif y % 6 == 4 and (x + y / 6 * 4) % 8 < 4:
						c = base.darkened(0.2)
				"Mountains":
					var mx := (x + (y / 8) % 2 * 4) % 8
					var my := y % 8
					if my >= 2 and absi(mx - 4) <= my - 2:
						c = Color("#e8ecef") if my == 2 else (base.lightened(0.15) if mx < 4 else base.darkened(0.25))
				"Tundra":
					if h % 9 == 0:
						c = Color("#f2f6f8")
				"Coast":
					if h % 13 == 0:
						c = base.lightened(0.2)
			if terrain != "sea" and terrain != "lake":
				c = c.lerp(Look.OWNER_COLORS.get(owner, Look.DIM), TINT)
			img.set_pixel(x, y, c)
	_patterns[key] = img
	return img


# =============================================================================
# Drawing: map, names, arrows
# =============================================================================

func _draw() -> void:
	var sim = Game.sim
	draw_rect(Rect2(Vector2.ZERO, size), SEA)
	var o := _origin()
	if _tex:
		draw_texture(_tex, o)
	# A captured region turns its new colour in a wave from the border it was taken across.
	for w in _waves:
		var front: float = w.far * (w.t / WAVE_SECONDS)
		var old_col: Color = w.old
		old_col.a = 0.55
		for c in w.dist:
			var d: int = w.dist[c]
			var p := o + Vector2(c % sim.map.w, c / sim.map.w) * CELL
			if d > front + 0.5:
				draw_rect(Rect2(p, Vector2(CELL, CELL)), old_col)
			elif d > front - 1.0:
				draw_rect(Rect2(p, Vector2(CELL, CELL)), Color(1, 1, 1, 0.55))
	# Arrows under the labels.
	for battle in sim.battles:
		var from := _nearest_owned(sim, battle.region)
		if from > 0:
			_arrow(_anchor(sim, from), _anchor(sim, battle.region), Look.ACCENT)
	for raid in sim.npc_raids:
		_arrow(_anchor(sim, raid.from), _anchor(sim, raid.target), Look.BAD)
	if sim.campaign:
		_draw_campaign(sim)
		return
	for reg in sim.regions:
		_label(sim, reg)


# =============================================================================
# The campaign layer: stacks, marches, battles, selection
# =============================================================================

func _draw_campaign(sim) -> void:
	var o := _origin()
	if selected > 0 and not sim.owns(selected):
		select(0)
	# The selected region's outline pulses; neighbours you can send to get a marker.
	if selected > 0:
		var a := 0.55 + 0.45 * sin(_t * 6.0)
		for i in range(0, _outline.size(), 2):
			draw_rect(Rect2(o + _outline[i], _outline[i + 1]), Color(1, 1, 1, a))
	for reg in sim.regions:
		if reg.owner == Sim.PLAYER:
			_draw_buildings(sim, reg)
	for m in sim.marches:
		_draw_march(sim, m)
	for reg in sim.regions:
		_campaign_label(sim, reg)
	_draw_pops()
	if selected > 0:
		for n in sim.neighbours(selected):
			_target_marker(_anchor(sim, n) + Vector2(0, 14), Look.ACCENT if sim.owns(n) else Look.BAD)
	if _drag_pos.x >= 0.0 and _press_region > 0 and sim.owns(_press_region):
		_arrow(_anchor(sim, _press_region), _drag_pos, Look.ACCENT)
	if selected > 0:
		_hint(sim, "%s: %s soldiers. Tap next door to send them, or tap again to open." % [sim.region(selected).name, Look.num(War.stack(sim, selected))])


## Your buildings stand in their region: little houses in their colours,
## smoke over the factories, a flag over the barracks.
func _draw_buildings(sim, reg: Dictionary) -> void:
	var list: Array = sim.buildings_in(reg.index)
	if list.is_empty():
		return
	var per_row := 6
	var rows := ceili(list.size() / float(per_row))
	var base := _anchor(sim, reg.index) + Vector2(0, 22)
	for i in list.size():
		var bd: Dictionary = list[i]
		var row := i / per_row
		var in_row := mini(per_row, list.size() - row * per_row)
		var p := (base + Vector2((i % per_row - (in_row - 1) * 0.5) * 7.0, row * 7.0 - (rows - 1) * 3.5)).floor()
		var col: Color = Look.BUILDING_LOOK[bd.type].color
		draw_rect(Rect2(p + Vector2(-3, -2), Vector2(7, 6)), Color(0, 0, 0, 0.6))
		draw_rect(Rect2(p + Vector2(-2, 0), Vector2(5, 3)), col)
		draw_rect(Rect2(p + Vector2(-1, -1), Vector2(3, 1)), col.darkened(0.35))
		draw_rect(Rect2(p + Vector2(0, -2), Vector2(1, 1)), col.darkened(0.35))
		draw_rect(Rect2(p + Vector2(0, 1), Vector2(1, 2)), Color(0, 0, 0, 0.55))   # a door
		if bd.level > 1:
			draw_rect(Rect2(p + Vector2(2, -2), Vector2(1, 1)), Color("#f2c94c"))   # upgraded
		if bd.type.begins_with("factory"):
			var k := fmod(_t * 0.8 + i * 0.37, 1.0)
			draw_rect(Rect2(p + Vector2(1 + k * 2.0, -3 - k * 6.0), Vector2(1, 1)), Color(0.8, 0.8, 0.8, 1.0 - k))
		elif bd.type == "barracks":
			var wave := 1.0 if int(_t * 3.0 + i) % 2 == 0 else 0.0
			draw_rect(Rect2(p + Vector2(-2, -5), Vector2(1, 4)), Color("#2a2a2a"))
			draw_rect(Rect2(p + Vector2(-1, -5 + wave), Vector2(2, 1)), Look.OWNER_COLORS[Sim.PLAYER])


## Every few seconds each of your regions shows what it makes: "+19" rising
## in the colour of its biggest output, per minute of play.
func _tick_pops(sim, delta: float) -> void:
	for p in _pops.duplicate():
		p.t += delta
		if p.t > POP_SECONDS:
			_pops.erase(p)
	for reg in sim.regions:
		if reg.owner != Sim.PLAYER:
			continue
		var due: float = _pop_due.get(reg.index, POP_EVERY * fmod(reg.index * 0.37, 1.0))
		due -= delta
		if due <= 0.0:
			due += POP_EVERY
			var made := {}
			for bd in sim.buildings_in(reg.index):
				var out: Dictionary = sim.building_output(bd)
				if out.resource in ["metal", "fuel", "food", "citizens", "rations", "equipment"]:
					made[out.resource] = made.get(out.resource, 0.0) + out.amount
			var best := ""
			for r in made:
				if best == "" or made[r] > made[best]:
					best = r
			if best != "" and made[best] > 0.0:
				_pops.append({"pos": _anchor(sim, reg.index) + Vector2(10, 14), "t": 0.0,
					"text": "+%s" % Look.num(made[best] / 60.0), "col": Look.RESOURCE_COLORS.get(best, Look.TEXT)})
		_pop_due[reg.index] = due


func _draw_pops() -> void:
	var font := get_theme_default_font()
	for p in _pops:
		var k: float = p.t / POP_SECONDS
		var pos: Vector2 = (p.pos + Vector2(0, -k * 14.0)).floor()
		var col: Color = p.col
		col.a = 1.0 - k * k
		draw_rect(Rect2(pos + Vector2(-5, -5), Vector2(3, 3)), col)
		draw_string(font, pos + Vector2(1, 1), p.text, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, Color(0, 0, 0, col.a * 0.9))
		draw_string(font, pos, p.text, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, col)


func select(r: int) -> void:
	selected = r
	_outline = PackedVector2Array()
	if r <= 0:
		return
	var sim = Game.sim
	var W: int = sim.map.w
	var cells: PackedInt32Array = sim.map.cells
	for i in cells.size():
		if cells[i] != r:
			continue
		var p := Vector2(i % W, i / W) * CELL
		if i % W == 0 or cells[i - 1] != r:
			_outline.append_array([p, Vector2(1, CELL)])
		if i % W == W - 1 or cells[i + 1] != r:
			_outline.append_array([p + Vector2(CELL - 1, 0), Vector2(1, CELL)])
		if i < W or cells[i - W] != r:
			_outline.append_array([p, Vector2(CELL, 1)])
		if i >= cells.size() - W or cells[i + W] != r:
			_outline.append_array([p + Vector2(0, CELL - 1), Vector2(CELL, 1)])


func _hint(sim, text: String) -> void:
	var font := get_theme_default_font()
	var o := _origin()
	var w := size.x - 8.0
	var lines := font.get_multiline_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, w - 8.0, Look.FONT_SIZE)
	draw_rect(Rect2(Vector2(4, 4), Vector2(w, lines.y + 6)), Color(0, 0, 0, 0.75))
	draw_multiline_string(font, Vector2(8, 4 + Look.FONT_SIZE), text, HORIZONTAL_ALIGNMENT_LEFT, w - 8.0, Look.FONT_SIZE, -1, Look.TEXT)


func _target_marker(p: Vector2, col: Color) -> void:
	var bob := floorf(fmod(_t * 4.0, 2.0))
	var q := (p + Vector2(0, bob)).floor()
	draw_colored_polygon(PackedVector2Array([q + Vector2(-4, -3), q + Vector2(4, -3), q + Vector2(0, 2)]), Color(0, 0, 0, 0.7))
	draw_colored_polygon(PackedVector2Array([q + Vector2(-3, -3), q + Vector2(3, -3), q + Vector2(0, 1)]), col)


## A column of little soldiers on the road, with how many there are.
func _draw_march(sim, m: Dictionary) -> void:
	var a := _anchor(sim, m.from)
	var b := _anchor(sim, m.to)
	var span: float = maxf(m.arrives_at - m.started_at, 1e-9)
	var p := clampf((sim.hours - m.started_at) / span, 0.0, 1.0)
	var col: Color = Look.OWNER_COLORS.get(m.owner, Look.DIM)
	var dir := (b - a).normalized()
	var d := 0.0
	var length := a.distance_to(b)
	while d < length:   # the road ahead, faint
		if d / length > p:
			draw_rect(Rect2((a + dir * d).floor(), Vector2(1, 1)), Color(col, 0.7))
		d += 3.0
	var head := a.lerp(b, p)
	var step := int(_t * 6.0)
	for i in range(2, -1, -1):
		_soldier(head - dir * (i * 9.0) + Vector2(0, -2 if (step + i) % 2 == 0 else 0), col, step + i, 2.0)
	var tag := Look.num(m.n)
	var font := get_theme_default_font()
	var tw := font.get_string_size(tag, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE).x
	var tp := (head + Vector2(6, -14)).floor()
	draw_rect(Rect2(tp + Vector2(-2, -7), Vector2(tw + 4, 9)), Color(0, 0, 0, 0.8))
	draw_rect(Rect2(tp + Vector2(-2, -7), Vector2(2, 9)), col)
	draw_string(font, tp + Vector2(1, 0), tag, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, col.lightened(0.45))


## A little pixel soldier (3x6, times `k`): helmet in their colour, legs stepping.
func _soldier(at: Vector2, col: Color, frame: int, k: float = 1.0) -> void:
	var p := at.floor() + Vector2(-1, -6) * k
	var px := func(x: float, y: float, w: float, h: float, c: Color):
		draw_rect(Rect2(p + Vector2(x, y) * k, Vector2(w, h) * k), c)
	px.call(-1, -1, 5, 8, Color(0, 0, 0, 0.55))
	px.call(0, 0, 3, 1, col.lightened(0.25))
	px.call(1, 1, 1, 1, Color("#e8c9a0"))
	px.call(0, 2, 3, 2, col)
	px.call(3, 1, 1, 3, Color("#b8b8b8"))   # a spear
	if frame % 2 == 0:
		px.call(0, 4, 1, 2, Color("#2a2a2a"))
		px.call(2, 4, 1, 2, Color("#2a2a2a"))
	else:
		px.call(1, 4, 1, 2, Color("#2a2a2a"))


func _campaign_label(sim, reg: Dictionary) -> void:
	var font := get_theme_default_font()
	var p := _anchor(sim, reg.index)
	var col: Color = Look.OWNER_COLORS.get(reg.owner, Look.DIM)
	var words: PackedStringArray = reg.name.to_upper().split(" ")
	var name_l := " ".join(words) if reg.name.length() <= 10 else words[0]
	_banner(p + Vector2(0, -13), col, _is_capital(sim, reg))
	var nw := font.get_string_size(name_l, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE).x
	var np := Vector2(p.x - nw * 0.5, p.y - 1).floor()
	draw_string(font, np + Vector2(1, 1), name_l, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, Color(0, 0, 0, 0.85))
	draw_string(font, np, name_l, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, Look.TEXT)
	var f: Dictionary = War.fight_at(sim, reg.index)
	if not f.is_empty():
		_battle_badge(sim, f, p + Vector2(0, 8))
		return
	if sim.annexing(reg.index):
		var talk: Dictionary = sim.annexes.filter(func(a): return a.region == reg.index)[0]
		_badge(p + Vector2(0, 8), "TALKS " + _clock(talk.ends_at - sim.hours), Look.OWNER_COLORS["Veyra Compact"], Color())
		return
	_badge(p + Vector2(0, 8), Look.num(War.stack(sim, reg.index)), col.lightened(0.45), col)


## A dark tag with a soldier (when `soldier_col` is set) and text.
func _badge(center: Vector2, text: String, text_col: Color, soldier_col: Color) -> void:
	var font := get_theme_default_font()
	var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE).x
	var icon := 5.0 if soldier_col.a > 0.0 else 0.0
	var w := tw + icon + 4.0
	var tl := (center - Vector2(w * 0.5, 4)).floor()
	draw_rect(Rect2(tl, Vector2(w, 9)), Color(0, 0, 0, 0.72))
	if soldier_col.a > 0.0:
		_soldier(tl + Vector2(3, 8), soldier_col, 0)
	draw_string(font, tl + Vector2(2 + icon, 7), text, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, text_col)


## Crossed swords, sparks and the clock where a battle is on.
func _battle_badge(sim, f: Dictionary, center: Vector2) -> void:
	var st: Dictionary = War.fight_state(sim, f)
	var flash := int(_t * 8.0) % 2 == 0
	var c := center.floor()
	var att: Color = Look.OWNER_COLORS.get(f.att, Look.DIM)
	var dfn: Color = Look.OWNER_COLORS.get(f.def, Look.DIM)
	# sparks
	for i in 4:
		var ang: float = _t * 3.0 + i * 1.7 + f.region
		var r := 6.0 + fmod(_t * 20.0 + i * 5.0, 6.0)
		draw_rect(Rect2((c + Vector2(cos(ang), sin(ang)) * r).floor(), Vector2(1, 1)), Color("#ffe08a") if i % 2 == 0 else Color.WHITE)
	var text := "%s %s %s" % [Look.num(st.att), _clock(f.ends_at - sim.hours), Look.num(st.def)]
	var font := get_theme_default_font()
	var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE).x
	var tl := (c - Vector2(tw * 0.5 + 3, 4)).floor()
	draw_rect(Rect2(tl, Vector2(tw + 6, 9)), Color("#3a1d1a") if flash else Color(0, 0, 0, 0.8))
	draw_rect(Rect2(tl, Vector2(2, 9)), att)
	draw_rect(Rect2(tl + Vector2(tw + 4, 0), Vector2(2, 9)), dfn)
	draw_string(font, tl + Vector2(3, 7), text, HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, Look.TEXT)
	# crossed swords above
	var s := c + Vector2(0, -22)
	for k in 5:
		draw_rect(Rect2(s + Vector2(-2 + k, -2 + k), Vector2(1, 1)), Color("#d8d8d8"))
		draw_rect(Rect2(s + Vector2(2 - k, -2 + k), Vector2(1, 1)), Color("#d8d8d8"))


func _start_wave(sim, e: Dictionary) -> void:
	var r: int = e.region
	var new_owner: String = sim.region(r).owner
	var old_owner: String = "You" if e.kind == "raid_lost" else sim.region(r).civ
	var cells: PackedInt32Array = sim.map.cells
	var W: int = sim.map.w
	var dist := {}
	var q: Array = []
	for i in cells.size():
		if cells[i] != r:
			continue
		for nb in [i - 1, i + 1, i - W, i + W]:
			if nb >= 0 and nb < cells.size() and cells[nb] != r and cells[nb] != 0 and sim.region(cells[nb]).owner == new_owner:
				dist[i] = 0
				q.append(i)
				break
	if q.is_empty():   # no shared border (e.g. annexed across water): start from the middle
		var a: Vector2i = sim.map.anchors[r]
		dist[a.y * W + a.x] = 0
		q.append(a.y * W + a.x)
	var head := 0
	var far := 0
	while head < q.size():
		var c: int = q[head]
		head += 1
		for nb in [c - 1, c + 1, c - W, c + W]:
			if nb >= 0 and nb < cells.size() and cells[nb] == r and not dist.has(nb):
				dist[nb] = dist[c] + 1
				far = maxi(far, dist[nb])
				q.append(nb)
	_waves.append({"region": r, "old": Look.OWNER_COLORS.get(old_owner, Look.DIM).lerp(Color.BLACK, 0.15), "t": 0.0, "dist": dist, "far": float(maxi(far, 1))})


func _anchor(sim, r: int) -> Vector2:
	var a: Vector2i = sim.map.anchors[r]
	return _origin() + (Vector2(a) + Vector2(0.5, 0.5)) * CELL


## Your region on its border closest to it: where the march starts.
func _nearest_owned(sim, target: int) -> int:
	var best := -1
	var best_d := INF
	for n in sim.neighbours(target):
		if sim.owns(n):
			var d := _anchor(sim, n).distance_squared_to(_anchor(sim, target))
			if d < best_d:
				best_d = d
				best = n
	return best


## A dotted arrow with dots marching toward the target.
func _arrow(a: Vector2, b: Vector2, col: Color) -> void:
	var dir := (b - a)
	var length := dir.length()
	if length < 1.0:
		return
	dir /= length
	var stop := length - 12.0          # leave room for the label
	var offset := fmod(_t * 18.0, 6.0)
	var d := 10.0 + offset
	while d < stop:
		var p := (a + dir * d).floor()
		draw_rect(Rect2(p - Vector2(1, 1), Vector2(3, 3)), Color(0, 0, 0, 0.6))
		draw_rect(Rect2(p - Vector2(1, 1), Vector2(2, 2)), col)
		d += 6.0
	var tip := (a + dir * stop).floor()
	var side := Vector2(-dir.y, dir.x)
	draw_colored_polygon(PackedVector2Array([tip + dir * 5.0, tip - dir * 3.0 + side * 4.0, tip - dir * 3.0 - side * 4.0]), col)


func _label(sim, reg: Dictionary) -> void:
	var font := get_theme_default_font()
	var p := _anchor(sim, reg.index)
	var mine: bool = reg.owner == Sim.PLAYER
	var lines: Array = []
	var words: PackedStringArray = reg.name.to_upper().split(" ")
	lines.append([" ".join(words) if reg.name.length() <= 10 else words[0], Look.TEXT])
	if reg.name.length() > 10 and words.size() > 1:
		lines.append([" ".join(words.slice(1)), Look.TEXT])
	var battle: Dictionary = sim.battle_at(reg.index)
	var raid := {}
	for r in sim.npc_raids:
		if r.target == reg.index:
			raid = r
	if not battle.is_empty():
		lines.append([_clock(battle.ends_at - sim.hours), Look.ACCENT])
	elif not raid.is_empty():
		var t: float = raid.warning_ends_at if raid.battle_ends_at < 0.0 else raid.battle_ends_at
		lines.append(["! " + _clock(t - sim.hours), Look.BAD])
	elif sim.annexing(reg.index):
		var talk: Dictionary = sim.annexes.filter(func(a): return a.region == reg.index)[0]
		lines.append(["TALKS " + _clock(talk.ends_at - sim.hours), Look.OWNER_COLORS["Veyra Compact"]])
	elif mine:
		lines.append(["%d/%d" % [reg.slots - sim.free_slots(reg.index), reg.slots], Look.ACCENT])
	else:
		var border: bool = sim.neighbours(reg.index).any(func(n): return sim.owns(n))
		lines.append(["%s %s" % ["x" if border else "", Look.num(reg.garrison)], Look.ACCENT if border else Look.DIM])
	_banner(p + Vector2(0, -lines.size() * 4.0 - 9), Look.OWNER_COLORS.get(reg.owner, Look.DIM), _is_capital(sim, reg))
	var y := p.y - lines.size() * 4.0
	for l in lines:
		var w := font.get_string_size(l[0], HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE).x
		var pos := Vector2(p.x - w * 0.5, y + 6).floor()
		draw_string(font, pos + Vector2(1, 1), l[0], HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, Color(0, 0, 0, 0.85))
		draw_string(font, pos, l[0], HORIZONTAL_ALIGNMENT_LEFT, -1, Look.FONT_SIZE, l[1])
		y += 8.0


## Your capital is region 1; each civilization's capital is its last region.
func _is_capital(sim, reg: Dictionary) -> bool:
	if reg.owner == Sim.PLAYER:
		return reg.index == 1
	var civ: Dictionary = sim.civs.get(reg.owner, {})
	return not civ.is_empty() and reg.index == civ.last


## A small pixel banner (and a crown over capitals) above each region's name.
func _banner(at: Vector2, col: Color, capital: bool) -> void:
	var p := at.floor()
	draw_rect(Rect2(p + Vector2(-4, -6), Vector2(1, 9)), Color("#2a2a2a"))
	draw_rect(Rect2(p + Vector2(-3, -6), Vector2(8, 5)), col.darkened(0.3))
	draw_rect(Rect2(p + Vector2(-3, -6), Vector2(7, 4)), col)
	draw_rect(Rect2(p + Vector2(-3, -6), Vector2(7, 1)), col.lightened(0.35))
	if capital:
		var gold := Color("#f2c94c")
		var c := p + Vector2(-3, -11)
		draw_rect(Rect2(c + Vector2(0, 2), Vector2(7, 2)), gold)
		for dx in [0, 3, 6]:
			draw_rect(Rect2(c + Vector2(dx, 0), Vector2(1, 2)), gold)


static func _clock(hours_left: float) -> String:
	var s := int(maxf(0.0, hours_left) * 3600.0)
	return "%d:%02d" % [s / 60, s % 60]


# =============================================================================
# Taps
# =============================================================================

func region_at(local: Vector2) -> int:
	var sim = Game.sim
	var c := ((local - _origin()) / CELL).floor()
	if c.x < 0 or c.y < 0 or c.x >= sim.map.w or c.y >= sim.map.h:
		return 0
	return sim.map.cells[int(c.y) * sim.map.w + int(c.x)]


func _gui_input(e: InputEvent) -> void:
	# Touches arrive as mouse events too (Godot emulates the mouse from touch),
	# so listening to the mouse alone covers phones, browsers and the editor.
	if e is InputEventMouseButton and e.button_index == MOUSE_BUTTON_LEFT:
		if e.pressed:
			_press_region = region_at(e.position)
			_drag_pos = Vector2(-1, -1)
			return
		var r := region_at(e.position)
		var start := _press_region
		_press_region = 0
		_drag_pos = Vector2(-1, -1)
		if Game.sim.campaign:
			_campaign_tap(start, r)
			accept_event()
		elif r > 0:
			region_tapped.emit(r)
			accept_event()
	elif e is InputEventMouseMotion and _press_region > 0 and (e.button_mask & MOUSE_BUTTON_MASK_LEFT):
		if region_at(e.position) != _press_region or _drag_pos.x >= 0.0:
			_drag_pos = e.position


## Campaign taps: pick one of your regions, then a neighbour to send its
## soldiers there. A drag from your region into a neighbour does both at once.
func _campaign_tap(start: int, r: int) -> void:
	var sim = Game.sim
	if r <= 0:
		select(0)
		return
	if start > 0 and start != r and sim.owns(start) and sim.borders(start, r):
		select(start)
		send_requested.emit(start, r)
		return
	if selected > 0 and r != selected and sim.borders(selected, r):
		send_requested.emit(selected, r)
		return
	var f: Dictionary = War.fight_at(sim, r)
	if not f.is_empty() and (f.att == Sim.PLAYER or f.def == Sim.PLAYER):
		battle_tapped.emit(r)
		return
	if sim.owns(r):
		if selected == r:
			select(0)
			region_tapped.emit(r)
		else:
			select(r)
		return
	select(0)
	region_tapped.emit(r)
