extends Control

#region === ENUMERACIONES Y VARIABLES GLOBALES ===

enum DrawMode { NONE, SERIES, BUCKET, ERASE }

var atlas_coords = {} # Se cargará desde archivo externo
var main_tile_ids = [] # IDs principales para el selector

var selected_tile_id = 0
var name_map: String = ""
var map_width: int = 0
var map_height: int = 0
var draw_mode: DrawMode = DrawMode.SERIES
var map_data: Array = []
var bucket_mode: bool = false

var pending_action = null
var entered_panel = false
var width : int = 64
var height : int = 64
var undo_stack := []
var redo_stack := []
var event_editor_visible := false
var cell_events := {}

#endregion

#region === CARGA DE ATLAS DESDE JSON EXTERNO ===

func load_atlas_coords(path: String) -> Dictionary:
	var file = FileAccess.open(path, FileAccess.READ)
	if not file:
		push_error("No se pudo abrir el archivo de atlas: %s" % path)
		return {}
	var data = file.get_as_text()
	var json = JSON.new()
	var err = json.parse(data)
	if err != OK:
		push_error("Error al parsear JSON del atlas: %s" % path)
		return {}
	var dict = json.data
	for k in dict.keys():
		dict[k].coord = Vector2i(dict[k].coord[0], dict[k].coord[1])
		dict[k].minimap_color = Color(dict[k].minimap_color[0], dict[k].minimap_color[1], dict[k].minimap_color[2])
	return dict

#endregion

#region === INICIALIZACIÓN Y CONEXIONES ===

func _ready() -> void:
	atlas_coords = load_atlas_coords("res://resources/grass_exterior.json")
	$Camera2D/HBoxContainer/ItemList.item_selected.connect(_on_item_selected)
	$Camera2D/HBoxContainer/GridContainer/Serie.pressed.connect(_on_draw_series_pressed)
	$Camera2D/HBoxContainer/GridContainer/Click.pressed.connect(_on_paint_bucket_pressed)
	$Camera2D/HBoxContainer/GridContainer/Erase.pressed.connect(_on_erase_mode_pressed)
	$Camera2D/ToolBar/VBoxContainer/Save.pressed.connect(_on_save_data)
	$ConfirmationDialog.confirmed.connect(_on_ConfirmationDialog_confirmed)
	$ConfirmationDialog.about_to_popup.connect(_on_ConfirmationDialog_about_to_show)
	$ConfirmationDialog.confirmed.connect(_on_ConfirmationDialog_closed)
	$ConfirmationDialog.get_cancel_button().pressed.connect(_on_ConfirmationDialog_closed)
	$ConfirmationDialog.close_requested.connect(_on_ConfirmationDialog_closed)
	$EventContextMenu.clear()
	$EventContextMenu.add_item("Crear Evento", 0)
	$EventContextMenu.add_item("Editar Evento", 1)
	$EventContextMenu.add_item("Quitar Evento", 2)
	$EventContextMenu.id_pressed.connect(_on_event_context_menu_id_pressed)
	$Camera2D/EventEditorPanel/LineEdit.text = ""
	$Camera2D/EventEditorPanel.set_meta("cell_key", _on_ButtonGuardar_pressed)
	set_process(true)
	set_process_input(true)
	set_process_unhandled_input(true)
	add_list_tilemap()
	_resize_minimap() # Ajuste inicial del minimapa

#endregion

#region === AUTOAJUSTE DEL MINIMAPA AL TAMAÑO DE VENTANA ===

func _notification(what):
	if what == NOTIFICATION_RESIZED:
		_resize_minimap()

func _resize_minimap():
	var viewport_size = get_viewport_rect().size
	var side = min(viewport_size.x, viewport_size.y) * 0.25
	$Camera2D/TextureRect.size = Vector2(side, side)
	$Camera2D/TextureRect.custom_minimum_size = Vector2(side, side)
	# Ejemplo: esquina superior derecha con 20px de margen
	var margin = 20
	$Camera2D/TextureRect.position = Vector2(viewport_size.x - side - margin, margin)

#endregion

#region === UTILIDAD: OBTENER IDS DE VARIANTES ===

func get_variant_ids() -> Dictionary:
	var variants := {}
	for key in atlas_coords.keys():
		for v in atlas_coords[key].variants:
			variants[str(v)] = true
	return variants

#endregion

#region === FUNCIÓN PARA ELEGIR VARIANTE SEGÚN PESO ===

func pick_weighted_variant(tile_info, default_id):
	var variants = tile_info.variants
	var weights = tile_info.variant_weights if tile_info.has("variant_weights") else []
	if variants.size() == 0 or weights.size() != variants.size():
		return default_id  # Si no hay variantes o no hay pesos bien definidos, usa el principal

	var rand = randf()
	var acc = 0.0
	for i in range(variants.size()):
		acc += weights[i]
		if rand < acc:
			return variants[i]
	return variants[-1]  # fallback

#endregion

#region === BLOQUEO DE CÁMARA POR CONFIRMATIONDIALOG ===

func _on_ConfirmationDialog_about_to_show():
	$Camera2D.camera_enabled = false

func _on_ConfirmationDialog_closed():
	$Camera2D.camera_enabled = true

#endregion

#region === ATAJOS DE TECLADO Y ENTRADA ===

func _input(event):
	if event is InputEventKey and event.pressed and not event.echo:
		if event.ctrl_pressed and event.keycode == KEY_S:
			confirm_action("¿Guardar el mapa actual?", _on_save_data)
			return
		if event.ctrl_pressed and event.keycode == KEY_N:
			confirm_action("¿Crear un nuevo mapa? Se perderán los cambios no guardados.", _on_new_map)
			return
		if event.ctrl_pressed and event.keycode == KEY_O:
			confirm_action("¿Abrir un mapa? Se perderán los cambios no guardados.", _on_open_map)
			return
		if event.ctrl_pressed and event.keycode == KEY_Z:
			_undo_action()
			return
		if event.ctrl_pressed and event.keycode == KEY_Y:
			_redo_action()
			return
		if event.keycode == KEY_1:
			_on_draw_series_pressed()
			return
		if event.keycode == KEY_2:
			_on_paint_bucket_pressed()
			return
		if event.keycode == KEY_3:
			_on_erase_mode_pressed()
			return
		if event.keycode == KEY_F4:
			_toggle_event_editor()
			return
	
	if draw_mode == DrawMode.NONE:
		return

	if draw_mode == DrawMode.SERIES:
		if event is InputEventMouseMotion and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			_save_undo_state()
			_draw_at_mouse()
		elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			_save_undo_state()
			_draw_at_mouse()

	elif draw_mode == DrawMode.BUCKET:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			_save_undo_state()
			_flood_fill_at_mouse()
			bucket_mode = false
			draw_mode = DrawMode.SERIES

	elif draw_mode == DrawMode.ERASE:
		if event is InputEventMouseMotion and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			_save_undo_state()
			_erase_at_mouse()
		elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			_save_undo_state()
			_erase_at_mouse()

#endregion

#region === EVENTOS: MENÚ CONTEXTUAL Y PANEL ===

func _on_ButtonGuardar_pressed():
	var cell_key = $Camera2D/EventEditorPanel.get_meta("cell_key")
	var code = $Camera2D/EventEditorPanel/LineEdit.text
	cell_events[cell_key] = code
	$Camera2D/EventEditorPanel.hide()
	showMessage("Evento guardado", 1)

func _on_ButtonCancelar_pressed():
	$Camera2D/EventEditorPanel.hide()

func _unhandled_input(event):
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
		var mouse_pos = get_global_mouse_position()
		var local_pos = $TileMap.to_local(mouse_pos)
		var cell = $TileMap.local_to_map(local_pos)
		var cell_key = "%d_%d" % [cell.x, cell.y]
		$EventContextMenu.set_item_disabled(1, not cell_events.has(cell_key))
		$EventContextMenu.set_item_disabled(2, not cell_events.has(cell_key))
		$EventContextMenu.set_meta("cell_key", cell_key)
		$EventContextMenu.set_position(get_viewport().get_mouse_position())
		$EventContextMenu.popup()

func _on_event_context_menu_id_pressed(id):
	var cell_key = $EventContextMenu.get_meta("cell_key")
	match id:
		0:
			entered_panel = true
			$Camera2D/EventEditorPanel.show()
			$Camera2D/EventEditorPanel/LineEdit.text = ""
			$Camera2D/EventEditorPanel.set_meta("cell_key", cell_key)
		1:
			entered_panel = true
			$Camera2D/EventEditorPanel.show()
			$Camera2D/EventEditorPanel/LineEdit.text = cell_events.get(cell_key, "")
			$Camera2D/EventEditorPanel.set_meta("cell_key", cell_key)
		2:
			cell_events.erase(cell_key)
			showMessage("Evento eliminado", 1)

#endregion

#region === CONFIRMACIONES ===

func confirm_action(msg: String, action_func):
	pending_action = action_func
	$ConfirmationDialog.dialog_text = msg
	$ConfirmationDialog.popup_centered()

func _on_ConfirmationDialog_confirmed():
	if pending_action:
		pending_action.call()
	pending_action = null

#endregion

#region === MODOS DE HERRAMIENTA ===

func _on_draw_series_pressed():
	draw_mode = DrawMode.SERIES
	bucket_mode = false

func _on_paint_bucket_pressed():
	draw_mode = DrawMode.BUCKET
	bucket_mode = true

func _on_erase_mode_pressed():
	draw_mode = DrawMode.ERASE
	bucket_mode = false

#endregion

#region === DIBUJADO, BORRADO Y CUBO ===

func _draw_at_mouse():
	if not entered_panel:
		var mouse_pos = get_global_mouse_position()
		var local_pos = $TileMap.to_local(mouse_pos)
		var cell = $TileMap.local_to_map(local_pos)
		if cell.x >= 0 and cell.x < map_width and cell.y >= 0 and cell.y < map_height:
			if str(selected_tile_id) in atlas_coords:
				var tile_info = atlas_coords[str(selected_tile_id)]
				var tile_id = selected_tile_id
				if tile_info.variants.size() > 0:
					tile_id = pick_weighted_variant(tile_info, selected_tile_id)
					tile_info = atlas_coords[str(tile_id)]
				var layer = tile_info.layer
				var coord = tile_info.coord
				print("Pintando: set_cell(", layer, ",", cell, ", 0, ", coord, ")")
				if layer >= 0 and layer < $TileMap.get_layers_count():
					$TileMap.set_cell(layer, cell, 0, coord)
				if cell.y < map_data.size() and cell.x < map_data[cell.y].size():
					map_data[cell.y][cell.x] = tile_id
				_generate_minimap()
			else:
				push_error("Tile ID no encontrado en atlas_coords")

func _erase_at_mouse():
	var mouse_pos = get_global_mouse_position()
	var local_pos = $TileMap.to_local(mouse_pos)
	var cell = $TileMap.local_to_map(local_pos)
	if map_data.is_empty():
		return
	if cell.y < 0 or cell.y >= map_data.size():
		return
	if cell.x < 0 or cell.x >= map_data[cell.y].size():
		return
	
	# Coloca el tile 1 como "borrado"
	var erase_tile_id = 1
	if str(erase_tile_id) in atlas_coords:
		var tile_info = atlas_coords[str(erase_tile_id)]
		var tile_id = erase_tile_id
		if tile_info.variants.size() > 0:
			tile_id = pick_weighted_variant(tile_info, erase_tile_id)
			tile_info = atlas_coords[str(tile_id)]
		var layer = tile_info.layer
		var coord = tile_info.coord
		if layer >= 0 and layer < $TileMap.get_layers_count():
			$TileMap.set_cell(layer, cell, 0, coord)
		map_data[cell.y][cell.x] = tile_id
		_generate_minimap()
	else:
		push_error("Tile ID 1 no encontrado en atlas_coords")

func _flood_fill_at_mouse():
	var mouse_pos = get_global_mouse_position()
	var local_pos = $TileMap.to_local(mouse_pos)
	var cell = $TileMap.local_to_map(local_pos)
	if cell.x < 0 or cell.x >= map_width or cell.y < 0 or cell.y >= map_height:
		return
	var target_id = map_data[cell.y][cell.x]
	var new_id = selected_tile_id
	if target_id == new_id:
		return
	_flood_fill(cell.x, cell.y, target_id, new_id)
	_generate_minimap()

func _flood_fill(x: int, y: int, target_id: int, new_id: int):
	if target_id == new_id:
		return
	var stack := [Vector2i(x, y)]
	while stack.size() > 0:
		var cell = stack.pop_back()
		var cx = cell.x
		var cy = cell.y
		if cx < 0 or cx >= map_width or cy < 0 or cy >= map_height:
			continue
		if map_data[cy][cx] != target_id:
			continue
		var tile_info = atlas_coords.get(str(new_id), null)
		var tile_id = new_id
		if tile_info and tile_info.variants.size() > 0:
			tile_id = pick_weighted_variant(tile_info, new_id)
			tile_info = atlas_coords[str(tile_id)]
		if tile_info:
			var layer = tile_info.layer
			var coord = tile_info.coord
			if layer >= 0 and layer < $TileMap.get_layers_count():
				$TileMap.set_cell(layer, Vector2i(cx, cy), 0, coord)
		map_data[cy][cx] = tile_id
		stack.append(Vector2i(cx + 1, cy))
		stack.append(Vector2i(cx - 1, cy))
		stack.append(Vector2i(cx, cy + 1))
		stack.append(Vector2i(cx, cy - 1))

#endregion

#region === MINIMAPA ===

func _generate_minimap():
	if map_width <= 0 or map_height <= 0 or map_data.is_empty():
		return
	var scale = 4
	var mini_width = map_width * scale
	var mini_height = map_height * scale
	var image = Image.create(mini_width, mini_height, false, Image.FORMAT_RGB8)
	for y in range(map_height):
		for x in range(map_width):
			var tile_id = map_data[y][x]
			var color = Color(1, 1, 1)
			if str(tile_id) in atlas_coords and atlas_coords[str(tile_id)].has("minimap_color"):
				color = atlas_coords[str(tile_id)].minimap_color
			for dy in range(scale):
				for dx in range(scale):
					image.set_pixel(x * scale + dx, y * scale + dy, color)
	var tex = ImageTexture.create_from_image(image)
	$Camera2D/TextureRect.texture = tex
	$Camera2D/TextureRect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	$Camera2D/TextureRect.stretch_mode = TextureRect.STRETCH_SCALE
	_resize_minimap() # Siempre ajusta el tamaño tras regenerar

#endregion

#region === SELECCIÓN DE TILE ===

func _on_item_selected(index: int) -> void:
	selected_tile_id = main_tile_ids[index]
	print("Seleccionado tile ID: ", selected_tile_id)

func selecteditem(index: int) -> void:
	selected_tile_id = main_tile_ids[index]

#endregion

#region === UNDO / REDO ===

func _save_undo_state():
	undo_stack.append(map_data.duplicate(true))
	if undo_stack.size() > 50:
		undo_stack.pop_front()
	redo_stack.clear()

func _undo_action():
	if undo_stack == []:
		showMessage("Nada que deshacer", 2)
		return
	redo_stack.append(map_data.duplicate(true))
	map_data = undo_stack.pop_back()
	_generate_map_from_data()
	showMessage("Deshacer", 1)
	_generate_minimap()

func _redo_action():
	if redo_stack == []:
		showMessage("Nada que rehacer", 2)
		return
	undo_stack.append(map_data.duplicate(true))
	map_data = redo_stack.pop_back()
	_generate_map_from_data()
	showMessage("Rehacer", 1)
	_generate_minimap()

func _generate_map_from_data():
	generate_map($TileMap, map_data)
	_generate_minimap()

#endregion

#region === GUARDADO, CARGA Y TEMPORAL ===

func _on_save_data():
	if name_map.strip_edges() == "":
		push_error("El nombre del mapa está vacío. No se puede guardar.")
		return
	ensure_maps_folder()
	save_map(name_map, map_width, map_height, $TileMap)

func save_map(nombre: String, width: int, height: int, tilemap: TileMap) -> void:
	ensure_maps_folder()
	var config = ConfigFile.new()
	config.set_value("map", "name_map", nombre)
	config.set_value("map", "width", width)
	config.set_value("map", "height", height)
	var layers_data = {}
	for l in range(tilemap.get_layers_count()):
		var layer_arr = []
		for y in range(height):
			var row = []
			for x in range(width):
				var cell = tilemap.get_cell_source_id(l, Vector2i(x, y))
				if cell == -1:
					row.append(-1)
				else:
					var found_id = -1
					for key in atlas_coords.keys():
						var id = key.to_int()
						var info = atlas_coords[key]
						if info.layer == l and tilemap.get_cell_atlas_coords(l, Vector2i(x, y)) == info.coord:
							found_id = id
							break
					row.append(found_id)
			layer_arr.append(row)
		layers_data[l] = layer_arr
	config.set_value("map", "layers", layers_data)
	var path = "user://Maps/%s" % nombre
	var err = config.save(path)
	if err != OK:
		push_error("Error al guardar el mapa en %s" % path)
	else:
		print("Mapa guardado correctamente en %s" % path)
		showMessage("Mapa %s guardado con exito"%[nombre],3)

func save_temp_map():
	var temp_name = "%s.temp" % name_map
	save_map(temp_name, map_width, map_height, $TileMap)

func load_map(nombre: String) -> Dictionary:
	$Camera2D.position = Vector2(0,0)
	var config = ConfigFile.new()
	var path = nombre
	var err = config.load(path)
	if err != OK:
		push_error("No se pudo cargar el mapa: %s" % path)
		return {}
	var width = config.get_value("map", "width", 0)
	var height = config.get_value("map", "height", 0)
	var layers_data = config.get_value("map", "layers", {})
	var name_map_in_file = config.get_value("map", "name_map", "")
	if width <= 0 or height <= 0 or layers_data.is_empty():
		push_error("Datos del mapa inválidos en: %s" % path)
		return {}
	showMessage("Mapa %s cargado con exito"%[name_map_in_file],3)
	return {
		"width": width,
		"height": height,
		"layers": layers_data,
		"name_map": name_map_in_file
	}

func load_and_generate_map(nombre: String) -> void:
	var map_info = load_map(nombre)
	if map_info.is_empty():
		return
	map_width = map_info.width
	map_height = map_info.height
	name_map = map_info.name_map
	generate_map_from_layers($TileMap, map_info.layers)
	add_list_tilemap()
	_generate_minimap()

func Selected_to_load(path: String) -> void:
	load_and_generate_map(path)

func generate_map_from_layers(tile_map: TileMap, layers_data: Dictionary) -> void:
	$Camera2D/HBoxContainer.show()
	$Camera2D/ToolBar.show()
	$Camera2D.camera_enabled = true
	tile_map.clear()
	for l in layers_data.keys():
		var layer_arr = layers_data[l]
		for y in range(layer_arr.size()):
			for x in range(layer_arr[y].size()):
				var tile_id = layer_arr[y][x]
				if str(tile_id) in atlas_coords:
					var coord = atlas_coords[str(tile_id)].coord
					tile_map.set_cell(int(l), Vector2i(x, y), 0, coord)
				else:
					tile_map.set_cell(int(l), Vector2i(x, y), -1, Vector2i.ZERO)
	_generate_minimap()

#endregion

#region === NUEVO, ABRIR Y UTILIDADES DE MAPA ===
func nuevoproyecto() -> void:
	confirm_action("¿Crear un nuevo mapa? Se perderán los cambios no guardados.", _on_new_map)

func _on_new_map():
	CreateNewMap()

func _on_open_map():
	Abrirmenu()

func ensure_maps_folder():
	var dir = DirAccess.open("user://")
	if not dir.dir_exists("Maps"):
		var err = dir.make_dir_recursive("user://Maps")
		if err != OK:
			push_error("No se pudo crear la carpeta Maps.")

#endregion

#region === INTERFAZ DE USUARIO Y BOTONES ===

func Abrirmenu() -> void:
	$Camera2D/PanelCreador.hide()
	$FileDialog.show()

func CanceledOpen() -> void:
	$FileDialog.hide()
	$Camera2D/PanelCreador.show()

func GenerateNew() -> void:
	$Camera2D.position = Vector2(0,0)
	if width <= 0 or height <= 0:
		print("Dimensiones inválidas")
		return
	map_width = width
	map_height = height
	map_data = generate_empty_map(width, height)
	name_map = $Camera2D/Creator/VBoxContainer/LineEdit.text.strip_edges()
	generate_map($TileMap, map_data)
	$Camera2D/Creator.hide()
	add_list_tilemap()
	_generate_minimap()

func CreateNewMap() -> void:
	$Camera2D/PanelCreador.hide()
	$Camera2D/Creator.show()

func Back() -> void:
	$Camera2D/Creator.hide()
	$Camera2D/PanelCreador.show()

#endregion

#region === GENERACIÓN Y VISUALIZACIÓN DE MAPAS ===

func generate_empty_map(width: int, height: int) -> Array:
	var map_dat = []
	for y in range(height):
		var row = []
		for x in range(width):
			row.append(0)
		map_dat.append(row)
	return map_dat

func generate_map(tile_map: TileMap, map_dat: Array) -> void:
	$Camera2D/HBoxContainer.show()
	$Camera2D/ToolBar.show()
	$Camera2D.camera_enabled = true
	tile_map.clear()
	for y in range(map_dat.size()):
		var row = map_dat[y]
		for x in range(row.size()):
			var tile_id = row[x]
			if str(tile_id) in atlas_coords:
				var tile_info = atlas_coords[str(tile_id)]
				var layer = tile_info.layer
				var coord = tile_info.coord
				if layer >= 0 and layer < tile_map.get_layers_count():
					tile_map.set_cell(layer, Vector2i(x, y), 0, coord)
			else:
				for l in range(tile_map.get_layers_count()):
					tile_map.set_cell(l, Vector2i(x, y), -1, Vector2i.ZERO)
	_generate_minimap()

# SOLO tiles principales en el selector:
func add_list_tilemap() -> void:
	$Camera2D/HBoxContainer/ItemList.clear()
	main_tile_ids.clear()
	var tileset: TileSet = $TileMap.tile_set
	if not tileset:
		push_error("TileSet no encontrado")
		return
	var atlas_source_id = 0
	var atlas_source = tileset.get_source(atlas_source_id) as TileSetAtlasSource
	if not atlas_source:
		push_error("AtlasSource no encontrado")
		return

	var variant_ids = get_variant_ids()
	for key in atlas_coords.keys():
		if variant_ids.has(key):
			continue # No mostrar variantes
		var atlas_coord = atlas_coords[key].coord
		var region: Rect2i = atlas_source.get_tile_texture_region(atlas_coord)
		var atlas_texture: Texture2D = atlas_source.texture
		if not atlas_texture:
			continue
		var atlas_image: Image = atlas_texture.get_image()
		var tile_image: Image = atlas_image.get_region(region)
		var icon_texture := ImageTexture.create_from_image(tile_image)
		$Camera2D/HBoxContainer/ItemList.add_icon_item(icon_texture)
		main_tile_ids.append(key.to_int())
	$Camera2D/HBoxContainer/ItemList.select(0)
	if main_tile_ids.size() > 0:
		selected_tile_id = main_tile_ids[0]

#endregion

#region === MENSAJES TEMPORALES ===

func showMessage(Message, time):
	$Camera2D/Info.text = Message
	await (get_tree().create_timer(time).timeout)
	$Camera2D/Info.text = ""

#endregion

#region === EDITOR DE EVENTOS BÁSICO ===

func _toggle_event_editor():
	event_editor_visible = !event_editor_visible
	$EventEditor.visible = event_editor_visible

func _save_event_text():
	var text = $EventEditor/TextEdit.text
	showMessage("Eventos guardados", 2)

func _load_event_text():
	$EventEditor/TextEdit.text = ""

#endregion

func ToolbarEnter() -> void:
	entered_panel = true
	$Camera2D.camera_enabled = false

func ToolBarExit() -> void:
	entered_panel = false
	$Camera2D.camera_enabled = true

func open() -> void:
	$Camera2D.camera_enabled = false
	_on_open_map()

func _process(_delta: float) -> void:
	var viewport_size = get_viewport().get_visible_rect().size
	$Camera2D/PanelCreador.position =  (viewport_size /2.3)
	$Camera2D/Creator.position =  (viewport_size /2.3)

func _on_option_button_item_selected(index: int) -> void:
	match index:
		0: 
			width = 8
			height = 8
		1:
			width = 16
			height = 16
		2: 
			width = 32
			height = 32
		3:
			width = 64
			height = 64
		4: 
			width = 96
			height = 69
		_:
			width = 64
			height = 64
