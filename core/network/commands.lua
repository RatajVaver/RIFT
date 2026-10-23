-- Temporary commands until UI exists

addChatCommand("servers", function(player, arguments)
    local lines = {}
    for id, server in pairs(RIFT.Servers.Cache) do
        table.insert(lines, string.format("%s - %s", id, server.title or id))
    end

    if #lines == 0 then
        RIFT.Notify.Info(player, "No other servers are registered.")
        return
    end

    table.sort(lines)
    RIFT.Notify.Info(player, table.concat(lines, "\n"))
end)

addChatCommand("travel", function(player, arguments)
    local id = arguments[1]
    if not id then
        RIFT.Notify.Warning(player, "Usage: /travel [ID] (see /servers)")
        return
    end

    local server = RIFT.Servers.Get(id)
    if not server then
        RIFT.Notify.Warning(player, "Unknown server '" .. id .. "'. See /servers.")
        return
    end

    RIFT.Players.TransferTo(player, server.address, server.title, function(success, error)
        if not success then
            RIFT.Notify.Error(player, error or "Failed to travel to that server. Please try again.")
        end
    end)
end)
