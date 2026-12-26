local camp_store = {}
local Store = {}
Store.__index = Store

local SHIPPED_DIR = "SmartCampPicker/navmesh_distances"
local COLLECTED_DIR = "SmartCampPicker/collected"
local STATE_PATH = COLLECTED_DIR .. "/state.json"
local CAMP_RADIUS_SQUARED = 50 * 50
local TIME_BUDGET = 0.002
local QUERY_BUDGET = 100

local function stage_path(dir, stage)
    return string.format("%s/stage_%d.json", dir, stage)
end

local function load(io, path)
    local ok, value = pcall(io.load, path)
    if ok and type(value) == "table" then return value end
end

local function dump(io, path, value)
    local ok, written = pcall(io.dump, path, value)
    return ok and written == true
end

local function squared_distance(a, b)
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return dx * dx + dy * dy + dz * dz
end

local function nearest(camps, pos)
    if not pos then return nil end

    local best_index, best_distance = nil, math.huge
    for index, camp in ipairs(camps) do
        local distance = squared_distance(camp, pos)
        if distance < best_distance then
            best_index, best_distance = index, distance
        end
    end
    if best_distance <= CAMP_RADIUS_SQUARED then return best_index end
end

local function position(values)
    return { x = values[1] + 0.0, y = values[2] + 0.0, z = values[3] + 0.0 }
end

local function finite(value)
    return type(value) == "number" and value > -math.huge and value < math.huge
end

local function valid_distance(value)
    return finite(value) and value >= 0
end

local function same_distances(a, b)
    if not a or not b then return a == b end
    if #a ~= #b then return false end
    for index, value in ipairs(a) do
        if value ~= b[index] then return false end
    end
    return true
end

local function array_length(value)
    if type(value) ~= "table" then return nil end
    local length, count = #value, 0
    for key in pairs(value) do
        if type(key) ~= "number" or not math.tointeger(key) or key < 1 or key > length then
            return nil
        end
        count = count + 1
    end
    if count == length then return count end
end

local function valid_position(values)
    return array_length(values) == 3 and finite(values[1]) and finite(values[2]) and finite(values[3])
end

local function integer_key(key)
    if type(key) ~= "string" then return false end
    local number = math.tointeger(tonumber(key))
    return number ~= nil and tostring(number) == key
end

local function copy_map(values)
    local result = {}
    for key, value in pairs(values) do result[key] = value end
    return result
end

local function new_stage(camps, areas, shipped)
    local paired = {}
    if shipped then
        for _, camp in ipairs(camps) do
            local match = nearest(shipped.camps, camp)
            if match then paired[match] = true end
        end
        for index, camp in ipairs(shipped.camps) do
            if not paired[index] then camps[#camps + 1] = camp end
        end
    end
    local area_count = 0
    for _ in pairs(areas) do area_count = area_count + 1 end
    return {
        camps = camps,
        areas = areas,
        area_count = area_count,
        saved_camp_count = #camps,
        saved_areas = copy_map(areas),
    }
end

local function read_shipped(data, stage)
    if not data or data.stage ~= stage or not array_length(data.camps) or type(data.areas) ~= "table" then
        return nil
    end
    local camps, ids = {}, {}
    for index, camp in ipairs(data.camps) do
        if type(camp) ~= "table" or not valid_position(camp.pos)
            or not finite(camp.campID) or not math.tointeger(camp.campID) then
            return nil
        end
        local id = tostring(math.tointeger(camp.campID))
        if ids[id] then return nil end
        camps[index] = position(camp.pos)
        ids[id] = index
    end
    local areas = {}
    for key, area in pairs(data.areas) do
        if not integer_key(key) or type(area) ~= "table" or type(area.distances) ~= "table" then
            return nil
        end
        local distances = {}
        for id, distance in pairs(area.distances) do
            if not ids[id] or not valid_distance(distance) or not math.tointeger(distance) then return nil end
            distances[ids[id]] = distance
        end
        areas[key] = distances
    end
    return { camps = camps, areas = areas }
end

local function read_collected(data)
    if not data or data.version ~= 1 then return nil end
    local positions, areas = data.camps, data.areas
    if positions == nil then positions = {} end
    if areas == nil then areas = {} end
    local camp_count = array_length(positions)
    if not camp_count or type(areas) ~= "table" then return nil end

    local camps = {}
    for index, camp in ipairs(positions) do
        if not valid_position(camp) then return nil end
        camps[index] = position(camp)
    end
    for key, distances in pairs(areas) do
        local count = array_length(distances)
        if not integer_key(key) or not count or count > camp_count then return nil end
        for _, distance in ipairs(distances) do
            if not valid_distance(distance) then return nil end
        end
    end
    return camps, areas
end

local function read_state(data)
    if not data or data.version ~= 1 or type(data.measuring) ~= "boolean" then return nil end
    local order = data.order
    if order == nil then order = {} end
    if type(order) ~= "table" then return nil end

    local latest = 0
    for stage, sequences in pairs(order) do
        if not integer_key(stage) or type(sequences) ~= "table" then return nil end
        for key, sequence in pairs(sequences) do
            if not integer_key(key) or type(sequence) ~= "number"
                or not math.tointeger(sequence) or sequence < 0 then
                return nil
            end
            latest = math.max(latest, math.tointeger(sequence))
        end
    end
    return order, latest, data.measuring
end

function camp_store.new(io)
    local order, sequence, measuring_off = read_state(load(io, STATE_PATH))
    local store = setmetatable({
        io = io,
        shipped = {},
        stages = {},
        dirty = {},
        persisted_stages = {},
        resetting_stages = {},
        shipped_stages = 0,
        shipped_camps = 0,
        map_count = 0,
        camp_count = 0,
        area_count = 0,
        measuring_off = measuring_off or false,
        order = order or {},
        sequence = sequence or 0,
    }, Store)
    for _, stage in ipairs(io.list_stages(SHIPPED_DIR)) do
        local shipped = read_shipped(load(io, stage_path(SHIPPED_DIR, stage)), stage)
        if shipped then
            store.shipped[stage] = shipped
            store.shipped_stages = store.shipped_stages + 1
            store.shipped_camps = store.shipped_camps + #shipped.camps
        end
    end
    for _, stage in ipairs(io.list_stages(COLLECTED_DIR)) do
        store.persisted_stages[stage] = true
        local camps, areas = read_collected(load(io, stage_path(COLLECTED_DIR, stage)))
        if camps then
            local data = new_stage(camps, areas, store.shipped[stage])
            store.stages[stage] = data
            if data.area_count > 0 then
                store.map_count = store.map_count + 1
                store.camp_count = store.camp_count + #data.camps
                store.area_count = store.area_count + data.area_count
            end
        end
    end
    return store
end

local function get_stage(store, stage)
    local data = store.stages[stage]
    if not data then
        data = new_stage({}, {}, store.shipped[stage])
        store.stages[stage] = data
    end
    return data
end

local function has_closer(camp, pos, positions)
    local distance = squared_distance(camp, pos)
    for _, other in ipairs(positions) do
        if squared_distance(camp, other) < distance then return true end
    end
    return false
end

function Store:record_camps(stage, positions)
    local data = get_stage(self, stage)
    local previous_count = #data.camps
    for _, pos in ipairs(positions) do
        local match = nearest(data.camps, pos)
        if not match or has_closer(data.camps[match], pos, positions) then
            data.camps[#data.camps + 1] = { x = pos.x + 0.0, y = pos.y + 0.0, z = pos.z + 0.0 }
            if data.area_count > 0 then self.camp_count = self.camp_count + 1 end
            self.dirty[stage] = true
        end
    end
    local visit = self.visit
    if visit and visit.stage == stage and #data.camps > previous_count then
        visit.areas = {}
        visit.remaining = nil
    end
end

local function write_state(store, measuring)
    return dump(store.io, STATE_PATH, { version = 1, measuring = measuring, order = store.order })
end

local function area_precedes(a, b)
    if a.complete ~= b.complete then return not a.complete end
    if a.complete and a.sequence ~= b.sequence then return a.sequence < b.sequence end
    return a.number < b.number
end

local function measure_area(camps, area, query)
    local distances, complete, found_path = {}, true, false
    for index, camp in ipairs(camps) do
        local ok, distance = pcall(query, camp, area)
        if ok and distance == false then
            distance = math.sqrt(squared_distance(camp, area))
        elseif ok and valid_distance(distance) then
            found_path = true
        end

        if ok and valid_distance(distance) then
            local integer, fraction = math.modf(distance)
            distances[index] = fraction >= 0.5 and integer + 1 or integer
        else
            complete = false
        end
    end
    return complete and distances or nil, found_path
end

local function start_visit(store, stage)
    if not store.visit or store.visit.stage ~= stage then
        store.visit = { stage = stage, areas = {} }
    end
    return store.visit
end

local function finish_visit_area(visit, key)
    if visit and not visit.areas[key] then
        visit.areas[key] = true
        visit.remaining = visit.remaining - 1
    end
end

function Store:needs_measuring(stage)
    local visit = start_visit(self, stage)
    return not self.measuring_off and visit.remaining ~= 0
end

local function measure(self, stage, areas, query, clock, started_at, due_only)
    local data = get_stage(self, stage)
    local stage_key = tostring(math.tointeger(stage))
    local sequences = self.order[stage_key] or {}
    local pending = {}
    local visit = self.visit and self.visit.stage == stage and self.visit
    local camp_count, measured, total = #data.camps, 0, 0
    for number, pos in pairs(areas) do
        total = total + 1
        local key = tostring(number)
        local distances = data.areas[key]
        local complete = distances ~= nil and #distances == camp_count
        if complete then measured = measured + 1 end
        if visit and camp_count > 0 and visit.areas[key] == nil then
            visit.areas[key] = false
            visit.remaining = (visit.remaining or 0) + 1
        end
        if not due_only or not visit.areas[key] then
            pending[#pending + 1] = {
                key = key, number = number, pos = pos, complete = complete, sequence = sequences[key] or 0,
            }
        end
    end
    self.current = { stage = stage, camps = camp_count, measured = measured, total = total }
    if camp_count == 0 or #pending == 0 or self.measuring_off then return false end

    table.sort(pending, area_precedes)
    if not write_state(self, true) then return false end

    local results, found_path, queries, attempted = {}, false, 0, 0
    for index, area in ipairs(pending) do
        if index > 1 and (not started_at or clock() - started_at >= TIME_BUDGET
            or queries + camp_count > QUERY_BUDGET) then
            break
        end
        local distances, area_found_path = measure_area(data.camps, area.pos, query)
        found_path = found_path or area_found_path
        queries = queries + camp_count
        attempted = index
        if distances then results[#results + 1] = { area = area, distances = distances } end
    end

    if found_path then
        for _, result in ipairs(results) do
            local area, distances = result.area, result.distances
            local previous = data.areas[area.key]
            if not previous then
                if data.area_count == 0 then
                    self.map_count = self.map_count + 1
                    self.camp_count = self.camp_count + camp_count
                end
                data.area_count = data.area_count + 1
                self.area_count = self.area_count + 1
            end
            if not same_distances(previous, distances) then
                data.areas[area.key] = distances
                self.dirty[stage] = true
            end
            if not area.complete then self.current.measured = self.current.measured + 1 end
            self.sequence = self.sequence + 1
            sequences[area.key] = self.sequence
            finish_visit_area(visit, area.key)
        end
        if #results > 0 then self.order[stage_key] = sequences end
    end
    local stored = found_path and #results > 0
    if due_only then
        for index = 1, attempted do finish_visit_area(visit, pending[index].key) end
    end
    self.state_pending = not write_state(self, false)
    return stored
end

function Store:measure(stage, areas, query, clock, started_at)
    return measure(self, stage, areas, query, clock, started_at, false)
end

function Store:measure_due(stage, areas, query, clock, started_at)
    start_visit(self, stage)
    return measure(self, stage, areas, query, clock, started_at, true)
end

function Store:measure_one(stage, areas, query, clock)
    start_visit(self, stage)
    return measure(self, stage, areas, query, clock, nil, true)
end

function Store:status()
    return {
        maps = self.map_count,
        camps = self.camp_count,
        areas = self.area_count,
        measuring_off = self.measuring_off,
        current = self.current and copy_map(self.current),
    }
end

function Store:select(stage, target_areas, candidates)
    local shipped, measured = self.shipped[stage], self.stages[stage]
    if not shipped and not measured then return nil end

    local shipped_matches, measured_matches, scores = {}, {}, {}
    for index, candidate in ipairs(candidates) do
        if shipped then shipped_matches[index] = nearest(shipped.camps, candidate.pos) end
        if measured then measured_matches[index] = nearest(measured.camps, candidate.pos) end
    end
    for _, area in ipairs(target_areas) do
        local key = tostring(math.tointeger(area))
        local shipped_values = shipped and shipped.areas[key] or {}
        local measured_values = measured and measured.areas[key] or {}
        local shipped_count, measured_count = 0, 0
        for index in ipairs(candidates) do
            if shipped_values[shipped_matches[index]] ~= nil then shipped_count = shipped_count + 1 end
            if measured_values[measured_matches[index]] ~= nil then measured_count = measured_count + 1 end
        end
        local values, matches = measured_values, measured_matches
        if shipped_count > measured_count then values, matches = shipped_values, shipped_matches end
        for index in ipairs(candidates) do
            local distance = values[matches[index]]
            if distance and distance < (scores[index] or math.huge) then scores[index] = distance end
        end
    end

    local best_index, best_score = nil, math.huge
    for index, candidate in ipairs(candidates) do
        local score = scores[index]
        if score and score < best_score then
            best_index, best_score = candidate.index, score
        end
    end
    return best_index
end

local function stage_changed(data)
    if #data.camps ~= data.saved_camp_count then return true end
    for key, distances in pairs(data.areas) do
        if not same_distances(data.saved_areas[key], distances) then return true end
    end
    return false
end

local function write_stage(store, stage, data)
    local camps = {}
    if data then
        for index, camp in ipairs(data.camps) do
            camps[index] = { camp.x, camp.y, camp.z }
        end
    end
    local value = { version = 1, camps = camps, areas = data and data.areas or {} }
    return dump(store.io, stage_path(COLLECTED_DIR, stage), value)
end

function Store:flush()
    for stage in pairs(self.dirty) do
        local data = self.stages[stage]
        if not self.resetting_stages[stage] and not stage_changed(data) then
            self.dirty[stage] = nil
        elseif write_stage(self, stage, data) then
            data.saved_camp_count = #data.camps
            data.saved_areas = copy_map(data.areas)
            self.persisted_stages[stage] = true
            self.dirty[stage] = nil
            self.resetting_stages[stage] = nil
        end
    end
    for stage in pairs(self.resetting_stages) do
        if not self.dirty[stage] and write_stage(self, stage) then
            self.persisted_stages[stage] = nil
            self.resetting_stages[stage] = nil
        end
    end
    if self.state_pending then self.state_pending = not write_state(self, false) end
end

function Store:reset()
    self.stages = {}
    self.dirty = {}
    self.resetting_stages = copy_map(self.persisted_stages)
    self.map_count = 0
    self.camp_count = 0
    self.area_count = 0
    self.current = nil
    self.visit = nil
    self.order = {}
    self.sequence = 0
    self.measuring_off = false
    self.state_pending = true
    self:flush()
end

return camp_store
