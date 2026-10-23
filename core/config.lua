RIFT.Config = RIFT.Config or {}

local values = {}

function RIFT.Config.Set(key, value)
    values[key] = value
end

function RIFT.Config.Get(key, default)
    local value = values[key]
    if value == nil then
        return default
    end
    return value
end

function RIFT.Config.SetAll(overrides)
    for key, value in pairs(overrides) do
        RIFT.Config.Set(key, value)
    end
end
