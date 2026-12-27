-- Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const gizmos = require("@render/gizmos")
const cube: Script = {}

const COLOR_MAGENTA = Color.fromName("Magenta")

function cube.init(entity: Entity)
	print("hai")
end

function cube.update(entity: Entity, dt: number)
	print("update")
	gizmos.box(entity.Position, Vec3.one, entity.Rotation, COLOR_MAGENTA)
end

function cube.deinit(entity: Entity)
	print("bai")
end

return cube
