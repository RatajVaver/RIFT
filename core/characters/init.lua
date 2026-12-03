RIFT.Characters = RIFT.Characters or {}
RIFT.Characters.Cache = {}

RIFT.Characters.Entry = RIFT.Characters.Entry or {}
RIFT.Characters.Entry.__index = RIFT.Characters.Entry

local variables = {}

RIFT.DB.Migrate([[
    CREATE TABLE IF NOT EXISTS rift_characters (
        id INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
        steam_id VARCHAR(32) NOT NULL,
        name VARCHAR(64) NOT NULL,
        created_at DATETIME NOT NULL,
        updated_at DATETIME NOT NULL,
        last_played_at DATETIME NULL,
        deleted_at DATETIME NULL,
        UNIQUE KEY idx_rift_characters_name (name),
        INDEX idx_rift_characters_steam_id (steam_id)
    )
]])

RIFT.DB.Migrate([[
    CREATE TABLE IF NOT EXISTS rift_character_data (
        character_id INT NOT NULL,
        `key` VARCHAR(64) NOT NULL,
        value TEXT NULL,
        PRIMARY KEY (character_id, `key`),
        FOREIGN KEY (character_id) REFERENCES rift_characters(id) ON DELETE CASCADE
    )
]])

local function disallowedNameCharacters()
    local allowed = "%a"

    if RIFT.Config.Get("characters.name_allow_digits", false) then
        allowed = allowed .. "%d"
    end

    if RIFT.Config.Get("characters.name_allow_spaces", true) then
        allowed = allowed .. " "
    end

    local special = RIFT.Config.Get("characters.name_special_characters", "'-")
    allowed = allowed .. special:gsub("%p", "%%%1")

    return "[^" .. allowed .. "]"
end

local function validateName(name)
    if type(name) ~= "string" then
        return nil, "Invalid name"
    end

    local trimmed = name:trim()

    local minLength = RIFT.Config.Get("characters.name_min_length", 3)
    local maxLength = RIFT.Config.Get("characters.name_max_length", 32)
    if #trimmed < minLength or #trimmed > maxLength then
        return nil, string.format("Name must be between %d and %d characters", minLength, maxLength)
    end

    if trimmed:find(disallowedNameCharacters()) then
        return nil, "Name contains disallowed characters"
    end

    local hookReason = RIFT.Hooks.Run("validateCharacterName", trimmed)
    if hookReason then
        return nil, hookReason
    end

    return trimmed
end

-- Declares a character variable and generates Get<Alias>/Set<Alias> accessors ("sub_class" -> GetSubClass)
-- Options: default, validate, alias, column.
--
-- Values are stored as JSON in `rift_character_data` by default.
-- If `column` is set to an SQL type (e.g. "INT NOT NULL DEFAULT 0"), the value gets its own column on `rift_characters` instead.
function RIFT.Characters.RegisterVariable(key, options)
    options = options or {}
    variables[key] = options

    if options.column then
        RIFT.DB.Migrate("ALTER TABLE `rift_characters` ADD COLUMN IF NOT EXISTS `" .. key .. "` " .. options.column)
    end

    local methodName = options.alias or key:gsub("^%l", string.upper):gsub("_(%l)", string.upper)
    local getter, setter = "Get" .. methodName, "Set" .. methodName

    if RIFT.Characters.Entry[getter] or RIFT.Characters.Entry[setter] then
        RIFT.Log.Warning("Characters",
            "variable '%s' would overwrite existing %s/%s, skipping accessor generation",
            key, getter, setter)
        return
    end

    RIFT.Characters.Entry[getter] = function(self)
        return self:Get(key)
    end

    RIFT.Characters.Entry[setter] = function(self, value, callback)
        return self:Set(key, value, callback)
    end
end

local function hasColumn(key)
    local definition = variables[key]
    return definition ~= nil and definition.column ~= nil
end

function RIFT.Characters.Get(id)
    return RIFT.Characters.Cache[id]
end

function RIFT.Characters.Entry:GetID()
    return self.id
end

function RIFT.Characters.Entry:GetOwner()
    return self.steamId
end

function RIFT.Characters.Entry:GetName()
    return self.name
end

function RIFT.Characters.Entry:GetContainer(callback)
    if self.containerId then
        RIFT.Containers.Load(self.containerId, callback)
        return
    end

    RIFT.DB.Handle:prepare("SELECT id FROM rift_containers WHERE owner_character_id = :id AND `type` = 'character'", {
        id = self.id
    }, function(success, err, rows)
        if not success then
            callback(false, err)
            return
        end

        local row = rows[1]
        if not row then
            callback(false, "Character has no container")
            return
        end

        self.containerId = row.id
        RIFT.Containers.Load(row.id, callback)
    end)
end

function RIFT.Characters.Entry:Get(key)
    local value
    if hasColumn(key) then
        value = self.columns[key]
    else
        value = self.data[key]
    end

    if value == nil and variables[key] then
        return variables[key].default
    end
    return value
end

function RIFT.Characters.Entry:Set(key, value, callback)
    local definition = variables[key]
    if definition and definition.validate and not definition.validate(value) then
        if callback then callback(false, "Invalid value") end
        return
    end

    local oldValue = self:Get(key)
    local sql, params

    if hasColumn(key) then
        self.columns[key] = value
        sql = "UPDATE rift_characters SET `" .. key .. "` = :value WHERE id = :id"
        params = { id = self.id, value = value }
    else
        self.data[key] = value
        sql = [[
            INSERT INTO rift_character_data (character_id, `key`, value)
            VALUES (:id, :key, :value)
            ON DUPLICATE KEY UPDATE value = :value
        ]]
        params = { id = self.id, key = key, value = JSON.stringify(value) }
    end

    RIFT.DB.Handle:prepare(sql, params, function(success, err)
        if not success then
            RIFT.Log.Warning("Characters", "Failed to save character %d variable '%s': %s", self.id, key, tostring(err))
        end
        if callback then callback(success, not success and "Failed to save character. Please try again." or nil) end
    end)

    RIFT.Hooks.Run("characterVariableChanged", self, key, value, oldValue)
end

function RIFT.Characters.List(steamId, callback)
    RIFT.DB.Handle:prepare([[
        SELECT id, name, created_at, last_played_at
        FROM rift_characters
        WHERE steam_id = :steamId AND deleted_at IS NULL
        ORDER BY last_played_at DESC, created_at DESC
    ]], { steamId = steamId }, callback)
end

function RIFT.Characters.Create(steamId, name, callback)
    local trimmedName, reason = validateName(name)
    if not trimmedName then
        callback(false, reason)
        return
    end

    Task.Spawn(function()
        local success, err, rows = Task.Await(RIFT.Characters.List, steamId)
        if not success then
            RIFT.Log.Warning("Characters", "Failed to list characters for %s before create: %s",
                steamId, tostring(err))
            callback(false, "Failed to create character. Please try again.")
            return
        end

        if #rows >= RIFT.Config.Get("characters.max_slots", 1) then
            callback(false, "Character slot limit reached")
            return
        end

        local insertOk, insertErr, id = Task.Await(RIFT.DB.Handle, "prepare", [[
            INSERT INTO rift_characters (steam_id, name, created_at, updated_at)
            VALUES (:steamId, :name, NOW(), NOW())
        ]], {
            steamId = steamId,
            name = trimmedName
        })

        if not insertOk then
            local message = "Failed to create character. Please try again."
            if tostring(insertErr):find("idx_rift_characters_name", 1, true) then
                message = "This name is already taken."
            else
                RIFT.Log.Warning("Characters", "Failed to create character '%s' for %s: %s", trimmedName, steamId, tostring(insertErr))
            end
            callback(false, message)
            return
        end

        local containerOk, containerErr = Task.Await(RIFT.Containers.Create, { type = "character", ownerCharacterId = id })
        if not containerOk then
            RIFT.Log.Warning("Characters", "Failed to create container for character %d: %s", id, tostring(containerErr))
        end

        RIFT.Hooks.Run("characterCreated", id, steamId, trimmedName)
        callback(true, nil, id)
    end)
end

local function columnKeys()
    local keys = {}
    for key in pairs(variables) do
        if hasColumn(key) then
            table.insert(keys, key)
        end
    end
    return keys
end

function RIFT.Characters.Load(id, callback)
    local cached = RIFT.Characters.Cache[id]
    if cached then
        callback(true, nil, cached)
        return
    end

    local keys = columnKeys()
    local selected = { "`id`", "`steam_id`", "`name`" }
    for _, key in ipairs(keys) do
        table.insert(selected, "`" .. key .. "`")
    end

    Task.Spawn(function()
        local success, err, rows = Task.Await(RIFT.DB.Handle, "prepare",
            "SELECT " .. table.concat(selected, ", ") .. " FROM `rift_characters` WHERE `id` = :id AND `deleted_at` IS NULL",
            { id = id })

        if not success then
            callback(false, err)
            return
        end

        local row = rows[1]
        if not row then
            callback(false, "Character not found")
            return
        end

        local dataOk, dataErr, dataRows = Task.Await(RIFT.DB.Handle, "prepare",
            "SELECT `key`, `value` FROM `rift_character_data` WHERE `character_id` = :id",
            { id = id })
        if not dataOk then
            callback(false, dataErr)
            return
        end

        local data = {}
        for _, dataRow in ipairs(dataRows) do
            data[dataRow.key] = JSON.parse(dataRow.value)
        end

        local columns = {}
        for _, key in ipairs(keys) do
            columns[key] = row[key]
        end

        local entry = setmetatable({
            id = row.id,
            steamId = row.steam_id,
            name = row.name,
            data = data,
            columns = columns
        }, RIFT.Characters.Entry)

        RIFT.Characters.Cache[id] = entry
        RIFT.Hooks.Run("characterLoaded", entry)
        callback(true, nil, entry)
    end)
end

function RIFT.Characters.Unload(id)
    local entry = RIFT.Characters.Cache[id]
    if not entry then return end

    RIFT.Characters.Cache[id] = nil
    RIFT.Hooks.Run("characterUnloaded", entry)
end

function RIFT.Characters.Select(player, id, callback)
    if not RIFT.Players.Get(player.ID) then
        if callback then callback(false, "Your session is not valid, please reconnect and try again.") end
        return
    end

    Task.Spawn(function()
        local success, err, entry = Task.Await(RIFT.Characters.Load, id)
        if not success then
            if callback then callback(false, err) end
            return
        end

        if entry.steamId ~= player:GetSteamID() then
            if callback then callback(false, "You do not own this character") end
            return
        end

        local cached = RIFT.Players.Get(player.ID)
        if cached then
            cached.character = entry
        end

        RIFT.DB.Handle:prepare("UPDATE `rift_characters` SET `last_played_at` = NOW() WHERE `id` = :id", { id = id })

        RIFT.Hooks.Run("characterSelected", entry, player)
        if callback then callback(true, nil, entry) end
    end)
end

function RIFT.Characters.Delete(id, callback)
    RIFT.DB.Handle:prepare("UPDATE `rift_characters` SET `deleted_at` = NOW() WHERE `id` = :id", { id = id },
        function(success, err, affected)
            local deleted = success and affected > 0
            if deleted then
                RIFT.Characters.Unload(id)
                RIFT.Hooks.Run("characterDeleted", id)
            end
            if callback then callback(deleted, err) end
        end)
end

RIFT.Hooks.Add("playerReleased", function(steamId, cached)
    if cached and cached.character then
        RIFT.Characters.Unload(cached.character:GetID())
    end
end)

RIFT.Hooks.Add("playerLocked", function(player, steamId)
    Task.Spawn(function()
        local success, err, rows = Task.Await(RIFT.Characters.List, steamId)
        if not success then
            RIFT.Log.Warning("Characters", "Failed to list characters for %s: %s",
                steamId, tostring(err))
            RIFT.Notify.Error(player, "Failed to load your characters. Try /charlist.")
            return
        end

        local lastPlayed = rows[1]
        if not lastPlayed then return end

        local selectOk, selectErr = Task.Await(RIFT.Characters.Select, player, lastPlayed.id)
        if not selectOk then
            RIFT.Log.Warning("Characters", "Failed to auto-select character #%d for %s: %s",
                lastPlayed.id, steamId, tostring(selectErr))
            RIFT.Notify.Warning(player, "Failed to auto-select your character. Use /charselect.")
        end
    end)
end)
