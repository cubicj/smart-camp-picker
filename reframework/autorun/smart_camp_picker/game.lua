local game = {}

local function finite(value)
    return type(value) == "number" and value > -math.huge and value < math.huge
end

function game.valid_stage(stage)
    return type(stage) == "number" and stage >= 0 and math.tointeger(stage) ~= nil
end

local function plain_position(pos)
    if not pos then return nil end
    local ok, x, y, z = pcall(function() return pos.x, pos.y, pos.z end)
    if ok and finite(x) and finite(y) and finite(z) then
        return { x = x + 0.0, y = y + 0.0, z = z + 0.0 }
    end
end

local function nullable_position(value)
    if value == nil then return nil end
    local ok, has_value = pcall(function() return value._HasValue end)
    if not ok or has_value == nil then
        ok, has_value = pcall(function() return value:call("get_HasValue") end)
    end
    if not ok or not has_value then return nil end

    local read, pos = pcall(function() return plain_position(value._Value) end)
    if read and pos then return pos end
    read, pos = pcall(function() return plain_position(value:call("get_Value")) end)
    if read then return pos end
end

local function find_method(type_name, method_name)
    local definition = sdk.find_type_definition(type_name)
    return definition and definition:get_method(method_name)
end

local distance_ok, query_nearest_tent, single_type = pcall(function()
    return find_method("app.CharacterUtil", "queryNearestTent"), sdk.find_type_definition("System.Single")
end)

if distance_ok and query_nearest_tent and single_type then
    function game.query(camp, area)
        local ok, distance = pcall(function()
            local list = sdk.create_instance("System.Collections.Generic.List`1<via.vec3>", true)
            if not list then return nil end
            list:call(".ctor")
            local value = ValueType.new(single_type)
            value:set_field("m_value", 99999.0)
            local found = query_nearest_tent:call(nil, Vector3f.new(camp.x, camp.y, camp.z),
                Vector3f.new(area.x, area.y, area.z), list, value:address())
            if found == false then return false end
            if found ~= true then return nil end

            local result = value:get_field("m_value")
            if type(result) == "number" and result > 0 and result < 99999.0 then return result end
        end)
        if ok then return distance end
    end
end

local stage_unavailable, areas_unavailable = false, false

function game.measuring_off()
    return not game.query or stage_unavailable or areas_unavailable
end

function game.current_stage()
    local ok, manager, stage = pcall(function()
        local field = sdk.get_managed_singleton("app.MasterFieldManager")
        if field then return field, field:call("get_CurrentStage") end
    end)
    stage_unavailable = not ok
    if ok and game.valid_stage(stage) then return stage, manager end
end

function game.area_positions(stage, manager)
    local ok, areas_manager = pcall(function() return manager:call("get_ZoneAreaFeildInfoManager") end)
    if not ok then
        areas_unavailable = true
        return nil
    end
    if not areas_manager then return {} end

    local areas, any_read = {}, false
    for area = 1, 63 do
        local read, value = pcall(function()
            return areas_manager:call("getAreaPos(app.FieldDef.STAGE, System.Int32)", stage, area)
        end)
        if read then
            any_read = true
            areas[area] = nullable_position(value)
        end
    end
    areas_unavailable = not any_read
    if any_read then return areas end
end

function game.quest_candidates(gui)
    local list = gui:get_CurrentStartPointList()
    if not list or list._size < 2 then return nil end

    local candidates = {}
    for index = 0, list._size - 1 do
        local ok, pos = pcall(function()
            local entry = list._items[index]
            local beacon = entry and entry:get_BeaconGimmick()
            return beacon and plain_position(beacon:call("getPos"))
        end)
        candidates[#candidates + 1] = { index = index, pos = ok and pos or nil }
    end
    return candidates
end

local function fast_travel_camp(entry)
    local param = entry.Gm800:call("get_AaaUniqueParam")
    local respawn, camp_set = param._IsEnableRespawn, param._IsEnableCampSet
    if type(respawn) ~= "boolean" or type(camp_set) ~= "boolean" or not (respawn or camp_set) then return nil end

    local beacon = entry.BeaconGimmick
    return beacon:call("getExistStage"), plain_position(beacon:call("getPos"))
end

function game.fast_travel_camps(gui)
    local by_stage = {}
    local list = gui._FastTravelList
    if not list then return by_stage end

    for index = 0, list._size - 1 do
        local ok, stage, pos = pcall(function() return fast_travel_camp(list._items[index]) end)
        if ok and game.valid_stage(stage) and pos then
            local camps = by_stage[stage] or {}
            camps[#camps + 1] = pos
            by_stage[stage] = camps
        end
    end
    return by_stage
end

function game.map_camps(stage)
    local camps = {}
    local ok, list, count = pcall(function()
        local map = sdk.get_managed_singleton("app.GUIManager"):get_MAP3D()
        local entries = map:call("getFastTravelList(app.FieldDef.STAGE, System.Boolean)", stage, false)
        if entries then return entries, entries:call("get_Count") end
    end)
    if not ok or type(count) ~= "number" then return camps end

    for index = 0, count - 1 do
        local read, camp_stage, pos = pcall(function() return fast_travel_camp(list:call("get_Item", index)) end)
        if read and camp_stage == stage and pos then camps[#camps + 1] = pos end
    end
    return camps
end

function game.built_camps(stage)
    local camps = {}
    local ok, gimmick_manager = pcall(sdk.get_managed_singleton, "app.GimmickManager")
    if not ok or not gimmick_manager then return camps end

    local read, list, count = pcall(function()
        local camp_manager = gimmick_manager:call("get_CampManager")
        local entries = camp_manager:call("getQuestStartPointInfoList(app.FieldDef.STAGE)", stage)
        if entries then return entries, entries:call("get_Count") end
    end)
    if read and type(count) == "number" then
        for index = 0, count - 1 do
            local read_item, pos = pcall(function()
                return plain_position(list:call("get_Item", index):call("get_Position"))
            end)
            if read_item and pos then camps[#camps + 1] = pos end
        end
    end
    return camps
end

return game
