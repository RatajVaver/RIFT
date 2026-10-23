RIFT.Inventory = RIFT.Inventory or {}
RIFT.Inventory.Cache = {}

RIFT.Inventory.Entry = RIFT.Inventory.Entry or {}
RIFT.Inventory.Entry.__index = RIFT.Inventory.Entry

RIFT.DB.Migrate([[
    CREATE TABLE IF NOT EXISTS rift_container_items (
        id INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
        container_id INT NOT NULL,
        item_id VARCHAR(64) NOT NULL,
        quantity INT NOT NULL DEFAULT 1,
        `data` TEXT NULL,
        created_at DATETIME NOT NULL,
        updated_at DATETIME NOT NULL,
        INDEX idx_rift_container_items_container_item (container_id, item_id),
        FOREIGN KEY (container_id) REFERENCES rift_containers(id) ON DELETE CASCADE
    )
]])

local function hydrate(row)
    local cached = RIFT.Inventory.Cache[row.id]
    if cached then return cached end

    local entry = setmetatable({
        id = row.id,
        containerId = row.container_id,
        itemId = row.item_id,
        quantity = row.quantity,
        data = row.data and JSON.parse(row.data) or {}
    }, RIFT.Inventory.Entry)

    RIFT.Inventory.Cache[row.id] = entry
    return entry
end

local function encodeData(data)
    if table.isEmpty(data) then return NULL end
    return JSON.stringify(data)
end

local function queryStackRows(containerId, itemId, callback)
    RIFT.DB.Handle:prepare([[
        SELECT id, container_id, item_id, quantity, `data`
        FROM rift_container_items
        WHERE container_id = :containerId AND item_id = :itemId
    ]], { containerId = containerId, itemId = itemId }, callback)
end

local function dataEquals(a, b)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end

    for k, v in pairs(a) do
        if not dataEquals(v, b[k]) then return false end
    end

    for k in pairs(b) do
        if a[k] == nil then return false end
    end

    return true
end

local function stackingRules(itemId)
    local definition = RIFT.Items.Get(itemId) or {}

    local maxStackSize = definition.MaxStackSize
    if not maxStackSize or maxStackSize <= 0 then
        maxStackSize = math.huge
    end

    return definition.Stackable ~= false, maxStackSize
end

function RIFT.Inventory.Get(id)
    return RIFT.Inventory.Cache[id]
end

function RIFT.Inventory.Entry:GetID()
    return self.id
end

function RIFT.Inventory.Entry:GetContainerID()
    return self.containerId
end

function RIFT.Inventory.Entry:GetItemID()
    return self.itemId
end

function RIFT.Inventory.Entry:GetDefinition()
    return RIFT.Items.Get(self.itemId)
end

function RIFT.Inventory.Entry:Call(hookName, ...)
    return RIFT.Items.Call(hookName, self.itemId, self, ...)
end

function RIFT.Inventory.Entry:GetQuantity()
    return self.quantity
end

function RIFT.Inventory.Entry:IsLocked()
    return self.locked == true
end

function RIFT.Inventory.Entry:Lock()
    self.locked = true
end

function RIFT.Inventory.Entry:Unlock()
    self.locked = nil
end

function RIFT.Inventory.Entry:SetQuantity(quantity, callback)
    local oldQuantity = self.quantity
    self.quantity = quantity

    RIFT.DB.Handle:prepare("UPDATE rift_container_items SET quantity = :quantity, updated_at = NOW() WHERE id = :id", {
        id = self.id,
        quantity = quantity
    }, function(success, error)
        if not success then
            RIFT.Log.Warning("Inventory", "Failed to save item %d quantity: %s", self.id, tostring(error))
        end
        if callback then callback(success, not success and "Failed to update that item. Please try again." or nil) end
    end)

    RIFT.Hooks.Run("itemQuantityChanged", self, quantity, oldQuantity)
end

function RIFT.Inventory.Entry:Consume(amount, callback)
    local remaining = self.quantity - (amount or 1)

    if remaining <= 0 then
        RIFT.Inventory.Remove(self.id, callback)
    else
        self:SetQuantity(remaining, callback)
    end
end

function RIFT.Inventory.Entry:GetData(key)
    return self.data[key]
end

function RIFT.Inventory.Entry:SetData(key, value, callback)
    local oldValue = self.data[key]
    self.data[key] = value

    RIFT.DB.Handle:prepare("UPDATE rift_container_items SET `data` = :data, updated_at = NOW() WHERE id = :id", {
        id = self.id,
        data = encodeData(self.data)
    }, function(success, error)
        if not success then
            RIFT.Log.Warning("Inventory", "Failed to save item %d data '%s': %s", self.id, key, tostring(error))
        end
        if callback then callback(success, not success and "Failed to update that item. Please try again." or nil) end
    end)

    RIFT.Hooks.Run("itemDataChanged", self, key, value, oldValue)
end

function RIFT.Inventory.List(containerId, callback)
    RIFT.DB.Handle:prepare("SELECT id, container_id, item_id, quantity, `data` FROM rift_container_items WHERE container_id = :containerId ORDER BY id", {
        containerId = containerId
    }, function(success, error, rows)
        if not success then
            callback(false, error)
            return
        end

        local items = {}
        for _, row in ipairs(rows) do
            table.insert(items, hydrate(row))
        end

        callback(true, nil, items)
    end)
end

local function insertNew(containerId, itemId, quantity, data, callback)
    RIFT.DB.Handle:prepare([[
        INSERT INTO rift_container_items (container_id, item_id, quantity, `data`, created_at, updated_at)
        VALUES (:containerId, :itemId, :quantity, :data, NOW(), NOW())
    ]], {
        containerId = containerId,
        itemId = itemId,
        quantity = quantity,
        data = encodeData(data)
    }, function(success, error, id)
        if not success then
            RIFT.Log.Warning("Inventory", "Failed to insert item '%s' into container %d: %s",
                itemId, containerId, tostring(error))
            if callback then callback(false, "Failed to add that item. Please try again.") end
            return
        end

        local entry = hydrate({
            id = id,
            container_id = containerId,
            item_id = itemId,
            quantity = quantity
        })
        entry.data = table.copy(data)

        RIFT.Hooks.Run("itemAdded", entry)
        if callback then callback(true, nil, entry) end
    end)
end

-- Add() and Take() both read then write, so calls for the same (containerId, itemId) run one at a time instead of racing on stale rows
local opQueues = {}

local function opQueueKey(containerId, itemId)
    return containerId .. ":" .. itemId
end

local function finishOp(containerId, itemId, callback, ...)
    if callback then callback(...) end

    local key = opQueueKey(containerId, itemId)
    local queue = opQueues[key]
    table.remove(queue, 1)

    local nextRun = queue[1]
    if nextRun then
        nextRun()
    else
        opQueues[key] = nil
    end
end

-- run must eventually call finishOp
local function enqueueOp(containerId, itemId, run)
    local key = opQueueKey(containerId, itemId)
    local queue = opQueues[key]
    if not queue then
        queue = {}
        opQueues[key] = queue
    end
    table.insert(queue, run)

    if #queue == 1 then
        run()
    end
end

function RIFT.Inventory.Add(containerId, itemId, options, callback)
    options = options or {}
    local quantity = options.quantity or 1
    local data = options.data or {}

    local stackable, maxStackSize = stackingRules(itemId)

    enqueueOp(containerId, itemId, function()
        Task.Spawn(function()
            local success, error, rows = Task.Await(queryStackRows, containerId, itemId)
            if not success then
                finishOp(containerId, itemId, callback, false, error)
                return
            end

            local remaining = quantity
            local lastEntry

            if stackable then
                for _, row in ipairs(rows) do
                    if remaining <= 0 then break end

                    local entry = hydrate(row)
                    local fillAmount = math.min(remaining, maxStackSize - entry.quantity)

                    if fillAmount > 0 and dataEquals(entry.data, data) then
                        remaining = remaining - fillAmount
                        lastEntry = entry

                        local fillOk, fillErr = Task.Await(entry, "SetQuantity", entry.quantity + fillAmount)
                        if not fillOk then
                            finishOp(containerId, itemId, callback, false, fillErr)
                            return
                        end
                    end
                end
            end

            while remaining > 0 do
                local insertAmount = math.min(remaining, maxStackSize)
                remaining = remaining - insertAmount

                local insertOk, insertErr, newEntry = Task.Await(insertNew, containerId, itemId, insertAmount, data)
                if not insertOk then
                    finishOp(containerId, itemId, callback, false, insertErr)
                    return
                end
                lastEntry = newEntry
            end

            finishOp(containerId, itemId, callback, true, nil, lastEntry)
        end)
    end)
end

function RIFT.Inventory.Take(containerId, itemId, quantity, callback)
    enqueueOp(containerId, itemId, function()
        Task.Spawn(function()
            local success, error, rows = Task.Await(queryStackRows, containerId, itemId)
            if not success then
                finishOp(containerId, itemId, callback, false, error)
                return
            end

            local entries = {}
            local total = 0
            for _, row in ipairs(rows) do
                local entry = hydrate(row)
                table.insert(entries, entry)
                total = total + entry.quantity
            end

            if total < quantity then
                finishOp(containerId, itemId, callback, false, "Not enough quantity")
                return
            end

            table.sort(entries, function(a, b) return a.quantity < b.quantity end)

            local remaining = quantity
            for _, entry in ipairs(entries) do
                if remaining <= 0 then break end

                local ok, err
                if entry.quantity <= remaining then
                    remaining = remaining - entry.quantity
                    ok, err = Task.Await(RIFT.Inventory.Remove, entry.id)
                else
                    ok, err = Task.Await(entry, "SetQuantity", entry.quantity - remaining)
                    remaining = 0
                end

                if not ok then
                    finishOp(containerId, itemId, callback, false, err)
                    return
                end
            end

            finishOp(containerId, itemId, callback, true)
        end)
    end)
end

-- Moves quantity units of an item instance into another container.
-- A stackable item merges into an unlocked destination stack with identical data and enough room.
-- Otherwise a whole-stack move repoints the row, and a partial move splits off a new row.
--
-- callback(success, error, entry, otherEntry, removedId):
--   entry - the row now holding the moved quantity at destContainerId
--   otherEntry - the source row after a partial move (same id, reduced quantity)
--   removedId - the source row's id when a whole-stack merge deleted it
function RIFT.Inventory.Move(id, quantity, destContainerId, callback)
    local entry = RIFT.Inventory.Get(id)
    if not entry then
        if callback then callback(false, "Item not found") end
        return
    end

    if entry:IsLocked() then
        if callback then callback(false, "Item is busy") end
        return
    end

    if not quantity or quantity <= 0 or quantity > entry.quantity then
        if callback then callback(false, "Invalid quantity") end
        return
    end

    if entry.containerId == destContainerId then
        if callback then callback(true, nil, entry) end
        return
    end

    local itemId = entry.itemId
    local sourceId = entry.id
    local wholeStack = quantity == entry.quantity
    local stackable, maxStackSize = stackingRules(itemId)

    entry:Lock()

    Task.Spawn(function()
        local matchEntry

        if stackable then
            local success, _, rows = Task.Await(queryStackRows, destContainerId, itemId)
            if success then
                for _, row in ipairs(rows) do
                    local candidate = hydrate(row)
                    if not candidate:IsLocked()
                        and maxStackSize - candidate.quantity >= quantity
                        and dataEquals(candidate.data, entry.data) then
                        matchEntry = candidate
                        break
                    end
                end
            end
        end

        local function finish(...)
            entry:Unlock()
            if matchEntry then matchEntry:Unlock() end
            if callback then callback(...) end
        end

        if matchEntry then
            matchEntry:Lock()

            local results = Task.All({
                wholeStack
                and function() return Task.Await(RIFT.Inventory.Remove, sourceId) end
                or function() return Task.Await(entry, "SetQuantity", entry.quantity - quantity) end,
                function() return Task.Await(matchEntry, "SetQuantity", matchEntry.quantity + quantity) end
            })

            local drainOk, drainErr = results[1][1], results[1][2]
            local growOk, growErr = results[2][1], results[2][2]
            if not drainOk or not growOk then
                finish(false, drainErr or growErr)
                return
            end

            if wholeStack then
                finish(true, nil, matchEntry, nil, sourceId)
            else
                finish(true, nil, matchEntry, entry)
            end
            return
        end

        if wholeStack then
            local oldContainerId = entry.containerId
            entry.containerId = destContainerId

            local success, error = Task.Await(RIFT.DB.Handle, "prepare",
                "UPDATE rift_container_items SET container_id = :containerId, updated_at = NOW() WHERE id = :id", {
                    id = entry.id,
                    containerId = destContainerId
                })

            if not success then
                RIFT.Log.Warning("Inventory", "Failed to move item %d to container %d: %s",
                    entry.id, destContainerId, tostring(error))
                entry.containerId = oldContainerId
                finish(false, "Could not move that item. Please try again.")
                return
            end

            finish(true, nil, entry)
            return
        end

        local results = Task.All({
            function() return Task.Await(entry, "SetQuantity", entry.quantity - quantity) end,
            function() return Task.Await(insertNew, destContainerId, itemId, quantity, entry.data) end
        })

        local reduceOk, reduceErr = results[1][1], results[1][2]
        local insertOk, insertErr, newEntry = results[2][1], results[2][2], results[2][3]
        if not reduceOk or not insertOk then
            finish(false, reduceErr or insertErr)
            return
        end

        finish(true, nil, newEntry, entry)
    end)
end

local function withPlayerContainer(player, callback, action)
    local character = RIFT.Players.GetCharacter(player)
    if not character then
        if callback then callback(false, "Player has no active character") end
        return
    end

    character:GetContainer(function(success, error, container)
        if not success then
            if callback then callback(false, error) end
            return
        end

        action(container:GetID())
    end)
end

function RIFT.Inventory.GiveToPlayer(player, itemId, options, callback)
    withPlayerContainer(player, callback, function(containerId)
        RIFT.Inventory.Add(containerId, itemId, options, callback)
    end)
end

function RIFT.Inventory.TakeFromPlayer(player, itemId, quantity, callback)
    withPlayerContainer(player, callback, function(containerId)
        RIFT.Inventory.Take(containerId, itemId, quantity, callback)
    end)
end

function RIFT.Inventory.Remove(id, callback)
    local entry = RIFT.Inventory.Cache[id]

    RIFT.DB.Handle:prepare("DELETE FROM rift_container_items WHERE id = :id", { id = id },
        function(success, error, affected)
            if not success then
                RIFT.Log.Warning("Inventory", "Failed to remove item %d: %s", id, tostring(error))
            end

            local removed = success and affected > 0
            if removed then
                RIFT.Inventory.Cache[id] = nil
                RIFT.Hooks.Run("itemRemoved", id, entry and entry.containerId, entry and entry.itemId)
            end
            if callback then callback(removed, not success and "Failed to remove that item. Please try again." or nil) end
        end)
end

RIFT.Hooks.Add("containerUnloaded", function(container)
    local containerId = container:GetID()
    for id, entry in pairs(RIFT.Inventory.Cache) do
        if entry.containerId == containerId then
            RIFT.Inventory.Cache[id] = nil
        end
    end
end)
