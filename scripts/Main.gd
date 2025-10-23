extends Control

# --- Simple state machine ---
enum GameMode { EXPLORE, COMBAT }
var mode:int = GameMode.EXPLORE

# --- Basic player/run state ---
var hp:int = 10
var inventory:Array[String] = []
var run_seed:int = 0
var rng:RandomNumberGenerator

# --- Event data loaded from JSON ---
var events:Dictionary = {}
var current_event_id:String = ""

# When a choice triggers combat, we store where to go after combat:
var pending_next_after_combat:String = "END"

# --- Node refs ---
@onready var title_label:Label = %Title
@onready var body_label:RichTextLabel = %Body
@onready var choice1_btn:Button = %Choice1
@onready var choice2_btn:Button = %Choice2
@onready var choice3_btn:Button = %Choice3
@onready var hp_label:Label = %HPLabel
@onready var seed_label:Label = %SeedLabel

# Combat UI
@onready var combat_panel:Panel = %CombatPanel
@onready var combat_log:RichTextLabel = %CombatLog
@onready var combat_resolve_btn:Button = %CombatResolveBtn

func _ready() -> void:
	# Mobile-friendly virtual size
	get_tree().root.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	get_tree().root.content_scale_size = Vector2i(1080, 1920)

	# RNG seed
	run_seed = int(Time.get_unix_time_from_system())
	rng = RandomNumberGenerator.new()
	rng.seed = run_seed

	# Load & validate events
	var ok := load_events_json("res://data/events.json")
	if not ok:
		_fatal_ui("Error", "Could not load events.json")
		return
	var v_ok := _validate_events(events)
	if not v_ok:
		_fatal_ui("Invalid Data", "events.json failed validation. Check the Output panel for errors.")
		return

	# Start
	current_event_id = events.get("start_event_id", "")
	if current_event_id == "" or not events["events"].has(current_event_id):
		push_error("Invalid start_event_id; defaulting to first event.")
		current_event_id = _first_event_id_or_empty()

	_update_hud()
	_enter_explore()
	_show_event(current_event_id)

	# Connect explore buttons
	choice1_btn.pressed.connect(func(): _on_choice_pressed(0))
	choice2_btn.pressed.connect(func(): _on_choice_pressed(1))
	choice3_btn.pressed.connect(func(): _on_choice_pressed(2))

	# Combat resolve
	combat_resolve_btn.pressed.connect(_on_combat_resolve)

# ---------- Data load / validate ----------

func load_events_json(path:String) -> bool:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var text := f.get_as_text()
	f.close()
	var result = JSON.parse_string(text)
	if typeof(result) != TYPE_DICTIONARY:
		return false
	events = result
	return true

func _validate_events(data:Dictionary) -> bool:
	var ok := true
	if not data.has("events") or typeof(data["events"]) != TYPE_DICTIONARY:
		push_error("events.json: missing or invalid 'events' dictionary")
		return false
	if not data.has("start_event_id"):
		push_error("events.json: missing 'start_event_id'")
		ok = false
	else:
		var se = str(data["start_event_id"])
		if not data["events"].has(se):
			push_error("events.json: 'start_event_id' does not exist in events: " + se)
			ok = false

	# Per-event checks
	for id in data["events"].keys():
		var e = data["events"][id]
		if typeof(e) != TYPE_DICTIONARY:
			push_error("Event '%s' is not a dictionary" % id)
			ok = false
			continue

		if not e.has("id") or str(e["id"]) != str(id):
			push_error("Event '%s': 'id' missing or does not match key" % id)
			ok = false
		if not e.has("text") or typeof(e["text"]) != TYPE_STRING:
			push_error("Event '%s': missing string 'text'" % id)
			ok = false
		if not e.has("choices") or typeof(e["choices"]) != TYPE_ARRAY:
			push_error("Event '%s': missing array 'choices'" % id)
			ok = false
			continue

		var choices:Array = e["choices"]
		if choices.size() < 1 or choices.size() > 3:
			push_error("Event '%s': choices must be between 1 and 3" % id)
			ok = false

		for i in choices.size():
			var c = choices[i]
			if typeof(c) != TYPE_DICTIONARY:
				push_error("Event '%s' choice %d is not a dict" % [id, i])
				ok = false
				continue
			if not c.has("text") or typeof(c["text"]) != TYPE_STRING:
				push_error("Event '%s' choice %d: missing string 'text'" % [id, i])
				ok = false
			if not c.has("next") or typeof(c["next"]) != TYPE_STRING:
				push_error("Event '%s' choice %d: missing string 'next'" % [id, i])
				ok = false
			if c.has("effects") and typeof(c["effects"]) != TYPE_DICTIONARY:
				push_error("Event '%s' choice %d: 'effects' must be a dict if present" % [id, i])
				ok = false

	return ok

func _first_event_id_or_empty() -> String:
	if events.has("events"):
		for k in events["events"].keys():
			return str(k)
	return ""

# ---------- Explore UI ----------

func _show_event(event_id:String) -> void:
	if mode != GameMode.EXPLORE:
		return

	if not events["events"].has(event_id):
		# End screen
		title_label.text = "The End"
		body_label.text = "Your journey concludes."
		choice1_btn.text = "Restart"
		choice1_btn.disabled = false
		choice2_btn.text = "Quit"
		choice2_btn.disabled = false
		choice3_btn.text = ""
		choice3_btn.disabled = true

# Rebind actions safely (Godot 4 compatible)
		for btn in [choice1_btn, choice2_btn, choice3_btn]:
			# Disconnect any existing pressed connections
			for conn in btn.pressed.get_connections():
				btn.pressed.disconnect(conn.callable)

		# Now connect the new ones
		choice1_btn.pressed.connect(_restart_run)
		choice2_btn.pressed.connect(func(): get_tree().quit())
		return

	current_event_id = event_id
	var e:Dictionary = events["events"][event_id]

	title_label.text = "Adventure"
	body_label.text = e.get("text", "…")

	var choices:Array = e.get("choices", [])

	# Fill 3 buttons dynamically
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
	if mode != GameMode.EXPLORE:
		return
	var e:Dictionary = events["events"].get(current_event_id, {})
	var choices:Array = e.get("choices", [])
	if index < 0 or index >= choices.size():
		return

	var choice:Dictionary = choices[index]
	var effects:Dictionary = choice.get("effects", {})
	var next_id:String = choice.get("next", "END")

	# If this starts combat, enter combat and handle 'next' afterwards
	if effects.get("start_combat", false):
		pending_next_after_combat = next_id
		_apply_effects(effects, true) # apply non-combat parts
		_enter_combat("A foe appears snarling. (Placeholder combat)\n\nTap resolve to continue.")
		return

	# Otherwise normal flow
	_apply_effects(effects)
	_update_hud()
	if next_id == "END":
		_show_event("__end__")
	else:
		_show_event(next_id)

func _apply_effects(effects:Dictionary, skip_combat_flag:bool=false) -> void:
	# hp delta
	if effects.has("hp"):
		hp += int(effects["hp"])
		hp = clamp(hp, 0, 99)

	# add item
	if effects.has("add_item"):
		var item:String = str(effects["add_item"])
		if not inventory.has(item):
			inventory.append(item)

	# Start combat handled elsewhere. We can append a small note in explore mode.
	if effects.get("start_combat", false) and not skip_combat_flag and mode == GameMode.EXPLORE:
		body_label.text += "\n\n[i]Combat would start here.[/i]"

func _restart_run() -> void:
	hp = 10
	inventory.clear()
	run_seed = int(Time.get_unix_time_from_system())
	rng.seed = run_seed
	_update_hud()
	_enter_explore()
	var start_id:String = events.get("start_event_id", "")
	if start_id == "" or not events["events"].has(start_id):
		start_id = _first_event_id_or_empty()
	_show_event(start_id)

func _update_hud() -> void:
	hp_label.text = "HP: %d" % hp
	seed_label.text = "Seed: %d" % run_seed

func _fatal_ui(title:String, msg:String) -> void:
	title_label.text = title
	body_label.text = msg
	for b in [choice1_btn, choice2_btn, choice3_btn]:
		b.disabled = true

# ---------- Combat placeholder ----------

func _enter_explore() -> void:
	mode = GameMode.EXPLORE
	%Margin.visible = true
	combat_panel.visible = false

func _enter_combat(opening_text:String) -> void:
	mode = GameMode.COMBAT
	%Margin.visible = false
	combat_panel.visible = true
	combat_log.text = opening_text
	_update_hud()

func _on_combat_resolve() -> void:
	if mode != GameMode.COMBAT:
		return

	# Simple placeholder: take 0–3 damage, then continue
	var dmg:int = rng.randi_range(0, 3)
	hp = clamp(hp - dmg, 0, 99)
	_update_hud()

	# Continue to pending next or end
	_enter_explore()
	if pending_next_after_combat == "END":
		_show_event("__end__")
	else:
		_show_event(pending_next_after_combat)
