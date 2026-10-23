RIFT.Log = RIFT.Log or {}

function RIFT.Log.Debug(component, message, ...)
    printDebug("RIFT." .. component .. ": " .. string.format(message, ...))
end

function RIFT.Log.Info(component, message, ...)
    printInfo("RIFT." .. component .. ": " .. string.format(message, ...))
end

function RIFT.Log.Warning(component, message, ...)
    printWarning("RIFT." .. component .. ": " .. string.format(message, ...))
end

function RIFT.Log.Error(component, message, ...)
    printError("RIFT." .. component .. ": " .. string.format(message, ...))
end
