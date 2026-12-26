package.path = "reframework/autorun/?.lua;" .. package.path

local camp_store = require("smart_camp_picker.camp_store")

local shipped_dir = "SmartCampPicker/navmesh_distances"
local collected_dir = "SmartCampPicker/collected"

local function stage_path(dir, stage)
    return dir .. "/stage_" .. stage .. ".json"
end

local function copy(value, json_write)
    if type(value) ~= "table" then return value end
    if json_write and next(value) == nil then return nil end
    local result = {}
    for key, item in pairs(value) do
        result[key] = copy(item, json_write)
    end
    return result
end

local function equal(actual, expected, label)
    assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local function memory_io(files)
    local writes, guard_writes = {}, {}
    return {
        load = function(path) return copy(files[path]) end,
        dump = function(path, data)
            writes[#writes + 1] = path
            files[path] = copy(data, true)
            return true
        end,
        read_guard = function() return files.measuring == true end,
        write_guard = function(active)
            guard_writes[#guard_writes + 1] = active
            files.measuring = active
            return true
        end,
        list_stages = function(dir)
            local stages = {}
            for path in pairs(files) do
                local stage = path:match("^" .. dir .. "/stage_(%-?%d+)%.json$")
                if stage then stages[#stages + 1] = tonumber(stage) end
            end
            return stages
        end,
    }, writes, guard_writes
end

local function pos(x, y, z)
    return { x = x, y = y or 0, z = z or 0 }
end

local function shipped_camp(id, x, y, z)
    return { campID = id, pos = { x, y or 0, z or 0 }, source = "beacon" }
end

local function known_camps()
    local shipped_path = stage_path(shipped_dir, 0)
    local path = stage_path(collected_dir, 0)
    local files = { [shipped_path] = { stage = 0, camps = { shipped_camp(1, 0) }, areas = {} } }
    local io, writes = memory_io(files)
    local store = camp_store.new(io)
    equal(store.shipped_stages, 1, "loaded shipped stages")
    equal(store.shipped_camps, 1, "loaded shipped camps")
    store:record_camps(0, { pos(1) })
    store:record_camps(0, { pos(50) })
    store:flush()
    equal(#writes, 0, "known beacons do not create a collected file")
    store:record_camps(0, { pos(51) })
    store:record_camps(0, { pos(52) })
    equal(#writes, 0, "recording only changes memory")
    store:flush()
    equal(#files[path].camps, 2, "the new beacon is recorded once alongside shipped camps")
    equal(files[path].camps[2][1], 51, "new camp position is retained")
end

local function close_shipped_camps()
    local path = stage_path(collected_dir, 2)
    local files = {
        [stage_path(shipped_dir, 2)] = {
            stage = 2,
            camps = { shipped_camp(3, 952, -142, -180), shipped_camp(6, 918, -112, -201) },
            areas = {},
        },
        [path] = { version = 1, camps = { { 918, -112, -201 } }, areas = { ["1"] = { 42 } } },
    }
    local io, writes = memory_io(files)
    local store = camp_store.new(io)
    store:flush()
    equal(#writes, 0, "loading shipped additions alone does not write")
    store:record_camps(2, { pos(2000) })
    store:flush()
    equal(#files[path].camps, 3, "two close shipped camps and a new camp")
    equal(files[path].camps[1][1], 918, "collected camp keeps its slot")
    equal(files[path].camps[2][1], 952, "unpaired shipped camp is appended")
    equal(files[path].areas["1"][1], 42, "existing distance keeps its camp")
end

local function close_new_camps()
    local path = stage_path(collected_dir, 12)
    local files = {}
    local io, writes = memory_io(files)
    local store = camp_store.new(io)
    local beacons = { pos(952, -142, -180), pos(918, -112, -201) }
    store:record_camps(12, beacons)
    store:record_camps(12, { beacons[2], beacons[1] })
    store:flush()
    equal(#files[path].camps, 2, "close beacons in one list stay separate camps")
    store:record_camps(12, { pos(953, -142, -180) })
    store:flush()
    equal(#writes, 1, "a later beacon near a known camp adds nothing")
end

local function shipped_without_metadata()
    local io = memory_io({
        [stage_path(shipped_dir, 0)] = {
            stage = 0,
            camps = { { campID = 1, pos = { 0, 0, 0 } } },
            areas = { ["1"] = { distances = { ["1"] = 10 } } },
        },
    })
    equal(camp_store.new(io):select(0, { 1 }, { { index = 3, pos = pos(0) } }), 3, "unused shipped fields are optional")
end

known_camps()
close_shipped_camps()
close_new_camps()
shipped_without_metadata()

local function still_clock()
    return 0
end

local function measuring_and_no_path()
    local path = stage_path(collected_dir, 12)
    local files = {
        [path] = {
            version = 1,
            camps = { { 0, 0, 0 }, { 60, 0, 0 } },
            areas = { ["3"] = { 23, 24 }, ["4"] = { 33, 34 } },
        },
    }
    local io = memory_io(files)
    local store = camp_store.new(io)
    local areas = { pos(4, 3), pos(10), pos(20), pos(30) }
    local guarded = true
    local function query(camp, area)
        guarded = guarded and files.measuring == true
        if area == areas[1] then return false end
        if area == areas[2] then return camp.x == 0 and 1.5 or false end
        if camp.x == 0 then return 100 end
        if area == areas[3] then return nil end
        error("query raised")
    end
    equal(store:measure(12, areas, query), true, "successful areas are stored")
    equal(guarded, true, "guard is on during each query")
    equal(files.measuring, false, "guard is cleared after a query raises")
    store:flush()
    local distances = files[path].areas
    equal(distances["1"][1], 5, "straight-line fallback uses the beacon and area positions")
    equal(distances["1"][2], 56, "straight-line fallback is rounded")
    equal(distances["2"][1], 2, "query distance is rounded")
    equal(distances["2"][2], 50, "a successful area can include a fallback")
    equal(distances["3"][1], 23, "nil preserves an area's previous values")
    equal(distances["4"][1], 33, "a raised error preserves an area's previous values")
    equal(files[path].order["3"], nil, "a failed area keeps its sequence")
    store:needs_measuring(14)
    equal(store:measure(12, areas, function() return false end), false, "all false stores nothing")
    store:flush()
    equal(files[path].areas["2"][1], 2, "all false preserves existing distances")
end

local function order_across_restarts()
    local path = stage_path(collected_dir, 12)
    local files = {
        [path] = {
            version = 1,
            camps = { { 0, 0, 0 }, { 60, 0, 0 } },
            areas = { ["1"] = { 1, 1 }, ["2"] = { 2, 2 }, ["4"] = { 4 } },
            order = { ["1"] = 10 },
        },
    }
    local io = memory_io(files)
    local areas = { pos(1), pos(2), pos(3), pos(4) }
    local function expired_clock() return 0.002 end

    for _, expected in ipairs({ 3, 4, 2, 1, 3 }) do
        local store = camp_store.new(io)
        local queried = {}
        local stored = store:measure_due(12, areas, function(_, area)
            queried[#queried + 1] = area.x
            return area.x
        end, expired_clock, 0)
        store:flush()
        equal(stored, true, "the first area runs with an expired time budget")
        equal(table.concat(queried, ","), expected .. "," .. expected, "area order after restart")
    end
end

local function damaged_order()
    local path = stage_path(collected_dir, 12)
    for _, order in ipairs({ true, { ["1"] = 10, ["2"] = "late" }, { [1] = 10 }, { ["1"] = 0.5 } }) do
        local io = memory_io({
            [path] = {
                version = 1,
                camps = { { 0, 0, 0 }, { 60, 0, 0 } },
                areas = { ["1"] = { 20, 1 }, ["2"] = { 1, 20 } },
                order = order,
            },
        })
        local store = camp_store.new(io)
        local candidates = { { index = 3, pos = pos(0) }, { index = 7, pos = pos(60) } }
        equal(store:select(12, { 1 }, candidates), 7, "damaged order preserves camps and distances")
        local queried = {}
        store:measure_due(12, { pos(1), pos(2) }, function(_, area)
            queried[#queried + 1] = area.x
            return 5
        end, function() return 0.002 end, 0)
        equal(table.concat(queried, ","), "1,1", "damaged order falls back to numeric area order")
    end
end

local function query_budget()
    local io = memory_io({})
    local store = camp_store.new(io)
    local camps = {}
    for index = 1, 30 do camps[index] = pos(index * 60) end
    store:record_camps(12, camps)
    local calls = 0
    local areas = { pos(1), pos(2), pos(3) }
    store:measure_due(12, areas, function()
        calls = calls + 1
        return 7
    end, still_clock, 0)
    equal(calls, 60, "query budget stops before another complete area")
    equal(store:status().current.measured, 2, "budget stores two complete areas")
end

local function crash_guard()
    local files = {
        measuring = true,
        [stage_path(shipped_dir, 0)] = { stage = 0, camps = { shipped_camp(1, 0) }, areas = {} },
    }
    local io, writes, guard_writes = memory_io(files)
    local read_guard = io.read_guard
    local guard_reads = 0
    io.read_guard = function()
        guard_reads = guard_reads + 1
        return read_guard()
    end
    local calls = 0
    local function query()
        calls = calls + 1
        return 1
    end
    for restart = 1, 2 do
        local store = camp_store.new(io)
        equal(store:status().measuring_off, true, "a persisted guard disables measurements")
        equal(store:measure(0, { pos(1) }, query), false, "crash guard blocks measurement")
        store:flush()
        equal(guard_reads, restart, "each store reads the guard once")
    end
    equal(#writes, 0, "a blocked measurement does not write stage data")
    equal(#guard_writes, 0, "a crash guard is left on disk")
    files.measuring = nil
    for _, reject in ipairs({ function() return false end, function() error("write failed") end }) do
        io.write_guard = reject
        local store = camp_store.new(io)
        equal(store:measure(0, { pos(1) }, query), false, "an unwritten guard blocks measurement")
    end
    equal(calls, 0, "guarded paths never query")
end

local function guard_clear_retry()
    local files = {}
    local io, writes, guard_writes = memory_io(files)
    local write_guard = io.write_guard
    local failures = 0
    io.write_guard = function(active)
        if not active and failures < 2 then
            failures = failures + 1
            if failures == 1 then return false end
            error("guard clear failed")
        end
        return write_guard(active)
    end
    local store = camp_store.new(io)
    store:record_camps(12, { pos(0) })
    equal(store:measure(12, { pos(1) }, function() return 10 end), true, "a guard clear failure retains results")
    equal(files.measuring, true, "failed clear leaves the guard set")
    store:flush()
    equal(files.measuring, true, "failed flush clear leaves the guard set")
    equal(#writes, 1, "guard clear failure does not block the stage write")
    store:flush()
    equal(files.measuring, false, "next flush clears the guard")
    store:flush()
    equal(#writes, 1, "guard retries do not repeat the stage write")
    equal(#guard_writes, 2, "flush does not repeat a successful guard clear")
end

local function no_measurement()
    local io, writes, guard_writes = memory_io({})
    local store = camp_store.new(io)
    local calls = 0
    local function query()
        calls = calls + 1
        return 1
    end
    equal(store:measure(12, { pos(1) }, query), false, "no known camps")
    equal(store:status().current.total, 1, "status reflects the areas passed without camps")
    equal(store:status().current.measured, 0, "no camps leaves the area unmeasured")
    store:record_camps(12, { pos(0) })
    equal(store:measure(12, {}, query), false, "no areas")
    equal(store:status().current.total, 0, "status reflects an empty area list")
    equal(store:status().current.camps, 1, "status still counts the known camp")
    equal(#writes, 0, "a no-op measurement writes no stage")
    equal(#guard_writes, 0, "a no-op measurement writes no guard")
    equal(calls, 0, "a no-op measurement queries nothing")
end

measuring_and_no_path()
order_across_restarts()
damaged_order()
query_budget()
crash_guard()
guard_clear_retry()
no_measurement()

local function selection()
    local files = {
        [stage_path(shipped_dir, 0)] = {
            stage = 0,
            camps = { shipped_camp(1, 0), shipped_camp(2, 60), shipped_camp(3, 120), shipped_camp(4, 180) },
            areas = {
                ["1"] = { center = { 0, 0, 0 }, distances = { ["1"] = 10, ["2"] = 30, ["3"] = 20, ["4"] = 40 } },
                ["2"] = { center = { 0, 0, 0 }, distances = { ["1"] = 100, ["2"] = 80, ["3"] = 90, ["4"] = 1 } },
                ["4"] = { center = { 0, 0, 0 }, distances = { ["1"] = 1 } },
            },
        },
        [stage_path(collected_dir, 0)] = {
            version = 1,
            camps = { { 0, 0, 0 }, { 60, 0, 0 }, { 120, 0, 0 }, { 180, 0, 0 } },
            areas = { ["1"] = { 900, 1, 800 }, ["2"] = { 55, 2, 77, 110 }, ["3"] = { 5, 5 }, ["4"] = { 9, 7 } },
        },
    }
    local io = memory_io(files)
    local store = camp_store.new(io)
    local candidates = {
        { index = 7 },
        { index = 4, pos = pos(500) },
        { index = 11, pos = pos(42) },
        { index = 0, pos = pos(0) },
        { index = 25, pos = pos(120) },
        { index = 16, pos = pos(180) },
    }
    equal(store:select(0, { 1 }, candidates), 0, "greater shipped coverage uses only shipped values")
    equal(store:select(0, { 2 }, candidates), 11, "equal coverage uses measured values and the nearest beacon")
    equal(store:select(0, { 1, 2 }, candidates), 11, "minimum across target areas wins")
    equal(store:select(0, { 3 }, candidates), 11, "equal scores keep the earlier candidate")
    equal(store:select(0, { 4 }, candidates), 11, "greater measured coverage uses only measured values")
    equal(store:select(0, { 99 }, candidates), nil, "without any distance the game keeps its selection")
    equal(store:select(0, { 1 }, { candidates[1], candidates[2] }), nil, "missing and unmatched beacons have no value")
end

selection()

local function storage_and_open_stages()
    local path = stage_path(collected_dir, 12)
    local files = {}
    local io, writes = memory_io(files)
    local dump = io.dump
    local failures = 0
    io.dump = function(write_path, value)
        if write_path == path and failures < 2 then
            failures = failures + 1
            if failures == 1 then return false end
            error("stage write failed")
        end
        return dump(write_path, value)
    end

    local store = camp_store.new(io)
    store:record_camps(12, { pos(0), pos(60) })
    local areas = { pos(10) }
    local function query(camp) return camp.x + 10 end
    equal(store:measure(12.0, areas, query), true, "an unshipped stage measures")
    store:flush()
    equal(files[path], nil, "a false write leaves the stage unsaved")
    store:flush()
    equal(files[path], nil, "a raised write leaves the stage unsaved")
    store:flush()
    store = camp_store.new(io)
    local candidates = { { index = 19, pos = pos(0) }, { index = 2, pos = pos(60) } }
    equal(store:select(12, { 1.0 }, candidates), 19, "an unshipped stage selects after retry and reload")
    equal(store:status().areas, 1, "reload counts measured areas")
    local write_count = #writes
    store:measure(12, areas, query)
    equal(#writes, write_count, "a storing measurement defers stage writes")
    store:flush()
    equal(#writes, write_count + 1, "an updated sequence needs one stage write with identical distances")
    store:flush()
    equal(#writes, write_count + 1, "a second flush has nothing left to write")
    local previous_sequence = files[path].order["1"]
    store:needs_measuring(14)
    store:measure(12, areas, function() return 5 end)
    store:needs_measuring(14)
    store:measure(12, areas, query)
    write_count = #writes
    store:flush()
    equal(#writes, write_count + 1, "flush writes the new sequence once even when distances return to their saved values")
    equal(files[path].areas["1"][1], 10, "flush retains the final distances")
    assert(files[path].order["1"] > previous_sequence, "flush retains the later sequence")
    write_count = #writes
    store:needs_measuring(14)
    equal(store:measure(12, areas, function() return false end), false, "an all-no-path call stores nothing")
    store:flush()
    equal(#writes, write_count, "no stored distance or new camp means no stage write")
    for _, written_path in ipairs(writes) do equal(written_path, path, "only the collected stage is written") end
end

local function shipped_fixture(stage)
    return {
        stage = stage,
        camps = { shipped_camp(1, 0), shipped_camp(2, 60) },
        areas = { ["1"] = { center = { 0, 0, 0 }, distances = { ["1"] = 10, ["2"] = 60 } } },
    }
end

local function damaged_files()
    local path = stage_path(collected_dir, 0)
    local healthy_path = stage_path(collected_dir, 12)
    local shipped_path = stage_path(shipped_dir, 0)
    local broken_shipped_path = stage_path(shipped_dir, 5)
    local candidates = { { index = 4, pos = pos(0) }, { index = 7, pos = pos(60) } }
    local bad_distances = {
        { 1, 2, 3 }, { -1, 2 }, { math.huge, 2 }, { 0 / 0, 2 }, { false, 2 }, { [1] = 5, [3] = 6 },
    }
    local bad_values = { "file is not a table", { version = 2 }, { version = 1, areas = true } }
    for _, distances in ipairs(bad_distances) do
        bad_values[#bad_values + 1] = {
            version = 1, camps = { { 0, 0, 0 }, { 60, 0, 0 } }, areas = { ["1"] = { 90, 1 }, ["2"] = distances },
        }
    end
    for _, camp in ipairs({ { 0, 0 }, { 0, 0, math.huge }, { 0, 0, 0, 0 } }) do
        bad_values[#bad_values + 1] = { version = 1, camps = { { 0, 0, 0 }, camp }, areas = { ["1"] = { 90, 1 } } }
    end
    for _, bad in ipairs(bad_values) do
        local files = {
            [path] = bad,
            [healthy_path] = { version = 1, camps = { { 0, 0, 0 }, { 60, 0, 0 } }, areas = { ["1"] = { 90, 1 } } },
            [shipped_path] = shipped_fixture(0),
            [broken_shipped_path] = { stage = 5, camps = { { campID = 1, pos = { 0 } } }, areas = {} },
        }
        local io = memory_io(files)
        local store = camp_store.new(io)
        equal(store.shipped_stages, 1, "malformed shipped data does not count")
        equal(store.shipped_camps, 2, "only valid shipped camps count")
        equal(store:select(0, { 1 }, candidates), 4, "a damaged stage uses shipped data")
        equal(store:select(12, { 1 }, candidates), 7, "damage does not affect other stages")
    end

    local files = {
        [path] = true, [shipped_path] = shipped_fixture(0),
        [broken_shipped_path] = true,
    }
    local io = memory_io(files)
    local load = io.load
    io.load = function(file)
        if file == path then error("read failed") end
        if file == broken_shipped_path then return nil end
        return load(file)
    end
    io.read_guard = function() error("guard read failed") end
    local store = camp_store.new(io)
    equal(store.shipped_stages, 1, "nil load skips the shipped stage")
    equal(store:status().measuring_off, false, "raised guard read does not set the crash flag")
    equal(store:select(0, { 1 }, candidates), 4, "raised collected load uses shipped data")
end

local function status_and_reset()
    local files = {
        [stage_path(shipped_dir, 0)] = shipped_fixture(0),
        [stage_path(shipped_dir, 1)] = shipped_fixture(1),
        [stage_path(collected_dir, 0)] = { version = 1, camps = { { 0, 0, 0 }, { 60, 0, 0 } }, areas = { ["1"] = { 90, 10 } },
            order = { ["1"] = 20 } },
        [stage_path(collected_dir, 12)] = { version = 1, camps = { { 100, 0, 0 } }, areas = { ["1"] = { 90 }, ["2"] = { 10 } },
            order = { ["1"] = 21 } },
        measuring = true,
    }
    local io = memory_io(files)
    local store = camp_store.new(io)
    equal(store:status().current, nil, "current stage is absent before a measurement attempt")
    store:record_camps(0, { pos(125) })
    store:record_camps(7, { pos(80) })
    local areas = { pos(10), pos(20) }
    local function query(camp) return camp.x end
    equal(store:measure(0, areas, query), false, "a persisted crash guard still blocks queries")
    local status = store:status()
    equal(status.maps, 2, "only measured maps count")
    equal(status.camps, 4, "count all known camps of measured maps")
    equal(status.areas, 3, "count all stored areas")
    equal(status.current.stage, 0, "current refers to the last attempted stage")
    equal(status.current.camps, 3, "recording appends to the known camps")
    equal(status.current.measured, 0, "areas missing a camp are incomplete")
    equal(status.current.total, 2, "current total is the number of passed areas")
    local candidates = { { index = 1, pos = pos(0) }, { index = 8, pos = pos(60) } }
    equal(store:select(0, { 1 }, candidates), 8, "selection works with measuring disabled")
    store:reset()
    for _, reset_store in ipairs({ store, camp_store.new(io) }) do
        status = reset_store:status()
        equal(status.maps, 0, "reset clears measured maps")
        equal(status.camps, 0, "reset clears collected camp counts")
        equal(status.areas, 0, "reset clears measured areas")
        equal(status.current, nil, "reset clears the last measurement")
        equal(status.measuring_off, false, "reset clears the crash guard")
        equal(reset_store:select(0, { 1 }, candidates), 1, "reset restores shipped selection")
        equal(reset_store:select(12, { 1 }, { { index = 4, pos = pos(100) } }), nil, "reset clears unshipped selection")
    end
    equal(files.measuring, false, "reset persists the cleared guard")
    for _, stage in ipairs({ 0, 12 }) do
        local data = files[stage_path(collected_dir, stage)]
        equal(data.camps, nil, "reset clears camps on disk")
        equal(data.areas, nil, "reset clears distances on disk")
        equal(data.order, nil, "reset clears order on disk")
    end
    store = camp_store.new(io)
    equal(store:measure(0, areas, query), true, "measurement resumes after reset and restart")
    equal(store:status().maps, 1, "new measurements populate status")
    equal(store:status().camps, 2, "only shipped camps remain after reset")
    equal(store:status().areas, 2, "new areas populate status")
    equal(store:measure(12, areas, query), false, "reset removes unshipped beacons")
end

storage_and_open_stages()
damaged_files()
status_and_reset()

local function ordinary_play_order()
    local files = {
        [stage_path(collected_dir, 0)] = {
            version = 1,
            camps = { { 0, 0, 0 }, { 60, 0, 0 } },
            areas = { ["1"] = { 1, 1 }, ["2"] = { 2, 2 }, ["4"] = { 4 } },
            order = { ["1"] = 10 },
        },
    }
    local io, _, guard_writes = memory_io(files)
    local store = camp_store.new(io)
    local areas = { pos(1), pos(2), pos(3), pos(4) }
    local queried = {}
    local function query(_, area)
        queried[#queried + 1] = area.x
        return area.x
    end

    for _, expected in ipairs({ 3, 4, 2, 1 }) do
        queried = {}
        equal(store:needs_measuring(0), true, "the visit has a due area")
        equal(store:measure_one(0, areas, query), true, "one due area is stored")
        equal(table.concat(queried, ","), expected .. "," .. expected, "one whole area in measurement order")
    end
    equal(store:needs_measuring(0), false, "all areas are current this visit")
    local write_count = #guard_writes
    equal(store:measure_one(0, areas, query), false, "a finished visit does not measure again")
    equal(#guard_writes, write_count, "a finished visit does not write a guard")
    equal(#queried, 2, "a finished visit does not query")
    store:record_camps(0, { pos(1) })
    store:record_camps(1, { pos(120) })
    equal(store:needs_measuring(0), false, "duplicate and other-stage camps do not reopen the visit")

    store:needs_measuring(14)
    for _, expected in ipairs({ 3, 4, 2, 1 }) do
        queried = {}
        equal(store:measure_one(0, areas, query), true, "a return from the lobby refreshes each area")
        equal(table.concat(queried, ","), expected .. "," .. expected, "the new visit keeps the stored order")
    end
    equal(store:needs_measuring(0), false, "unchanged distances still count as stored in this visit")
    store:reset()
    equal(store:needs_measuring(0), true, "reset reopens a finished visit")
end

local function screen_measurements_during_visit()
    local io = memory_io({})
    local store = camp_store.new(io)
    local areas = { pos(1), pos(2), pos(3) }
    local queried = {}
    local function query(_, area)
        queried[area.x] = (queried[area.x] or 0) + 1
        return area.x
    end
    store:record_camps(0, { pos(0) })
    equal(store:measure_one(0, areas, query), true, "ordinary play starts the visit")
    queried = {}
    equal(store:measure(0, areas, query), true, "the first opening stores the remaining areas")
    equal(queried[1], nil, "the opening skips the stored area")
    equal(queried[2], 1, "the opening queries the second area once")
    equal(queried[3], 1, "the opening queries the third area once")
    equal(store:needs_measuring(0), false, "the opening finishes the visit")
    queried = {}
    equal(store:measure(0, areas, query), false, "a repeat opening stores nothing")
    equal(next(queried), nil, "a repeat opening queries nothing")
    store:reset()
    store:record_camps(0, { pos(0) })
    queried = {}
    equal(store:measure(0, areas, query), true, "a screen starts a fresh visit after reset")
    for index = 1, #areas do
        equal(queried[index], 1, "reset makes each area due again")
    end
end

local function screen_retries_incomplete_results()
    local path = stage_path(collected_dir, 0)
    local files = {
        [path] = { version = 1, camps = { { 0, 0, 0 }, { 60, 0, 0 } }, areas = { ["2"] = { 11, 12 } } },
    }
    local io = memory_io(files)
    local store = camp_store.new(io)
    local areas = { pos(1), pos(2) }
    equal(store:measure(0, areas, function(camp, area)
        if area.x == 2 and camp.x == 60 then return nil end
        return 7
    end), true, "a complete result is stored alongside a partial failure")
    store:flush()
    equal(files[path].areas["1"][2], 7, "the first area has a complete result")
    equal(files[path].areas["2"][2], 12, "a partial failure leaves the older result in place")

    local queried, unexpected = {}, 0
    equal(store:measure(0, areas, function(camp, area)
        if area.x ~= 2 then unexpected = unexpected + 1 end
        queried[camp.x] = (queried[camp.x] or 0) + 1
        return 9
    end), true, "the next opening stores the previously incomplete area")
    equal(unexpected, 0, "the retry skips the area already stored this visit")
    equal(queried[0], 1, "the retry queries the first camp once")
    equal(queried[60], 1, "the retry queries the second camp once")
    store:flush()
    equal(files[path].areas["2"][1], 9, "the retry replaces the older result")
    equal(files[path].areas["2"][2], 9, "the retry stores both camp distances")
end

local function ordinary_play_failed_attempts()
    local io = memory_io({})
    local store = camp_store.new(io)
    local areas = { pos(1), pos(2), pos(3) }
    local queried = {}
    local function query(_, area)
        queried[#queried + 1] = area.x
        if area.x == 1 then return false end
        if area.x == 2 then return nil end
        return 3
    end

    store:record_camps(0, { pos(0) })
    equal(store:measure_one(0, areas, query), false, "all no-path queries store nothing")
    equal(store:measure_one(0, areas, query), false, "a failed query stores nothing")
    equal(store:measure_one(0, areas, query), true, "failed areas do not block later areas")
    equal(table.concat(queried, ","), "1,2,3", "each area is attempted once")
    equal(store:needs_measuring(0), false, "failed attempts count toward finishing the visit")
    local retried = {}
    equal(store:measure(0, areas, function(_, area)
        retried[area.x] = (retried[area.x] or 0) + 1
        return 8
    end), true, "a screen can retry failed areas")
    equal(retried[1], 1, "the screen retries the no-path area once")
    equal(retried[2], 1, "the screen retries the failed area once")
    equal(retried[3], nil, "the screen skips the area stored in ordinary play")
    equal(store:status().current.measured, 3, "the screen stores all areas after a successful retry")
    equal(store:needs_measuring(0), false, "screen retries do not reopen the ordinary play visit")

    store:record_camps(0, { pos(60) })
    equal(store:needs_measuring(0), true, "a new camp reopens a finished visit")
    queried = {}
    for _ = 1, 3 do store:measure_one(0, areas, query) end
    equal(table.concat(queried, ","), "1,1,2,2,3,3", "the new camp makes all areas due again")
    equal(store:needs_measuring(0), false, "the visit stops again after retrying with the new camp")
end

ordinary_play_order()
screen_measurements_during_visit()
screen_retries_incomplete_results()
ordinary_play_failed_attempts()

local function ordinary_play_crash_guard()
    local files = {
        measuring = true,
        [stage_path(shipped_dir, 0)] = { stage = 0, camps = { shipped_camp(1, 0) }, areas = {} },
    }
    local io, writes, guard_writes = memory_io(files)
    local store = camp_store.new(io)
    local calls = 0
    local function query()
        calls = calls + 1
        return 7
    end
    local areas = { pos(1) }

    equal(store:needs_measuring(0), false, "the persisted guard disables ordinary play measurements")
    equal(store:measure_one(0, areas, query), false, "a guarded measurement stores nothing")
    equal(calls, 0, "a guarded measurement never queries")
    equal(#writes, 0, "guarded ordinary play writes no stage")
    equal(#guard_writes, 0, "a persisted guard is left on disk")
    equal(store:status().current.stage, 0, "a guarded measurement still updates status")
    store:reset()
    equal(store:needs_measuring(0), true, "reset re-enables ordinary play measuring")
end

local function ordinary_play_loading()
    local io, writes, guard_writes = memory_io({})
    local store = camp_store.new(io)
    local reads, calls = 0, 0
    io.load = function() reads = reads + 1 end
    io.read_guard = function() reads = reads + 1 end
    io.list_stages = function()
        reads = reads + 1
        return {}
    end
    local function query()
        calls = calls + 1
        return 7
    end
    local areas = { pos(1) }

    equal(store:needs_measuring(0), true, "a fresh visit needs measurement before collecting data")
    equal(store:measure_one(0, areas, query), false, "no camps yet")
    equal(store:status().current.total, 1, "status counts areas seen while waiting for camps")
    equal(store:needs_measuring(0), true, "waiting for camps keeps the visit open")
    store:record_camps(0, { pos(0) })
    equal(store:measure_one(0, {}, query), false, "no areas yet")
    equal(store:status().current.total, 0, "status counts an empty area list")
    equal(store:needs_measuring(0), true, "waiting for areas keeps the visit open")
    equal(reads, 0, "checking ordinary play readiness never reads files")
    equal(#writes, 0, "checking readiness and waiting for data never write stages")
    equal(#guard_writes, 0, "checking readiness and waiting for data never write the guard")
    equal(calls, 0, "waiting for data never queries")
    equal(store:measure_one(0, areas, query), true, "one camp is enough to measure")
    equal(calls, 1, "a one-camp measurement queries once")
    equal(store:needs_measuring(0), false, "the loaded visit is finished")
    equal(store:measure_one(14, {}, query), false, "the lobby has nothing to measure")
    equal(store:needs_measuring(0), true, "measure_one observes a stage change even without areas")
end

local function ordinary_play_guard_and_storage()
    local path = stage_path(collected_dir, 0)
    local files = {}
    local io, writes = memory_io(files)
    local write_guard = io.write_guard
    local reject_guard = true
    io.write_guard = function(active)
        if reject_guard and active then return false end
        return write_guard(active)
    end
    local store = camp_store.new(io)
    store:record_camps(0, { pos(0), pos(60) })
    local areas = { pos(1), pos(2) }
    local calls, guarded = 0, true
    local function query(camp, area)
        calls = calls + 1
        guarded = guarded and files.measuring == true
        if area.x == 1 then error("query raised") end
        return camp.x == 0 and 8.5 or false
    end

    equal(store:measure_one(0, areas, query), false, "a guard write failure blocks measurement")
    equal(calls, 0, "an unwritten guard never permits queries")
    reject_guard = false
    equal(store:measure_one(0, areas, query), false, "a query error stores no distances")
    equal(calls, 2, "the area still runs once the guard can be written")
    equal(files.measuring, false, "ordinary play clears the guard after a query raises")
    equal(store:measure_one(0, areas, query), true, "the next area stores a complete result")
    equal(calls, 4, "the failed area is skipped and both camps in the next area are queried")
    equal(guarded, true, "the guard is written before querying either area")
    equal(files.measuring, false, "ordinary play clears the guard after a successful area")
    local current = store:status().current
    equal(current.stage, 0, "status follows the ordinary play measurement")
    equal(current.camps, 2, "status counts both camps")
    equal(current.measured, 1, "status counts only complete areas")
    equal(current.total, 2, "status includes every passed area")
    equal(files[path], nil, "ordinary play stages are only written by flush")
    store:flush()
    equal(writes[#writes], path, "flush writes the stage")
    local distances = files[path].areas
    equal(distances["1"], nil, "the raised query left no stored area")
    equal(distances["2"][1], 9, "ordinary play rounds the returned distance")
    equal(distances["2"][2], 58, "ordinary play stores the mod's straight-line fallback")
end

ordinary_play_crash_guard()
ordinary_play_loading()
ordinary_play_guard_and_storage()

local function due_batches()
    local io = memory_io({})
    local store = camp_store.new(io)
    local camps = {}
    for index = 1, 20 do camps[index] = pos(index * 60) end
    store:record_camps(0, camps)
    local areas = { pos(1), pos(2), pos(3), pos(4), pos(5) }
    local queried = {}
    local function query(camp, area)
        if camp.x == 60 then queried[#queried + 1] = area.x end
        if area.x == 2 then return nil end
        return 7
    end

    equal(store:needs_measuring(0), true, "a new visit is due")
    equal(store:measure_due(0, areas, query, still_clock, 0), true, "a batch stores the areas it can")
    equal(table.concat(queried, ","), "1,2,3", "a batch stops before exceeding the query budget")
    queried = {}
    store:measure_due(0, areas, query, still_clock, 0)
    equal(table.concat(queried, ","), "4,5", "the next batch skips stored and failed areas")
    equal(store:needs_measuring(0), false, "batches finish the visit")
    queried = {}
    equal(store:measure_due(0, areas, query, still_clock, 0), false, "a finished visit has no batch")
    equal(#queried, 0, "a finished visit does not query")

    store:needs_measuring(14)
    store:measure_due(0, areas, query, function() return 0.002 end, 0)
    equal(#queried, 1, "an expired time budget leaves one area per batch")
    local files = { measuring = true }
    store = camp_store.new(memory_io(files))
    store:record_camps(0, { pos(60) })
    queried = {}
    equal(store:measure_due(0, areas, query, still_clock, 0), false, "the crash guard blocks batches")
    equal(#queried, 0, "a guarded batch never queries")
end

due_batches()

local function failed_guard_set()
    local files = {}
    local io, _, guard_writes = memory_io(files)
    local write_guard = io.write_guard
    local reject = true
    io.write_guard = function(active)
        if active and reject then
            files.measuring = true
            return false
        end
        return write_guard(active)
    end
    local store = camp_store.new(io)
    store:record_camps(12, { pos(0) })
    local function query() return 5 end
    equal(store:status().guard_failed, false, "no guard failure before a measurement")
    equal(store:measure(12, { pos(1) }, query), false, "a failed guard set blocks measuring")
    equal(store:status().guard_failed, true, "status reports the failed guard set")
    store:flush()
    equal(files.measuring, false, "a guard that may have reached the disk is cleared without a query")
    reject = false
    equal(store:measure(12, { pos(1) }, query), true, "measuring resumes once the guard can be set")
    equal(store:status().guard_failed, false, "status follows the recovered guard")
end

failed_guard_set()
