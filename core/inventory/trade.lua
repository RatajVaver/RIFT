RIFT.Trade = RIFT.Trade or {}

local sessions = {}

local function findOfferingSide(entryId)
    for _, session in pairs(sessions) do
        for _, side in ipairs(session.sides) do
            if side.offer[entryId] then return side end
        end
    end
end

function RIFT.Trade.IsOffered(entryId)
    return findOfferingSide(entryId) ~= nil
end

function RIFT.Trade.IsTrading(player)
    return sessions[player.ID] ~= nil
end

local function sideOf(session, playerId)
    return session.sides[1].player.ID == playerId and session.sides[1] or session.sides[2]
end

local function otherSide(side)
    local sides = side.session.sides
    return sides[1] == side and sides[2] or sides[1]
end

local function notifyAll(session, text)
    for _, side in ipairs(session.sides) do
        if side.player:IsValid() then
            RIFT.Notify.Warning(side.player, text)
        end
    end
end

local function buildOfferRows(side)
    local rows = {}
    for entryId, quantity in pairs(side.offer) do
        local entry = RIFT.Inventory.Get(entryId)
        if entry then
            local row = RIFT.Inventory.BuildItemRow(entry, side.player)
            row.quantity = quantity
            row.actions = {}
            row.equipped = 0
            table.insert(rows, row)
        end
    end
    table.sort(rows, function(a, b) return a.id < b.id end)
    return rows
end

local function pushState(session)
    local rows = { buildOfferRows(session.sides[1]), buildOfferRows(session.sides[2]) }

    for i, side in ipairs(session.sides) do
        R3.UpdateTrade(side.player, session.revision, rows[i], rows[3 - i], side.accepted, otherSide(side).accepted)
    end
end

local function markChanged(session)
    session.revision = session.revision + 1
    for _, side in ipairs(session.sides) do
        side.accepted = false
    end
    pushState(session)
end

local function closeSession(session, completed, skipPlayerId)
    if session.closed then return end
    session.closed = true

    for _, side in ipairs(session.sides) do
        sessions[side.player.ID] = nil

        if side.player.ID ~= skipPlayerId and side.player:IsValid() then
            R3.CloseTrade(side.player, completed)
        end
    end
end

local function cancelWithNotice(session, leaverSide, text, skipPlayerId)
    local other = otherSide(leaverSide)
    closeSession(session, false, skipPlayerId)
    if other.player:IsValid() then
        RIFT.Notify.Info(other.player, string.format(text, leaverSide.character:GetName()))
    end
end

local function validateOffer(side, entry, quantity)
    if not entry then
        return "This item no longer exists."
    end

    if entry:GetContainerID() ~= side.containerId then
        return "This item isn't in your inventory."
    end

    if quantity > entry:GetQuantity() then
        return "You don't have that many."
    end

    if side.character:GetEquippedSlot(entry) then
        return "Unequip this item first."
    end

    local definition = entry:GetDefinition()
    if definition and definition.Tradeable == false then
        return "This item cannot be traded."
    end

    return RIFT.Hooks.Run("canTradeItem", side.player, entry, quantity)
end

local function inRange(a, b)
    local maxDistance = RIFT.Config.Get("trade.max_distance", 512)
    if maxDistance <= 0 then return true end
    return a:GetPosition():getDistanceTo(b:GetPosition()) <= maxDistance
end

local function checkCanTrade(player, target)
    if not RIFT.Players.GetCharacter(target) then
        return "This player doesn't have a character selected."
    end

    if sessions[target.ID] then
        return "This player is already trading with someone else."
    end

    if not inRange(player, target) then
        return "You are too far away to trade."
    end

    return RIFT.Hooks.Run("canTrade", player, target)
end

local function openSession(playerA, playerB)
    local characterA = RIFT.Players.GetCharacter(playerA)
    local characterB = RIFT.Players.GetCharacter(playerB)

    Task.Spawn(function()
        local loaded, err, containerA, containerB = RIFT.AwaitAll({
            function() return Task.Await(characterA, "GetContainer") end,
            function() return Task.Await(characterB, "GetContainer") end,
            function() return Task.Await(RIFT.Equipment.Load, characterA:GetID()) end,
            function() return Task.Await(RIFT.Equipment.Load, characterB:GetID()) end
        })

        if not loaded then
            RIFT.Log.Warning("Trade", "Failed to open trade between %s and %s: %s",
                playerA:GetSteamID(), playerB:GetSteamID(), tostring(err))
            RIFT.Notify.Error(playerA, "Failed to open the trade.")
            RIFT.Notify.Error(playerB, "Failed to open the trade.")
            return
        end

        if not playerA:IsValid() or not playerB:IsValid()
            or RIFT.Players.GetCharacter(playerA) ~= characterA
            or RIFT.Players.GetCharacter(playerB) ~= characterB
            or sessions[playerA.ID] or sessions[playerB.ID] then
            return
        end

        local session = { revision = 1, sides = {} }
        for i, side in ipairs({ { playerA, characterA, containerA }, { playerB, characterB, containerB } }) do
            session.sides[i] = {
                player = side[1],
                character = side[2],
                containerId = side[3]:GetID(),
                offer = {},
                accepted = false,
                session = session
            }
            sessions[side[1].ID] = session
        end

        local openedA = R3.InitializeTrade(playerA, characterB:GetName(), session.revision)
        local openedB = R3.InitializeTrade(playerB, characterA:GetName(), session.revision)
        if not openedA or not openedB then
            RIFT.Log.Warning("Trade", "Trade window failed to open between %s and %s",
                playerA:GetSteamID(), playerB:GetSteamID())
            closeSession(session, false)
            RIFT.Notify.Error(playerA, "Failed to open the trade.")
            RIFT.Notify.Error(playerB, "Failed to open the trade.")
            return
        end
        pushState(session)

        RIFT.Log.Debug("Trade", "Opened trade between %s (#%d) and %s (#%d)",
            playerA:GetSteamID(), characterA:GetID(), playerB:GetSteamID(), characterB:GetID())
        RIFT.Hooks.Run("tradeOpened", playerA, playerB)
    end)
end

local function requestTrade(player, arguments)
    if not RIFT.RateLimit.Check(player.ID .. ":requestTrade",
            RIFT.Config.Get("trade.request_rate_limit", 1000)) then
        return
    end

    if not RIFT.Players.GetCharacter(player) then
        RIFT.Notify.Warning(player, "Select a character before trading.")
        return
    end

    local targetId = tonumber(arguments[1])
    local target = targetId and getPlayerFromID(targetId)
    if not target or target.ID == player.ID then
        RIFT.Notify.Warning(player, "You can't trade with this player.")
        return
    end

    local staleSession = sessions[player.ID]
    if staleSession and not staleSession.committing then
        cancelWithNotice(staleSession, sideOf(staleSession, player.ID), "%s cancelled the trade.")
    end

    local denyReason = checkCanTrade(player, target)
    if denyReason then
        RIFT.Notify.Warning(player, denyReason)
        return
    end

    openSession(player, target)
end
on("R3.requestTrade", requestTrade)

local function setTradeOffer(player, arguments)
    if not RIFT.RateLimit.Check(player.ID .. ":setTradeOffer",
            RIFT.Config.Get("trade.offer_rate_limit", 100)) then
        return
    end

    local session = sessions[player.ID]
    if not session or session.committing then return end

    local entryId = tonumber(arguments[2])
    local quantity = tonumber(arguments[3])
    if not entryId or not quantity or quantity < 0 or quantity ~= math.floor(quantity) then
        RIFT.Log.Warning("Trade", "Malformed setTradeOffer from %s", player:GetSteamID())
        return
    end

    local side = sideOf(session, player.ID)
    if side.offer[entryId] == quantity or (quantity == 0 and not side.offer[entryId]) then return end

    if quantity > 0 then
        local errorText = validateOffer(side, RIFT.Inventory.Get(entryId), quantity)
        if not errorText and not side.offer[entryId]
            and table.count(side.offer) >= RIFT.Config.Get("trade.max_items", 24) then
            errorText = "You can't offer any more items."
        end

        if errorText then
            RIFT.Notify.Warning(player, errorText)
            pushState(session)
            return
        end
    end

    side.offer[entryId] = quantity > 0 and quantity or nil
    markChanged(session)
end
on("R3.setTradeOffer", setTradeOffer)

local function validateSession(session)
    if not inRange(session.sides[1].player, session.sides[2].player) then
        return "You are too far away to trade."
    end

    local errorText
    for _, side in ipairs(session.sides) do
        for entryId, quantity in pairs(side.offer) do
            local entry = RIFT.Inventory.Get(entryId)
            local entryError = validateOffer(side, entry, quantity)
            if entryError then
                errorText = entryError
                if not entry or entry:GetContainerID() ~= side.containerId then
                    side.offer[entryId] = nil
                end
            end
        end
    end
    return errorText
end

local function commit(session)
    local errorText = validateSession(session)
    if errorText then
        notifyAll(session, "Trade could not complete: " .. errorText)
        markChanged(session)
        return
    end

    local moves = {}
    for _, side in ipairs(session.sides) do
        local to = otherSide(side).containerId
        for entryId, quantity in pairs(side.offer) do
            table.insert(moves, { id = entryId, quantity = quantity, to = to })
        end
    end

    local a, b = session.sides[1], session.sides[2]
    session.committing = true

    RIFT.Inventory.Transfer(moves, function(success, err)
        session.committing = false

        if success then
            closeSession(session, true)
            RIFT.Log.Info("Trade", "%s (#%d) and %s (#%d) traded %d item row(s)",
                a.player:GetSteamID(), a.character:GetID(), b.player:GetSteamID(), b.character:GetID(), #moves)
            RIFT.Hooks.Run("tradeCompleted", a.player, b.player, moves)
            return
        end

        RIFT.Log.Warning("Trade", "Trade between %s and %s failed, nothing was exchanged: %s",
            a.player:GetSteamID(), b.player:GetSteamID(), tostring(err))

        for _, side in ipairs(session.sides) do
            if not side.player:IsValid() or RIFT.Players.GetCharacter(side.player) ~= side.character then
                closeSession(session, false)
                return
            end
        end

        notifyAll(session, "Trade could not complete: " .. tostring(err))
        markChanged(session)
    end)
end

local function acceptTrade(player, arguments)
    local session = sessions[player.ID]
    if not session or session.committing then return end

    if tonumber(arguments[1]) ~= session.revision then
        pushState(session)
        return
    end

    if table.isEmpty(session.sides[1].offer) and table.isEmpty(session.sides[2].offer) then
        RIFT.Notify.Warning(player, "There's nothing to trade.")
        pushState(session)
        return
    end

    local side = sideOf(session, player.ID)
    side.accepted = true

    if otherSide(side).accepted then
        commit(session)
    else
        pushState(session)
    end
end
on("R3.acceptTrade", acceptTrade)

local function cancelTrade(player)
    local session = sessions[player.ID]
    if not session or session.committing then return end

    cancelWithNotice(session, sideOf(session, player.ID), "%s cancelled the trade.")
end
on("R3.cancelTrade", cancelTrade)

local function onOfferedItemChanged(entryId, remaining)
    local side = findOfferingSide(entryId)
    if not side then return end

    if remaining == 0 then
        side.offer[entryId] = nil
    elseif remaining then
        side.offer[entryId] = math.min(side.offer[entryId], remaining)
    end

    if not side.session.committing then
        markChanged(side.session)
    end
end

RIFT.Hooks.Add("itemQuantityChanged", function(entry) onOfferedItemChanged(entry:GetID(), entry:GetQuantity()) end)
RIFT.Hooks.Add("itemDataChanged", function(entry) onOfferedItemChanged(entry:GetID()) end)
RIFT.Hooks.Add("itemEquipped", function(entry) if entry then onOfferedItemChanged(entry:GetID(), 0) end end)
RIFT.Hooks.Add("itemMoved", function(entry) onOfferedItemChanged(entry:GetID(), 0) end)
RIFT.Hooks.Add("itemRemoved", function(id) onOfferedItemChanged(id, 0) end)

on("player_quit", function(id)
    local session = sessions[id]
    if not session or session.committing then return end

    cancelWithNotice(session, sideOf(session, id), "%s left, the trade was cancelled.", id)
end)

RIFT.Hooks.Add("characterUnloaded", function(character)
    for _, session in pairs(sessions) do
        for _, side in ipairs(session.sides) do
            if side.character == character and not session.committing then
                cancelWithNotice(session, side, "%s left, the trade was cancelled.")
                return
            end
        end
    end
end)
