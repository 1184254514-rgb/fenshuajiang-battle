-- Verify 4v4v4 team battle: shared team home, 3 distinct colours, keep territory on death.
local M = require("natives.scene_match")

local checks = 0
local function check(cond, msg)
	checks = checks + 1
	assert(cond, msg)
end
local function equal(actual, expected, msg)
	checks = checks + 1
	assert(actual == expected, msg .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local orig_host = Host
local colour_log = {}
local fake_view = setmetatable({
	begin_scene = function() end,
	end_scene = function() end,
	set_manor_colour = function(_, mid, col) colour_log[mid] = col end,
	set_cell = function() end,
	set_cell_valuation = function() end,
	set_player = function() end,
	set_player_dir = function() end,
	set_player_model = function() end,
	set_area_ratio = function() end,
	set_music_paused = function() end,
	clear_trail_cell = function() end,
	music_ms = function() return 0 end,
	beat_count = function() return 0 end,
	beat_at = function() return 0 end,
	hud_fx = { set_skill_fuse = function() end, set_skill_tooltip_slot = function() end, clear_skill_tooltips = function() end },
}, { __index = function() return function() end end })

Host = {
	scene_view = fake_view,
	read_text = function(_, p) return orig_host:read_text(p) end,
	write_text = function() end,
	start_music = function() end,
}

local ok, err = pcall(function()
	local sc = CGameScene:new()
	sc:Create(nil, 0, false)
	sc:Start()
	sc.CreatePlayerContex = function(_, acc, manor, head, equip, music, skill, _f, star, sml, _p1, _p2, nick)
		return { accountID = acc, manorID = manor, headID = head, equipID = equip, musicID = music, skillID = skill, starNum = star, skillMaxLevel = sml, nickName = nick }
	end

	M.Configure(sc, 60000, true)
	equal(sc.__team_mode, true, "team mode enabled")
	equal(sc.__maxCount, 12, "4v4v4 max count is 12")

	-- Director (team 1, slot 1)
	local d_id = sc:AllocObjectID(true)
	local director = sc:AddPlayer(d_id, { nickName = "player", equipID = 1 }, CPos16:new(960, 960), 80)
	director:StartUp(1)
	sc.m_pDirectorObj = director

	-- Tick spawns the remaining 11 AIs (3 red + 4 blue + 4 yellow)
	M.Tick(sc, 16)
	equal(#sc.__order, 12, "total 12 players in 4v4v4")

	local team_counts = { [1] = 0, [2] = 0, [3] = 0 }
	local team_manors = {}
	local team_colors = {}
	for _, p in ipairs(sc.__order) do
		local tid = p.__teamID
		check(tid == 1 or tid == 2 or tid == 3, "valid teamID 1..3")
		team_counts[tid] = team_counts[tid] + 1
		if not team_manors[tid] then
			team_manors[tid] = p.__manor
			team_colors[tid] = p.__manor.colorID
		else
			equal(p.__manor, team_manors[tid], "teammates share the exact same CManor")
			equal(p.__manor.manorID, team_manors[tid].manorID, "teammates share manorID")
		end
		-- Verify spawn cell is inside the team's 7x7 home and owned by the team
		local hx, hy = sc:GetTeamHome(tid)
		local px, py = math.floor(p.__x / 16), math.floor(p.__y / 16)
		check(math.abs(px - hx) <= 3 and math.abs(py - hy) <= 3,
			string.format("player %d spawned inside team %d home (%d,%d vs %d,%d)", p.__objectID, tid, px, py, hx, hy))
		equal(sc.__owner[py * sc.__W + px], p.__manor.manorID, "spawn cell belongs to team manor")
	end

	equal(team_counts[1], 4, "red team has 4 players")
	equal(team_counts[2], 4, "blue team has 4 players")
	equal(team_counts[3], 4, "yellow team has 4 players")

	-- 3 distinct colours (red=0, blue=3, yellow=7)
	equal(team_colors[1], 0, "red team color is 0")
	equal(team_colors[2], 3, "blue team color is 3")
	equal(team_colors[3], 7, "yellow team color is 7")
	check(team_colors[1] ~= team_colors[2] and team_colors[2] ~= team_colors[3] and team_colors[1] ~= team_colors[3],
		"3 teams have distinct colours")
	equal(colour_log[team_manors[1].manorID], 0, "scene_view manor colour synced for red")
	equal(colour_log[team_manors[2].manorID], 3, "scene_view manor colour synced for blue")
	equal(colour_log[team_manors[3].manorID], 7, "scene_view manor colour synced for yellow")

	-- Each team starts with a 7x7 = 49 cell shared home
	equal(team_manors[1].count, 49, "red team starts with 49 shared home cells")
	equal(team_manors[2].count, 49, "blue team starts with 49 shared home cells")
	equal(team_manors[3].count, 49, "yellow team starts with 49 shared home cells")

	-- Pick an enemy from blue team and kill director: director's trail clears, red team cells stay intact!
	local blue_enemy
	for _, p in ipairs(sc.__order) do if p.__teamID == 2 then blue_enemy = p; break end end
	local trail_idx = (math.floor(director.__y / 16) + 5) * sc.__W + math.floor(director.__x / 16)
	sc.__trail[trail_idx] = director.__objectID
	director.__trail = { trail_idx }

	local killed = SceneSim.kill_player(sc, director, blue_enemy, true, "trail")
	equal(killed, true, "enemy can kill director")
	equal(director.__alive, false, "director is dead")
	equal(sc.__trail[trail_idx], 0, "director trail cleared on death")
	equal(team_manors[1].count, 49, "red team territory count preserved on death")
	local owned_after = 0
	for i = 0, sc.__W * sc.__H - 1 do
		if sc.__owner[i] == team_manors[1].manorID then owned_after = owned_after + 1 end
	end
	equal(owned_after, 49, "all 49 red team cells remain painted on board after death")

	-- Friendly fire is blocked
	local red_mate
	for _, p in ipairs(sc.__order) do if p.__teamID == 1 and p ~= director then red_mate = p; break end end
	local red_mate2
	for _, p in ipairs(sc.__order) do if p.__teamID == 1 and p ~= director and p ~= red_mate then red_mate2 = p; break end end
	equal(SceneSim.kill_player(sc, red_mate, red_mate2, true, "trail"), false, "friendly fire blocked")

	-- Respawn director inside red team territory without wiping cells
	local respawned = M.Respawn(sc, director)
	equal(respawned, true, "director respawned in team mode")
	equal(director.__alive, true, "director alive after respawn")
	equal(team_manors[1].count, 49, "red team territory count still 49 after respawn")
	local rx, ry = math.floor(director.__x / 16), math.floor(director.__y / 16)
	equal(sc.__owner[ry * sc.__W + rx], team_manors[1].manorID, "director respawned on red team territory")

	-- All 11 AI bots have distinct equipIDs (no duplicates, and not colliding with director)
	local seen_equips = {}
	local ai_count = 0
	for _, p in ipairs(sc.__order) do
		if p ~= director then
			ai_count = ai_count + 1
			local eq = tonumber(p.__equipID) or 0
			check(eq > 0, "AI player has valid equipID: " .. tostring(eq))
			equal(seen_equips[eq], nil, "AI equipID must be distinct: " .. tostring(eq))
			seen_equips[eq] = true
		end
	end
	equal(ai_count, 11, "all 11 AIs verified for distinct skins")

	-- Territory percentage ranking & 50% own-score death penalty
	local yellow_bot
	for _, p in ipairs(sc.__order) do if p.__teamID == 3 then yellow_bot = p; break end end
	check(red_mate ~= nil and blue_enemy ~= nil and yellow_bot ~= nil, "all three teams have bots")

	for _, p in ipairs(sc.__order) do p.__match_score = 0 end
	M.AddCaptureScore(director, 1000)
	M.AddCaptureScore(red_mate, 600)
	M.AddCaptureScore(blue_enemy, 1200)
	M.AddCaptureScore(yellow_bot, 400)
	team_manors[1].count = 320
	team_manors[2].count = 200
	team_manors[3].count = 120

	local function team_rows(res)
		return (res and res.teamSummary and res.teamSummary.teams) or (res and res.teams) or res
	end

	local res1 = M.Results(sc)
	local rows1 = team_rows(res1)
	equal(#rows1, 3, "Results has 3 team rows before death")
	equal(rows1[1].area, 320, "team rank 1 before death is Red area(320)")
	equal(rows1[2].area, 200, "team rank 2 before death is Blue area(200)")
	equal(rows1[3].area, 120, "team rank 3 before death is Yellow area(120)")

	-- Kill director via boundary death: only director loses 50% (1000 -> 500); red_mate stays 600 (Red = 1100),
	-- while Red retains #1 rank if its territory area (320) still exceeds Blue (200)
	director.__protectUntil = 0
	director.__invulnUntil = 0
	equal(SceneSim.kill_player(sc, director, nil, true, "border"), true, "director killed with score")
	equal(director.__match_score, 500, "director lost 50% of own score on death")
	equal(red_mate.__match_score, 600, "teammate score preserved when director dies")
	equal(M.GetTeamScore(sc, 1), 1100, "red team combined score is 1100")

	local res2 = M.Results(sc)
	local rows2 = team_rows(res2)
	equal(#rows2, 3, "Results has 3 team rows")
	equal(rows2[1].teamID, 1, "Red stays rank 1 by territory even when Blue score(1200) > Red score(1100)")

	-- When Blue takes larger territory (400 > 320), Blue overtakes rank 1
	team_manors[2].count = 400
	local res3 = M.Results(sc)
	local rows3 = team_rows(res3)
	equal(rows3[1].teamID, 2, "Blue takes rank 1 after reaching area 400")
	equal(rows3[2].teamID, 1, "Red becomes rank 2 at area 320")
	equal(rows3[3].teamID, 3, "Yellow stays rank 3 at area 120")

	equal(M.Respawn(sc, director), true, "director respawns with remaining 50% score")
	equal(director.__match_score, 500, "director score remains 500 after respawn")

	-- sc:UpdateRank dispatches 3 team area entries to GameMain:UpdateRank
	local orig_app = rawget(_G, "g_App")
	local rank_calls = {}
	_G.g_App = {
		GetGameMain = function()
			return {
				UpdateRank = function(_, ...)
					rank_calls[#rank_calls + 1] = { ... }
				end
			}
		end
	}
	local ur_ok, ur_err = pcall(function() sc:UpdateRank() end)
	_G.g_App = orig_app
	assert(ur_ok, ur_err)
	check(#rank_calls >= 1, "sc:UpdateRank invoked GameMain:UpdateRank")
	local last_call = rank_calls[#rank_calls]
	local rank_stream = last_call[2]
	local rank_count = last_call[3]
	equal(rank_count, 3, "UpdateRank dispatches 3 team entries")
	rank_stream:SetPosition(0)
	local seen_areas = {}
	for i = 1, 3 do
		local _oid = rank_stream:ReadUint16()
		local a_val = rank_stream:ReadUint32()
		seen_areas[a_val] = true
	end
	check(seen_areas[320] and seen_areas[400] and seen_areas[120], "UpdateRank includes 320, 400, 120 team territory areas")

	-- AI non-stop movement: placing blue_enemy at left border facing left turns it away continuously
	blue_enemy.__alive = true
	blue_enemy.__x = 8
	blue_enemy.__y = 160
	blue_enemy.__tx = 8
	blue_enemy.__ty = 160
	blue_enemy.__dir = 1
	blue_enemy.__speed = blue_enemy.__speed or 80
	blue_enemy.__a_motion_speed = 0
	blue_enemy.__ai_think_cd = 0
	blue_enemy.__ai_turn_cd = 0
	blue_enemy.__nextTurnAt = 0
	local start_x, start_y = blue_enemy.__x, blue_enemy.__y
	for step = 1, 20 do
		SceneAI.Think(sc, blue_enemy, 16)
		SceneSim.step_player(sc, blue_enemy, 16)
	end
	check(blue_enemy.__dir ~= 1, "AI turned away from left map border instead of stopping")
	check(blue_enemy.__x ~= start_x or blue_enemy.__y ~= start_y, "AI kept moving continuously across ticks")

	-- Teammate crossing trail does not kill & does not break close_loop flood fill; killed overlapped trail restores survivor
	local W = sc.__W
	local hx, hy = sc:GetTeamHome(1)
	local lx0, ly0 = hx + 3, hy
	for yy = ly0, ly0 + 3 do
		for xx = lx0 + 1, lx0 + 4 do
			local idx = yy * W + xx
			sc.__owner[idx] = 0
			sc.__trail[idx] = 0
		end
	end
	director.__alive = true
	director.__trail, director.__trailUnder, director.__segStart = {}, {}, 1
	red_mate.__alive = true
	red_mate.__trail, red_mate.__trailUnder, red_mate.__segStart = {}, {}, 1
	red_mate2.__alive = true
	red_mate2.__trail, red_mate2.__trailUnder, red_mate2.__segStart = {}, {}, 1

	local loop_cells = {
		{ lx0 + 1, ly0 }, { lx0 + 2, ly0 },
		{ lx0 + 2, ly0 + 1 }, { lx0 + 2, ly0 + 2 },
		{ lx0 + 1, ly0 + 2 },
	}
	for _, pt in ipairs(loop_cells) do
		SceneSim.enter_node(sc, director, pt[1], pt[2])
	end
	-- Teammate crosses director's trail at (lx0 + 2, ly0 + 1)
	local cross_idx = (ly0 + 1) * W + (lx0 + 2)
	SceneSim.enter_node(sc, red_mate, lx0 + 2, ly0 + 1)
	equal(director.__alive, true, "teammate crossing trail does not kill director")
	equal(sc.__trail[cross_idx], red_mate.__objectID, "cross cell now holds teammate trail")

	-- Director closes loop cleanly back into home (lx0, ly0 + 2)
	SceneSim.enter_node(sc, director, lx0, ly0 + 2)
	local interior_idx = (ly0 + 1) * W + (lx0 + 1)
	equal(sc.__owner[interior_idx], team_manors[1].manorID, "close_loop fills interior despite teammate trail crossing")
	equal(sc.__trail[cross_idx], red_mate.__objectID, "closing loop preserves live teammate trail on shared cell")

	-- Two teammates overlap outside territory at unowned overlap_idx; killing red_mate2 restores red_mate's trail
	local overlap_idx = (ly0 + 1) * W + (lx0 + 3)
	SceneSim.enter_node(sc, red_mate, lx0 + 3, ly0 + 1)
	equal(sc.__trail[overlap_idx], red_mate.__objectID, "red_mate lays trail at unowned overlap_idx")
	SceneSim.enter_node(sc, red_mate2, lx0 + 3, ly0 + 1)
	equal(sc.__trail[overlap_idx], red_mate2.__objectID, "second teammate overlaps overlap_idx")
	red_mate2.__protectUntil, red_mate2.__invulnUntil = 0, 0
	equal(SceneSim.kill_player(sc, red_mate2, nil, true, "border"), true, "kill overlapping teammate")
	equal(sc.__trail[overlap_idx], red_mate.__objectID, "killing teammate restores surviving teammate trail")

	-- Shared-home AI sensing: fresh Blue bot outside returns to nearby teammate-painted cell at (20, 62)
	local blue_helper = sc:SpawnAI(1, 2, 2)
	check(blue_helper ~= nil, "spawned blue helper AI")
	for yy = 58, 64 do
		for xx = 18, 22 do
			local idx = yy * W + xx
			sc.__owner[idx] = 0
			sc.__trail[idx] = 0
		end
	end
	local patch_idx = 62 * W + 20
	sc.__owner[patch_idx] = team_manors[2].manorID
	blue_helper.__x, blue_helper.__y = 20 * 16 + 8, 60 * 16 + 8
	blue_helper.__dir = 2
	blue_helper.__trail = { 60 * W + 19, 60 * W + 20 }
	sc.__trail[60 * W + 19] = blue_helper.__objectID
	sc.__trail[60 * W + 20] = blue_helper.__objectID
	SceneAI.Think(sc, blue_helper, 1000)
	equal(blue_helper.__dir, 4, "AI turns toward nearby teammate-painted shared territory")

	-- Respawn in team mode sets an inward cardinal direction (1/2/4/8)
	director.__protectUntil, director.__invulnUntil = 0, 0
	SceneSim.kill_player(sc, director, nil, true, "border")
	equal(M.Respawn(sc, director), true, "director respawns near end of test")
	check(director.__dir == 1 or director.__dir == 2 or director.__dir == 4 or director.__dir == 8,
		"team respawn picks valid cardinal direction")

	-- Shielded teammates overlapping must NOT kill each other; shielded player vs unshielded enemy DOES kill
	director.__alive, red_mate.__alive, blue_enemy.__alive = true, true, true
	director.__x, director.__y = 40 * 16 + 8, 40 * 16 + 8
	red_mate.__x, red_mate.__y = 40 * 16 + 8, 40 * 16 + 8
	blue_enemy.__x, blue_enemy.__y = 80 * 16 + 8, 80 * 16 + 8
	SceneSkills.Use(director, 5)
	sc:Update(16)
	equal(red_mate.__alive, true, "shielded director does not kill overlapping teammate")
	blue_enemy.__x, blue_enemy.__y = director.__x, director.__y
	blue_enemy.__protectUntil, blue_enemy.__invulnUntil = 0, 0
	sc:Update(16)
	equal(blue_enemy.__alive, false, "shielded director kills overlapping unshielded enemy")
	equal(M.Respawn(sc, blue_enemy), true, "respawn enemy for ConcreteLine elimination check")

	-- ConcreteLine claiming an opponent's last remaining cell eliminates them with reason='territory'
	local solo_idx = 95 * W + 95
	for _, p in ipairs(sc.__order) do
		if p ~= director and p.__manor and p.__manor.manorID == blue_enemy.__manor.manorID then
			if p ~= blue_enemy then p.__alive = false end
		end
	end
	for yy = 0, sc.__H - 1 do
		for xx = 0, sc.__W - 1 do
			local cidx = yy * W + xx
			if sc.__owner[cidx] == blue_enemy.__manor.manorID then
				sc.__owner[cidx] = 0
			end
		end
	end
	sc.__owner[solo_idx] = blue_enemy.__manor.manorID
	blue_enemy.__manor.count = 1
	blue_enemy.__alive = true
	blue_enemy.__protectUntil, blue_enemy.__invulnUntil = 0, 0
	sc.__trail[solo_idx] = director.__objectID
	director.__trail = { solo_idx }
	director.__skill_cooldowns[2] = nil
	equal(SceneSkills.Use(director, 2), true, "director casts ConcreteLine on enemy's last cell")
	equal(blue_enemy.__alive, false, "ConcreteLine claiming last enemy cell kills opponent")
	equal(blue_enemy.__last_death and blue_enemy.__last_death.reason, "territory", "ConcreteLine elimination records territory reason")

	-- SceneBattleHUD keeps personal contribution row visible in team mode & never shows placeholder death text
	if SceneBattleHUD and type(SceneBattleHUD.Sync) == "function" then
		local rank_self_shown = nil
		local death_msg = nil
		local orig_app_hud = rawget(_G, "g_App")
		local fake_ctrl = function(on_show, on_text)
			return {
				__node = { global_position = { x = 1000, y = 500 }, size = { x = 64, y = 64 } },
				ShowWnd = function(_, v) if on_show then on_show(v) end end,
				SetWndText = function(_, t) if on_text then on_text(t) end end,
				EnableWnd = function() end,
				SetRange = function() end,
				SetPos = function() end,
				GetWndWidth = function() return 64 end,
				GetWndHeight = function() return 64 end,
				RestoreImageFromCreateParam = function() end,
				GetImageCount = function() return 0 end,
				AddImage = function() end,
				RemoveEventListener = function() end,
				AddEventListener = function() end,
				RemoveActionListener = function() end,
				AddActionListener = function() end,
				RemoveAllEffects = function() end,
				AddEffect = function() end,
				GetDlgChild = function() return nil end,
			}
		end
		local rank1_self_w = fake_ctrl(function(v) rank_self_shown = v end)
		local tyro_w = { m_wndContent = fake_ctrl(nil, function(t) death_msg = t end), ShowWnd = function() end }
		local passive_w = { fake_ctrl(), fake_ctrl(), fake_ctrl() }
		local btn_skill = fake_ctrl()
		local fake_gm = {
			m_pGameButton = {
				__node = { move_child = function() end, get_child_count = function() return 1 end },
				m_pBtnSkill = btn_skill,
				m_tblWndPassive = passive_w,
				GetDlgChild = function() return fake_ctrl() end,
			},
			m_pWndGameTime = fake_ctrl(),
			m_wndExpProgress = fake_ctrl(),
			m_wndLevelUp = fake_ctrl(),
			m_pWndTaskTips = fake_ctrl(),
			m_pWndTask = fake_ctrl(),
			m_pBtnClose = fake_ctrl(),
			m_pWndTyro = tyro_w,
			m_pWndRank1 = { GetDlgChild = function(_, k) if k == "xinxi.zhujue" then return rank1_self_w end; return fake_ctrl() end },
			GetDlgChild = function() return fake_ctrl() end,
		}
		_G.g_App = {
			__scene = sc,
			GetScene = function() return sc end,
			GetGameMain = function() return fake_gm end,
			GetString = function(_, s) return s end,
		}
		director.__alive = false
		director.__last_death = { reason = "anchor", killer = "蓝队" }
		SceneBattleHUD.Sync()
		_G.g_App = orig_app_hud
		director.__alive = true
		equal(rank_self_shown, true, "team mode keeps xinxi.zhujue personal contribution row visible")
		check(death_msg ~= nil and death_msg:find("死亡原因待核对", 1, true) == nil, "death notice uses localized reason, never placeholder text")
	end

	-- M.Finish + M.SettlementDataJSON includes teamMode, teamMembers, and MVP
	local orig_app2 = rawget(_G, "g_App")
	local orig_hic = rawget(_G, "CHeadIconConfig")
	_G.g_App = {
		__scene = sc,
		GetScene = function() return sc end,
		GetString = function() return "×%d" end,
	}
	_G.CHeadIconConfig = orig_hic or {
		Inst = function() return { cfg = {} } end,
	}
	local fin_ok, json_out = pcall(function()
		M.Finish(sc)
		return M.SettlementDataJSON()
	end)
	_G.g_App = orig_app2
	_G.CHeadIconConfig = orig_hic
	assert(fin_ok, json_out)
	check(json_out:find('"teamMode":true', 1, true) ~= nil, "SettlementDataJSON contains teamMode=true")
	check(json_out:find('"teamMembers":', 1, true) ~= nil, "SettlementDataJSON contains teamMembers")
	check(json_out:find('"mvp":true', 1, true) ~= nil, "SettlementDataJSON marks MVP")
end)

Host = orig_host
assert(ok, err)
return "team 4v4v4 ok: " .. checks .. " checks"
