local camp_store = require("smart_camp_picker.camp_store")
local game = require("smart_camp_picker.game")

local MOD_NAME = "Smart Camp Picker"
local CONFIG_PATH = "SmartCampPicker/config.json"

local config = { enabled = true }

local function load_config()
    local ok, data = pcall(json.load_file, CONFIG_PATH)
    if ok and type(data) == "table" and type(data.enabled) == "boolean" then
        config.enabled = data.enabled
    end
end

local function save_config()
    pcall(json.dump_file, CONFIG_PATH, config)
end

local function find_method(type_name, method_name)
    local td = sdk.find_type_definition(type_name)
    if not td then error("Type not found: " .. type_name) end
    local m = td:get_method(method_name)
    if not m then error("Method not found: " .. type_name .. "::" .. method_name) end
    return m
end

local function safe_hook(method, pre, post)
    local wrapped_pre = pre and function(args)
        local ok, result = pcall(pre, args)
        if not ok then return sdk.PreHookResult.CALL_ORIGINAL end
        return result
    end

    local wrapped_post = post and function(retval)
        local ok, result = pcall(post, retval)
        if not ok then return retval end
        return result
    end

    sdk.hook(method, wrapped_pre, wrapped_post)
end

local function glob_data(dir, filename_pattern)
    if not fs or not fs.glob then return nil end
    local dir_pattern = dir:gsub("/", function() return [=[[/\\]]=] end)
    local ok, paths = pcall(fs.glob, "^" .. dir_pattern .. [=[[/\\]]=] .. filename_pattern .. "$")
    if ok and type(paths) == "table" then return paths end
end

local shipped_dir = "SmartCampPicker/navmesh_distances"
local collected_dir = "SmartCampPicker/collected"
local guard_path = collected_dir .. "/measuring.txt"
local shipped_paths = glob_data(shipped_dir, [[stage_[0-9]+\.json]])
local collected_paths = glob_data(collected_dir, [[stage_[0-9]+\.json]])

local guard_read = false
local guard_file
local function read_guard()
    local file = io.open(guard_path, "rb")
    if not file then return false end
    local value, read_error = file:read(1)
    file:close()
    guard_read = not read_error
    return value == "1"
end

local function write_guard(active)
    if not guard_read then
        local file = io.open(guard_path, "a+b")
        if not file then return false end
        local start = file:seek("set", 0)
        local value, read_error
        if start then value, read_error = file:read(1) end
        file:close()
        if not start or read_error or (active and value == "1") then return false end
        guard_read = true
    end
    if not guard_file then guard_file = io.open(guard_path, "r+b") end
    if not guard_file or not guard_file:seek("set", 0) then return false end
    if not guard_file:write(active and "1" or "0") then return false end
    if not guard_file:flush() then return false end
    return true
end

local function stage_range(last)
    local stages = {}
    for stage = 0, last do stages[#stages + 1] = stage end
    return stages
end

local function list_stages(dir)
    local paths = collected_paths
    if dir == shipped_dir then paths = shipped_paths end
    if not paths then return stage_range(dir == shipped_dir and 4 or 31) end

    local stages, seen = {}, {}
    for _, path in ipairs(paths) do
        local digits = path:gsub("\\", "/"):match("^" .. dir .. "/stage_(%d+)%.json$")
        local stage = math.tointeger(tonumber(digits))
        if stage and tostring(stage) == digits and not seen[stage] then
            stages[#stages + 1] = stage
            seen[stage] = true
        end
    end
    return stages
end

local function load_data(path)
    local ok, value = pcall(json.load_file, path)
    if ok then return value end
end

local store = camp_store.new({
    load = load_data,
    dump = function(path, value)
        local ok, written = pcall(json.dump_file, path, value)
        return ok and written == true
    end,
    list_stages = list_stages,
    read_guard = read_guard,
    write_guard = write_guard,
})

local collecting = false
local function collect(action)
    if collecting then return end
    collecting = true
    pcall(action)
    collecting = false
end

local clock = os.clock
local last_attempt = -math.huge

local function defer_ordinary_play()
    last_attempt = clock()
end

local function measure_current_stage(started_at, trigger)
    if not game.query then return end

    local stage, manager = game.current_stage()
    if stage == nil then return end

    local needs_measuring = store:needs_measuring(stage)
    if trigger ~= "screen" and not needs_measuring then return end

    local areas = game.area_positions(stage, manager)
    if not areas then return end

    if trigger == "screen" then
        store:measure(stage, areas, game.query, clock, started_at)
        return
    end

    if next(areas) then
        store:record_camps(stage, game.built_camps(stage))
        store:record_camps(stage, game.map_camps(stage))
    end
    if trigger == "quest" then
        store:measure_due(stage, areas, game.query, clock, started_at)
    else
        store:measure_one(stage, areas, game.query, clock)
    end
end

local function collect_screen(record)
    collect(function()
        local started_at = clock()
        last_attempt = started_at
        pcall(record)
        pcall(measure_current_stage, started_at, "screen")
        store:flush()
    end)
end

local function collect_playing(trigger, interval)
    if not config.enabled or not game.query or collecting then return end
    local started_at = clock()
    if started_at - last_attempt < interval then return end
    last_attempt = started_at
    collect(function()
        pcall(measure_current_stage, started_at, trigger)
        store:flush()
    end)
end

local function register_menu(draw)
    pcall(re.on_draw_ui, function()
        pcall(function()
            if imgui.tree_node(MOD_NAME) then
                pcall(draw)
                imgui.tree_pop()
            end
        end)
    end)
end

load_config()

local ok, err = pcall(function()
    local initStartPoint = find_method("app.GUI050001", "initStartPoint()")
    local initStartPointList = find_method("app.GUI050001_StartPointList", "initStartPointList()")
    local onClose = find_method("app.GUI050001", "onClose()")
    local onVisibleUpdate = find_method("app.GUI050001_AcceptList", "onVisibleUpdate()")

    local hook_storage = {
        quest_accept_ui = nil,
        accept_list = nil,
        target_camp_index = nil,
        need_apply = false,
    }

    local function reset_hook_storage()
        hook_storage.quest_accept_ui = nil
        hook_storage.accept_list = nil
        hook_storage.target_camp_index = nil
        hook_storage.need_apply = false
    end

    local function get_target_info(quest_accept_ui)
        local quest_view_data = quest_accept_ui:get_QuestOrderParam().QuestViewData
        local target_em_start_areas = quest_view_data:get_TargetEmStartArea()
        local areas = {}
        for _, start_area in pairs(target_em_start_areas) do
            if start_area and start_area.m_value ~= nil then
                table.insert(areas, start_area.m_value)
            end
        end
        if #areas == 0 then return nil, nil end

        local stage = quest_view_data:get_Stage()
        return stage, areas
    end

    local function find_nearest_camp_index()
        if not hook_storage.quest_accept_ui then return nil end

        local stage, target_areas = get_target_info(hook_storage.quest_accept_ui)
        if not stage or not target_areas then return nil end

        local candidates = game.quest_candidates(hook_storage.quest_accept_ui)
        if not candidates then return nil end
        return store:select(stage, target_areas, candidates)
    end

    local function calculate_target()
        hook_storage.target_camp_index = nil
        hook_storage.need_apply = false
        local target_index = find_nearest_camp_index()
        if target_index ~= nil then
            hook_storage.target_camp_index = target_index
            hook_storage.need_apply = true
        end
    end

    local function record_quest_camps()
        local gui = hook_storage.quest_accept_ui
        local stage = gui:get_QuestOrderParam().QuestViewData:get_Stage()
        if not game.valid_stage(stage) then return end

        local candidates = game.quest_candidates(gui)
        if not candidates then return end

        local positions = {}
        for _, candidate in ipairs(candidates) do
            if candidate.pos then positions[#positions + 1] = candidate.pos end
        end
        if #positions > 0 then store:record_camps(stage, positions) end
    end

    safe_hook(initStartPointList, nil, function(retval)
        if not config.enabled then
            hook_storage.need_apply = false
            return retval
        end
        calculate_target()
        return retval
    end)

    safe_hook(initStartPoint, function(args)
        if config.enabled then defer_ordinary_play() end
        reset_hook_storage()
        hook_storage.quest_accept_ui = sdk.to_managed_object(args[2])
        return sdk.PreHookResult.CALL_ORIGINAL
    end, function(retval)
        if not config.enabled or not hook_storage.quest_accept_ui then return retval end

        collect_screen(record_quest_camps)
        calculate_target()

        return retval
    end)

    safe_hook(onVisibleUpdate, function(args)
        if config.enabled and hook_storage.need_apply then
            hook_storage.accept_list = sdk.to_managed_object(args[2])
        end
        return sdk.PreHookResult.CALL_ORIGINAL
    end, function(retval)
        if not config.enabled then hook_storage.need_apply = false end
        if not hook_storage.need_apply or not hook_storage.quest_accept_ui then return retval end

        local current = nil
        pcall(function()
            current = hook_storage.quest_accept_ui.CurrentSelectStartPointIndex
        end)

        if current == hook_storage.target_camp_index then
            hook_storage.need_apply = false
            return retval
        end

        local set_ok = pcall(function()
            hook_storage.quest_accept_ui:call("setCurrentSelectStartPointIndex(System.Int32)", hook_storage.target_camp_index)
        end)

        if set_ok and hook_storage.accept_list then
            pcall(function()
                hook_storage.accept_list:call("updateStartPointText()")
            end)
        end

        hook_storage.need_apply = false
        return retval
    end)

    safe_hook(onClose, nil, function(retval)
        if hook_storage.quest_accept_ui then
            reset_hook_storage()
        end
        return retval
    end)
end)

if not ok then
    register_menu(function()
        imgui.text_colored("Init failed: " .. tostring(err), 0xFF4040FF)
    end)
    return
end

pcall(function()
    local initFastTravelList = find_method("app.cGUI060101CommonList", "initFastTravelList()")
    local fast_travel_ui
    safe_hook(initFastTravelList, function(args)
        if config.enabled then defer_ordinary_play() end
        fast_travel_ui = nil
        if config.enabled then fast_travel_ui = sdk.to_managed_object(args[2]) end
        return sdk.PreHookResult.CALL_ORIGINAL
    end, function(retval)
        local gui = fast_travel_ui
        fast_travel_ui = nil
        if config.enabled and gui then
            collect_screen(function()
                for stage, positions in pairs(game.fast_travel_camps(gui)) do
                    store:record_camps(stage, positions)
                end
            end)
        end
        return retval
    end)
end)

pcall(function()
    local queryWayPoint = find_method("app.CharacterUtil", "queryWayPoint")
    safe_hook(queryWayPoint, function()
        collect_playing("path", 5)
        return sdk.PreHookResult.CALL_ORIGINAL
    end, nil)
end)

pcall(function()
    local evQuestFlowChanged = find_method("app.MissionManager", "evQuestFlowChanged")
    safe_hook(evQuestFlowChanged, function()
        collect_playing("quest", 1)
        return sdk.PreHookResult.CALL_ORIGINAL
    end, nil)
end)

register_menu(function()
    local chk, val = imgui.checkbox("Enabled", config.enabled)
    if chk then
        config.enabled = val
        save_config()
    end
    if store.shipped_stages == 5 then
        imgui.text(string.format("Data: %d/5 stages, %d camps", store.shipped_stages, store.shipped_camps))
    else
        imgui.text_colored(string.format("Data: %d/5 stages loaded", store.shipped_stages), 0xFF4040FF)
    end

    local status = store:status()
    imgui.text(string.format("Measured: %d maps, %d camps, %d areas", status.maps, status.camps, status.areas))
    local current = status.current
    if not current then
        imgui.text("Current map: not measured yet")
    elseif current.camps == 0 or current.total == 0 then
        imgui.text("Current map: nothing to measure here")
    else
        imgui.text(string.format("Current map: %d/%d areas measured", current.measured, current.total))
    end
    if status.measuring_off then
        imgui.text("Measuring is off: the game closed during a measurement. Reset to turn it back on.")
    end
    if game.measuring_off() then
        imgui.text("Measuring is off: a game function was not found.")
    end
    if imgui.button("Reset collected data") then store:reset() end
end)

pcall(re.on_config_save, save_config)
