RIFT.Modules = RIFT.Modules or {}

local loaded = {}

function RIFT.Modules.Load(names)
    for _, name in ipairs(names) do
        if loaded[name] then
            RIFT.Log.Debug("Modules", "Module '%s' already loaded, skipping", name)
        else
            loaded[name] = true

            local ok, err = pcall(function() include("../modules/" .. name .. ".lua") end)
            if ok then
                RIFT.Log.Debug("Modules", "Module loaded '%s'", name)
            else
                RIFT.Log.Error("Modules", "Module failed to load '%s': %s", name, tostring(err))
            end
        end
    end
end
