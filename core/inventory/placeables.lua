local function sendContainerToPlayer(player, container)
    local character = RIFT.Inventory.RequireCharacter(player, "sendContainer")
    if not character then return end

    local canAccess, reason = container:CanAccess(player)
    if not canAccess then
        RIFT.Log.Warning("Inventory", "%s denied access to container #%d (%s): %s",
            player:GetSteamID(), container:GetID(), container:GetType(), reason)
        RIFT.Notify.Warning(player, reason)
        return
    end

    Task.Spawn(function()
        local success, err, ownContainer = Task.Await(character, "GetContainer")
        if not success then
            RIFT.Log.Warning("Inventory", "Failed to load own container for %s: %s", player:GetSteamID(), tostring(err))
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

        local rows, versions = RIFT.Inventory.BuildItemRows(player, ownItems, containerItems)
        local ok = R3.SendContainer(player, container:GetID(), "Container", versions, rows)
        RIFT.Log.Debug("Inventory", "Sent container #%d, %d row(s), %d version(s) to %s (ok=%s)",
            container:GetID(), #rows, #versions, player:GetSteamID(), tostring(ok))
    end)
end

local function createPlaceableContainer(player)
    Task.Spawn(function()
        local success, err, container = Task.Await(RIFT.Containers.Create, { type = "placeable" })
        if not success then
            RIFT.Log.Warning("Inventory", "Failed to create placeable container for %s: %s", player:GetSteamID(), tostring(err))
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
        local success, err, container = Task.Await(RIFT.Containers.Load, containerId)
        if not success then
            RIFT.Log.Warning("Inventory", "requestContainer #%d from %s not found (%s), creating a new one",
                containerId, player:GetSteamID(), tostring(err))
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
        local success, err, container = Task.Await(RIFT.Containers.Load, containerId)
        if not success then
            RIFT.Log.Warning("Inventory", "destroyContainer #%d not found: %s", containerId, tostring(err))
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
