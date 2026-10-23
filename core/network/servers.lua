RIFT.Servers = RIFT.Servers or {}
RIFT.Servers.Cache = {}

function RIFT.Servers.Get(id)
    return RIFT.Servers.Cache[id]
end

function RIFT.Servers.Register(list)
    RIFT.Servers.Cache = {}
    for _, server in ipairs(list) do
        RIFT.Servers.Cache[server.id] = server
    end
end
