RIFT.Items = RIFT.Items or {}

local definitions = {}

function RIFT.Items.Register(uniqueID, definition, quiet)
    definition = definition or {}

    if definitions[uniqueID] and not quiet then
        RIFT.Log.Warning("Items", "'%s' is already registered, overwriting", uniqueID)
    end

    definitions[uniqueID] = definition
end

function RIFT.Items.Unregister(uniqueID)
    definitions[uniqueID] = nil
end

function RIFT.Items.Resolve()
    for uniqueID, definition in pairs(definitions) do
        if definition.Base and not getmetatable(definition) then
            local base = definitions[definition.Base]
            if base then
                setmetatable(definition, { __index = base })
            else
                RIFT.Log.Warning("Items", "'%s' has unknown base '%s'", uniqueID, definition.Base)
            end
        end
    end
end

local function baseIDFor(dir)
    return dir .. "_base"
end

local loadedIDs = {}

-- Registers a batch of item files, replacing old ones provided by the same source - a stable name such as name of the plugin providing it (schema by default)
function RIFT.Items.LoadFiles(source, files)
    local baseDirs = {}
    for path, result in pairs(files) do
        if not result.error then
            local dir, name = path:match("^(.-)([^/]+)$")
            if name == "_base.lua" then
                baseDirs[dir] = true
            end
        end
    end

    local newIDs = {}
    for path, result in pairs(files) do
        local dir, name = path:match("^(.-)([^/]+)$")
        local isBase = name == "_base.lua"
        local uniqueID = isBase and baseIDFor(dir) or name:removeSuffix(".lua")

        if result.error then
            RIFT.Log.Warning("Items", "Failed to load item '%s': %s", uniqueID, tostring(result.error))
        else
            local definition = result.definition
            if isBase then
                definition.IsBase = true
            elseif not definition.Base and baseDirs[dir] then
                definition.Base = baseIDFor(dir)
            end
            definition.Version = result.version or 0

            RIFT.Items.Register(uniqueID, definition, true)
            newIDs[uniqueID] = true
        end
    end

    local previousIDs = loadedIDs[source]
    if previousIDs then
        for uniqueID in pairs(previousIDs) do
            if not newIDs[uniqueID] then
                RIFT.Items.Unregister(uniqueID)
            end
        end
    end
    loadedIDs[source] = newIDs

    RIFT.Items.Resolve()
end

function RIFT.Items.Get(uniqueID)
    return definitions[uniqueID]
end

function RIFT.Items.GetAll()
    return definitions
end

function RIFT.Items.Call(hookName, uniqueID, ...)
    local definition = definitions[uniqueID]
    local fn = definition and definition[hookName]
    if not fn then return end

    local ok, result = pcall(fn, ...)
    if not ok then
        RIFT.Log.Warning("Items", "Error in %s for item '%s': %s", hookName, uniqueID, tostring(result))
        return
    end

    return result
end
