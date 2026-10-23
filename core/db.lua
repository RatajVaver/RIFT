RIFT.DB = RIFT.DB or {}

local migrations = {}

local function runMigration(sql)
    RIFT.DB.Handle:exec(sql, function(success, error)
        if not success then
            RIFT.Log.Error("DB", "Failed to run migration: %s", tostring(error))
        end
    end)
end

function RIFT.DB.Migrate(sql)
    if RIFT.DB.Handle then
        runMigration(sql)
    else
        table.insert(migrations, sql)
    end
end

function RIFT.DB.Init()
    local connectionString = getSecret("RIFT_DB")
    if connectionString == "" then
        RIFT.Log.Error("DB", "Missing RIFT_DB in ratchet/secrets.txt")
        return
    end

    RIFT.DB.Handle = dbConnect("mysql", connectionString)
    if not RIFT.DB.Handle then
        RIFT.Log.Error("DB", "Failed to connect to the database")
        return
    end

    for _, sql in ipairs(migrations) do
        runMigration(sql)
    end
    migrations = {}
end
