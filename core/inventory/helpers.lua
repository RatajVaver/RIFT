RIFT.Inventory = RIFT.Inventory or {}

function RIFT.Inventory.RequireCharacter(player, request)
    local character = RIFT.Players.GetCharacter(player)
    if not character then
        RIFT.Log.Debug("Inventory", "%s from %s but no character selected yet, dropping", request, player:GetSteamID())
        RIFT.Notify.Warning(player, "Select a character first.")
    end
    return character
end

function RIFT.Inventory.FindViewer(containerId)
    local container = RIFT.Containers.Get(containerId)
    local characterId = container and container:GetOwnerCharacterID()
    if not characterId then return nil end
    return RIFT.Players.FindByCharacterID(characterId)
end

function RIFT.Inventory.BuildItemRow(item, player)
    local character = RIFT.Players.GetCharacter(player)
    local slotName = character and character:GetEquippedSlot(item)

    return {
        id = item:GetID(),
        template = item:GetItemID(),
        quantity = item:GetQuantity(),
        actions = item:Call("GetActions", player, character) or {},
        details = item:Call("GetDetails", player, character) or {},
        equipped = (slotName and RIFT.Equipment.Slots[slotName]) or 0,
        container = item:GetContainerID()
    }
end

function RIFT.Inventory.BuildItemRows(player, ...)
    local rows, versions, seenTemplates = {}, {}, {}

    for _, items in ipairs({ ... }) do
        for _, item in ipairs(items) do
            local templateId = item:GetItemID()
            if not seenTemplates[templateId] then
                seenTemplates[templateId] = true
                local definition = item:GetDefinition()
                table.insert(versions, definition and definition.Version or 0)
            end
            table.insert(rows, RIFT.Inventory.BuildItemRow(item, player))
        end
    end

    return rows, versions
end

function RIFT.Inventory.DataEquals(a, b)
    if a == b then
        return true
    end

    if type(a) ~= "table" or type(b) ~= "table" then
        return false
    end

    for k, v in pairs(a) do
        if not RIFT.Inventory.DataEquals(v, b[k]) then
            return false
        end
    end

    for k in pairs(b) do
        if a[k] == nil then
            return false
        end
    end

    return true
end

function RIFT.Inventory.StackingRules(itemId)
    local definition = RIFT.Items.Get(itemId) or {}

    local maxStackSize = definition.MaxStackSize
    if not maxStackSize or maxStackSize <= 0 then
        maxStackSize = math.huge
    end

    return definition.Stackable ~= false, maxStackSize
end

-- "key=Display Text" -> "key"
function RIFT.Inventory.ActionKey(action)
    return action:split("=")[1]
end

-- "use" -> "OnUse"
function RIFT.Inventory.ActionHookName(key)
    local name = "On"
    for word in key:gmatch("%a+") do
        name = name .. word:sub(1, 1):upper() .. word:sub(2)
    end
    return name
end

function RIFT.Inventory.IsActionOffered(entry, key, player, character)
    for _, offered in ipairs(entry:Call("GetActions", player, character) or {}) do
        if RIFT.Inventory.ActionKey(offered) == key then
            return true
        end
    end
    return false
end

function RIFT.Inventory.RunHook(hookName, ...)
    Task.Spawn(RIFT.Hooks.Run, hookName, ...)
end
