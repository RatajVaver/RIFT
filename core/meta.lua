RIFT.Meta = RIFT.Meta or {}

function RIFT.Meta.Init()
    RIFT.Meta.ServerId = getSecret("RIFT_SERVER_ID")
    if RIFT.Meta.ServerId == "" then
        RIFT.Log.Error("Meta", "Missing RIFT_SERVER_ID in ratchet/secrets.txt")
        return
    end

    R3.SetServerID(RIFT.Meta.ServerId)
end
