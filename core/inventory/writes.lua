local ITEM_GONE = "This item no longer exists."
local INVALID_QUANTITY = "Invalid quantity."
local INVENTORY_CHANGED = "Your inventory changed, please try again."
local TRY_AGAIN = "Something went wrong, please try again."

local function fail(callback, err)
    if callback then callback(false, err) end
end

local function isCount(n)
    return type(n) == "number" and n > 0 and n == math.floor(n)
end

local function encodeData(data)
    if table.isEmpty(data) then return NULL end
    return JSON.stringify(data)
end

local function sortedKeys(t)
    local keys = table.keys(t)
    table.sort(keys)
    return keys
end

local function each(map, fn)
    for _, id in ipairs(sortedKeys(map)) do
        fn(id, map[id])
    end
end

local function loadStacks(containerId, itemId)
    local success, err, rows = Task.Await(RIFT.DB.Handle, "prepare", [[
        SELECT id, container_id, item_id, quantity, `data`
        FROM rift_container_items
        WHERE container_id = :containerId AND item_id = :itemId
    ]], { containerId = containerId, itemId = itemId })

    if not success then
        RIFT.Log.Warning("Inventory", "Failed to load '%s' stacks in container #%d: %s", itemId, containerId, tostring(err))
        return nil
    end

    local stacks = {}
    for _, row in ipairs(rows) do
        table.insert(stacks, RIFT.Inventory.Hydrate(row))
    end
    return stacks
end

local queues = {}

local function acquire(containerId, onTurn)
    queues[containerId] = queues[containerId] or {}
    local queue = queues[containerId]

    table.insert(queue, onTurn)
    if #queue == 1 then onTurn() end
end

local function release(containerId)
    local queue = queues[containerId]
    table.remove(queue, 1)

    if queue[1] then
        queue[1]()
    else
        queues[containerId] = nil
    end
end

function RIFT.Inventory.Run(containerIds, run, callback)
    local unique = {}
    for _, id in ipairs(containerIds) do
        unique[id] = true
    end
    local ids = sortedKeys(unique)

    local function start()
        Task.Spawn(function()
            local results = table.pack(pcall(run))
            for _, id in ipairs(ids) do
                release(id)
            end

            if not results[1] then
                RIFT.Log.Error("Inventory", "Inventory write raised an error: %s", tostring(results[2]))
                results = table.pack(true, false, TRY_AGAIN)
            end

            if callback then
                local ok, callbackError = pcall(callback, table.unpack(results, 2, results.n))
                if not ok then
                    RIFT.Log.Error("Inventory", "Inventory write callback raised an error: %s", tostring(callbackError))
                end
            end
        end)
    end

    local function acquireFrom(index)
        if index > #ids then return start() end
        acquire(ids[index], function() acquireFrom(index + 1) end)
    end

    acquireFrom(1)
end

local function commit(plan)
    local quantities, data, moved, deleted, inserts =
        plan.quantities or {}, plan.data or {}, plan.moved or {}, plan.deleted or {}, plan.inserts or {}

    local entries = {}
    for _, changes in ipairs({ quantities, data, moved, deleted }) do
        for id in pairs(changes) do
            entries[id] = RIFT.Inventory.Get(id) or error(string.format("item #%s isn't cached", tostring(id)))
        end
    end

    local newData = {}
    each(data, function(id, change)
        newData[id] = table.copy(entries[id].data)
        newData[id][change.key] = change.value
    end)

    local statements = {}
    local function add(sql, params)
        table.insert(statements, { sql, params, expect = 1 })
    end

    each(quantities, function(id, quantity)
        add("UPDATE rift_container_items SET quantity = :quantity, updated_at = NOW() WHERE id = :id AND quantity = :old",
            { id = id, quantity = quantity, old = entries[id].quantity })
    end)

    each(data, function(id)
        add("UPDATE rift_container_items SET `data` = :data, updated_at = NOW() WHERE id = :id AND quantity = :quantity",
            { id = id, data = encodeData(newData[id]), quantity = entries[id].quantity })
    end)

    each(moved, function(id, to)
        add("UPDATE rift_container_items SET container_id = :to, updated_at = NOW() WHERE id = :id AND container_id = :from AND quantity = :quantity",
            { id = id, to = to, from = entries[id].containerId, quantity = entries[id].quantity })
    end)

    each(deleted, function(id)
        add("DELETE FROM rift_container_items WHERE id = :id AND quantity = :quantity",
            { id = id, quantity = entries[id].quantity })
    end)

    local firstInsert = #statements + 1
    for _, insert in ipairs(inserts) do
        add([[INSERT INTO rift_container_items (container_id, item_id, quantity, `data`, created_at, updated_at)
              VALUES (:containerId, :itemId, :quantity, :data, NOW(), NOW())]],
            { containerId = insert.containerId, itemId = insert.itemId, quantity = insert.quantity, data = encodeData(insert.data) })
    end

    local result = { changed = {}, removed = {}, created = {} }
    if #statements == 0 then
        return true, nil, result
    end

    local success, dbError, results = Task.Await(RIFT.DB.Handle, "transaction", statements)
    if not success then
        RIFT.Log.Warning("Inventory", "Inventory write rolled back: %s", tostring(dbError))
        return false, INVENTORY_CHANGED
    end

    each(quantities, function(id, quantity)
        local entry = entries[id]
        local oldQuantity = entry.quantity
        entry.quantity = quantity
        table.insert(result.changed, entry)
        RIFT.Inventory.RunHook("itemQuantityChanged", entry, quantity, oldQuantity)
    end)

    each(data, function(id, change)
        local entry = entries[id]
        local oldValue = entry.data[change.key]
        entry.data = newData[id]
        table.insert(result.changed, entry)
        RIFT.Inventory.RunHook("itemDataChanged", entry, change.key, change.value, oldValue)
    end)

    each(moved, function(id, to)
        local entry = entries[id]
        local fromContainerId = entry.containerId
        entry.containerId = to
        table.insert(result.changed, entry)
        RIFT.Inventory.RunHook("itemMoved", entry, fromContainerId)
    end)

    each(deleted, function(id)
        local entry = entries[id]
        RIFT.Inventory.Cache[id] = nil
        table.insert(result.removed, id)
        RIFT.Inventory.RunHook("itemRemoved", id, entry.containerId, entry.itemId)
    end)

    for i, insert in ipairs(inserts) do
        local entry = RIFT.Inventory.Hydrate({
            id = results[firstInsert + i - 1].insertId,
            container_id = insert.containerId,
            item_id = insert.itemId,
            quantity = insert.quantity
        })
        entry.data = insert.data
        table.insert(result.changed, entry)
        table.insert(result.created, entry)
        RIFT.Inventory.RunHook("itemAdded", entry)
    end

    return true, nil, result
end

local function runOnEntry(entry, run, callback)
    local containerId = entry.containerId

    RIFT.Inventory.Run({ containerId }, function()
        if RIFT.Inventory.Get(entry.id) ~= entry or entry.containerId ~= containerId then
            return false, ITEM_GONE
        end
        return run(entry)
    end, callback)
end

function RIFT.Inventory.Entry:SetQuantity(quantity, callback)
    if not isCount(quantity) then return fail(callback, INVALID_QUANTITY) end

    runOnEntry(self, function(entry)
        if entry.quantity == quantity then return true end
        return commit({ quantities = { [entry.id] = quantity } })
    end, callback)
end

function RIFT.Inventory.Entry:Consume(amount, callback)
    amount = amount or 1
    if not isCount(amount) then return fail(callback, INVALID_QUANTITY) end

    runOnEntry(self, function(entry)
        if amount >= entry.quantity then
            return commit({ deleted = { [entry.id] = true } })
        end
        return commit({ quantities = { [entry.id] = entry.quantity - amount } })
    end, callback)
end

function RIFT.Inventory.Entry:SetData(key, value, callback)
    runOnEntry(self, function(entry)
        if RIFT.Inventory.DataEquals(entry.data[key], value) then return true end
        return commit({ data = { [entry.id] = { key = key, value = value } } })
    end, callback)
end

function RIFT.Inventory.Remove(id, callback)
    local entry = RIFT.Inventory.Get(id)
    if not entry then return fail(callback, ITEM_GONE) end

    runOnEntry(entry, function()
        return commit({ deleted = { [id] = true } })
    end, callback)
end

function RIFT.Inventory.Add(containerId, itemId, options, callback)
    options = options or {}
    local quantity = options.quantity or 1
    local data = options.data or {}
    if not isCount(quantity) then return fail(callback, INVALID_QUANTITY) end

    RIFT.Inventory.Run({ containerId }, function()
        local stacks = loadStacks(containerId, itemId)
        if not stacks then return false, TRY_AGAIN end

        local stackable, maxStackSize = RIFT.Inventory.StackingRules(itemId)
        local plan = { quantities = {}, inserts = {} }
        local remaining = quantity
        local lastFilled

        if stackable then
            for _, stack in ipairs(stacks) do
                local fill = math.min(remaining, maxStackSize - stack.quantity)
                if fill > 0 and RIFT.Inventory.DataEquals(stack.data, data) then
                    plan.quantities[stack.id] = stack.quantity + fill
                    remaining = remaining - fill
                    lastFilled = stack
                end
            end
        end

        while remaining > 0 do
            local amount = math.min(remaining, maxStackSize)
            remaining = remaining - amount
            table.insert(plan.inserts, { containerId = containerId, itemId = itemId, quantity = amount, data = table.copy(data) })
        end

        local committed, commitError, result = commit(plan)
        if not committed then return false, commitError end

        return true, nil, result.created[#result.created] or lastFilled
    end, callback)
end

function RIFT.Inventory.Take(containerId, itemId, quantity, callback)
    if not isCount(quantity) then return fail(callback, INVALID_QUANTITY) end

    RIFT.Inventory.Run({ containerId }, function()
        local stacks = loadStacks(containerId, itemId)
        if not stacks then return false, TRY_AGAIN end

        local total = 0
        for _, stack in ipairs(stacks) do
            total = total + stack.quantity
        end
        if total < quantity then return false, "There aren't enough of this item." end

        table.sort(stacks, function(a, b) return a.quantity < b.quantity end)

        local plan = { quantities = {}, deleted = {} }
        local remaining = quantity
        for _, stack in ipairs(stacks) do
            if remaining == 0 then break end

            local taken = math.min(remaining, stack.quantity)
            remaining = remaining - taken
            if taken == stack.quantity then
                plan.deleted[stack.id] = true
            else
                plan.quantities[stack.id] = stack.quantity - taken
            end
        end

        local committed, commitError = commit(plan)
        if not committed then return false, commitError end

        return true
    end, callback)
end

local function validateMoves(moves, sourceContainers)
    local sources = {}

    for _, move in ipairs(moves) do
        local entry = RIFT.Inventory.Get(move.id)
        if not entry or entry.containerId ~= sourceContainers[move.id] then
            return nil, ITEM_GONE
        end
        if sources[move.id] then
            return nil, "The same item can only be moved once."
        end
        if not isCount(move.quantity) or move.quantity > entry.quantity then
            return nil, "You don't have that many."
        end
        if entry.containerId ~= move.to and RIFT.Equipment.GetItemSlot(entry) then
            return nil, "Unequip this item first."
        end
        sources[move.id] = entry
    end

    return sources
end

local function plannedQuantity(plan, entry)
    return plan.quantities[entry.id] or entry.quantity
end

local function findMergeTarget(plan, stacks, sources, entry, quantity)
    local _, maxStackSize = RIFT.Inventory.StackingRules(entry.itemId)

    for _, stack in ipairs(stacks) do
        if not sources[stack.id]
            and plannedQuantity(plan, stack) + quantity <= maxStackSize
            and RIFT.Inventory.DataEquals(stack.data, entry.data) then
            return stack
        end
    end
end

local function planMove(plan, entry, quantity, to, target)
    local remaining = entry.quantity - quantity

    if not target and remaining == 0 then
        plan.moved[entry.id] = to
        return
    end

    if target then
        plan.quantities[target.id] = plannedQuantity(plan, target) + quantity
    else
        table.insert(plan.inserts, { containerId = to, itemId = entry.itemId, quantity = quantity, data = table.copy(entry.data) })
    end

    if remaining == 0 then
        plan.deleted[entry.id] = true
    else
        plan.quantities[entry.id] = remaining
    end
end

-- moves: list of { id = entry id, quantity = n, to = container id }; all of them happen or none do
function RIFT.Inventory.Transfer(moves, callback)
    local containerIds, sourceContainers = {}, {}
    for _, move in ipairs(moves) do
        local entry = RIFT.Inventory.Get(move.id)
        if not entry then return fail(callback, ITEM_GONE) end

        sourceContainers[move.id] = entry.containerId
        table.insert(containerIds, entry.containerId)
        table.insert(containerIds, move.to)
    end

    RIFT.Inventory.Run(containerIds, function()
        local sources, invalid = validateMoves(moves, sourceContainers)
        if not sources then return false, invalid end

        local plan = { quantities = {}, moved = {}, deleted = {}, inserts = {} }
        local loadedStacks = {}

        for _, move in ipairs(moves) do
            local entry = sources[move.id]
            if entry.containerId ~= move.to then
                local stacks = {}
                if RIFT.Inventory.StackingRules(entry.itemId) then
                    local key = move.to .. ":" .. entry.itemId
                    loadedStacks[key] = loadedStacks[key] or loadStacks(move.to, entry.itemId)
                    stacks = loadedStacks[key]
                    if not stacks then return false, TRY_AGAIN end
                end

                local target = findMergeTarget(plan, stacks, sources, entry, move.quantity)
                planMove(plan, entry, move.quantity, move.to, target)
            end
        end

        local committed, commitError, result = commit(plan)
        if not committed then return false, commitError end

        return true, nil, result.changed, result.removed
    end, callback)
end

local function withPlayerContainer(player, callback, action)
    local character = RIFT.Players.GetCharacter(player)
    if not character then return fail(callback, "Player has no character selected.") end

    character:GetContainer(function(success, err, container)
        if not success then return fail(callback, err) end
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
