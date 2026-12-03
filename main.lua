-- RIFT: Roleplay Framework
--
-- DO NOT edit this plugin, unless you know what you're doing. Use schema for server-specific edits.
-- Also keep the framework up-to-date to make sure everything is in line with the Workshop mod.

RIFT = RIFT or {}

include("core/utils/log.lua")
include("core/utils/notify.lua")
include("core/utils/ratelimit.lua")
include("core/utils/hooks.lua")
include("core/utils/async.lua")

include("core/db.lua")
include("core/config.lua")
include("core/meta.lua")
include("core/modules.lua")

include("core/network/servers.lua")
include("core/network/players.lua")
include("core/network/commands.lua")

include("core/characters/init.lua")
include("core/characters/commands.lua")

include("core/inventory/slots.lua")
include("core/inventory/definitions.lua")
include("core/inventory/helpers.lua")
include("core/inventory/containers.lua")
include("core/inventory/items.lua")
include("core/inventory/writes.lua")
include("core/inventory/equipment.lua")
include("core/inventory/ui.lua")
include("core/inventory/placeables.lua")
include("core/inventory/actions.lua")
include("core/inventory/trade.lua")

RIFT.Meta.Init()
RIFT.DB.Init()
RIFT.Players.RegisterConnected()

export("Get", function() return RIFT end)
