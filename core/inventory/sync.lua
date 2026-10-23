-- Events to bridge inventory between RIFT and its Workshop mod

local function requireCharacter(player, request)
    local character = RIFT.Players.GetCharacter(player)
    if not character then
        RIFT.Log.Debug("Inventory", "%s from %s but no character selected yet, dropping", request, player:GetSteamID())
    end
    return character
end

local function buildItemRow(item, player)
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

local function buildRows(player, ...)
    local rows, versions, seenTemplates = {}, {}, {}

    for _, items in ipairs({ ... }) do
        for _, item in ipairs(items) do
            local templateId = item:GetItemID()
            if not seenTemplates[templateId] then
                seenTemplates[templateId] = true
                local definition = item:GetDefinition()
                table.insert(versions, definition and definition.Version or 0)
            end
            table.insert(rows, buildItemRow(item, player))
        end
    end

    return rows, versions
end

local function sendInventory(player)
    local character = requireCharacter(player, "requestInventory")
    if not character then return end

    Task.Spawn(function()
        local success, error, container = Task.Await(character, "GetContainer")
        if not success then
            RIFT.Log.Warning("Inventory", "Failed to load container for %s: %s", player:GetSteamID(), tostring(error))
            RIFT.Notify.Error(player, "Failed to load inventory.")
            return
        end

        local results = Task.All({
            function() return Task.Await(RIFT.Inventory.List, container:GetID()) end,
            function() return Task.Await(RIFT.Equipment.Load, character:GetID()) end
        })

        local itemsOk, itemsErr, items = results[1][1], results[1][2], results[1][3]
        local equipOk, equipErr = results[2][1], results[2][2]
        if not itemsOk or not equipOk then
            RIFT.Log.Warning("Inventory", "Failed to list items for container %d: %s", container:GetID(), tostring(itemsErr or equipErr))
            RIFT.Notify.Error(player, "Failed to load inventory.")
            return
        end

        local rows, versions = buildRows(player, items)
        local ok = R3.SendInventory(player, versions, rows)
        RIFT.Log.Debug("Inventory", "Sent %d row(s), %d version(s) to %s (ok=%s)", #rows, #versions, player:GetSteamID(), tostring(ok))
    end)
end
on("R3.requestInventory", sendInventory)

local function sendContainerToPlayer(player, container)
    local character = requireCharacter(player, "sendContainer")
    if not character then return end

    local canAccess, reason = container:CanAccess(player)
    if not canAccess then
        RIFT.Log.Warning("Inventory", "%s denied access to container #%d (%s): %s",
            player:GetSteamID(), container:GetID(), container:GetType(), reason)
        RIFT.Notify.Warning(player, reason)
        return
    end

    Task.Spawn(function()
        local success, error, ownContainer = Task.Await(character, "GetContainer")
        if not success then
            RIFT.Log.Warning("Inventory", "Failed to load own container for %s: %s", player:GetSteamID(), tostring(error))
            RIFT.Notify.Error(player, "Failed to load inventory.")
            return
        end

        local results = Task.All({
            function() return Task.Await(RIFT.Inventory.List, ownContainer:GetID()) end,
            function() return Task.Await(RIFT.Inventory.List, container:GetID()) end,
            function() return Task.Await(RIFT.Equipment.Load, character:GetID()) end
        })

        local ownOk, ownErr, ownItems = results[1][1], results[1][2], results[1][3]
        local containerOk, containerErr, containerItems = results[2][1], results[2][2], results[2][3]
        local equipOk, equipErr = results[3][1], results[3][2]
        if not ownOk or not containerOk or not equipOk then
            RIFT.Log.Warning("Inventory", "Failed to list items for %s / container %d: %s",
                player:GetSteamID(), container:GetID(), tostring(ownErr or containerErr or equipErr))
            RIFT.Notify.Error(player, "Failed to open container.")
            return
        end

        local rows, versions = buildRows(player, ownItems, containerItems)
        local ok = R3.SendContainer(player, container:GetID(), "Container", versions, rows)
        RIFT.Log.Debug("Inventory", "Sent container #%d, %d row(s), %d version(s) to %s (ok=%s)",
            container:GetID(), #rows, #versions, player:GetSteamID(), tostring(ok))
    end)
end

local function createPlaceableContainer(player)
    Task.Spawn(function()
        local success, error, container = Task.Await(RIFT.Containers.Create, { type = "placeable" })
        if not success then
            RIFT.Log.Warning("Inventory", "Failed to create placeable container for %s: %s", player:GetSteamID(), tostring(error))
            RIFT.Notify.Error(player, "Failed to open container.")
            return
        end
        sendContainerToPlayer(player, container)
    end)
end

-- containerId is 0 for a placeable that was never opened
local function requestContainer(player, arguments)
    if not RIFT.RateLimit.Check(player.ID .. ":requestContainer",
            RIFT.Config.Get("inventory.request_container_rate_limit", 250)) then
        return
    end

    local containerId = tonumber(arguments[1]) or 0
    if containerId == 0 then
        createPlaceableContainer(player)
        return
    end

    Task.Spawn(function()
        local success, error, container = Task.Await(RIFT.Containers.Load, containerId)
        if not success then
            RIFT.Log.Warning("Inventory", "requestContainer #%d from %s not found (%s), creating a new one",
                containerId, player:GetSteamID(), tostring(error))
            createPlaceableContainer(player)
            return
        end

        if container:GetType() ~= "placeable" then
            RIFT.Log.Warning("Inventory", "requestContainer #%d from %s is type '%s', not 'placeable', creating a new one",
                containerId, player:GetSteamID(), container:GetType())
            createPlaceableContainer(player)
            return
        end

        sendContainerToPlayer(player, container)
    end)
end
on("R3.requestContainer", requestContainer)

local function destroyContainer(arguments)
    local containerId = tonumber(arguments[1])
    if not containerId then
        RIFT.Log.Warning("Inventory", "malformed destroyContainer")
        return
    end

    Task.Spawn(function()
        local success, error, container = Task.Await(RIFT.Containers.Load, containerId)
        if not success then
            RIFT.Log.Warning("Inventory", "destroyContainer #%d not found: %s", containerId, tostring(error))
            return
        end

        if container:GetType() ~= "placeable" then
            RIFT.Log.Warning("Inventory", "destroyContainer targets non-placeable container #%d (type=%s), ignoring",
                containerId, container:GetType())
            return
        end

        local deleteOk, deleteError = Task.Await(RIFT.Containers.Delete, containerId)
        if not deleteOk then
            RIFT.Log.Warning("Inventory", "Failed to delete container #%d: %s", containerId, tostring(deleteError))
            return
        end
        RIFT.Log.Debug("Inventory", "Destroyed placeable container #%d", containerId)
    end)
end
on("R3.destroyContainer", destroyContainer)

local function findViewer(containerId)
    local container = RIFT.Containers.Get(containerId)
    local characterId = container and container:GetOwnerCharacterID()
    if not characterId then return nil end
    return RIFT.Players.FindByCharacterID(characterId)
end

local function pushItem(entry)
    if not entry then return end

    local player = findViewer(entry:GetContainerID())
    if player then R3.UpdateItem(player, buildItemRow(entry, player)) end
end

for _, hookName in ipairs({ "itemAdded", "itemQuantityChanged", "itemDataChanged", "itemEquipped", "itemUnequipped" }) do
    RIFT.Hooks.Add(hookName, pushItem)
end

RIFT.Hooks.Add("itemRemoved", function(id, containerId)
    local player = findViewer(containerId)
    if player then R3.RemoveItem(player, id) end
end)

-- Placeholder for templates with no registered definition (e.g. removed from schema but still in an old container row)
local UNKNOWN_ITEM_DEFINITION = {
    version = 0,
    name = "Unknown Item",
    description = "Item definition not found!",
    tooltip = "<r>This item's definition is missing or was removed from the server.</>",
    icon = "",
    color = Color(200, 90, 90)
}

local function sendItems(player, templates)
    RIFT.Log.Debug("Inventory", "requestItems from %s for %d template(s)", player:GetSteamID(), #templates)

    for _, templateId in ipairs(templates) do
        local definition = RIFT.Items.Get(templateId)
        local payload = UNKNOWN_ITEM_DEFINITION

        if definition then
            payload = {
                version = definition.Version or 0,
                name = definition.Name or "",
                description = definition.Description or "",
                tooltip = definition.Tooltip or "",
                icon = definition.Icon or "",
                color = definition.Color
            }
        else
            RIFT.Log.Warning("Inventory", "Requested unknown item template '%s', sending stub definition", templateId)
        end

        if not R3.SendItemDefinition(player, templateId, payload) then
            RIFT.Log.Warning("Inventory", "Failed to send definition '%s' to %s", templateId, player:GetSteamID())
        end
    end
end
on("R3.requestItems", sendItems)

-- "key=Display Text" -> "key"
local function actionKey(action)
    return action:split("=")[1]
end

-- "use" -> "OnUse"
local function actionHookName(key)
    local name = "On"
    for word in key:gmatch("%a+") do
        name = name .. word:sub(1, 1):upper() .. word:sub(2)
    end
    return name
end

local function isActionOffered(entry, key, player, character)
    for _, offered in ipairs(entry:Call("GetActions", player, character) or {}) do
        if actionKey(offered) == key then
            return true
        end
    end
    return false
end

local function useItemAction(player, arguments)
    if not RIFT.RateLimit.Check(player.ID .. ":useItemAction",
            RIFT.Config.Get("inventory.action_rate_limit", 150)) then
        return
    end

    local itemId = tonumber(arguments[1])
    local action = arguments[2]
    if not itemId or not action or action == "" then
        RIFT.Log.Warning("Inventory", "Malformed useItemAction from %s", player:GetSteamID())
        return
    end

    local entry = RIFT.Inventory.Get(itemId)
    if not entry then
        RIFT.Log.Warning("Inventory", "useItemAction for unknown item #%d from %s", itemId, player:GetSteamID())
        return
    end

    local character = requireCharacter(player, "useItemAction")
    if not character then return end

    Task.Spawn(function()
        local success, error, container = Task.Await(character, "GetContainer")
        if not success then
            RIFT.Log.Warning("Inventory", "useItemAction failed to load container for %s: %s", player:GetSteamID(), tostring(error))
            return
        end

        if entry:GetContainerID() ~= container:GetID() then
            RIFT.Log.Warning("Inventory", "useItemAction from %s for item #%d outside their container, ignoring",
                player:GetSteamID(), itemId)
            return
        end

        local key = actionKey(action)
        if not isActionOffered(entry, key, player, character) then
            RIFT.Log.Warning("Inventory", "useItemAction '%s' from %s not currently offered for item #%d, ignoring",
                action, player:GetSteamID(), itemId)
            return
        end

        local hookName = actionHookName(key)
        local definition = entry:GetDefinition()
        if not definition or not definition[hookName] then
            RIFT.Log.Warning("Inventory", "Item '%s' offers action '%s' but has no %s handler", entry:GetItemID(), action, hookName)
            return
        end

        entry:Call(hookName, player, character)
    end)
end
on("R3.useItemAction", useItemAction)

-- Moves an item into another container (-1 means the player's own container)
local function transferItem(player, arguments)
    if not RIFT.RateLimit.Check(player.ID .. ":transferItem",
            RIFT.Config.Get("inventory.transfer_rate_limit", 100)) then
        return
    end

    local itemId = tonumber(arguments[1])
    local quantity = tonumber(arguments[2])
    local requestedId = tonumber(arguments[3])

    if not itemId or not quantity or quantity <= 0 or not requestedId then
        RIFT.Log.Warning("Inventory", "Malformed transferItem from %s", player:GetSteamID())
        return
    end

    local entry = RIFT.Inventory.Get(itemId)
    if not entry then
        RIFT.Log.Warning("Inventory", "transferItem for unknown item #%d from %s", itemId, player:GetSteamID())
        return
    end

    local character = requireCharacter(player, "transferItem")
    if not character then return end

    Task.Spawn(function()
        local success, error, ownContainer = Task.Await(character, "GetContainer")
        if not success then
            RIFT.Log.Warning("Inventory", "transferItem failed to load container for %s: %s", player:GetSteamID(), tostring(error))
            RIFT.Notify.Error(player, "Failed to move item.")
            return
        end

        local ownId = ownContainer:GetID()
        local accessId = R3.GetContainerAccess(player)
        local sourceId = entry:GetContainerID()

        if sourceId ~= ownId and sourceId ~= accessId then
            RIFT.Log.Warning("Inventory", "transferItem from %s for item #%d outside their accessible containers, ignoring",
                player:GetSteamID(), itemId)
            return
        end

        local destId
        if requestedId == -1 then
            destId = ownId
        elseif requestedId == accessId then
            destId = accessId
        else
            RIFT.Log.Warning("Inventory", "transferItem from %s targets container #%d that isn't currently accessible, ignoring",
                player:GetSteamID(), requestedId)
            return
        end

        -- An item can't stay worn once it leaves the character's own container.
        local equippedSlot = character:GetEquippedSlot(entry)
        if equippedSlot and destId ~= ownId then
            local unequipOk, unequipErr = Task.Await(RIFT.Equipment.Unequip, character, equippedSlot)
            if not unequipOk then
                RIFT.Log.Warning("Inventory", "transferItem failed to unequip item #%d for %s: %s",
                    itemId, player:GetSteamID(), tostring(unequipErr))
                RIFT.Notify.Error(player, unequipErr or "Failed to move item.")
                return
            end
        end

        local moveOk, moveError, movedEntry, otherEntry, removedId =
            Task.Await(RIFT.Inventory.Move, itemId, quantity, destId)

        if not moveOk then
            RIFT.Log.Warning("Inventory", "transferItem from %s failed for item #%d: %s", player:GetSteamID(), itemId, tostring(moveError))
            RIFT.Notify.Warning(player, moveError or "Could not move item.")
            return
        end

        R3.UpdateItem(player, buildItemRow(movedEntry, player))
        if otherEntry then
            R3.UpdateItem(player, buildItemRow(otherEntry, player))
        end
        if removedId then
            R3.RemoveItem(player, removedId)
        end
    end)
end
on("R3.transferItem", transferItem)
