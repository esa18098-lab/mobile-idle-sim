extends RefCounted
## The live campaign: armies that march between regions, battles fought out
## over time, and opponents that play. The state lives on the sim (marches,
## fights, ai) so it saves with everything else; this file is the rules.
## Pure: no scenes, no clock. Every function takes the sim as `s`.
##
## Battles are the closed-form combat run over time. Both sides fight as
## "power" (attackers count 1 each, defenders def_advantage x terrain x river).
## Power falls by Lanchester's square law:
##     dPa/dt = -k * ed * Pd      dPd/dt = -k * ea * Pa
## With no orders (ea = ed = 1) and k = atanh(weak/strong) / T, the loser runs
## out exactly at the sheet's battle time T with the sheet's survivors. Orders
## change k (speed) and how hard the enemy hits you; reserves add power mid-fight.
## The equations have an exact solution, so a battle is stored as its state at
## one moment and read at any other: catch-up after a day away is exact.

const Combat := preload("res://scripts/sim/combat.gd")

const ORDERS: PackedStringArray = ["", "charge", "hold"]
const AI_THINK_HOURS := 20.0 / 3600.0


# =============================================================================
# Stacks: the soldiers standing in a region
# =============================================================================

## Your capital's stack is the trained army (`soldiers`); everywhere else it's
## the region's garrison.
static func stack(s, idx: int) -> float:
	var reg: Dictionary = s.region(idx)
	if idx == 1 and reg.owner == s.PLAYER:
		return s.soldiers + reg.garrison
	return reg.garrison


static func _add(s, idx: int, n: float) -> void:
	if idx == 1 and s.region(1).owner == s.PLAYER:
		s.soldiers += n
	else:
		s.region(idx).garrison += n


static func _take(s, idx: int, n: float) -> void:
	var reg: Dictionary = s.region(idx)
	if idx == 1 and reg.owner == s.PLAYER:
		var from_g := minf(reg.garrison, n)
		reg.garrison -= from_g
		s.soldiers = maxf(0.0, s.soldiers - (n - from_g))
	else:
		reg.garrison = maxf(0.0, reg.garrison - n)


## Who would defend a region if attacked now: its stack, plus the militia at
## your capital (they never march).
static func defenders(s, idx: int) -> float:
	var n := stack(s, idx)
	if idx == 1 and s.region(1).owner == s.PLAYER:
		n += s.b.num("capital_militia")
	return n


## Soldiers on the move toward a region, by owner.
static func inbound(s, idx: int, owner: String) -> float:
	var n := 0.0
	for m in s.marches:
		if m.to == idx and m.owner == owner:
			n += m.n
	return n


# =============================================================================
# Marching
# =============================================================================

## Minutes to march across one border: slower into rough ground and over rivers.
## Reserves sent into a battle next door are already staged, so they're quicker.
static func march_minutes(s, from: int, to: int) -> float:
	var m: float = s.b.num("march_minutes") * s.region(to).defense_mod
	if s.geography and s.river_share(from, to) >= 0.5:
		m *= s.b.num("march_river_mult")
	if not fight_at(s, to).is_empty():
		m *= s.b.num("reserve_march_share")
	return m


## Why `owner` can't send `n` from one region to another, or "".
static func send_blocker(s, from: int, to: int, n: int, owner: String) -> String:
	if s.region(from).owner != owner:
		return "Not your region"
	if not s.borders(from, to):
		return "Not next door"
	if not fight_at(s, from).is_empty():
		return "Fighting there: order a retreat instead"
	if n < 1:
		return "Send at least one soldier"
	if n > floori(stack(s, from) + 1e-6):
		return "Only %d there" % floori(stack(s, from) + 1e-6)
	var target: Dictionary = s.region(to)
	if target.owner != owner and owner == s.PLAYER and s.annexing(to):
		return "Talks under way"
	return ""


static func send(s, from: int, to: int, n: int, owner: String = "You", on_capture: String = "Occupy") -> bool:
	if send_blocker(s, from, to, n, owner) != "":
		return false
	_take(s, from, n)
	var minutes := march_minutes(s, from, to)
	s.marches.append({"owner": owner, "from": from, "to": to, "n": float(n),
		"started_at": s.hours, "arrives_at": s.hours + minutes / 60.0, "on_capture": on_capture})
	var target: Dictionary = s.region(to)
	if target.owner != owner:
		_declare_war(s, owner, target.owner)
	if owner == s.PLAYER:
		s._log("March %d from %s to %s (%.1f min)" % [n, s.region(from).name, target.name, minutes], "march", to)
	elif target.owner == s.PLAYER:
		s._log("%s march %d on %s" % [owner.split(" ")[0], n, target.name], "enemy_march", to)
	else:
		s._log("%s move %d to %s" % [owner.split(" ")[0], n, target.name], "enemy_move", to)
	return true


static func _arrive(s, m: Dictionary) -> void:
	var reg: Dictionary = s.region(m.to)
	var f := fight_at(s, m.to)
	if not f.is_empty():
		if m.owner == f.att or m.owner == f.def:
			_rebase(s, f)
			if m.owner == f.att:
				f.pa += m.n
			else:
				f.pd += m.n * f.mult
				f.d_total += m.n
			_schedule_end(s, f)
			s._log("%d reserves reach the battle for %s" % [m.n, reg.name], "reserves", m.to)
		else:
			_bounce(s, m)
		return
	if reg.owner == m.owner:
		_add(s, m.to, m.n)
		return
	if m.owner != s.PLAYER and reg.owner != s.PLAYER:
		_bounce(s, m)   # the AI only fights you
		return
	_start_fight(s, m)


## A march that can't go in turns around (instantly, to keep it simple).
static func _bounce(s, m: Dictionary) -> void:
	if s.region(m.from).owner == m.owner:
		_add(s, m.from, m.n)


# =============================================================================
# Battles
# =============================================================================

static func fight_at(s, idx: int) -> Dictionary:
	for f in s.fights:
		if f.region == idx:
			return f
	return {}


## The defense multiplier per defending soldier: def_advantage x terrain,
## and the river when the attack comes over one.
static func defense_per_soldier(s, from: int, to: int) -> float:
	var m: float = s.b.num("def_advantage") * s.region(to).defense_mod
	if s.geography and s.river_share(from, to) >= 0.5:
		m *= 1.0 + s.b.num("river_crossing_defense")
	return m


static func _start_fight(s, m: Dictionary) -> void:
	var reg: Dictionary = s.region(m.to)
	var real := stack(s, m.to)
	var d := defenders(s, m.to)
	if d < 0.5:
		_take(s, m.to, real)
		_win(s, m.to, m.owner, m.n, m.on_capture)
		return
	_take(s, m.to, real)
	var mult := defense_per_soldier(s, m.from, m.to)
	var pa: float = m.n
	var pd: float = d * mult
	var minutes := Combat.battle_minutes(m.n, d, pa, pd, s.b)
	var r := minf(minf(pa, pd) / maxf(pa, pd), 0.999)
	var k := _atanh(r) / maxf(minutes / 60.0, 1e-6)
	var f := {"region": m.to, "att": m.owner, "def": reg.owner, "from": m.from, "mult": mult,
		"pa": pa, "pd": pd, "pa0": pa, "pd0": pd, "k": k, "t0": s.hours, "started_at": s.hours,
		"order_att": "", "order_def": "", "on_capture": m.on_capture, "ends_at": 0.0,
		"militia": d - real, "d_total": d}
	_schedule_end(s, f)
	s.fights.append(f)
	s._log("Battle for %s: %d attack, %d defend" % [reg.name, m.n, d], "battle_started", m.to)


## How fast the fight runs and how hard each side hits, given both orders.
## ea: damage the attacker deals; ed: damage the defender deals.
static func _rates(s, f: Dictionary) -> Dictionary:
	var k: float = f.k
	var ea := 1.0
	var ed := 1.0
	match f.order_att:
		"charge":
			k *= s.b.num("order_charge_speed")
			ed *= s.b.num("order_charge_losses")
		"hold":
			k *= s.b.num("order_hold_speed")
			ed *= s.b.num("order_hold_losses")
	match f.order_def:
		"charge":
			k *= s.b.num("order_charge_speed")
			ea *= s.b.num("order_charge_losses")
		"hold":
			k *= s.b.num("order_hold_speed")
			ea *= s.b.num("order_hold_losses")
	return {"k": k, "ea": ea, "ed": ed}


## Both sides' power `dt` hours after the stored moment (exact).
static func _powers_after(s, f: Dictionary, dt: float) -> Vector2:
	var r := _rates(s, f)
	var w: float = r.k * sqrt(r.ea * r.ed)
	var rho: float = sqrt(r.ed / r.ea)
	var c := cosh(w * dt)
	var sh := sinh(w * dt)
	return Vector2(maxf(0.0, f.pa * c - rho * f.pd * sh), maxf(0.0, f.pd * c - f.pa / rho * sh))


## The battle as it stands now: soldiers left on each side, and morale (0..1).
static func fight_state(s, f: Dictionary) -> Dictionary:
	var p := _powers_after(s, f, minf(s.hours, f.ends_at) - f.t0)
	return {"att": p.x, "def": p.y / f.mult, "att_morale": p.x / maxf(f.pa0, 1e-9),
		"def_morale": p.y / maxf(f.pd0, 1e-9)}


## Move the stored moment to now (before an order or reserves change the fight).
static func _rebase(s, f: Dictionary) -> void:
	var p := _powers_after(s, f, s.hours - f.t0)
	f.pa = p.x
	f.pd = p.y
	f.t0 = s.hours


static func _schedule_end(s, f: Dictionary) -> void:
	var r := _rates(s, f)
	var w: float = r.k * sqrt(r.ea * r.ed)
	var rho: float = sqrt(r.ed / r.ea)
	var x: float
	if f.pa <= 1e-9 or f.pd <= 1e-9:
		x = 0.0
	elif f.pa / (rho * f.pd) < rho * f.pd / f.pa:
		x = f.pa / (rho * f.pd)    # the attacker runs out first
	else:
		x = rho * f.pd / f.pa      # the defender does
	f.ends_at = f.t0 + _atanh(minf(x, 0.9999)) / maxf(w, 1e-9)


static func set_order(s, idx: int, order: String, side: String = "You") -> bool:
	var f := fight_at(s, idx)
	if f.is_empty() or not (order in ORDERS):
		return false
	_rebase(s, f)
	if f.att == side:
		f.order_att = order
	elif f.def == side:
		f.order_def = order
	else:
		return false
	_schedule_end(s, f)
	return true


## Pull your side out: survivors (less what the retreat costs) march to safety
## and the other side takes the field.
static func retreat(s, idx: int, side: String = "You") -> bool:
	var f := fight_at(s, idx)
	if f.is_empty() or not (side == f.att or side == f.def):
		return false
	_rebase(s, f)
	s.fights.erase(f)
	var keep: float = 1.0 - s.b.num("retreat_loss")
	if side == f.att:
		var left: float = f.pa * keep
		if s.region(f.from).owner == side and left >= 0.5:
			s.marches.append({"owner": side, "from": f.region, "to": f.from, "n": left,
				"started_at": s.hours, "arrives_at": s.hours + march_minutes(s, f.region, f.from) / 60.0, "on_capture": "Occupy"})
		_add(s, f.region, f.pd / f.mult * (1.0 - f.militia / maxf(f.d_total, 1e-9)))
		s._log("Retreat from %s: %.0f fall back" % [s.region(idx).name, left], "retreat", idx)
	else:
		var left: float = f.pd / f.mult * keep * (1.0 - f.militia / maxf(f.d_total, 1e-9))
		var to := _fallback(s, idx, side)
		if to > 0 and left >= 0.5:
			s.marches.append({"owner": side, "from": idx, "to": to, "n": left,
				"started_at": s.hours, "arrives_at": s.hours + march_minutes(s, idx, to) / 60.0, "on_capture": "Occupy"})
		s._log("Abandoned %s: %.0f fall back" % [s.region(idx).name, left], "retreat", idx)
		_win(s, idx, f.att, f.pa, f.on_capture)
	return true


## Where retreating defenders go: your neighbouring region with the most soldiers.
static func _fallback(s, idx: int, side: String) -> int:
	var best := -1
	for n in s.neighbours(idx):
		if s.region(n).owner == side and fight_at(s, n).is_empty():
			if best < 0 or stack(s, n) > stack(s, best):
				best = n
	return best


static func _finish_fight(s, f: Dictionary) -> void:
	s.hours = maxf(s.hours, f.ends_at)
	var p := _powers_after(s, f, f.ends_at - f.t0)
	s.fights.erase(f)
	if p.x > p.y:
		_win(s, f.region, f.att, p.x, f.on_capture)
	else:
		_add(s, f.region, p.y / f.mult * (1.0 - f.militia / maxf(f.d_total, 1e-9)))   # the militia's share stays militia
		var reg: Dictionary = s.region(f.region)
		if f.att == s.PLAYER:
			s._log("Lost the battle for %s: %.0f defenders left" % [reg.name, p.y / f.mult], "battle_lost", f.region)
		else:
			var pay: float = f.pa0 * s.b.num("npc_repel_gold_per_attacker")
			s.res.gold += pay
			s._log("Held %s against %s: +%.0f gold" % [reg.name, f.att, pay], "raid_repelled", f.region)


static func _win(s, idx: int, winner: String, survivors: float, on_capture: String) -> void:
	if winner == s.PLAYER:
		s._capture(idx, on_capture)
		_add(s, idx, survivors)
	else:
		s._lose_region(idx, winner, survivors)


# =============================================================================
# Time
# =============================================================================

## Runs the campaign up to `s.hours + dt`, ending marches and battles at the
## moment they're due (in order), then lets the opponents think.
static func advance(s, dt: float) -> void:
	var end: float = s.hours + dt
	while true:
		var due := minf(next_event(s), s._ai_due)
		if due > end + 1e-12:
			break
		s.hours = maxf(s.hours, due)
		_resolve_due(s)
		if s.hours >= s._ai_due - 1e-12:
			s._ai_due += AI_THINK_HOURS
			ai_think(s)
	s.hours = end


static func next_event(s) -> float:
	var t := INF
	for m in s.marches:
		t = minf(t, m.arrives_at)
	for f in s.fights:
		t = minf(t, f.ends_at)
	return t


static func _resolve_due(s) -> void:
	for m in s.marches.duplicate():
		if m.arrives_at <= s.hours + 1e-12 and m in s.marches:
			s.marches.erase(m)
			_arrive(s, m)
	for f in s.fights.duplicate():
		if f.ends_at <= s.hours + 1e-12 and f in s.fights:
			_finish_fight(s, f)


# =============================================================================
# Opponents
# =============================================================================

## A civ goes to war with you when you march on it, or (if it's big enough to
## worry about you) once you hold `ai_war_at_regions` regions.
static func _declare_war(s, a: String, b_name: String) -> void:
	var civ := a if a != s.PLAYER else b_name
	if civ == s.PLAYER or not s.ai.has(civ) or s.ai[civ].war:
		return
	s.ai[civ].war = true
	s.ai[civ].wake_at = s.hours + s.b.num("ai_muster_min") / 60.0   # caught off guard: a first strike lands
	s.ai[civ].next_attack_at = s.ai[civ].wake_at + s.b.num("ai_attack_cooldown_min") / 60.0
	s._log("%s are at war with you" % civ, "war", s.civs[civ].last)


static func at_war(s, civ: String) -> bool:
	return s.ai.has(civ) and s.ai[civ].war and s._civ_hostile(civ) and not s.civ_absorbed(civ)


static func _civ_regions(s, civ: String) -> Array:
	var out: Array = []
	for reg in s.regions:
		if reg.owner == civ:
			out.append(reg.index)
	return out


## Soldiers a civ region wants to stand up to what you have next door.
static func _need(s, civ: String, idx: int) -> float:
	var threat := 0.0
	for n in s.neighbours(idx):
		if s.region(n).owner == s.PLAYER:
			threat = maxf(threat, stack(s, n) + inbound(s, idx, s.PLAYER))
	return threat * s.b.num("ai_defense_margin") / defense_per_soldier(s, 0, idx) if threat > 0.0 else s.b.num("ai_min_garrison")


static func ai_think(s) -> void:
	var held := 0
	for reg in s.regions:
		if reg.owner == s.PLAYER:
			held += 1
	for civ in s.ai:
		if s.civ_absorbed(civ):
			continue
		var st: Dictionary = s.ai[civ]
		if not st.war and held >= int(s.b.num("ai_war_at_regions")) and s._civ_hostile(civ):
			_declare_war(s, civ, s.PLAYER)
		_recruit(s, civ, st)
		if s.hours < st.get("wake_at", 0.0) - 1e-9:   # (tolerance: saves round the 17th digit)
			continue
		_reinforce(s, civ)
		if s.online and at_war(s, civ) and s.hours >= st.next_attack_at - 1e-9:
			if _attack(s, civ):
				st.next_attack_at = s.hours + s.b.num("ai_attack_cooldown_min") / 60.0


## Recruits gather at the civ's capital (or its biggest region if that fell),
## up to a cap that grows with the land it holds.
static func _recruit(s, civ: String, st: Dictionary) -> void:
	var owned := _civ_regions(s, civ)
	if owned.is_empty():
		st.last_recruit = s.hours
		return
	var dt: float = s.hours - st.last_recruit
	st.last_recruit = s.hours
	var total := 0.0
	var cap := 0.0
	for idx in owned:
		total += stack(s, idx)
		cap += Combat.region_garrison(idx, s.b) * s.b.num("ai_army_cap_mult")
	for m in s.marches:
		if m.owner == civ:
			total += m.n
	var n := minf(s.b.num("ai_recruit_per_region_hr") * owned.size() * dt, maxf(0.0, cap - total))
	if n <= 0.0:
		return
	var home: int = s.civs[civ].last
	if s.region(home).owner != civ:
		home = owned[0]
		for idx in owned:
			if stack(s, idx) > stack(s, home):
				home = idx
	_add(s, home, n)


## Move spare soldiers one border toward the regions that need them most.
static func _reinforce(s, civ: String) -> void:
	for idx in _civ_regions(s, civ):
		if not fight_at(s, idx).is_empty():
			continue
		var spare: float = stack(s, idx) - _need(s, civ, idx)
		if spare < 2.0:
			continue
		var worst := -1
		var worst_gap := 0.0
		for n in s.neighbours(idx):
			if s.region(n).owner != civ:
				continue
			var gap: float = _need(s, civ, n) - stack(s, n) - inbound(s, n, civ)
			if not fight_at(s, n).is_empty():
				gap += s.b.num("ai_min_garrison") * 4.0   # a battle next door: send help
			if gap > worst_gap:
				worst = n
				worst_gap = gap
		var n := floori(minf(spare, worst_gap))
		if worst > 0 and n >= maxi(3, roundi(stack(s, idx) * 0.2)):   # no shuffling handfuls about
			send(s, idx, worst, n, civ)


## Strike your weakest region next door when the odds are good, retaking its
## own land first. Returns true if it launched an attack.
static func _attack(s, civ: String) -> bool:
	var best := {}
	var best_score := -INF
	for idx in _civ_regions(s, civ):
		if not fight_at(s, idx).is_empty():
			continue
		var spare: float = stack(s, idx) - s.b.num("ai_min_garrison")
		for n in s.neighbours(idx):
			var target: Dictionary = s.region(n)
			if target.owner != s.PLAYER or not fight_at(s, n).is_empty():
				continue
			var need: float = (defenders(s, n) + inbound(s, n, s.PLAYER)) * defense_per_soldier(s, idx, n) * s.b.num("attack_margin")
			if ceili(maxf(need, 1.0)) > spare:
				continue
			var send_n := mini(floori(spare), ceili(maxf(need * 1.6, 3.0)))   # come in strong, not just enough
			var score: float = spare / send_n + (1.0 if target.civ == civ else 0.0)
			if score > best_score:
				best_score = score
				best = {"from": idx, "to": n, "n": send_n}
	if best.is_empty():
		return false
	return send(s, best.from, best.to, best.n, civ)


static func _atanh(x: float) -> float:
	return 0.5 * log((1.0 + x) / (1.0 - x))
