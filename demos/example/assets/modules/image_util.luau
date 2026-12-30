-- Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const assets = require("@assets")
const image_util = {}

-- We don't need to bother keeping track of what objects to release, Lua garbage collects them.
function image_util.cubemapFromCross(path: AssetPath): Asset
	const cross = assets.load(path):expect("image")
	const size = cross.size[2] // 3

	-- +x, -x, +y, -y, +z, -z
	const cells = { { 2, 1 }, { 0, 1 }, { 1, 0 }, { 1, 2 }, { 1, 1 }, { 3, 1 } }
	const stripAsset = assets.createImage(size, size * 6, cross.format)
	const strip = stripAsset:get()

	for i, cell in cells do
		strip:blit(cross, cell[1] * size, cell[2] * size, size, size, 0, (i - 1) * size)
	end

	print(`Strip size: {Vec2.new(unpack(strip.size))}`)
	return stripAsset
end

return image_util
