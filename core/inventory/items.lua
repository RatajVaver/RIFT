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

-- The cached entry for a rift_container_items row, caching it first if needed
function RIFT.Inventory.Hydrate(row)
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

function RIFT.Inventory.Get(id)
    return RIFT.Inventory.Cache[id]
end

function RIFT.Inventory.List(containerId, callback)
    RIFT.DB.Handle:prepare("SELECT id, container_id, item_id, quantity, `data` FROM rift_container_items WHERE container_id = :containerId ORDER BY id", {
        containerId = containerId
    }, function(success, err, rows)
        if not success then
            callback(false, err)
            return
        end

        local items = {}
        for _, row in ipairs(rows) do
            table.insert(items, RIFT.Inventory.Hydrate(row))
        end

        callback(true, nil, items)
    end)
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

function RIFT.Inventory.Entry:GetQuantity()
    return self.quantity
end

function RIFT.Inventory.Entry:GetData(key)
    return self.data[key]
end

function RIFT.Inventory.Entry:GetDefinition()
    return RIFT.Items.Get(self.itemId)
end

function RIFT.Inventory.Entry:Call(hookName, ...)
    return RIFT.Items.Call(hookName, self.itemId, self, ...)
end

RIFT.Hooks.Add("containerUnloaded", function(container)
    local containerId = container:GetID()
    for id, entry in pairs(RIFT.Inventory.Cache) do
        if entry.containerId == containerId then
            RIFT.Inventory.Cache[id] = nil
        end
    end
end)
