RIFT.Containers = RIFT.Containers or {}
RIFT.Containers.Cache = {}

RIFT.Containers.Entry = RIFT.Containers.Entry or {}
RIFT.Containers.Entry.__index = RIFT.Containers.Entry

-- Type is free-form string (e.g. character, placeable, clan)
-- NULL owner means a freestanding container (chest, vendor)
RIFT.DB.Migrate([[
    CREATE TABLE IF NOT EXISTS rift_containers (
        id INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
        type VARCHAR(32) NOT NULL DEFAULT 'virtual',
        owner_character_id INT NULL,
        created_at DATETIME NOT NULL,
        FOREIGN KEY (owner_character_id) REFERENCES rift_characters(id) ON DELETE CASCADE
    )
]])

local function cacheEntry(id, containerType, ownerCharacterId)
    local container = setmetatable({
        id = id,
        type = containerType,
        ownerCharacterId = ownerCharacterId
    }, RIFT.Containers.Entry)

    RIFT.Containers.Cache[id] = container
    return container
end

function RIFT.Containers.Get(id)
    return RIFT.Containers.Cache[id]
end

function RIFT.Containers.Entry:GetID()
    return self.id
end

function RIFT.Containers.Entry:GetType()
    return self.type
end

function RIFT.Containers.Entry:GetOwnerCharacterID()
    return self.ownerCharacterId
end

function RIFT.Containers.Entry:CanAccess(player)
    if self.type == "character" then
        local character = RIFT.Players.GetCharacter(player)
        if not character or character:GetID() ~= self.ownerCharacterId then
            return false, "This is not your inventory."
        end
    end

    local denyReason = RIFT.Hooks.Run("canAccessContainer", self, player)
    if denyReason then
        return false, denyReason
    end

    return true
end

function RIFT.Containers.Entry:AddItem(itemId, options, callback)
    RIFT.Inventory.Add(self.id, itemId, options, callback)
end

function RIFT.Containers.Entry:TakeItem(itemId, quantity, callback)
    RIFT.Inventory.Take(self.id, itemId, quantity, callback)
end

function RIFT.Containers.Create(options, callback)
    options = options or {}

    local containerType = options.type
    if not containerType then
        RIFT.Log.Warning("Containers", "Create() called without a type, defaulting to 'virtual'")
        containerType = "virtual"
    end

    RIFT.DB.Handle:prepare("INSERT INTO rift_containers (type, owner_character_id, created_at) VALUES (:type, :ownerCharacterId, NOW())", {
        type = containerType,
        ownerCharacterId = options.ownerCharacterId or NULL
    }, function(success, err, insertId)
        if not success then
            callback(false, err)
            return
        end

        callback(true, nil, cacheEntry(insertId, containerType, options.ownerCharacterId))
    end)
end

function RIFT.Containers.Delete(id, callback)
    RIFT.DB.Handle:prepare("DELETE FROM rift_containers WHERE id = :id", { id = id },
        function(success, err, affected)
            local deleted = success and affected > 0
            if deleted then
                local container = RIFT.Containers.Cache[id]
                RIFT.Containers.Cache[id] = nil
                if container then
                    RIFT.Hooks.Run("containerUnloaded", container)
                end
            end
            if callback then
                callback(deleted, not deleted and (err or "Container not found.") or nil)
            end
        end)
end

function RIFT.Containers.Load(id, callback)
    local cached = RIFT.Containers.Cache[id]
    if cached then
        callback(true, nil, cached)
        return
    end

    RIFT.DB.Handle:prepare("SELECT id, type, owner_character_id FROM rift_containers WHERE id = :id", {
        id = id
    }, function(success, err, rows)
        if not success then
            callback(false, err)
            return
        end

        local row = rows[1]
        if not row then
            callback(false, "Container not found.")
            return
        end

        callback(true, nil, cacheEntry(row.id, row.type, row.owner_character_id))
    end)
end

RIFT.Hooks.Add("characterUnloaded", function(character)
    local characterId = character:GetID()
    for id, container in pairs(RIFT.Containers.Cache) do
        if container.ownerCharacterId == characterId then
            RIFT.Containers.Cache[id] = nil
            RIFT.Hooks.Run("containerUnloaded", container)
        end
    end
end)
