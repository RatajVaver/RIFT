-- Temporary commands until UI exists

addChatCommand("charcreate", function(player, args)
    local name = args[1]
    if not name then
        RIFT.Notify.Warning(player, "Usage: /charcreate <name>")
        return
    end

    local steamId = player:GetSteamID()
    RIFT.Characters.Create(steamId, name, function(success, error, id)
        if not success then
            RIFT.Notify.Error(player, "Failed to create character: " .. tostring(error))
            return
        end

        RIFT.Characters.Select(player, id, function(success, error)
            if not success then
                RIFT.Notify.Error(player, "Created #" .. id .. " but failed to select it: " .. tostring(error))
                return
            end

            RIFT.Notify.Success(player, string.format("Created and selected character #%d (%s)", id, name))
        end)
    end)
end)

addChatCommand("charlist", function(player, args)
    RIFT.Characters.List(player:GetSteamID(), function(success, error, rows)
        if not success then
            RIFT.Notify.Error(player, "Failed to list characters: " .. tostring(error))
            return
        end

        if #rows == 0 then
            RIFT.Notify.Info(player, "You don't have any characters. Use /charcreate [Name] to create one.")
            return
        end

        local lines = {}
        for _, row in ipairs(rows) do
            table.insert(lines, string.format("#%d %s", row.id, row.name))
        end
        RIFT.Notify.Info(player, table.concat(lines, "\n"))
    end)
end)

addChatCommand("charselect", function(player, args)
    local id = tonumber(args[1])
    if not id then
        RIFT.Notify.Warning(player, "Usage: /charselect [ID] (see /charlist)")
        return
    end

    RIFT.Characters.Select(player, id, function(success, error)
        if not success then
            RIFT.Notify.Error(player, "Failed to select character #" .. id .. ": " .. tostring(error))
            return
        end

        RIFT.Notify.Success(player, "Selected character #" .. id)
    end)
end)
