RIFT.Players = RIFT.Players or {}
RIFT.Players.Cache = {}

RIFT.Players.Entry = RIFT.Players.Entry or {}
RIFT.Players.Entry.__index = RIFT.Players.Entry

RIFT.DB.Migrate([[
    CREATE TABLE IF NOT EXISTS rift_players (
        steam_id VARCHAR(32) NOT NULL PRIMARY KEY,
        active_server_id VARCHAR(32) NULL,
        locked_at DATETIME NULL,
        created_at DATETIME NOT NULL,
        updated_at DATETIME NOT NULL
    )
]])

function RIFT.Players.Get(id)
    return RIFT.Players.Cache[id]
end

function RIFT.Players.GetCharacter(player)
    local cached = RIFT.Players.Cache[player.ID]
    return cached and cached.character
end

function RIFT.Players.FindByCharacterID(characterId)
    for playerId, cached in pairs(RIFT.Players.Cache) do
        if cached.character and cached.character:GetID() == characterId then
            return getPlayerFromID(playerId)
        end
    end
    return nil
end

function RIFT.Players.Lock(steamId, callback)
    RIFT.DB.Handle:prepare([[
        INSERT INTO rift_players (steam_id, active_server_id, locked_at, created_at, updated_at)
        VALUES (:steamId, :serverId, NOW(), NOW(), NOW())
        ON DUPLICATE KEY UPDATE
            active_server_id = :serverId,
            locked_at = NOW(),
            updated_at = NOW()
    ]], {
        steamId = steamId,
        serverId = RIFT.Meta.ServerId
    }, callback)
end

function RIFT.Players.Release(steamId, callback)
    RIFT.DB.Handle:prepare([[
        UPDATE rift_players
        SET active_server_id = NULL, locked_at = NULL, updated_at = NOW()
        WHERE steam_id = :steamId AND active_server_id = :serverId
    ]], {
        steamId = steamId,
        serverId = RIFT.Meta.ServerId
    }, function(success, err, affectedRows)
        if callback then
            callback(success and affectedRows > 0, err)
        end
    end)
end

local TRANSFER_FAILED = "Failed to transfer you to that server. Please try again."

function RIFT.Players.TransferTo(player, address, title, callback)
    local steamId = player:GetSteamID()

    RIFT.Players.Release(steamId, function(success, err)
        if not success then
            RIFT.Log.Warning("Players", "Failed to release player %s before transfer: %s", steamId, tostring(err))
            if callback then callback(false, TRANSFER_FAILED) end
            return
        end

        local redirected = R3.Redirect(player, address, title)
        if callback then callback(redirected, not redirected and TRANSFER_FAILED or nil) end
    end)
end

function RIFT.Players.OnJoin(player)
    local steamId = player:GetSteamID()
    RIFT.Players.Cache[player.ID] = setmetatable({ steamId = steamId }, RIFT.Players.Entry)

    RIFT.Players.Lock(steamId, function(success, err)
        if success then
            RIFT.Hooks.Run("playerLocked", player, steamId)
        else
            RIFT.Log.Warning("Players", "Failed to lock player %s: %s", steamId, tostring(err))
            RIFT.Notify.Error(player, "Failed to initialize your character session. Please reconnect.")
        end
    end)
end
on("player_join", RIFT.Players.OnJoin)

function RIFT.Players.OnQuit(id)
    local cached = RIFT.Players.Cache[id]
    RIFT.Players.Cache[id] = nil
    if not cached then return end

    RIFT.Players.Release(cached.steamId, function(success, err)
        if success then
            RIFT.Hooks.Run("playerReleased", cached.steamId, cached)
        elseif err then
            RIFT.Log.Warning("Players", "Failed to release player %s: %s", cached.steamId, tostring(err))
        end
    end)
end
on("player_quit", RIFT.Players.OnQuit)

function RIFT.Players.RegisterConnected()
    for _, player in ipairs(getAllPlayers()) do
        if not RIFT.Players.Cache[player.ID] then
            RIFT.Players.OnJoin(player)
        end
    end
end
