local function sendInventory(player)
    local character = RIFT.Inventory.RequireCharacter(player, "requestInventory")
    if not character then return end

    Task.Spawn(function()
        local success, err, container = Task.Await(character, "GetContainer")
        if not success then
            RIFT.Log.Warning("Inventory", "Failed to load container for %s: %s", player:GetSteamID(), tostring(err))
            RIFT.Notify.Error(player, "Failed to load inventory.")
            return
        end

        local loaded, loadErr, items = RIFT.AwaitAll({
            function() return Task.Await(RIFT.Inventory.List, container:GetID()) end,
            function() return Task.Await(RIFT.Equipment.Load, character:GetID()) end
        })
        if not loaded then
            RIFT.Log.Warning("Inventory", "Failed to list items for container %d: %s", container:GetID(), tostring(loadErr))
            RIFT.Notify.Error(player, "Failed to load inventory.")
            return
        end

        local rows, versions = RIFT.Inventory.BuildItemRows(player, items)
        local ok = R3.SendInventory(player, versions, rows)
        RIFT.Log.Debug("Inventory", "Sent %d row(s), %d version(s) to %s (ok=%s)", #rows, #versions, player:GetSteamID(), tostring(ok))
    end)
end
on("R3.requestInventory", sendInventory)

local function pushItem(entry)
    if not entry then return end

    local player = RIFT.Inventory.FindViewer(entry:GetContainerID())
    if player then R3.UpdateItem(player, RIFT.Inventory.BuildItemRow(entry, player)) end
end

for _, hookName in ipairs({ "itemAdded", "itemQuantityChanged", "itemDataChanged", "itemEquipped", "itemUnequipped" }) do
    RIFT.Hooks.Add(hookName, pushItem)
end

RIFT.Hooks.Add("itemRemoved", function(id, containerId)
    local player = RIFT.Inventory.FindViewer(containerId)
    if player then R3.RemoveItem(player, id) end
end)

RIFT.Hooks.Add("itemMoved", function(entry, fromContainerId)
    local oldViewer = RIFT.Inventory.FindViewer(fromContainerId)
    local newViewer = RIFT.Inventory.FindViewer(entry:GetContainerID())

    if oldViewer and (not newViewer or oldViewer.ID ~= newViewer.ID) then
        R3.RemoveItem(oldViewer, entry:GetID())
    end
    if newViewer then
        R3.UpdateItem(newViewer, RIFT.Inventory.BuildItemRow(entry, newViewer))
    end
end)

-- Placeholder for templates with no registered definition (e.g. removed from schema but still in an old container row)
local UNKNOWN_ITEM_DEFINITION = {
    version = 0,
    name = "Unknown Item",
    description = "Item definition not found!",
    tooltip = "<r>This item's definition is missing or was removed from the server.</>",
    icon = "",
    color = Color(200, 90, 90)
}

local function sendItems(player, templates)
    RIFT.Log.Debug("Inventory", "requestItems from %s for %d template(s)", player:GetSteamID(), #templates)

    for _, templateId in ipairs(templates) do
        local definition = RIFT.Items.Get(templateId)
        local payload = UNKNOWN_ITEM_DEFINITION

        if definition then
            payload = {
                version = definition.Version or 0,
                name = definition.Name or "",
                description = definition.Description or "",
                tooltip = definition.Tooltip or "",
                icon = definition.Icon or "",
                color = definition.Color
            }
        else
            RIFT.Log.Warning("Inventory", "Requested unknown item template '%s', sending stub definition", templateId)
        end

        if not R3.SendItemDefinition(player, templateId, payload) then
            RIFT.Log.Warning("Inventory", "Failed to send definition '%s' to %s", templateId, player:GetSteamID())
        end
    end
end
on("R3.requestItems", sendItems)
