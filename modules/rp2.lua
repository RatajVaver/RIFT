-- Keeps a RIFT character and a Roleplay Enhanced (RP2) character linked 1:1
-- Enable with RIFT.Modules.Load({ "rp2" }) in your schema

RIFT.Characters.RegisterVariable("rp2_uid", { alias = "RP2UID" })

function RIFT.Characters.FindByRP2UID(rp2Uid, callback)
    RIFT.DB.Handle:prepare(
        "SELECT character_id FROM rift_character_data WHERE `key` = 'rp2_uid' AND value = :value",
        { value = JSON.stringify(rp2Uid) },
        function(success, err, rows)
            if not success then
                callback(false, err)
                return
            end
            callback(true, nil, rows[1] and rows[1].character_id)
        end)
end

local function adoptRP2Link(entry, rp2Uid)
    Task.Spawn(function()
        local success, err, existingId = Task.Await(RIFT.Characters.FindByRP2UID, rp2Uid)
        if not success then
            RIFT.Log.Warning("Modules(rp2)", "Failed to look up link for '%s': %s", rp2Uid, tostring(err))
            return
        end

        if existingId and existingId ~= entry:GetID() then
            RIFT.Log.Warning("Modules(rp2)", "RP2 character '%s' is already linked to character #%d, not adopting for #%d",
                rp2Uid, existingId, entry:GetID())
            return
        end

        success, err = Task.Await(entry, "SetRP2UID", rp2Uid)
        if not success then
            RIFT.Log.Warning("Modules(rp2)", "Failed to link character #%d to '%s': %s", entry:GetID(), rp2Uid, tostring(err))
        end
    end)
end

local function rp2CharacterName(player, uid)
    for _, character in ipairs(RP2.GetCharacters(player)) do
        if character.id == uid and not character.name:isEmpty() then
            return character.name
        end
    end
    return "Character"
end

local function mirrorFromRP2(player, uid)
    local steamId = player:GetSteamID()

    Task.Spawn(function()
        local success, err, id = Task.Await(RIFT.Characters.Create, steamId, rp2CharacterName(player, uid))
        if not success then
            RIFT.Log.Warning("Modules(rp2)", "Failed to mirror-create RIFT character for %s: %s", steamId, tostring(err))
            return
        end

        local entry
        success, err, entry = Task.Await(RIFT.Characters.Load, id)
        if not success then
            RIFT.Log.Warning("Modules(rp2)", "Failed to load mirrored character #%d: %s", id, tostring(err))
            return
        end

        success, err = Task.Await(entry, "SetRP2UID", uid)
        if not success then
            RIFT.Log.Warning("Modules(rp2)", "Failed to link mirrored character #%d to '%s': %s", id, uid, tostring(err))
        end

        success, err = Task.Await(RIFT.Characters.Select, player, id)
        if not success then
            RIFT.Log.Warning("Modules(rp2)", "Failed to select mirrored character #%d for %s: %s", id, steamId, tostring(err))
            RIFT.Notify.Error(player, "Failed to select your new character. Use /charselect.")
        end
    end)
end

local function onCharacterSwitched(player, uid)
    local character = RIFT.Players.GetCharacter(player)
    if not character then
        mirrorFromRP2(player, uid)
        return
    end

    local linkedUid = character:GetRP2UID()
    if linkedUid == uid then return end

    if not linkedUid then
        adoptRP2Link(character, uid)
        return
    end

    if not RP2.SwitchCharacter(player, linkedUid) then
        RIFT.Log.Warning("Modules(rp2)", "Failed to revert RP2 to linked character '%s' for %s", linkedUid, player:GetSteamID())
    end
end
on("RP2_charSwitch", onCharacterSwitched)

local function onCharacterCreated(player)
    local uid = RP2.GetCharacter(player).charId
    if uid and not uid:isEmpty() then
        onCharacterSwitched(player, uid)
    end
end
on("RP2_charCreate", onCharacterCreated)

RIFT.Hooks.Add("characterSelected", function(entry, player)
    local current = RP2.GetCharacter(player)
    local currentUid = current and current.charId
    local linkedUid = entry:GetRP2UID()

    if linkedUid then
        if currentUid ~= linkedUid and not RP2.SwitchCharacter(player, linkedUid) then
            RIFT.Log.Warning("Modules(rp2)", "Failed to switch RP2 character to '%s' for %s", linkedUid, player:GetSteamID())
        end
        return
    end

    if currentUid and not currentUid:isEmpty() then
        adoptRP2Link(entry, currentUid)
        return
    end

    local created, uid = RP2.CreateCharacter(player, entry:GetName())
    if not created or uid:isEmpty() then
        RIFT.Log.Warning("Modules(rp2)", "Failed to mirror-create RP2 character for character #%d (%s)", entry:GetID(), player:GetSteamID())
        return
    end

    entry:SetRP2UID(uid, function(success, err)
        if not success then
            RIFT.Log.Warning("Modules(rp2)", "Failed to link character #%d to new RP2 character '%s': %s",
                entry:GetID(), uid, tostring(err))
        end
    end)

    if not RP2.SwitchCharacter(player, uid) then
        RIFT.Log.Warning("Modules(rp2)", "Failed to switch RP2 to newly created character '%s' for %s", uid, player:GetSteamID())
    end
end)
