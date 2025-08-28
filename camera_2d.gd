extends Camera2D

#region === VARIABLES EXPORTADAS Y DE CONTROL ===

@export var camera_speed := 600.0  # Velocidad de desplazamiento de la cámara (pixeles/segundo)
@export var edge_margin := 32      # Margen en píxeles desde el borde de la ventana para activar el desplazamiento
var camera_enabled := false        # Si es true, la cámara puede desplazarse

#endregion

#region === PROCESO PRINCIPAL DE MOVIMIENTO ===

# Desplaza la cámara automáticamente si el mouse se acerca a los bordes de la ventana.
func _process(delta):
	if not camera_enabled:
		return

	var viewport_size = get_viewport_rect().size
	var mouse_pos = get_viewport().get_mouse_position()
	var move = Vector2.ZERO

	# Desplazamiento horizontal
	if mouse_pos.x <= edge_margin:
		move.x -= 1
	elif mouse_pos.x >= viewport_size.x - edge_margin:
		move.x += 1

	# Desplazamiento vertical
	if mouse_pos.y <= edge_margin:
		move.y -= 1
	elif mouse_pos.y >= viewport_size.y - edge_margin:
		move.y += 1

	# Aplica el movimiento si corresponde
	if move != Vector2.ZERO:
		global_position += move.normalized() * camera_speed * delta

#endregion
