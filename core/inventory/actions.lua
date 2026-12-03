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

    local character = RIFT.Inventory.RequireCharacter(player, "useItemAction")
    if not character then return end

    Task.Spawn(function()
        local success, err, container = Task.Await(character, "GetContainer")
        if not success then
            RIFT.Log.Warning("Inventory", "useItemAction failed to load container for %s: %s", player:GetSteamID(), tostring(err))
            return
        end

        if entry:GetContainerID() ~= container:GetID() then
            RIFT.Log.Warning("Inventory", "useItemAction from %s for item #%d outside their container, ignoring",
                player:GetSteamID(), itemId)
            return
        end

        local key = RIFT.Inventory.ActionKey(action)
        if not RIFT.Inventory.IsActionOffered(entry, key, player, character) then
            RIFT.Log.Warning("Inventory", "useItemAction '%s' from %s not currently offered for item #%d, ignoring",
                action, player:GetSteamID(), itemId)
            return
        end

        local hookName = RIFT.Inventory.ActionHookName(key)
        local definition = entry:GetDefinition()
        if not definition or not definition[hookName] then
            RIFT.Log.Warning("Inventory", "Item '%s' offers action '%s' but has no %s handler", entry:GetItemID(), action, hookName)
            return
        end

        -- The container load above yields, so the item may have been removed meanwhile
        if RIFT.Inventory.Get(itemId) ~= entry then return end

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

    if RIFT.Trade.IsOffered(itemId) then
        RIFT.Notify.Warning(player, "This item is offered in a trade.")
        return
    end

    local character = RIFT.Inventory.RequireCharacter(player, "transferItem")
    if not character then return end

    Task.Spawn(function()
        local success, err, ownContainer = Task.Await(character, "GetContainer")
        if not success then
            RIFT.Log.Warning("Inventory", "transferItem failed to load container for %s: %s", player:GetSteamID(), tostring(err))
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

        local moveOk, moveError, changed, removed =
            Task.Await(RIFT.Inventory.Transfer, { { id = itemId, quantity = quantity, to = destId } })

        if not moveOk then
            RIFT.Log.Warning("Inventory", "transferItem from %s failed for item #%d: %s", player:GetSteamID(), itemId, tostring(moveError))
            RIFT.Notify.Warning(player, moveError or "Could not move item.")
            return
        end

        -- Hooks only reach a container's owner, and a placeable has none
        for _, changedEntry in ipairs(changed) do
            R3.UpdateItem(player, RIFT.Inventory.BuildItemRow(changedEntry, player))
        end
        for _, removedId in ipairs(removed) do
            R3.RemoveItem(player, removedId)
        end
    end)
end
on("R3.transferItem", transferItem)
