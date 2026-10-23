RIFT.RateLimit = RIFT.RateLimit or {}

local active = {}

function RIFT.RateLimit.Check(key, ms)
    if active[key] then
        return false
    end

    active[key] = true

    setTimer(function()
        active[key] = nil
    end, ms, 1)

    return true
end
