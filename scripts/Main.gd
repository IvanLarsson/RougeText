extends Control

# --- Modes ---
enum GameMode { EXPLORE, COMBAT, LOOT, MAP, INVENTORY }
var mode:int = GameMode.EXPLORE
var on_end_screen: bool = false

# --- Player/Run state ---
var hp:int = 10
var gold:int = 0
var inventory:Array[String] = []
var run_seed:int = 0
var rng:RandomNumberGenerator

# --- Data ---
var events:Dictionary = {}
var enemies_data:Dictionary = {}
var current_event_id:String = ""
var pending_next_after_combat:String = "END"

# --- Combat state ---
var enemy_id:String = ""
var enemy_name:String = ""
var enemy_hp:int = 0
var enemy_atk_min:int = 1
var enemy_atk_max:int = 3
var enemy_ai:Dictionary = {}
var player_defending:bool = false
var enemy_defending:bool = false

# --- Loot state ---
var loot_gold:int = 0
var loot_item:String = ""

# --- Map state (5x5 grid) ---
const MAP_W:int = 5
const MAP_H:int = 5
const MAP_ORIGIN:Vector2i = Vector2i(2, 2) # start near center
var map_pos:Vector2i = MAP_ORIGIN
var discovered := {} # String keys "x,y" -> true

# Biome -> default enemy pool (ids must exist in enemies.json)
var biome_enemies := {
	"forest": ["wolf", "bandit"],
	"road":   ["bandit", "wolf"],
	"haunted":["ghost"],
	"ruins":  ["bandit", "ghost"]
}

# --- Node refs (Explore/HUD) ---
@onready var title_label:Label = %Title
@onready var body_label:RichTextLabel = %Body
@onready var choice1_btn:Button = %Choice1
@onready var choice2_btn:Button = %Choice2
@onready var choice3_btn:Button = %Choice3
@onready var hp_label:Label = %HPLabel
@onready var seed_label:Label = %SeedLabel
@onready var gold_label:Label = %GoldLabel
@onready var map_btn:Button = %MapBtn
@onready var bag_btn:Button = %BagBtn

# --- Combat UI ---
@onready var combat_panel:Panel = %CombatPanel
@onready var combat_log:RichTextLabel = %CombatLog
@onready var attack_btn:Button = %AttackBtn
@onready var defend_btn:Button = %DefendBtn
@onready var item_btn:Button = %ItemBtn
@onready var flee_btn:Button = %FleeBtn
@onready var player_label:Label = %PlayerLabel
@onready var enemy_label:Label = %EnemyLabel

# --- Loot UI ---
@onready var loot_panel:Panel = %LootPanel
@onready var loot_body:RichTextLabel = %LootBody
@onready var loot_continue_btn:Button = %LootContinueBtn

# --- Map UI ---
@onready var map_panel:Panel = %MapPanel
@onready var map_grid:GridContainer = %MapGrid
@onready var map_close_btn:Button = %MapCloseBtn

# --- Inventory UI ---
@onready var inv_panel:Panel = %InventoryPanel
@onready var inv_list:ItemList = %InvList
@onready var inv_use_btn:Button = %InvUseBtn
@onready var inv_close_btn:Button = %InvCloseBtn

func _ready() -> void:
	# Mobile-friendly virtual size
	get_tree().root.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	get_tree().root.content_scale_size = Vector2i(1080, 1920)

	# RNG
	run_seed = int(Time.get_unix_time_from_system())
	rng = RandomNumberGenerator.new()
	rng.seed = run_seed

	# Load data
	if not load_events_json("res://data/events.json"):
		_fatal_ui("Error", "Could not load events.json"); return
	if not load_enemies_json("res://data/enemies.json"):
		_fatal_ui("Error", "Could not load enemies.json"); return
	if not _validate_events(events):
		_fatal_ui("Invalid Data", "events.json failed validation."); return
	if not _validate_enemies(enemies_data):
		_fatal_ui("Invalid Data", "enemies.json failed validation."); return

	# Start event
	current_event_id = events.get("start_event_id", "")
	if current_event_id == "" or not events["events"].has(current_event_id):
		current_event_id = _first_event_id_or_empty()

	# Map: mark start as discovered
	_discover(map_pos)

	_update_hud()
	_enter_explore()
	_show_event(current_event_id)

	# Explore buttons (one-time)
	choice1_btn.pressed.connect(func(): _on_choice_pressed(0))
	choice2_btn.pressed.connect(func(): _on_choice_pressed(1))
	choice3_btn.pressed.connect(func(): _on_choice_pressed(2))

	# HUD tools
	map_btn.pressed.connect(_open_map)
	bag_btn.pressed.connect(_open_inventory)

	# Combat buttons
	attack_btn.pressed.connect(_on_attack_pressed)
	defend_btn.pressed.connect(_on_defend_pressed)
	item_btn.pressed.connect(_on_item_pressed)
	flee_btn.pressed.connect(_on_flee_pressed)

	# Loot
	loot_continue_btn.pressed.connect(_on_loot_continue)

	# Map
	map_close_btn.pressed.connect(_close_map)

	# Inventory
	inv_close_btn.pressed.connect(_close_inventory)
	inv_use_btn.pressed.connect(_on_inv_use)

# ------------------ Loaders & Validators ------------------
func load_events_json(path:String) -> bool:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null: return false
	var text := f.get_as_text(); f.close()
	var result = JSON.parse_string(text)
	if typeof(result) != TYPE_DICTIONARY: return false
	events = result
	return true

func load_enemies_json(path:String) -> bool:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null: return false
	var text := f.get_as_text(); f.close()
	var result = JSON.parse_string(text)
	if typeof(result) != TYPE_DICTIONARY: return false
	enemies_data = result
	return true

func _validate_events(data:Dictionary) -> bool:
	if not data.has("events") or typeof(data["events"]) != TYPE_DICTIONARY:
		push_error("events.json: missing or invalid 'events'"); return false
	if not data.has("start_event_id"):
		push_error("events.json: missing 'start_event_id'"); return false
	var se = str(data["start_event_id"])
	if not data["events"].has(se):
		push_error("events.json: start_event_id not found: " + se); return false
	return true

func _validate_enemies(data:Dictionary) -> bool:
	if not data.has("enemies") or typeof(data["enemies"]) != TYPE_DICTIONARY:
		push_error("enemies.json: missing 'enemies' dict"); return false
	return true

func _first_event_id_or_empty() -> String:
	if events.has("events"):
		for k in events["events"].keys(): return str(k)
	return ""

# ------------------ Explore ------------------
func _show_event(event_id:String) -> void:
	if mode != GameMode.EXPLORE: return

	if event_id == "__end__" or not events["events"].has(event_id):
		on_end_screen = true
		title_label.text = "The End"
		body_label.text = "Your journey concludes."
		choice1_btn.text = "Restart"; choice1_btn.disabled = false
		choice2_btn.text = "Quit";    choice2_btn.disabled = false
		choice3_btn.text = "";        choice3_btn.disabled = true
		return

	on_end_screen = false
	current_event_id = event_id

	var e:Dictionary = events["events"][event_id]
	var biome:String = e.get("biome", "forest")

	title_label.text = "Adventure"
	body_label.text = e.get("text", "")

	var choices:Array = e.get("choices", [])
	_set_choice_button(choice1_btn, choices, 0)
	_set_choice_button(choice2_btn, choices, 1)
	_set_choice_button(choice3_btn, choices, 2)

func _set_choice_button(btn:Button, choices:Array, idx:int) -> void:
	if idx < choices.size():
		btn.text = str(choices[idx].get("text", ""))
		btn.disabled = false
	else:
		btn.text = ""
		btn.disabled = true

func _on_choice_pressed(index:int) -> void:
	if on_end_screen:
		if index == 0: _restart_run()
		elif index == 1: get_tree().quit()
		return

	if mode != GameMode.EXPLORE: return
	var e:Dictionary = events["events"].get(current_event_id, {})
	var choices:Array = e.get("choices", [])
	if index < 0 or index >= choices.size(): return
	var choice:Dictionary = choices[index]
	var effects:Dictionary = choice.get("effects", {})
	var next_id:String = choice.get("next", "END")

	# Movement (optional)
	if effects.has("move"):
		var mv = effects["move"]
		if typeof(mv) == TYPE_DICTIONARY and mv.has("dx") and mv.has("dy"):
			_map_move(Vector2i(int(mv["dx"]), int(mv["dy"])))

	# Start combat?
	if effects.get("start_combat", false):
		pending_next_after_combat = next_id
		_apply_effects(effects, true) # non-combat side effects
		var forced_enemy_id:String = effects.get("enemy", "")
		_start_combat_biome_aware(forced_enemy_id)
		return

	# Otherwise apply effects and continue
	_apply_effects(effects)
	_update_hud()
	if next_id == "END": _show_event("__end__")
	else: _show_event(next_id)

func _apply_effects(effects:Dictionary, skip_combat_flag:bool=false) -> void:
	if effects.has("hp"):
		hp = clamp(hp + int(effects["hp"]), 0, 99)
	if effects.has("add_item"):
		var item = str(effects["add_item"])
		if not inventory.has(item): inventory.append(item)
	if effects.has("gold"):
		gold = max(gold + int(effects["gold"]), 0)

func _restart_run() -> void:
	hp = 10
	gold = 0
	inventory.clear()
	run_seed = int(Time.get_unix_time_from_system()); rng.seed = run_seed
	# reset map
	map_pos = MAP_ORIGIN
	discovered.clear()
	_discover(map_pos)

	_update_hud()
	_enter_explore()
	var start_id = events.get("start_event_id", "")
	if start_id == "" or not events["events"].has(start_id):
		start_id = _first_event_id_or_empty()
	_show_event(start_id)

func _update_hud() -> void:
	hp_label.text = "HP: %d" % hp
	seed_label.text = "Seed: %d" % run_seed
	gold_label.text = "Gold: %d" % gold

func _fatal_ui(title:String, msg:String) -> void:
	title_label.text = title
	body_label.text = msg
	for b in [choice1_btn, choice2_btn, choice3_btn]:
		b.disabled = true

# ------------------ Mode switches ------------------
func _enter_explore() -> void:
	mode = GameMode.EXPLORE
	%Margin.visible = true
	combat_panel.visible = false
	loot_panel.visible = false
	map_panel.visible = false
	inv_panel.visible = false

func _enter_combat() -> void:
	mode = GameMode.COMBAT
	%Margin.visible = false
	combat_panel.visible = true
	loot_panel.visible = false
	map_panel.visible = false
	inv_panel.visible = false

func _enter_loot() -> void:
	mode = GameMode.LOOT
	%Margin.visible = false
	combat_panel.visible = false
	loot_panel.visible = true
	map_panel.visible = false
	inv_panel.visible = false

func _enter_map() -> void:
	mode = GameMode.MAP
	%Margin.visible = false
	combat_panel.visible = false
	loot_panel.visible = false
	map_panel.visible = true
	inv_panel.visible = false

func _enter_inventory() -> void:
	mode = GameMode.INVENTORY
	%Margin.visible = false
	combat_panel.visible = false
	loot_panel.visible = false
	map_panel.visible = false
	inv_panel.visible = true

# ------------------ Combat (biome-aware) ------------------
func _start_combat_biome_aware(forced_enemy_id:String) -> void:
	# Determine biome from current event (default forest)
	var biome:String = "forest"
	if events["events"].has(current_event_id):
		var e: Dictionary = events["events"][current_event_id] as Dictionary
		biome = str(e.get("biome", "forest"))

	# Pick enemy
	var pick_id = forced_enemy_id
	if pick_id == "" or not enemies_data["enemies"].has(pick_id):
		var pool:Array = biome_enemies.get(biome, [])
		if pool.size() == 0:
			pool = ["wolf"]  # fallback
		pick_id = str(pool[rng.randi_range(0, pool.size() - 1)])

	_start_combat_data_driven(pick_id)

func _start_combat_data_driven(enemy_id_in:String) -> void:
	enemy_id = enemy_id_in
	if not enemies_data["enemies"].has(enemy_id):
		enemy_id = "wolf"
	var e = enemies_data["enemies"][enemy_id]
	enemy_name = str(e.get("name", enemy_id.capitalize()))
	enemy_hp = int(e.get("hp", 6))
	var atk:Array = e.get("atk", [1, 3])
	enemy_atk_min = int(atk[0]); enemy_atk_max = int(atk[1])
	enemy_ai = e.get("ai", { "attack": 1.0 })
	player_defending = false
	enemy_defending = false
	_enter_combat()
	combat_log.text = "[b]%s[/b] appears!\n" % enemy_name
	_update_combat_status()

func _update_combat_status() -> void:
	player_label.text = "You: HP %d" % hp
	enemy_label.text = "%s: HP %d" % [enemy_name, enemy_hp]
	_update_hud()

# --- Player actions ---
func _on_attack_pressed() -> void:
	if mode != GameMode.COMBAT: return
	var dmg = rng.randi_range(2, 5)
	if enemy_defending: dmg = int(dmg / 2)
	enemy_hp -= dmg
	combat_log.append_text("You attack for %d damage!\n" % dmg)
	player_defending = false
	_update_combat_status()
	if enemy_hp <= 0:
		_end_combat(true)
	else:
		await _enemy_turn()

func _on_defend_pressed() -> void:
	if mode != GameMode.COMBAT: return
	player_defending = true
	combat_log.append_text("You brace yourself for the next attack.\n")
	await _enemy_turn()

func _on_item_pressed() -> void:
	if mode != GameMode.COMBAT: return
	if inventory.has("ration"):
		hp = min(hp + 4, 99); inventory.erase("ration")
		combat_log.append_text("You eat a ration (+4 HP).\n")
		_update_combat_status()
		await _enemy_turn()
	elif inventory.has("bomb"):
		var dmg = rng.randi_range(4, 7)
		enemy_hp -= dmg; inventory.erase("bomb")
		combat_log.append_text("You throw a bomb for %d damage!\n" % dmg)
		_update_combat_status()
		if enemy_hp <= 0: _end_combat(true)
		else: await _enemy_turn()
	else:
		combat_log.append_text("No usable items!\n")

func _on_flee_pressed() -> void:
	if mode != GameMode.COMBAT: return
	var success = rng.randf() < 0.5
	if success:
		combat_log.append_text("You flee successfully!\n")
		await get_tree().create_timer(0.5).timeout
		_end_combat(false, true)
	else:
		combat_log.append_text("Failed to flee!\n")
		await _enemy_turn()

# --- Enemy logic ---
func _enemy_turn() -> void:
	await get_tree().create_timer(0.8).timeout
	enemy_defending = false
	var action := _enemy_pick_action(enemy_ai)
	if action == "attack":
		var dmg = rng.randi_range(enemy_atk_min, enemy_atk_max)
		if player_defending: dmg = int(dmg / 2)
		hp -= dmg
		combat_log.append_text("%s attacks for %d damage!\n" % [enemy_name, dmg])
	elif action == "defend":
		enemy_defending = true
		combat_log.append_text("%s takes a defensive stance.\n" % enemy_name)
	else:
		combat_log.append_text("%s snarls menacingly.\n" % enemy_name)
	_update_combat_status()
	if hp <= 0:
		_end_combat(false)
	await get_tree().create_timer(0.8).timeout

func _enemy_pick_action(ai:Dictionary) -> String:
	var keys = ["attack", "defend", "taunt"]
	var weights:Array = []
	var sum_w:float = 0.0
	for k in keys:
		var w = float(ai.get(k, 0.0))
		weights.append(w); sum_w += w
	if sum_w <= 0.0: return "attack"
	var r = rng.randf() * sum_w
	var acc = 0.0
	for i in range(keys.size()):
		acc += weights[i]
		if r <= acc: return keys[i]
	return "attack"

func _end_combat(player_won:bool, fled:bool=false) -> void:
	if player_won:
		combat_log.append_text("You defeated %s!\n" % enemy_name)
		await get_tree().create_timer(1.0).timeout
		_roll_loot(enemy_id)
		_show_loot_panel()
	elif fled:
		combat_log.append_text("You escaped the battle.\n")
		await get_tree().create_timer(1.0).timeout
		_enter_explore()
		if pending_next_after_combat == "END": _show_event("__end__")
		else: _show_event(pending_next_after_combat)
	else:
		combat_log.append_text("You were defeated...\n")
		await get_tree().create_timer(1.0).timeout
		_enter_explore()
		_show_event("__end__")

# ------------------ Loot ------------------
func _roll_loot(e_id:String) -> void:
	loot_gold = rng.randi_range(2, 6)
	var roll = rng.randf()
	if roll < 0.35:
		var items = ["ration", "bomb", "key"]
		loot_item = items[rng.randi_range(0, items.size()-1)]
	else:
		loot_item = ""

func _show_loot_panel() -> void:
	_enter_loot()
	var text := "You find [b]%d gold[/b]." % loot_gold
	if loot_item != "":
		text += "\nYou also find a [b]%s[/b]." % loot_item
	loot_body.text = text

func _on_loot_continue() -> void:
	gold += loot_gold
	if loot_item != "" and not inventory.has(loot_item):
		inventory.append(loot_item)
	loot_gold = 0; loot_item = ""
	_update_hud()
	_enter_explore()
	if pending_next_after_combat == "END": _show_event("__end__")
	else: _show_event(pending_next_after_combat)

# ------------------ Map ------------------
func _open_map() -> void:
	if mode != GameMode.EXPLORE: return
	_enter_map()
	_rebuild_map_grid()

func _close_map() -> void:
	_enter_explore()

func _rebuild_map_grid() -> void:
	# Clear previous tiles
	for c in map_grid.get_children():
		c.queue_free()
	# Build 5x5 tiles
	for y in range(MAP_H):
		for x in range(MAP_W):
			var cr := ColorRect.new()
			cr.custom_minimum_size = Vector2(56, 56)
			var pos := Vector2i(x, y)
			var key := "%d,%d" % [pos.x, pos.y]
			var discovered_here := discovered.has(key)
			var is_current := (pos == map_pos)
			if is_current:
				cr.color = Color(0.2, 0.6, 1.0) # current
			elif discovered_here:
				cr.color = Color(0.4, 0.4, 0.4) # discovered
			else:
				cr.color = Color(0.15, 0.15, 0.15) # fog
			map_grid.add_child(cr)

func _map_move(delta:Vector2i) -> void:
	var np := map_pos + delta
	np.x = clamp(np.x, 0, MAP_W - 1)
	np.y = clamp(np.y, 0, MAP_H - 1)
	map_pos = np
	_discover(map_pos)

func _discover(p:Vector2i) -> void:
	var key := "%d,%d" % [p.x, p.y]
	discovered[key] = true

# ------------------ Inventory ------------------
func _open_inventory() -> void:
	if mode != GameMode.EXPLORE: return
	_enter_inventory()
	_refresh_inventory_ui()

func _close_inventory() -> void:
	_enter_explore()

func _refresh_inventory_ui() -> void:
	inv_list.clear()
	for item in inventory:
		inv_list.add_item(item)

func _on_inv_use() -> void:
	if mode != GameMode.INVENTORY: return
	var idx := inv_list.get_selected_items()
	if idx.size() == 0: return
	var item := inv_list.get_item_text(idx[0])

	if item == "ration":
		hp = min(hp + 3, 99)
		inventory.erase("ration")
		_refresh_inventory_ui()
		_update_hud()
	elif item == "bomb":
		# Out of combat, we won't allow using bombs
		# You could pop a small message; for now do nothing
		pass
	elif item == "key":
		# No generic use yet
		pass
