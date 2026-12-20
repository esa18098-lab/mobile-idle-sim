extends SceneTree
const BalanceData := preload("res://scripts/data/balance_data.gd")
const PF := preload("res://scripts/sim/planet_factory.gd")
const War := preload("res://scripts/sim/war.gd")
func _initialize():
	var b := BalanceData.new(); b.load_dir()
	for seed in [1, 2, 3]:
		var sim = PF.new_game(b, seed).sim
		sim.start_campaign()
		print("== seed ", seed)
		var seen := 0
		for sec in range(0, 45 * 60, 10):
			sim.advance(10.0 / 3600.0)
			# simple player: attack the weakest enemy neighbour from the best own region when it has 1.3x needed
			if sec % 30 == 0:
				var best := {}
				for reg in sim.regions:
					if reg.owner != "You" or not War.fight_at(sim, reg.index).is_empty():
						continue
					for n in sim.neighbours(reg.index):
						var t = sim.region(n)
						if t.owner == "You" or not War.fight_at(sim, n).is_empty() or t.owner != "Kharn Clans":
							continue
						var need := (War.stack(sim, n) + War.inbound(sim, n, t.owner)) * War.defense_per_soldier(sim, reg.index, n) * 1.3
						var have := War.stack(sim, reg.index) - (8.0 if reg.index == 1 else 4.0)
						if have >= need and (best.is_empty() or need < best.need):
							best = {"from": reg.index, "to": n, "need": need}
				if not best.is_empty():
					War.send(sim, best.from, best.to, ceili(best.need))
			while seen < sim.events.size():
				var e = sim.events[seen]; seen += 1
				if e.kind in ["march", "enemy_march", "battle_started", "captured", "battle_lost", "raid_lost", "raid_repelled", "war"]:
					print("  %5.1f min  %s" % [e.hours * 60.0, e.text])
		var owned = sim.regions.filter(func(r): return r.owner == "You").map(func(r): return r.index)
		print("  after 45 min: own ", owned, " army ", War.stack(sim, 1))
	quit()
