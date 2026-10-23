RIFT.Notify = RIFT.Notify or {}

RIFT.Notify.Types = {
    Error = { icon = "Error", color = Color(0xE5484D) },
    Warning = { icon = "Warning", color = Color(0xF5A524) },
    Success = { icon = "Check", color = Color(0x2ECC71) },
    Info = { icon = "Info", color = Color(0x3B82F6) },
}

function RIFT.Notify.Send(player, kind, text)
    if not player then return end

    local definition = RIFT.Notify.Types[kind]
    if not definition then
        RIFT.Log.Error("Notify", "Unknown RIFT.Notify type: %s", tostring(kind))
        return
    end

    player:Notify(definition.icon, text, definition.color)
end

function RIFT.Notify.Error(player, text)
    RIFT.Notify.Send(player, "Error", text)
end

function RIFT.Notify.Warning(player, text)
    RIFT.Notify.Send(player, "Warning", text)
end

function RIFT.Notify.Success(player, text)
    RIFT.Notify.Send(player, "Success", text)
end

function RIFT.Notify.Info(player, text)
    RIFT.Notify.Send(player, "Info", text)
end
