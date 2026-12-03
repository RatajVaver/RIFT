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
    }, function(success, err, rows)
        if not success then
            callback(false, err)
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

local function ownerOf(containerId)
    local container = RIFT.Containers.Get(containerId)
    return container and container:GetOwnerCharacterID()
end

function RIFT.Equipment.GetItemSlot(entry)
    local cached = RIFT.Equipment.Cache[ownerOf(entry:GetContainerID())]
    return cached and cached.byItem[entry:GetID()]
end

function RIFT.Equipment.CanEquip(character, entry, slotName)
    if not RIFT.Equipment.Slots[slotName] then
        return false, "Unknown equipment slot."
    end

    local cached = RIFT.Equipment.Cache[character:GetID()]
    if not cached then
        return false, "Your equipment isn't loaded yet, please try again."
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
                return false, "This slot is blocked by another equipped item."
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
                return false, string.format("The %s slot needs to be empty first.", blockedSlot)
            end
        end
    end

    if definition and definition.CanEquip then
        local ok, reason = definition.CanEquip(entry, character, slotName)
        if ok == false then
            return false, reason or "This item can't be equipped."
        end
    end

    local hookReason = RIFT.Hooks.Run("canEquip", entry, character, slotName)
    if hookReason then
        return false, hookReason
    end

    return true
end

-- Not queued: the caller must already hold the container of the item worn in slotName
local function clearSlot(character, slotName, callback)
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
    }, function(success, err)
        if not success then
            RIFT.Log.Warning("Equipment", "Failed to unequip slot '%s' for character %d: %s",
                slotName, characterId, tostring(err))
            if callback then callback(false, "Failed to unequip that item. Please try again.") end
            return
        end

        cached.bySlot[slotName] = nil
        cached.byItem[itemId] = nil

        RIFT.Inventory.RunHook("itemUnequipped", RIFT.Inventory.Get(itemId), slotName, character)
        if callback then callback(true) end
    end)
end

function RIFT.Equipment.Unequip(character, slotName, callback)
    local cached = RIFT.Equipment.Cache[character:GetID()]
    local itemId = cached and cached.bySlot[slotName]
    local entry = itemId and RIFT.Inventory.Get(itemId)

    RIFT.Inventory.Run(entry and { entry:GetContainerID() } or {}, function()
        return Task.Await(clearSlot, character, slotName)
    end, callback)
end

function RIFT.Equipment.Equip(character, entry, slotName, callback)
    local containerId = entry:GetContainerID()

    RIFT.Inventory.Run({ containerId }, function()
        if RIFT.Inventory.Get(entry:GetID()) ~= entry or entry:GetContainerID() ~= containerId then
            return false, "This item no longer exists."
        end

        local characterId = character:GetID()
        if ownerOf(containerId) ~= characterId then
            return false, "This item isn't in your inventory."
        end

        local itemId = entry:GetID()
        local cached = RIFT.Equipment.Cache[characterId]
        if cached and cached.byItem[itemId] == slotName then
            return true
        end

        local ok, reason = RIFT.Equipment.CanEquip(character, entry, slotName)
        if not ok then
            return false, reason
        end

        for _, slot in ipairs({ slotName, cached.byItem[itemId] }) do
            local success, err = Task.Await(clearSlot, character, slot)
            if not success then
                return false, err
            end
        end

        local success, err = Task.Await(RIFT.DB.Handle, "prepare",
            "INSERT INTO rift_character_equipment (character_id, slot, container_item_id) VALUES (:characterId, :slot, :itemId)",
            { characterId = characterId, slot = slotName, itemId = itemId })

        if not success then
            RIFT.Log.Warning("Equipment", "Failed to equip item #%d into slot '%s' for character %d: %s",
                itemId, slotName, characterId, tostring(err))
            return false, "Failed to equip that item. Please try again."
        end

        cached.bySlot[slotName] = itemId
        cached.byItem[itemId] = slotName

        RIFT.Inventory.RunHook("itemEquipped", entry, slotName, character)
        return true
    end, callback)
end

local function notifyOnFailure(character, fallbackMessage, callback)
    return function(success, err)
        if not success then
            local player = RIFT.Players.FindByCharacterID(character:GetID())
            if player then RIFT.Notify.Error(player, err or fallbackMessage) end
        end
        if callback then callback(success, err) end
    end
end

function RIFT.Characters.Entry:Equip(item, slotName, callback)
    RIFT.Equipment.Equip(self, item, slotName, notifyOnFailure(self, "This item can't be equipped.", callback))
end

function RIFT.Characters.Entry:Unequip(slotName, callback)
    RIFT.Equipment.Unequip(self, slotName, notifyOnFailure(self, "This item can't be unequipped.", callback))
end

function RIFT.Characters.Entry:GetEquippedSlot(item)
    if ownerOf(item:GetContainerID()) == self:GetID() then
        return RIFT.Equipment.GetItemSlot(item)
    end
end

RIFT.Hooks.Add("characterUnloaded", function(character)
    RIFT.Equipment.Cache[character:GetID()] = nil
end)

RIFT.Hooks.Add("itemRemoved", function(id, containerId)
    local cached = RIFT.Equipment.Cache[ownerOf(containerId)]
    local slotName = cached and cached.byItem[id]
    if slotName then
        cached.byItem[id] = nil
        cached.bySlot[slotName] = nil
    end
end)
