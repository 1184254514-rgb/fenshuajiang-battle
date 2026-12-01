-- Local timed competition adapter. It deliberately reuses the offline room-0
-- world, not the unavailable field server. Duration comes from the original
-- timed scene (nLimitTime=240000); respawn and tie rules below are explicit
-- local-mode rules, not claims about the original server implementation.
local M = { DEFAULT_DURATION_MS = 240000, RESPAWN_MS = 5000, BOT_COUNT = 9 }
SceneMatch = M

local function scene(sc)
    return sc or (g_App and g_App.__scene)
end
local function number(value, fallback)
    value = tonumber(value)
    if not value or value ~= value or math.abs(value) == math.huge then return fallback end
    return value
end
local function current_time(sc)
    return math.max(0, number(sc and sc.__time, 0))
end
local function invoke(obj, name, ...)
    if not obj then return false end
    local fn = obj[name]
    -- Godot methods are callable userdata in lua-gdextension, while Lua
    -- instance methods are functions. Both use the same colon-call arguments.
    if type(fn) ~= "function" and type(fn) ~= "userdata" then return false end
    return pcall(fn, obj, ...)
end
local function stop_tick(tick)
    if tick then invoke(tick, "Stop") end
end
local function hide_old_results(sc)
    local wf = sc and sc.m_pWanfa
    if not wf then return end
    for _, key in ipairs({ "m_pWndDieTip", "m_pWndBalance", "m_pWndBalanceBeyond",
        "m_pResultWnd", "m_pRhythmSettWnd", "m_pWndModeOpenReward" }) do
        invoke(wf[key], "ShowWnd", false)
    end
end
local function stop_endless_checks(sc)
    local wf = sc and sc.m_pWanfa
    if not wf then return end
    stop_tick(wf.m_tickCheck)
    stop_tick(wf.m_tickDieBalance)
end

local function show_original_clock(show)
    local ok, gm = invoke(g_App, "GetGameMain")
    if not ok or not gm then return end
    local found, clock = invoke(gm, "GetDlgChild", "W_youxishijian")
    if found and clock then invoke(clock, "ShowWnd", show) end
end

function M.IsTimed(sc)
    sc = scene(sc)
    return sc ~= nil and sc.__timed_match == true
end
function M.IsFinished(sc)
    sc = scene(sc)
    return M.IsTimed(sc) and sc.__match_finished == true
end
function M.GetTimeRemain(sc)
    sc = scene(sc)
    if not M.IsTimed(sc) then return 0 end
    if sc.__match_finished then return 0 end
    return math.max(0, math.floor((sc.__limit or M.DEFAULT_DURATION_MS)
        - (current_time(sc) - (sc.__match_started_at or 0))))
end

-- Primary key: CURRENT territory area / percentage. Ties fall back to kills, score, then smaller object ID.
function M.Less(a, b)
    local aa, ab = number(a.area, 0), number(b.area, 0)
    if aa ~= ab then return aa > ab end
    if a.kills ~= b.kills then return a.kills > b.kills end
    local sa, sb = number(a.score, 0), number(b.score, 0)
    if sa ~= sb then return sa > sb end
    return a.objectID < b.objectID
end

function M.SyncPlayerScore(p)
    if not p then return 0 end
    local st = p.__stats
    local kill_s, combo_s = 0, 0
    if SceneScore and p.__scene and type(SceneScore.Enabled) == "function" and SceneScore.Enabled(p.__scene) then
        kill_s = number(SceneScore.GetProperty(p, SceneScore.SPT.KILL_SCORE), 0)
        combo_s = number(SceneScore.GetProperty(p, SceneScore.SPT.COMBO_SCORE), 0)
    elseif st then
        kill_s = number(st.killScore, 0)
        combo_s = number(st.comboScore, 0)
    end
    local base_score = number(p.__match_score, 0)
    local synced_kill = number(p.__score_sync_kill, 0)
    local synced_combo = number(p.__score_sync_combo, 0)
    if kill_s > synced_kill then
        base_score = base_score + (kill_s - synced_kill)
    end
    p.__score_sync_kill = kill_s
    if combo_s > synced_combo then
        base_score = base_score + (combo_s - synced_combo)
    end
    p.__score_sync_combo = combo_s
    p.__match_score = math.max(0, math.floor(base_score))
    return p.__match_score
end

function M.AddCaptureScore(p, points)
    if not p then return 0 end
    M.SyncPlayerScore(p)
    local pts = math.floor(number(points, 0))
    if pts > 0 then
        p.__match_score = math.max(0, math.floor((p.__match_score or 0) + pts))
    end
    return p.__match_score or 0
end

function M.GetTeamScore(sc, team_id)
    sc = scene(sc)
    if not sc then return 0 end
    local sum = 0
    for _, p in ipairs(sc.__order or {}) do
        if (p.__teamID or 1) == team_id then
            sum = sum + M.SyncPlayerScore(p)
        end
    end
    return math.floor(sum)
end

function M.GetTeamArea(sc, team_id)
    sc = scene(sc)
    if not sc then return 0 end
    local sum, seen = 0, {}
    for _, p in ipairs(sc.__order or {}) do
        if (p.__teamID or 1) == team_id then
            local m = p.__manor
            if m and not seen[m.manorID] then
                seen[m.manorID] = true
                sum = sum + math.max(0, math.floor(number(m.count, 0)))
            end
        end
    end
    return math.floor(sum)
end

local function player_score(p)
    if p.__match_score ~= nil or (p.__scene and p.__scene.__timed_match) then
        return M.SyncPlayerScore(p)
    end
    if SceneScore then
        return SceneScore.GetProperty(p, SceneScore.SPT.AREA_SCORE)
            + SceneScore.GetProperty(p, SceneScore.SPT.KILL_SCORE)
            + SceneScore.GetProperty(p, SceneScore.SPT.COMBO_SCORE)
    end
    local st = p.__stats or {}
    return (st.areaScore or 0) + (st.killScore or 0) + (st.comboScore or 0)
end

local function standings(sc)
    local rows = {}
    local total = math.max(1, (sc.__W or 1) * (sc.__H or 1))
    if sc.__team_mode then
        local teams = {}
        local team_labels = { "红队", "蓝队", "黄队" }
        for tid = 1, 3 do
            teams[tid] = {
                teamID = tid,
                objectID = nil,
                name = (tid == 1) and "红队（我方）" or team_labels[tid],
                area = 0,
                kills = 0,
                score = 0,
                alive = false,
                director = (tid == 1),
                _seenManor = {},
            }
        end
        for _, p in ipairs(sc.__order or {}) do
            local tid = p.__teamID or 1
            local entry = teams[tid]
            if entry then
                if p == sc.m_pDirectorObj or entry.objectID == nil then
                    entry.objectID = number(p.__objectID, tid)
                end
                local m = p.__manor
                if m and not entry._seenManor[m.manorID] then
                    entry._seenManor[m.manorID] = true
                    entry.area = entry.area + math.max(0, number(m.count, 0))
                end
                entry.kills = entry.kills + number(p.__stats and p.__stats.killCount or p.__kills, 0)
                entry.score = entry.score + M.SyncPlayerScore(p)
                if p.__alive then entry.alive = true end
            end
        end
        for tid = 1, 3 do
            local entry = teams[tid]
            rows[#rows + 1] = {
                teamID = tid,
                objectID = entry.objectID or tid,
                name = entry.name,
                area = entry.area,
                percent = entry.area * 100 / total,
                kills = entry.kills,
                score = math.floor(entry.score),
                alive = entry.alive,
                director = entry.director,
            }
        end
    else
        for _, p in ipairs(sc.__order or {}) do
            local area = p.__alive and p.__manor and p.__manor.count or 0
            rows[#rows + 1] = {
                objectID = number(p.__objectID, 0), name = tostring(p.__nick or "画匠"),
                area = math.max(0, number(area, 0)), percent = area * 100 / total,
                kills = number(p.__stats and p.__stats.killCount or p.__kills, 0),
                score = player_score(p), alive = p.__alive == true,
                director = p == sc.m_pDirectorObj,
            }
        end
    end
    table.sort(rows, M.Less)
    for index, row in ipairs(rows) do row.rank = index end
    return rows
end
function M.Results(sc)
    sc = scene(sc)
    if not M.IsTimed(sc) then return {} end
    return sc.__match_results or standings(sc)
end
function M.GetPlayerRank(sc, objectID)
    for index, row in ipairs(M.Results(sc)) do
        if row.objectID == objectID then return index end
    end
    return 0
end

-- Rank-tiered AI rosters (BigLevel 1=青铜 .. 8=王者), mapped to SceneAI / ai.txt profile IDs.
M.AI_POOLS = {
    [1] = { 1, 1, 2, 2, 1, 2, 3, 1, 2 },               -- 青铜：新手节奏偏慢、保守
    [2] = { 2, 2, 3, 3, 21, 2, 3, 4, 21 },             -- 白银：初级进阶 + 少量平衡型
    [3] = { 3, 4, 11, 22, 22, 31, 3, 22, 12 },         -- 黄金：中级混合 + 少量进攻型
    [4] = { 12, 13, 23, 23, 32, 32, 13, 23, 32 },      -- 铂金：节奏准确提升、积极切线
    [5] = { 13, 14, 24, 24, 33, 33, 24, 34, 14 },      -- 钻石：高频反应 + 强对抗
    [6] = { 14, 15, 24, 25, 34, 34, 25, 35, 15 },      -- 大师：精英节奏 + 高压切线
    [7] = { 25, 35, 35, 34, 35, 1011, 35, 34, 1011 },  -- 宗师：顶尖反应 + 强侵略性
    [8] = { 35, 35, 35, 1011, 35, 1011, 35, 1011, 35 },-- 王者：全员地狱级极限 AI
}

M.AI_DIFF_STARS = { [1]=0, [2]=4, [3]=8, [4]=14, [5]=22, [6]=35, [7]=50, [8]=72 }
M.AI_DIFF_NAMES = {
    [0] = "跟随段位", [1] = "青铜 · 新手", [2] = "白银 · 简单", [3] = "黄金 · 普通",
    [4] = "铂金 · 进阶", [5] = "钻石 · 困难", [6] = "大师 · 精英", [7] = "宗师 · 极难", [8] = "王者 · 地狱",
}

function M.ApplyAIDifficulty(sc, level)
    sc = scene(sc)
    local lvl = math.max(0, math.min(8, math.floor(number(level, 0))))
    local tier, stars
    if lvl > 0 then
        tier = lvl
        stars = M.AI_DIFF_STARS[lvl] or 8
    else
        local rank_info = FakeWorld and type(FakeWorld.GetRankInfo) == "function" and FakeWorld.GetRankInfo() or { stars = 0, tier = 1 }
        tier = rank_info.tier or 1
        stars = rank_info.stars or 0
    end
    if sc then
        sc.__match_rank_tier = tier
        sc.__match_rank_stars = stars
        sc.__ai_difficulty = lvl
        if SceneAI and type(SceneAI.SetMatch) == "function" then
            SceneAI.SetMatch(sc, sc.__team_mode and 2 or 0, stars)
        end
        local pool = M.AI_POOLS[tier] or M.AI_POOLS[1]
        local bot_idx = 0
        for _, p in ipairs(sc.__order or {}) do
            if p.__ai then
                local ai_id = pool[(bot_idx % #pool) + 1] or 1
                if SceneSim and type(SceneSim.get_ai_cfg) == "function" then
                    p.__aiCfg = SceneSim.get_ai_cfg(ai_id)
                end
                if SceneAI and type(SceneAI.SetPlayerConfig) == "function" then
                    SceneAI.SetPlayerConfig(p, ai_id)
                end
                if SceneSkills and type(SceneSkills.SyncAIDifficulty) == "function" then
                    SceneSkills.SyncAIDifficulty(p)
                end
                if p.__alive and tier >= 4 then
                    p.__speedup = true
                    p.__lastGrade = tier >= 7 and 0 or 1
                end
                bot_idx = bot_idx + 1
            end
        end
    end
    return tier, M.AI_DIFF_NAMES[lvl] or ""
end

local TEAM_NAMES = { "红队", "蓝队", "黄队" }
local TEAM_COLORS = { 0, 3, 7 }
M.__team_roster = M.__team_roster or {}

function M.SetTeamRoster(members)
    local red = {}
    if type(members) == "table" then
        for slot_idx = 1, 3 do
            local m = members[slot_idx]
            if m then
                red[slot_idx + 1] = {
                    nick = m.szName,
                    skillID = tonumber(m.nSkillID),
                    equipID = tonumber(m.nEquipID),
                }
            end
        end
    end
    M.__team_roster = { [1] = red }
end

function M.GetTeamSlotProfile(team_id, slot)
    return M.__team_roster and M.__team_roster[team_id] and M.__team_roster[team_id][slot] or nil
end

local function assign_team(sc, p, team_id, label)
    p.__teamID = team_id
    local color = TEAM_COLORS[team_id] or 0
    if p.__manor then
        p.__manor.colorID = color
        if Host and Host.scene_view and Host.scene_view.set_manor_colour then
            Host.scene_view:set_manor_colour(p.__manor.manorID, color)
        end
    end
    if label then p.__nick = label end
    if sc.m_tblPlayerInfo and sc.m_tblPlayerInfo[p.__objectID] then
        local info = sc.m_tblPlayerInfo[p.__objectID]
        info.m_nColorID = color
        info.m_nManorID = p.__manor and p.__manor.manorID or info.m_nManorID
        if label then info.m_szNickName = label end
    end
    if Host and Host.scene_view and Host.scene_view.set_player then
        Host.scene_view:set_player(p.__objectID, p.__x, p.__y, color, p.__nick, p.__alive, sc.m_pDirectorObj == p)
    end
end

function M.Configure(sc, duration_ms, team_mode)
    assert(sc and sc.__roomType == 0, "Timed competition requires the local room-0 world")
    sc.__timed_match = true
    sc.__team_mode = team_mode == true
    if sc.__team_mode then sc.__maxCount = 12 end
    if ScenePlanner then ScenePlanner.Configure(sc) end
    if not duration_ms or duration_ms==M.DEFAULT_DURATION_MS then duration_ms=ScenePlanner and ScenePlanner.settings.duration_ms or duration_ms end
    sc.__limit = math.max(1, math.floor(number(duration_ms, M.DEFAULT_DURATION_MS)))
    sc.__match_started_at = current_time(sc)
    sc.__match_finished, sc.__match_results = false, nil
    sc.__match_respawns, sc.__match_roster_ready = {}, false
    sc.__spectate_killer_id = 0
    sc.__match_seed_attempts = 0
    sc.__match_rank_applied, sc.__match_rank_result, sc.__match_team_summary = false, nil, ""
    local rank_info = FakeWorld and type(FakeWorld.GetRankInfo) == "function" and FakeWorld.GetRankInfo() or { stars = 0, tier = 1, name = "青铜" }
    sc.__match_rank_tier = rank_info.tier or 1
    sc.__match_rank_stars = rank_info.stars or 0
    local diff = (sc.__planner_cfg and tonumber(sc.__planner_cfg.ai_difficulty))
        or (ScenePlanner and ScenePlanner.settings and tonumber(ScenePlanner.settings.ai_difficulty)) or 0
    diff = math.max(0, math.min(8, math.floor(number(diff, 0))))
    sc.__ai_difficulty = diff
    if diff > 0 then
        sc.__match_rank_tier = diff
        sc.__match_rank_stars = M.AI_DIFF_STARS[diff] or sc.__match_rank_stars
    end
    if SceneAI and type(SceneAI.SetMatch) == "function" then
        SceneAI.SetMatch(sc, sc.__team_mode and 2 or 0, sc.__match_rank_stars)
    end
    if SceneProgression then SceneProgression.Configure(sc) end
    stop_endless_checks(sc)
    hide_old_results(sc)
    show_original_clock(true)
    return sc
end
function M.Start(duration_ms, team_mode)
    if not g_App or type(g_App.EnterRoom) ~= "function" then return false, "尚未进入游戏" end
    if g_App.__scene then M.ReturnHome() end
    g_App:EnterRoom(eRT_Endless or 0)
    local sc = g_App.__scene
    if not sc then return false, "创建本地对局失败" end
    M.Configure(sc, duration_ms, team_mode)
    return sc
end
function M.Rematch()
    local sc = scene()
    local duration = ScenePlanner and ScenePlanner.settings.duration_ms or (sc and sc.__limit or M.DEFAULT_DURATION_MS)
    local was_team = sc and sc.__team_mode == true or false
    return M.Start(duration, was_team)
end
function M.ReturnHome()
    if not g_App then return false end
    local sc = g_App.__scene
    if sc then
        sc.__started = false
        stop_endless_checks(sc)
        if sc.m_pWanfa then stop_tick(sc.m_pWanfa.m_tickCreateDirector) end
        hide_old_results(sc)
        show_original_clock(true)
    end
    invoke(g_App, "SetDirector", nil)
    local ok = invoke(g_App, "SwitchStart")
    return ok
end

local function free_position(sc, p)
    local half = math.max(1, math.floor((p.__manorWidth or 80) / 16 / 2))
    local stride = 2 * half + 3
    local cols = math.floor((sc.__W - 2 * half - 2) / stride) + 1
    local rows = math.floor((sc.__H - 2 * half - 2) / stride) + 1
    if cols <= 0 or rows <= 0 then return nil end
    local total = cols * rows
    local start = (math.floor(p.__objectID or 0) * 17 + math.floor(current_time(sc) / 1000)) % total
    for offset = 0, total - 1 do
        local k = (start + offset) % total
        local x, y = half + 1 + k % cols * stride, half + 1 + math.floor(k / cols) * stride
        local free = true
        -- Local timed respawns need room to leave the initial manor. An empty
        -- 5x5 square alone can put the head directly beside a live enemy route.
        local clearance = half + 2
        for yy = y - clearance, y + clearance do
            for xx = x - clearance, x + clearance do
                local idx = yy * sc.__W + xx
                if xx < 0 or yy < 0 or xx >= sc.__W or yy >= sc.__H
                    or (sc.__owner[idx] or 0) ~= 0 or (sc.__trail[idx] or 0) ~= 0
                    or ((sc.__c_itemFlags and sc.__c_itemFlags[idx] or 0) & 1) ~= 0 then
                    free = false; break
                end
            end
            if not free then break end
        end
        if free then
            local px,py=(x+0.5)*16,(y+0.5)*16
            for _,other in ipairs(sc.__order or {}) do
                if other~=p and other.__alive and other.__x and other.__y
                    and (px-other.__x)^2+(py-other.__y)^2 < ((half+8)*16)^2 then
                    free=false;break
                end
            end
            if free then return px,py end
        end
    end
end
local function team_respawn_position(sc, p)
    local mid = p.__manor and p.__manor.manorID or 0
    local W, H = sc.__W or 120, sc.__H or 120
    local function safe_for_team(cx, cy)
        local idx = cy * W + cx
        if sc.__owner[idx] ~= mid or (sc.__trail[idx] or 0) ~= 0 then return false end
        local px, py = (cx + 0.5) * 16, (cy + 0.5) * 16
        for _, other in ipairs(sc.__order or {}) do
            if other ~= p and other.__alive and other.__teamID ~= p.__teamID and other.__x and other.__y then
                if (px - other.__x)^2 + (py - other.__y)^2 < (5 * 16)^2 then return false end
            end
        end
        return true
    end
    -- 1. Try the player's own home slot inside the team's shared base.
    if p.__teamID and type(sc.GetTeamSpawnCell) == "function" then
        local sx, sy = sc:GetTeamSpawnCell(p.__teamID, p.__teamSlot or 1)
        if sx >= 1 and sy >= 1 and sx < W - 1 and sy < H - 1 and safe_for_team(sx, sy) then
            return (sx + 0.5) * 16, (sy + 0.5) * 16
        end
    end
    -- 2. Otherwise pick a safe cell inside the team's remaining territory.
    local m = p.__manor
    if m and (m.count or 0) > 0 then
        local x0 = m.__minX and math.max(1, m.__minX) or 1
        local x1 = m.__maxX and math.min(W - 2, m.__maxX) or (W - 2)
        local y0 = m.__minY and math.max(1, m.__minY) or 1
        local y1 = m.__maxY and math.min(H - 2, m.__maxY) or (H - 2)
        local fallback_x, fallback_y
        for y = y0, y1, 2 do
            for x = x0, x1, 2 do
                local idx = y * W + x
                if sc.__owner[idx] == mid then
                    if safe_for_team(x, y) then return (x + 0.5) * 16, (y + 0.5) * 16 end
                    if not fallback_x then fallback_x, fallback_y = (x + 0.5) * 16, (y + 0.5) * 16 end
                end
            end
        end
        if fallback_x then return fallback_x, fallback_y end
    end
    -- 3. Entire team territory was wiped out: fall back to a free spot.
    return free_position(sc, p)
end

function M.Respawn(sc, p)
    if not M.IsTimed(sc) or M.IsFinished(sc) or not p or p.__alive then return false end
    local x, y
    if sc.__team_mode then
        x, y = team_respawn_position(sc, p)
    else
        x, y = free_position(sc, p)
    end
    if not x then return false end
    p.__x, p.__y = x, y
    p.__trail, p.__segStart = {}, 1
    p.__trailUnder = {}
    p.__trailRevision = (p.__trailRevision or 0) + 1
    if not sc.__team_mode then
        p.__manor.count = 0
    end
    p.__b_frozen, p.__b_settlement, p.__b_deathNodes = false, nil, nil
    p.__b_endTime = nil
    p.__killedBy, p.__killedByID, p.__speedup, p.m_bJustDie = "", 0, false, false
    p.__aiPlan, p.__a_path, p.__a_cells, p.__a_visits, p.__a_home = nil, nil, nil, nil, nil
    p.__a_tracing = false
    -- The death path removes the object from scene membership without
    -- destroying its fixed-roster identity. Reinsert through the same native
    -- hook before StartUp dispatches the original OnInsertToScene callbacks.
    if p.__c_inScene == false then
        invoke(sc, "InsertObject", p, CPos16:new(x, y))
    end
    p.__c_inScene = true
    if SceneProgression then SceneProgression.OnRespawn(p) end
    p:StartUp(p.__equipID or 0)
    if sc.__team_mode then
        local dx = (sc.__W or 120) * 8 - x
        local dy = (sc.__H or 120) * 8 - y
        p.__dir = (math.abs(dx) >= math.abs(dy)) and (dx >= 0 and 2 or 1) or (dy >= 0 and 4 or 8)
        if Host and Host.scene_view and Host.scene_view.set_player_dir then
            Host.scene_view:set_player_dir(p.__objectID, p.__dir)
        end
    end
    if p == sc.m_pDirectorObj and g_App then
        sc.__spectate_killer_id = 0
        if Host and Host.scene_view then
            invoke(Host.scene_view, "set_killer_mark", -1, false)
            invoke(Host.scene_view, "set_follow", p.__objectID)
        end
        invoke(g_App, "SetDirector", p)
        local ok, gm = invoke(g_App, "GetGameMain")
        if ok and gm then gm.m_bIsDie = false end
    end
    if p.__ai then
        p.__homeX, p.__homeY = math.floor(x / 16), math.floor(y / 16)
        local tier = tonumber(sc.__match_rank_tier) or 0
        if tier >= 4 then
            p.__speedup = true
            p.__lastGrade = tier >= 7 and 0 or 1
        end
    end
    sc.__match_respawns[p.__objectID] = nil
    return p.__alive == true
end
function M.OnPlayerDeath(sc, victim, killer)
    if not M.IsTimed(sc) or M.IsFinished(sc) or not victim then return end
    if not sc.__lan_client then
        M.SyncPlayerScore(victim)
        victim.__match_score = math.floor((victim.__match_score or 0) * 0.5)
        if killer and killer ~= victim then M.SyncPlayerScore(killer) end
    end
    if not sc.__lan_client then
        local function add(actor, field, other)
            actor[field] = actor[field] or {}
            local id = other and other.__objectID or 0
            local entry
            for _, row in ipairs(actor[field]) do if row.id == id then entry=row; break end end
            if not entry then
                entry={id=id,name=other and other.__nick or "领地消失",equip=other and other.__equipID or 0,count=0}
                actor[field][#actor[field]+1]=entry
            end
            entry.count=entry.count+1
        end
        add(victim,"__battle_deaths",killer ~= victim and killer or nil)
        if killer and killer ~= victim then add(killer,"__battle_kills",victim) end
    end
    sc.__match_respawns[victim.__objectID] = current_time(sc) + (sc.__planner_cfg and sc.__planner_cfg.respawn_ms or M.RESPAWN_MS)
    if victim == sc.m_pDirectorObj then
        if killer and killer ~= victim and killer.__alive then
            sc.__spectate_killer_id = killer.__objectID
            if Host and Host.scene_view then
                invoke(Host.scene_view, "set_killer_mark", killer.__objectID, true)
                invoke(Host.scene_view, "set_follow", killer.__objectID)
            end
        else
            sc.__spectate_killer_id = 0
            if Host and Host.scene_view then
                invoke(Host.scene_view, "set_killer_mark", -1, false)
            end
        end
    end
end
function M.RespawnRemaining(sc, p)
    if not M.IsTimed(sc) or not p or p.__alive or M.IsFinished(sc) then return 0 end
    local due = sc.__match_respawns and sc.__match_respawns[p.__objectID]
    return due and math.max(0, due - current_time(sc)) or M.RESPAWN_MS
end

function M.Finish(sc)
    sc = scene(sc)
    if not M.IsTimed(sc) then return false end
    if sc.__match_finished then return sc.__match_results end
    sc.__time = (sc.__match_started_at or 0) + sc.__limit
    if SceneScore then SceneScore.OnUpdateManorScore(sc) end
    for _, p in ipairs(sc.__order or {}) do
        M.SyncPlayerScore(p)
    end
    sc.__match_results = standings(sc)
    sc.__match_finished, sc.__started = true, false
    sc.__spectate_killer_id = 0
    if Host and Host.scene_view then
        invoke(Host.scene_view, "set_killer_mark", -1, false)
    end
    if not sc.__match_rank_applied and not sc.__lan_client and FakeWorld and type(FakeWorld.ApplyMatchRank) == "function" then
        sc.__match_rank_applied = true
        if sc.__team_mode then
            local by_team = sc.__match_results or {}
            local my_team_rank = 3
            for idx, row in ipairs(by_team) do
                if row.teamID == 1 then my_team_rank = idx; break end
            end
            local r1, r2, r3 = by_team[1] or {}, by_team[2] or {}, by_team[3] or {}
            sc.__match_team_summary = string.format("团队赛第%d名（%s %.1f%% · %s %.1f%% · %s %.1f%%）",
                my_team_rank,
                TEAM_NAMES[r1.teamID or 1] or "红队", number(r1.percent, 0),
                TEAM_NAMES[r2.teamID or 2] or "蓝队", number(r2.percent, 0),
                TEAM_NAMES[r3.teamID or 3] or "黄队", number(r3.percent, 0))
            sc.__match_rank_result = FakeWorld.ApplyMatchRank(my_team_rank, true)
        else
            local my_rank = 10
            for _, row in ipairs(sc.__match_results or {}) do
                if row.director then my_rank = row.rank; break end
            end
            sc.__match_rank_result = FakeWorld.ApplyMatchRank(my_rank, false)
        end
    end
    stop_endless_checks(sc)
    local wf = sc.m_pWanfa
    if wf then
        stop_tick(wf.m_tickUpdateRank)
        stop_tick(wf.m_tickCreateDirector)
        wf.m_bBalance = true
    end
    hide_old_results(sc)
    for _, p in ipairs(sc.__order or {}) do
        p.__speedup = false
        -- Also reject direct rhythm notifications from original UI callbacks
        -- while the result snapshot is displayed.
        p.__b_frozen = true
    end
    if g_App then
        local ok, gm = invoke(g_App, "GetGameMain")
        if ok and gm then
            local got, buttons = invoke(gm, "GetGameButton")
            if got and buttons then invoke(buttons, "ShowWnd", false) end
        end
    end
    if Host and Host.scene_view then invoke(Host.scene_view, "set_music_paused", true) end
    return sc.__match_results
end

function M.Tick(sc, _dt)
    if not M.IsTimed(sc) or M.IsFinished(sc) then return end
    if M.GetTimeRemain(sc) == 0 then M.Finish(sc); return end
    stop_endless_checks(sc)
    if sc.m_pDirectorObj and not sc.__match_roster_ready then
        if sc.__team_mode and not sc.m_pDirectorObj.__teamLabelApplied then
            sc.m_pDirectorObj.__teamLabelApplied = true
            local base_nick = tostring(sc.m_pDirectorObj.__nick or "player")
            if not base_nick:find("^%[红队%]") then base_nick = "[红队] " .. base_nick end
            assign_team(sc, sc.m_pDirectorObj, 1, base_nick)
        end
        local bots = 0
        for _, p in ipairs(sc.__order or {}) do if p.__ai then bots = bots + 1 end end
        local target = sc.__team_mode and 11 or math.min(M.BOT_COUNT, math.max(1, (sc.__maxCount or 10) - 1))
        local pool = M.AI_POOLS[sc.__match_rank_tier or 1] or M.AI_POOLS[1]
        local team_slots = {
            { 1, 2 }, { 1, 3 }, { 1, 4 },             -- 红队 3 名队友（加玩家共 4 人）
            { 2, 1 }, { 2, 2 }, { 2, 3 }, { 2, 4 },   -- 蓝队 4 人
            { 3, 1 }, { 3, 2 }, { 3, 3 }, { 3, 4 },   -- 黄队 4 人
        }
        while bots < target and type(sc.SpawnAI) == "function" do
            local ai_id = pool[(bots % #pool) + 1] or 1
            local slot_cfg = sc.__team_mode and team_slots[bots + 1] or nil
            local ai = slot_cfg and sc:SpawnAI(ai_id, slot_cfg[1], slot_cfg[2]) or sc:SpawnAI(ai_id)
            if not ai then break end
            if SceneAI and type(SceneAI.SetPlayerConfig) == "function" then
                SceneAI.SetPlayerConfig(ai, ai_id)
            end
            if sc.__team_mode and slot_cfg then
                local tid = slot_cfg[1]
                local raw_nick = tostring(ai.__nick or ("画匠" .. tostring(bots + 1)))
                local prefix = "[" .. (TEAM_NAMES[tid] or "队") .. "] "
                if raw_nick:sub(1, #prefix) ~= prefix then
                    raw_nick = prefix .. raw_nick
                end
                assign_team(sc, ai, tid, raw_nick)
            end
            bots = bots + 1
        end
        sc.__match_seed_attempts = (sc.__match_seed_attempts or 0) + 1
        if bots >= target or sc.__match_seed_attempts >= 10 then sc.__match_roster_ready = true end
    end
    if sc.m_pDirectorObj and not sc.m_pDirectorObj.__alive and (sc.__spectate_killer_id or 0) > 0 then
        local view = Host and Host.scene_view
        if view then
            invoke(view, "set_killer_mark", sc.__spectate_killer_id, true)
            local ok_f, cur_follow = pcall(function() return view.follow_id end)
            if ok_f and cur_follow ~= sc.__spectate_killer_id then
                invoke(view, "set_follow", sc.__spectate_killer_id)
            end
        end
    end
    for _, p in ipairs(sc.__order or {}) do
        if p.__ai and sc.__planner_pause_ai then
            -- Planner pause also suspends AI respawns; resume keeps their due time.
        elseif not p.__alive then
            local due = sc.__match_respawns[p.__objectID]
            if not due then
                sc.__match_respawns[p.__objectID] = current_time(sc) + (sc.__planner_cfg and sc.__planner_cfg.respawn_ms or M.RESPAWN_MS)
            elseif current_time(sc) >= due and not M.Respawn(sc, p) then
                sc.__match_respawns[p.__objectID] = current_time(sc) + 500
            end
        else
            sc.__match_respawns[p.__objectID] = nil
        end
    end
end

-- Installed after GameClientRequire; original scripts remain untouched.
function M.InstallHooks()
    if M.__hooks_installed or not CWanfaEndless then return end
    M.__hooks_installed = true
    local addAI = CGameScene.OnAddAiTick
    function CGameScene:OnAddAiTick(interval)
        if M.IsTimed(self) then return end
        return addAI(self, interval)
    end
    if CGameStartLua then
        function CGameStartLua:OnEnterEndless()
            return M.Start(240000)
        end
        function CGameStartLua:OnEnterLimitTime()
            return M.Start()
        end
    end
    local balance = CWanfaEndless.Balance
    function CWanfaEndless:Balance(reason)
        if M.IsTimed(self.m_pScene) then
            if M.GetTimeRemain(self.m_pScene) == 0 then return M.Finish(self.m_pScene) end
            return -- a death or a full board does not end a timed match early.
        end
        return balance(self, reason)
    end
    if CGameMainLua and type(CGameMainLua.UpdateRank) == "function" then
        local orig_gm_rank = CGameMainLua.UpdateRank
        function CGameMainLua:UpdateRank(nDirectorID, arySysScore, nCount, bShowFirst)
            local pScene = g_App and g_App:GetScene()
            if not pScene or not pScene.__timed_match or not arySysScore or (nCount or 0) <= 0 then
                return orig_gm_rank(self, nDirectorID, arySysScore, nCount, bShowFirst)
            end
            if self.IsCreated and not self:IsCreated() then return end
            if arySysScore.SetPosition then arySysScore:SetPosition(0) end
            if arySysScore.SetDataSize then arySysScore:SetDataSize(nCount * 6) end
            local tblRankData = {}
            for _ = 1, nCount do
                local temp = {}
                temp.m_nObjectID = arySysScore:ReadUint16()
                temp.m_nCalAllScore = arySysScore:ReadUint32()
                table.insert(tblRankData, temp)
            end
            table.sort(tblRankData, function(a, b)
                if a.m_nCalAllScore ~= b.m_nCalAllScore then
                    return a.m_nCalAllScore > b.m_nCalAllScore
                end
                return a.m_nObjectID < b.m_nObjectID
            end)
            if self.m_wndFirst and self.m_wndFirst.ShowWnd then
                self.m_wndFirst:ShowWnd(bShowFirst and tblRankData[1] ~= nil and tblRankData[1].m_nObjectID == nDirectorID)
            end
            if self.m_pWndRank2 and self.m_pWndRank2.ShowWnd then self.m_pWndRank2:ShowWnd(false) end
            if self.m_pWndRank1 then
                if self.m_pWndRank1.ShowWnd then self.m_pWndRank1:ShowWnd(true) end
                if self.m_pWndRank1.UpdateRank then
                    self.m_pWndRank1:UpdateRank(nDirectorID, tblRankData, nCount, pScene)
                end
            end
            if self.UpdateTrackTip then
                pcall(self.UpdateTrackTip, self, nDirectorID, tblRankData, pScene)
            end
        end
    end
    if CWndMainRank1 and type(CWndMainRank1.UpdateRank) == "function" then
        local orig_rank1_update = CWndMainRank1.UpdateRank
        function CWndMainRank1:UpdateRank(nDirectorID, tblRankData, nCount, pScene)
            if not pScene or not pScene.__timed_match then
                for i = 1, 7 do
                    local node = self.GetDlgChild and self:GetDlgChild("xinxi.paihang.paihang_" .. i)
                    if node and node.ShowWnd then node:ShowWnd(true) end
                end
                return orig_rank1_update(self, nDirectorID, tblRankData, nCount, pScene)
            end
            if not self:IsCreated() then return end
            local is_team = pScene.__team_mode == true
            local max_rows = is_team and 3 or 7
            local empty_txt = g_App and g_App.GetString and g_App:GetString("rankEmpty") or "-"
            local total_cells = math.max(1, (pScene.__W or 1) * (pScene.__H or 1))
            local function fmt_pct(area_val)
                return string.format("%.1f%%", math.max(0, number(area_val, 0)) * 100 / total_cells)
            end
            local dir_player = pScene.GetCharacterByID and pScene:GetCharacterByID(nDirectorID)
            local dir_team_idx, dir_team_area = 1, 0

            for i = 1, 7 do
                local pParNode = self:GetDlgChild("xinxi.paihang.paihang_" .. i)
                if pParNode then
                    if i > max_rows then
                        pParNode:ShowWnd(false)
                    else
                        pParNode:ShowWnd(true)
                        local pPlac = pParNode:GetDlgChild("mingci")
                        local pName = pParNode:GetDlgChild("mingcheng")
                        local pScore = pParNode:GetDlgChild("jifen")
                        if pPlac then pPlac:SetWndText(tostring(i)) end
                        if pName then pName:SetWndText(empty_txt) end
                        if pScore then pScore:SetWndText("0.0%") end
                        if pPlac then pPlac:SetBackgroundColor(GSM_BS_BK, eST_ENABLE, 0) end
                        pParNode:SetBackgroundColor(GSM_BS_BK, eST_ENABLE, 0)

                        local entry = i <= (nCount or 0) and tblRankData[i] or nil
                        if entry then
                            local oid = entry.m_nObjectID
                            local area_val = math.max(0, math.floor(number(entry.m_nCalAllScore, 0)))
                            local char_obj = pScene.GetCharacterByID and pScene:GetCharacterByID(oid)
                            local info = pScene.GetPlayerInfo and pScene:GetPlayerInfo(oid)
                            local color_id = (char_obj and char_obj.__manor and char_obj.__manor.colorID)
                                or (info and info.m_nColorID) or 0
                            local disp_name
                            if is_team then
                                local tid = (char_obj and char_obj.__teamID) or 1
                                disp_name = (tid == 1) and "红队（我方）" or (TEAM_NAMES[tid] or ("队伍" .. tid))
                                color_id = TEAM_COLORS[tid] or color_id
                                if tid == 1 or oid == nDirectorID then
                                    dir_team_idx = i
                                    dir_team_area = area_val
                                end
                            else
                                disp_name = (info and info.m_szNickName) or (char_obj and char_obj.__nick) or ("画匠" .. tostring(oid))
                                if oid == nDirectorID then
                                    dir_team_idx = i
                                    dir_team_area = area_val
                                end
                            end
                            if pName then pName:SetWndText(disp_name) end
                            if pScore then pScore:SetWndText(fmt_pct(area_val)) end
                            if g_App and g_App.GetManorColor then
                                local nColor = g_App:GetManorColor(color_id)
                                if pPlac then pPlac:SetBackgroundColor(GSM_BS_BK, eST_ENABLE, nColor) end
                                nColor = BitOr(BitAnd(nColor, 0x00FFFFFF), 0xB4000000)
                                pParNode:SetBackgroundColor(GSM_BS_BK, eST_ENABLE, nColor)
                            end
                        end
                    end
                end
            end

            local pWndPlayer = self:GetDlgChild("xinxi.zhujue")
            if pWndPlayer then
                local pPlac = pWndPlayer:GetDlgChild("mingci")
                local pName = pWndPlayer:GetDlgChild("mingcheng")
                local pScore = pWndPlayer:GetDlgChild("jifen")
                if is_team and dir_player then
                    local my_score = math.max(0, math.floor(M.SyncPlayerScore(dir_player) or 0))
                    local squad_rank = 1
                    local my_tid = dir_player.__teamID or 1
                    for _, m_p in ipairs(pScene.__order or {}) do
                        if (m_p.__teamID or 1) == my_tid and m_p ~= dir_player then
                            local ms = math.max(0, math.floor(M.SyncPlayerScore(m_p) or 0))
                            if ms > my_score or (ms == my_score and (m_p.__objectID or 0) < (dir_player.__objectID or 0)) then
                                squad_rank = squad_rank + 1
                            end
                        end
                    end
                    if pPlac then pPlac:SetWndText("队" .. tostring(squad_rank)) end
                    if pName then pName:SetWndText("个人贡献") end
                    if pScore then pScore:SetWndText(tostring(my_score) .. "分") end
                else
                    if pPlac then pPlac:SetWndText(tostring(dir_team_idx)) end
                    if pName then
                        local self_name = (dir_player and dir_player.__nick) or (g_App and g_App.GetNickName and g_App:GetNickName()) or "player"
                        pName:SetWndText(self_name)
                    end
                    if pScore then pScore:SetWndText(fmt_pct(dir_team_area)) end
                end
            end
            if self.pWndSelfRank and self.pWndSelfRank.ShowWnd then
                self.pWndSelfRank:ShowWnd(false)
            end
        end
    end
    if CGameMainLua and type(CGameMainLua.UpdateTrackTip) == "function" then
        local orig_track_tip = CGameMainLua.UpdateTrackTip
        function CGameMainLua:UpdateTrackTip(nDirectorID, tblRankData, pScene)
            local sc = pScene or (g_App and g_App:GetScene())
            if not sc or not sc.__team_mode or not self.m_aryTrackTipForTeam then
                return orig_track_tip(self, nDirectorID, tblRankData, sc)
            end
            if self.m_aryTrackTip then
                for i = 1, #self.m_aryTrackTip do
                    local solo_tip = self.m_aryTrackTip[i]
                    if solo_tip and solo_tip.ShowWnd then solo_tip:ShowWnd(false) end
                end
            end
            local gui = self.GetGUI and self:GetGUI()
            local pCamera = g_App and g_App.GetCamera and g_App:GetCamera()
            local dir_player = sc.GetCharacterByID and sc:GetCharacterByID(nDirectorID)
            local dir_team = (dir_player and dir_player.__teamID) or 1
            local teammates = {}
            for _, m_p in ipairs(sc.__order or {}) do
                if (m_p.__teamID or 1) == dir_team and m_p ~= dir_player then
                    teammates[#teammates + 1] = m_p
                end
            end
            local tip1 = self.m_aryTrackTipForTeam[1]
            local tip_w = tip1 and tip1.GetWndWidth and tip1:GetWndWidth() or 40
            local tip_h = tip1 and tip1.GetWndHeight and tip1:GetWndHeight() or 40
            local root_w = gui and gui.GetRootWidth and gui:GetRootWidth() or (self.GetWndWidth and self:GetWndWidth() or 1280)
            local root_h = gui and gui.GetRootHeight and gui:GetRootHeight() or (self.GetWndHeight and self:GetWndHeight() or 720)
            local view_w = self.GetWndWidth and self:GetWndWidth() or root_w
            local view_h = self.GetWndHeight and self:GetWndHeight() or root_h
            local rectWnd = CFRect and CFRect:new(0, 0, root_w - tip_w, root_h - tip_h) or nil
            local vecCenter = CVector2f and CVector2f:new(root_w / 2, root_h / 2) or nil
            local nColor = (g_App and g_App.GetManorColor) and g_App:GetManorColor(TEAM_COLORS[dir_team] or 0) or 0xffff5555
            for k = 1, #self.m_aryTrackTipForTeam do
                local tip = self.m_aryTrackTipForTeam[k]
                local mate = teammates[k]
                if tip then
                    if not mate or not mate.__alive or not pCamera or not rectWnd or not vecCenter
                        or (pCamera.GetScene and pCamera:GetScene() ~= sc) then
                        tip:ShowWnd(false)
                    else
                        local vecPos = mate.GetPixelPos and mate:GetPixelPos()
                        if not vecPos then
                            tip:ShowWnd(false)
                        else
                            local vPlayerPos = CVector3f:new(vecPos:x(), 0, vecPos:y())
                            local vecUIPos = CVector2f:new()
                            g_App:ScenePosToUIPos(vPlayerPos, pCamera, vecUIPos)
                            if vecUIPos:x() > 0 and vecUIPos:x() < view_w and vecUIPos:y() > 0 and vecUIPos:y() < view_h then
                                tip:ShowWnd(false)
                            else
                                Cut2DLine(rectWnd, vecCenter, vecUIPos)
                                local vDir = CDir:new()
                                vDir:Set(CVector2f:new(vecUIPos:x() - vecCenter:x(), vecCenter:y() - vecUIPos:y()))
                                tip:ShowWnd(true)
                                tip:SetGlobalX(vecUIPos:x())
                                tip:SetGlobalY(vecUIPos:y())
                                local pWndArrow = tip:GetDlgChild("bg_jiantou")
                                if pWndArrow then
                                    pWndArrow:SetRotationZ(vDir:GetRadian())
                                    pWndArrow:SetBackgroundColor(GSM_BS_BK, eST_ENABLE, nColor)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

local function clean(value)
    return tostring(value or ""):gsub("[|\r\n\t]", " ")
end
function M.UIState()
    if not g_App then return "none" end
    local sc = g_App.__scene
    if not M.IsTimed(sc) then
        if sc then return "none" end
        local ok, home = invoke(g_App, "GetGameStart")
        local visible = false
        if ok and home then
            if home.__node then
                local vok, v = invoke(home.__node, "is_visible_in_tree")
                visible = vok and v == true
            else
                local vok, v = invoke(home, "IsShow")
                visible = vok and v == true
            end
        end
        return visible and "home" or "none"
    end
    local board = M.Results(sc)
    local director = sc.m_pDirectorObj
    local mine, rank = nil, 0
    for i, row in ipairs(board) do if row.director then mine, rank = row, i; break end end
    mine = mine or { percent = 0, kills = 0, score = 0 }
    local state = { table.concat({ M.IsFinished(sc) and "finished" or "playing",
        M.GetTimeRemain(sc), rank, #board, string.format("%.2f", mine.percent),
        mine.kills, mine.score, M.RespawnRemaining(sc, director),
        clean(board[1] and board[1].name), board[1] and board[1].objectID or 0,
        clean(director and director.__last_death and director.__last_death.reason),
        clean(director and director.__last_death and director.__last_death.killer) }, "|") }
    for i = 1, math.min(#board, 10) do
        local row = board[i]
        state[#state + 1] = table.concat({ i, row.objectID, clean(row.name), row.area,
            string.format("%.2f", row.percent), row.kills, row.score, row.director and 1 or 0,
            row.alive and 1 or 0 }, "|")
    end
    return table.concat(state, "\n")
end
-- Settlement consumes the same host-owned stats on offline and LAN worlds.
-- No ladder progress, paid currency or unrecorded official-server result is invented.
function M.SettlementDataJSON()
    local sc=scene()
    if not M.IsFinished(sc) then return "{}" end
    local p=sc.m_pDirectorObj
    local st=p and p.__stats or {}
    local rhythm=p and p.__rhythm or {}
    local counts={}
    for i=1,4 do counts[i]=(rhythm.count or {})[i] or 0 end
    local area=SceneScore.GetProperty(p,SceneScore.SPT.AREA_SCORE)
    local kill=SceneScore.GetProperty(p,SceneScore.SPT.KILL_SCORE)
    local combo=SceneScore.GetProperty(p,SceneScore.SPT.COMBO_SCORE)
    local avatars={}
    local cfg=CHeadIconConfig:Inst().cfg or {}
    for _,actor in ipairs(sc.__order or {}) do
        local icon=cfg[actor.__equipID or 1]
        if icon then avatars[tostring(actor.__objectID)]={icon.fLeft,icon.fTop,icon.fRight,icon.fBottom} end
    end
    local rr = sc.__match_rank_result or {}
    local total_score = (p and (p.__match_score ~= nil or sc.__timed_match)) and M.SyncPlayerScore(p) or (area + kill + combo)
    local team_members
    if sc.__team_mode then
        local team_order = {}
        for idx, row in ipairs(standings(sc)) do
            team_order[row.teamID] = idx
        end
        local list, mvp_id, best_score, best_kills = {}, nil, -1, -1
        for _, actor in ipairs(sc.__order or {}) do
            local s_val = math.max(0, math.floor(M.SyncPlayerScore(actor) or 0))
            local k_val = number(actor.__stats and actor.__stats.killCount or actor.__kills, 0)
            if s_val > best_score or (s_val == best_score and k_val > best_kills) then
                best_score, best_kills, mvp_id = s_val, k_val, actor.__objectID
            end
            list[#list + 1] = { actor = actor, score = s_val, kills = k_val, tr = team_order[actor.__teamID or 1] or 9 }
        end
        table.sort(list, function(a, b)
            if a.tr ~= b.tr then return a.tr < b.tr end
            if a.score ~= b.score then return a.score > b.score end
            if a.kills ~= b.kills then return a.kills > b.kills end
            return (a.actor.__objectID or 0) < (b.actor.__objectID or 0)
        end)
        team_members = {}
        for idx, item in ipairs(list) do
            local actor = item.actor
            team_members[#team_members + 1] = {
                rank = idx,
                teamID = actor.__teamID or 1,
                objectID = actor.__objectID or 0,
                name = tostring(actor.__nick or ""),
                kills = item.kills,
                score = item.score,
                director = (actor == sc.m_pDirectorObj),
                mvp = (actor.__objectID == mvp_id),
            }
        end
    end
    return SceneSkills.EncodeJSON({avatars=avatars,area=area,kill=kill,combo=combo,
        total=total_score,kills=st.killCount or 0,deaths=p.__deaths or 0,
        killDetails=p.__battle_kills or {},deathDetails=p.__battle_deaths or {},directorID=p.__objectID,
        countFormat=g_App:GetString("jiesuantips1"),
        counts=counts,beats=rhythm.total or 0,maxCombo=rhythm.maxCombo or 0,
        seconds=math.floor((current_time(sc)-(sc.__match_started_at or 0))/1000),
        rankBefore=rr.before or 0,rankAfter=rr.after or 0,rankDelta=rr.delta or 0,
        rankName=rr.name or "",rankTier=rr.tier or (sc.__match_rank_tier or 1),
        teamSummary=sc.__match_team_summary or "",
        teamMode=sc.__team_mode == true,
        teamMembers=team_members})
end
return M
