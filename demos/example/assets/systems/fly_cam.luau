-- Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.
--!nonstrict

local input = require("@input")

local speed = 1
local yaw, pitch = 0, 0
local RADIANS_PER_PIXEL = 0.01
local PITCH_LIMIT = math.rad(89)

local flyCam: System = {}
flyCam.query = { "FlyCam" }

function flyCam.init()
    world:registerComponent("FlyCam")
end

function flyCam.update(entity: Entity, dt: number)
    local mode = input.getCursorMode()
    if mode == "locked" and input.wasKeyPressed("escape") then 
        input.setCursorMode("normal")
        mode = "normal"
    elseif mode == "normal" and input.wasMouseButtonPressed("left") then
        input.setCursorMode("locked")
        mode = "locked"
    end

    if mode == "locked" then
        const dx, dy = input.getMouseDelta()
        speed = math.max(0, speed + select(-1, input.getScrollDelta()))

        yaw += dx * RADIANS_PER_PIXEL
        pitch = math.clamp(pitch + dy * RADIANS_PER_PIXEL, -PITCH_LIMIT, PITCH_LIMIT)
        
        const rotation = Quat.fromEuler(Vec3.new(pitch, yaw, 0))
        entity.Rotation = rotation
    end

    const move = entity.Rotation:rotate(Vec3.new(
        input.getKeyAxis("d", "a"),
        input.getKeyAxis("space", "leftShift"),
        input.getKeyAxis("w", "s")
    ):scale(dt * speed))
    entity.Position += move
end

function flyCam.deinit()
    print("Deinit")
end

return flyCam
