-- Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const world3d = require("@world3d").getHandle() :: World3D
const windowing = require("@windowing")
const ui = require("@ui")
const assets = require("@assets")

const image_util = require("./modules/image_util")

-- Create window
const window = windowing.createWindow({ title = "summit", size = Vec2.new(1280, 720) })
windowing.setMainWindow(window)
window:Focus()

-- Create a scene inside the world
const scene = world3d:spawnEntity()
scene:addComponent("Scene", {
	environment = {
		ambient = Color.new(0.5, 0.5, 0.5),
		clearColor = Color.fromName("CornflowerBlue"),
	},
})

-- Yay, component modification deeper than one field works!
-- But if you hold the component then access it later, the changes are still visible from that reference.
-- That might be expected, but it should be documented regardless.
const temp = scene.Scene.environment
const tempFinalized = scene.Scene.environment:finalize()
scene.Scene.environment = { ambient = Color.new(0.5, 0.5, 0.5), clearColor = Color.fromName("Red") }
scene.Scene.environment.clearColor = Color.fromName("WhiteSmoke")
print(temp.clearColor)
print(tempFinalized.clearColor)

world3d:registerSystem(assets.load("asset://systems/fly_cam.luau"))
world3d:registerSystem(assets.load("asset://systems/spin.luau"))

const camera = world3d:spawnEntity()
camera:addComponent("Position", Vec3.zero)
camera:addComponent("Rotation", Quat.identity)
camera:addComponent("AudioListener", {})
camera:addComponent("Camera", {})

const cube = world3d:spawnEntity()
cube:setParent(scene)

const floor = world3d:spawnEntity()
cube:setParent(scene)

const light = world3d:spawnEntity()
light:addComponent("Light", {
	color = Color.fromName("White"),
	intensity = 5,
	kind = { point = { radius = 10 } },
})
light:addComponent("Position", Vec3.zero)
light:setParent(scene)

camera:addComponent("Script", assets.load("asset://scripts/camera.luau"))
floor:addComponent("Script", assets.load("asset://scripts/floor.luau"))

print(window.Element)
ui.createElement({
	parent = window.Element,
	renderView = { camera = camera, scene = scene },
	position = Vec2.zero,
	size = { width = "fill", height = "fill" },
})
