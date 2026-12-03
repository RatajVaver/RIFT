function RIFT.AwaitAll(fns)
    local values = {}

    for i, result in ipairs(Task.All(fns)) do
        if not result[1] then
            return false, result[2] or result.error
        end
        values[i] = result[3]
    end

    return true, nil, table.unpack(values, 1, #fns)
end
