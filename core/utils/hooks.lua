RIFT.Hooks = RIFT.Hooks or {}

local PREFIX = "R3."

function RIFT.Hooks.Add(name, callback, priority)
    Hook.Add(PREFIX .. name, callback, priority)
end

function RIFT.Hooks.Watch(name, callback, priority)
    Hook.Watch(PREFIX .. name, callback, priority)
end

function RIFT.Hooks.Remove(name, callback)
    Hook.Remove(PREFIX .. name, callback)
end

function RIFT.Hooks.Run(name, ...)
    return Hook.Run(PREFIX .. name, ...)
end

function RIFT.Hooks.Fold(name, initial, combiner, ...)
    return Hook.Fold(PREFIX .. name, initial, combiner, ...)
end
