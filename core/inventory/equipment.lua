RIFT.Equipment = RIFT.Equipment or {}
RIFT.Equipment.Cache = {}

RIFT.DB.Migrate([[
    CREATE TABLE IF NOT EXISTS rift_character_equipment (
        character_id INT NOT NULL,
        slot VARCHAR(32) NOT NULL,
        container_item_id INT NOT NULL,
        PRIMARY KEY (character_id, slot),
        UNIQUE KEY idx_rift_character_equipment_item (container_item_id),
        FOREIGN KEY (character_id) REFERENCES rift_characters(id) ON DELETE CASCADE,
        FOREIGN KEY (container_item_id) REFERENCES rift_container_items(id) ON DELETE CASCADE
    )
]])

function RIFT.Equipment.Load(characterId, callback)
    local cached = RIFT.Equipment.Cache[characterId]
    if cached then
        callback(true, nil, cached)
        return
    end

    RIFT.DB.Handle:prepare("SELECT slot, container_item_id FROM rift_character_equipment WHERE character_id = :id", {
        id = characterId
    }, function(success, error, rows)
        if not success then
            callback(false, error)
            return
        end

        local bySlot, byItem = {}, {}
        for _, row in ipairs(rows) do
            bySlot[row.slot] = row.container_item_id
            byItem[row.container_item_id] = row.slot
        end

        local cache = { bySlot = bySlot, byItem = byItem }
        RIFT.Equipment.Cache[characterId] = cache
        callback(true, nil, cache)
    end)
end

function RIFT.Equipment.GetAll(characterId)
    local cached = RIFT.Equipment.Cache[characterId]
    return cached and cached.bySlot or {}
end

function RIFT.Equipment.GetSlotItem(characterId, slotName)
    local cached = RIFT.Equipment.Cache[characterId]
    return cached and cached.bySlot[slotName]
end

function RIFT.Equipment.GetEquippedSlot(characterId, containerItemId)
    local cached = RIFT.Equipment.Cache[characterId]
    return cached and cached.byItem[containerItemId]
end

function RIFT.Equipment.CanEquip(character, entry, slotName)
    if not RIFT.Equipment.Slots[slotName] then
        return false, "Unknown equipment slot"
    end

    local cached = RIFT.Equipment.Cache[character:GetID()]
    if not cached then
        return false, "Equipment not loaded"
    end

    local itemId = entry:GetID()

    -- Is slotName reserved by another equipped item, e.g. a two-handed weapon blocking offHand?
    for occupiedSlot, occupiedItemId in pairs(cached.bySlot) do
        if occupiedSlot ~= slotName and occupiedItemId ~= itemId then
            local occupiedEntry = RIFT.Inventory.Get(occupiedItemId)
            local occupiedDefinition = occupiedEntry and occupiedEntry:GetDefinition()
            local blocks = occupiedDefinition and occupiedDefinition.BlocksSlots
                and occupiedDefinition.BlocksSlots[occupiedSlot]
            if blocks and table.contains(blocks, slotName) then
                return false, "Slot is blocked by another equipped item"
            end
        end
    end

    -- Would this item reserve slots that are currently occupied?
    local definition = entry:GetDefinition()
    local blocksHere = definition and definition.BlocksSlots and definition.BlocksSlots[slotName]
    if blocksHere then
        for _, blockedSlot in ipairs(blocksHere) do
            local blockedOccupant = cached.bySlot[blockedSlot]
            if blockedOccupant and blockedOccupant ~= itemId then
                return false, string.format("Requires the %s slot to be empty", blockedSlot)
            end
        end
    end

    if definition and definition.CanEquip then
        local ok, reason = definition.CanEquip(entry, character, slotName)
        if ok == false then
            return false, reason or "Cannot equip this item"
        end
    end

    local hookReason = RIFT.Hooks.Run("canEquip", entry, character, slotName)
    if hookReason then
        return false, hookReason
    end

    return true
end

function RIFT.Equipment.Unequip(character, slotName, callback)
    local characterId = character:GetID()
    local cached = RIFT.Equipment.Cache[characterId]
    local itemId = cached and cached.bySlot[slotName]
    if not itemId then
        if callback then callback(true) end
        return
    end

    RIFT.DB.Handle:prepare("DELETE FROM rift_character_equipment WHERE character_id = :characterId AND slot = :slot", {
        characterId = characterId,
        slot = slotName
    }, function(success, error)
        if not success then
            RIFT.Log.Warning("Equipment", "failed to unequip slot '%s' for character %d: %s",
                slotName, characterId, tostring(error))
            if callback then callback(false, "Failed to unequip that item. Please try again.") end
            return
        end

        cached.bySlot[slotName] = nil
        cached.byItem[itemId] = nil

        RIFT.Hooks.Run("itemUnequipped", RIFT.Inventory.Get(itemId), slotName, character)
        if callback then callback(true) end
    end)
end

function RIFT.Equipment.Equip(character, entry, slotName, callback)
    local characterId = character:GetID()
    local itemId = entry:GetID()
    local cached = RIFT.Equipment.Cache[characterId]

    if cached and cached.byItem[itemId] == slotName then
        if callback then callback(true) end
        return
    end

    local ok, reason = RIFT.Equipment.CanEquip(character, entry, slotName)
    if not ok then
        if callback then callback(false, reason) end
        return
    end

    Task.Spawn(function()
        for _, slot in ipairs({ slotName, cached.byItem[itemId] }) do
            local unequipOk, unequipErr = Task.Await(RIFT.Equipment.Unequip, character, slot)
            if not unequipOk then
                if callback then callback(false, unequipErr) end
                return
            end
        end

        local success, error = Task.Await(RIFT.DB.Handle, "prepare",
            "INSERT INTO rift_character_equipment (character_id, slot, container_item_id) VALUES (:characterId, :slot, :itemId)",
            { characterId = characterId, slot = slotName, itemId = itemId })

        if not success then
            RIFT.Log.Warning("Equipment", "failed to equip item #%d into slot '%s' for character %d: %s",
                itemId, slotName, characterId, tostring(error))
            if callback then callback(false, "Failed to equip that item. Please try again.") end
            return
        end

        cached.bySlot[slotName] = itemId
        cached.byItem[itemId] = slotName

        RIFT.Hooks.Run("itemEquipped", entry, slotName, character)
        if callback then callback(true) end
    end)
end

local function notifyOnFailure(character, fallbackMessage, callback)
    return function(success, error)
        if not success then
            local player = RIFT.Players.FindByCharacterID(character:GetID())
            if player then RIFT.Notify.Error(player, error or fallbackMessage) end
        end
        if callback then callback(success, error) end
    end
end

function RIFT.Characters.Entry:Equip(item, slotName, callback)
    RIFT.Equipment.Equip(self, item, slotName, notifyOnFailure(self, "Cannot equip this item", callback))
end

function RIFT.Characters.Entry:Unequip(slotName, callback)
    RIFT.Equipment.Unequip(self, slotName, notifyOnFailure(self, "Cannot unequip this item", callback))
end

function RIFT.Characters.Entry:GetEquippedSlot(item)
    return RIFT.Equipment.GetEquippedSlot(self:GetID(), item:GetID())
end

RIFT.Hooks.Add("characterUnloaded", function(character)
    RIFT.Equipment.Cache[character:GetID()] = nil
end)

RIFT.Hooks.Add("itemRemoved", function(id)
    for _, cached in pairs(RIFT.Equipment.Cache) do
        local slotName = cached.byItem[id]
        if slotName then
            cached.byItem[id] = nil
            cached.bySlot[slotName] = nil
            break
        end
    end
end)
