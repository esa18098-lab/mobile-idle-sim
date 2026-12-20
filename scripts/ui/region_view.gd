extends VBoxContainer
## Region zoom: one region's slots. Tap an empty slot to build, a building to
## upgrade or demolish it.

const Look := preload("res://scripts/ui/look.gd")
const Icon := preload("res://scripts/ui/icon.gd")
const Sim := preload("res://scripts/sim/sim.gd")
const War := preload("res://scripts/sim/war.gd")

signal back_tapped
signal empty_slot_tapped(region_idx: int)
signal building_tapped(building_id: int)
signal attack_tapped(region_idx: int)
signal annex_tapped(region_idx: int)
signal move_soldiers(region_idx: int, n: int)   ## positive: in from home, negative: back home
signal battle_tapped(region_idx: int)   ## campaign: watch the battle here
signal send_from(region_idx: int)       ## campaign: send this region's soldiers somewhere

const COLUMNS := 4

var region_idx := 1
var _battle_label: Label
var _battle_bar: ColorRect
var _battle_track: Control
var _raid_label: Label


func _ready() -> void:
	add_theme_constant_override("separation", 6)
	rebuild()


func rebuild() -> void:
	for c in get_children():
		remove_child(c)   # detach now: the new nodes reuse the old names
		c.queue_free()
	var sim = Game.sim
	var reg: Dictionary = sim.region(region_idx)
	var mine: bool = reg.owner == Sim.PLAYER

	var head := HBoxContainer.new()
	var back := Button.new()
	back.name = "back"
	back.text = "< Planet"
	back.pressed.connect(func(): back_tapped.emit())
	head.add_child(back)
	var title := Look.label("  " + reg.name, Look.FONT_TITLE)
	head.add_child(title)
	add_child(head)

	var owner_color: Color = Look.OWNER_COLORS.get(reg.owner, Look.DIM)
	add_child(Look.label("%s · %s" % ["Yours" if mine else reg.owner, reg.terrain], Look.FONT_SIZE, owner_color))
	add_child(Look.label(_terrain_line(reg), Look.FONT_SMALL, Look.DIM))

	var grid := GridContainer.new()
	grid.name = "slots"
	grid.columns = COLUMNS
	grid.add_theme_constant_override("h_separation", 4)
	grid.add_theme_constant_override("v_separation", 4)
	add_child(grid)

	if not mine:
		for i in reg.slots:
			grid.add_child(_slot_tile(Icon.make(Look.DIM, "?", 2, true), "Held", reg.owner.split(" ")[0], "", true, Callable()))
		add_child(Look.label("Garrison %s · defense ×%.2f with home advantage ×%.2f" % [Look.num(reg.garrison), reg.defense_mod, sim.b.num("def_advantage")], Look.FONT_SIZE))
		if sim.campaign:
			_campaign_enemy_actions(reg)
			return
		if sim.river_crossing(region_idx):
			var rv := Look.label("Every border you hold with it is a river: their defense +%d%%. A dry border removes it." % roundi(sim.b.num("river_crossing_defense") * 100), Look.FONT_SMALL, Look.OWNER_COLORS["Veyra Compact"])
			rv.name = "river"
			rv.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			add_child(rv)
		if sim.battle_at(region_idx).size() > 0:
			_add_battle_bar()
		else:
			var blocker: String = sim.attack_blocker(region_idx, 1)
			var plan := Button.new()
			plan.name = "plan_attack"
			plan.custom_minimum_size = Vector2(0, 44)
			plan.text = "Plan attack" if blocker in ["", "Send at least one soldier"] or blocker.begins_with("Only") else blocker
			plan.disabled = blocker == "Not on your border"
			plan.pressed.connect(func(): attack_tapped.emit(region_idx))
			var annex := Button.new()
			annex.name = "annex"
			annex.custom_minimum_size = Vector2(0, 44)
			annex.text = "Annex: talks under way" if sim.annexing(region_idx) else "Annex instead (diplomacy)"
			annex.pressed.connect(func(): annex_tapped.emit(region_idx))
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", 4)
			plan.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			annex.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			row.add_child(plan)
			row.add_child(annex)
			add_child(row)
		return

	for bd in sim.buildings_in(region_idx):
		var out: Dictionary = sim.building_output(bd)
		var id: int = bd.id
		var queued := _queued_upgrades(id)
		var lvl := "Lv %d" % bd.level + (" +%d" % queued if queued > 0 else "")
		var tile := _slot_tile(Icon.for_building(bd.type), Look.BUILDING_LOOK[bd.type].label, lvl,
			"%s %s" % [Look.rate(out.amount), _short(out.resource)], false, func(): building_tapped.emit(id))
		tile.name = "building_%d" % id
		grid.add_child(tile)
	for q in sim.queue:
		if q.kind == "build" and q.region == region_idx:
			grid.add_child(_slot_tile(Icon.for_building(q.type, 2, true), Look.BUILDING_LOOK[q.type].label, "queued", "", true, Callable()))
	for i in sim.open_slots(region_idx):
		var t := _slot_tile(Icon.make(Look.DIM, "+", 2, true), "Empty", "tap to build", "", false, func(): empty_slot_tapped.emit(region_idx))
		t.name = "empty_%d" % i
		grid.add_child(t)

	_add_garrison_row(reg)

	if reg.kept_credits > 0:
		var kept := Look.label("%d captured buildings fit your plan: placing them here is free, at level %d." % [reg.kept_credits, reg.kept_level], Look.FONT_SMALL, Look.ACCENT)
		kept.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		add_child(kept)
	var summary := Look.label(_summary(), Look.FONT_SMALL, Look.DIM)
	summary.name = "summary"
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(summary)


## Campaign: watch a battle here, or send soldiers from next door; or annex.
func _campaign_enemy_actions(reg: Dictionary) -> void:
	var sim = Game.sim
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	var main := Button.new()
	main.custom_minimum_size = Vector2(0, 44)
	main.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if not War.fight_at(sim, region_idx).is_empty():
		main.name = "watch"
		main.text = "Watch the battle"
		main.pressed.connect(func(): battle_tapped.emit(region_idx))
	else:
		main.name = "plan_attack"
		var border: bool = sim.neighbours(region_idx).any(func(n): return sim.owns(n))
		main.text = "Attack" if border else "Not on your border"
		main.disabled = not border
		main.pressed.connect(func(): attack_tapped.emit(region_idx))
	row.add_child(main)
	var annex := Button.new()
	annex.name = "annex"
	annex.custom_minimum_size = Vector2(0, 44)
	annex.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	annex.text = "Annex: talks under way" if sim.annexing(region_idx) else "Annex instead"
	annex.pressed.connect(func(): annex_tapped.emit(region_idx))
	row.add_child(annex)
	add_child(row)


func _add_garrison_row(reg: Dictionary) -> void:
	var sim = Game.sim
	if sim.campaign:
		var crow := HBoxContainer.new()
		crow.add_theme_constant_override("separation", 4)
		var here := Look.label("Soldiers here %s" % Look.num(War.stack(sim, region_idx)), Look.FONT_SIZE)
		here.name = "garrison"
		here.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		crow.add_child(here)
		var fighting: bool = not War.fight_at(sim, region_idx).is_empty()
		var sb := Button.new()
		sb.name = "watch" if fighting else "send"
		sb.text = "Watch the battle" if fighting else "Send troops"
		sb.custom_minimum_size = Vector2(110, 32)
		sb.disabled = not fighting and War.stack(sim, region_idx) < 1.0
		sb.pressed.connect(func():
			if fighting:
				battle_tapped.emit(region_idx)
			else:
				send_from.emit(region_idx))
		crow.add_child(sb)
		add_child(crow)
		return
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	var info := Look.label("Garrison %s" % Look.num(reg.garrison), Look.FONT_SIZE)
	info.name = "garrison"
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(info)
	for pair in [["In 10", 10], ["Out 10", -10]]:
		var bt := Button.new()
		bt.name = "move_in" if pair[1] > 0 else "move_out"
		bt.text = pair[0]
		bt.custom_minimum_size = Vector2(64, 32)
		var n: int = pair[1]
		bt.disabled = (n > 0 and sim.soldiers < 1.0) or (n < 0 and reg.garrison < 1.0)
		bt.pressed.connect(func(): move_soldiers.emit(region_idx, n))
		row.add_child(bt)
	add_child(row)
	for raid in sim.npc_raids:
		if raid.target == region_idx:
			_raid_label = Look.label("", Look.FONT_SIZE, Look.BAD)
			_raid_label.name = "incoming"
			_raid_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			add_child(_raid_label)
			refresh_live()


func _add_battle_bar() -> void:
	_battle_label = Look.label("", Look.FONT_SIZE, Look.ACCENT)
	_battle_label.name = "battle"
	add_child(_battle_label)
	_battle_track = ColorRect.new()
	_battle_track.color = Look.PANEL_HI
	_battle_track.custom_minimum_size = Vector2(0, 8)
	add_child(_battle_track)
	_battle_bar = ColorRect.new()
	_battle_bar.color = Look.ACCENT
	_battle_track.add_child(_battle_bar)
	refresh_live()


## Called a few times a second: moves the battle bar without a full rebuild.
func refresh_live() -> void:
	if _raid_label != null and is_instance_valid(_raid_label):
		for raid in Game.sim.npc_raids:
			if raid.target == region_idx:
				_raid_label.text = _raid_text(raid)
	if _battle_label == null or not is_instance_valid(_battle_label):
		return
	var sim = Game.sim
	var battle: Dictionary = sim.battle_at(region_idx)
	if battle.is_empty():
		return
	var total: float = battle.ends_at - battle.started_at
	var done := clampf((sim.hours - battle.started_at) / total, 0.0, 1.0) if total > 0.0 else 1.0
	var left := int(maxf(0.0, battle.ends_at - sim.hours) * 3600.0)
	_battle_label.text = "Battle: %d attacking · %s left · then %s" % [battle.soldiers, _clock(left), battle.on_capture.to_lower()]
	_battle_bar.size = Vector2(_battle_track.size.x * done, 8)


static func _raid_text(raid: Dictionary) -> String:
	var sim = Game.sim
	var reg: Dictionary = sim.region(raid.target)
	if raid.battle_ends_at < 0.0:
		var left := int(maxf(0.0, raid.warning_ends_at - sim.hours) * 3600.0)
		var auto := (" +%d auto" % sim.reinforcement_for(raid)) if sim.auto_reinforce else " (auto off)"
		return "%s attack in %s: %d vs your %s%s" % [raid.civ.split(" ")[0], _clock(left), raid.force, Look.num(reg.garrison), auto]
	var left2 := int(maxf(0.0, raid.battle_ends_at - sim.hours) * 3600.0)
	return "Defending against %s: %d vs %s, %s left" % [raid.civ.split(" ")[0], raid.force, Look.num(reg.garrison), _clock(left2)]


static func _clock(secs: int) -> String:
	return "%d:%02d" % [secs / 60, secs % 60] if secs < 3600 else "%d:%02d:%02d" % [secs / 3600, (secs / 60) % 60, secs % 60]


func _slot_tile(icon: Control, line1: String, line2: String, line3: String, disabled: bool, on_tap: Callable) -> Button:
	var tile := Button.new()
	tile.custom_minimum_size = Vector2(84, 92)
	tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tile.disabled = disabled
	if on_tap.is_valid():
		tile.pressed.connect(on_tap)
	var box := VBoxContainer.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 4)
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 1)
	tile.add_child(box)
	var icon_row := CenterContainer.new()
	icon_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon_row.add_child(icon)
	box.add_child(icon_row)
	for t in [[line1, Look.FONT_SIZE, Look.TEXT], [line2, Look.FONT_SMALL, Look.DIM], [line3, Look.FONT_SMALL, Look.TEXT]]:
		if t[0] == "":
			continue
		var l := Look.label(t[0], t[1], t[2])
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(l)
	return tile


func _queued_upgrades(id: int) -> int:
	var n := 0
	for q in Game.sim.queue:
		if q.kind == "upgrade" and q.id == id:
			n += 1
	return n


func _terrain_line(reg: Dictionary) -> String:
	var parts: PackedStringArray = ["defense ×%.2f" % reg.defense_mod]
	for k in ["food", "metal", "fuel"]:
		if not is_equal_approx(reg.mult[k], 1.0):
			parts.append("%s ×%.2f" % [k, reg.mult[k]])
	return ", ".join(parts)


func _summary() -> String:
	var totals := {}
	for bd in Game.sim.buildings_in(region_idx):
		var o: Dictionary = Game.sim.building_output(bd)
		totals[o.resource] = totals.get(o.resource, 0.0) + o.amount
	if totals.is_empty():
		return "Nothing built here yet."
	var parts: PackedStringArray = []
	for k in totals:
		parts.append("%s %s" % [Look.rate(totals[k]), k])
	return "This region: " + ", ".join(parts)


static func _short(res: String) -> String:
	return {"citizens": "cit.", "equipment": "equip.", "soldiers": "sold."}.get(res, res)
