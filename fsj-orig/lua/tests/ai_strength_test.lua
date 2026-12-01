-- Verify AI strength upgrades: tier 8 spawn sprint/skills/passives, opportunistic trail cutting,
-- tactical ConcreteLine casting under threat, and multi-second tier 8 vs tier 1 combat simulation.
local M = require("natives.scene_match")
local S = assert(SceneSkills, "scene_skills required")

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
local orig_passives = S.passives
local orig_passive_levels = S.passive_levels
local fake_view = setmetatable({
	begin_scene = function() end,
	end_scene = function() end,
	set_manor_colour = function() end,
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
}, { __index = function() return function() end end })

Host = {
	scene_view = fake_view,
	read_text = function(_, p) return orig_host:read_text(p) end,
	write_text = function() end,
	start_music = function() end,
}

local function make_scene(tier_diff)
	local sc = CGameScene:new()
	sc:Create(nil, 0, false)
	sc:Start()
	sc.CreatePlayerContex = function(_, acc, manor, head, equip, music, skill, _f, star, sml, _p1, _p2, nick)
		return { accountID = acc, manorID = manor, headID = head, equipID = equip, musicID = music, skillID = skill, starNum = star, skillMaxLevel = sml, nickName = nick }
	end
	M.Configure(sc, 60000, false)
	M.ApplyAIDifficulty(sc, tier_diff)
	return sc
end

local ok, err = pcall(function()
	-- 1. Tier 8 spawn & respawn: immediate sprint + lv6 skill + independent passives (never copies human loadout)
	S.passives = { 102, 103, 0 }
	S.passive_levels = { 1, 1, 1 }
	local sc8 = make_scene(8)
	local bot8 = sc8:SpawnAI(35)
	check(bot8 ~= nil, "tier 8 bot spawned")
	S.InitPlayer(bot8)
	equal(bot8.__speedup, true, "tier 8 AI starts sprinting immediately")
	equal(bot8.__skill_level, 6, "tier 8 AI active skill level is 6")
	equal(#bot8.__skill_passives, 3, "tier 8 AI receives 3 independent passives")
	equal(bot8.__skill_passives[1], 104, "tier 8 AI passive[1] is 104, not human 102")
	equal(bot8.__skill_passive_levels[1], 6, "tier 8 AI passive level is 6")

	bot8.__protectUntil, bot8.__invulnUntil = 0, 0
	SceneSim.kill_player(sc8, bot8, nil, true, "border")
	equal(M.Respawn(sc8, bot8), true, "tier 8 AI respawns cleanly")
	equal(bot8.__speedup, true, "tier 8 AI sprints immediately on respawn")

	-- 2. Opportunistic trail cutting while already outside painting (no AttackCooldown wait)
	local sc_cut = make_scene(8)
	local hunter = sc_cut:SpawnAI(35)
	local prey = sc_cut:AddPlayer(sc_cut:AllocObjectID(true), { nickName = "prey", equipID = 1 }, CPos16:new(40 * 16 + 8, 40 * 16 + 8), 80)
	prey:StartUp(1)
	local W = sc_cut.__W
	for yy = 28, 36 do
		for xx = 26, 36 do
			local idx = yy * W + xx
			sc_cut.__owner[idx] = 0
			sc_cut.__trail[idx] = 0
		end
	end
	hunter.__x, hunter.__y = 30 * 16 + 8, 30 * 16 + 8
	hunter.__dir = 2 -- moving right (+x)
	hunter.__trail = { 30 * W + 28, 30 * W + 29, 30 * W + 30 }
	for _, tidx in ipairs(hunter.__trail) do sc_cut.__trail[tidx] = hunter.__objectID end

	-- Prey trail runs vertically right below hunter at (30, 32)
	local cut_cell = 32 * W + 30
	prey.__trail = { 31 * W + 31, 32 * W + 31, cut_cell }
	sc_cut.__trail[31 * W + 31] = prey.__objectID
	sc_cut.__trail[32 * W + 31] = prey.__objectID
	sc_cut.__trail[cut_cell] = prey.__objectID
	sc_cut.__time = 500

	SceneAI.Think(sc_cut, hunter, 16)
	equal(hunter.__dir, 4, "tier 8 AI opportunistically turns toward adjacent enemy trail while outside")
	check(hunter.__ai_attacking == true, "hunter marks opportunistic cut as attacking")

	-- 3. Tactical ConcreteLine (skill 2) + instant threat detection
	local sc_tact = make_scene(8)
	local tact_bot = sc_tact:SpawnAI(35)
	local chaser = sc_tact:AddPlayer(sc_tact:AllocObjectID(true), { nickName = "chaser", equipID = 1 }, CPos16:new(50 * 16 + 8, 50 * 16 + 8), 80)
	chaser:StartUp(1)
	tact_bot.__configuredSkillID = 2
	tact_bot.__skill_initialized = nil
	S.InitPlayer(tact_bot)
	equal(tact_bot.__skillID, 2, "tactical AI equipped ConcreteLine (id=2)")

	tact_bot.__x, tact_bot.__y = 20 * 16 + 8, 20 * 16 + 8
	tact_bot.__trail = { 20 * W + 19, 20 * W + 20 }
	for _, tidx in ipairs(tact_bot.__trail) do sc_tact.__trail[tidx] = tact_bot.__objectID end
	sc_tact.__time = 3000
	SceneAI.Think(sc_tact, tact_bot, 16)
	S.Tick(sc_tact, 16)
	equal(tact_bot.__skill_last_cast, nil, "tier 8 AI does NOT waste ConcreteLine on unthreatened 2-cell trail")

	-- Place chaser 2 cells away from trail + lengthen trail to 4 cells -> instant threat + emergency ConcreteLine
	table.insert(tact_bot.__trail, 20 * W + 21)
	table.insert(tact_bot.__trail, 20 * W + 22)
	for _, tidx in ipairs(tact_bot.__trail) do sc_tact.__trail[tidx] = tact_bot.__objectID end
	chaser.__x, chaser.__y = 21 * 16 + 8, 19 * 16 + 8
	sc_tact.__time = 3050
	SceneAI.Think(sc_tact, tact_bot, 16)
	check(tact_bot.__ai_threatened == true, "tier 8 AI detects nearby enemy threat immediately")
	S.Tick(sc_tact, 16)
	equal(tact_bot.__skill_last_cast, 3050, "tier 8 AI casts ConcreteLine immediately when threatened")
	equal(#tact_bot.__trail, 0, "ConcreteLine solidified trail cleanly")

	-- 4. Multi-second simulation: tier 8 AI moves continuously, claims territory quickly, stays competitive vs tier 1
	local function run_sim(diff, steps)
		math.randomseed(42)
		local sc = make_scene(diff)
		local bots = {}
		local pool = M.AI_POOLS[diff]
		for i = 1, 4 do
			local b = sc:SpawnAI(pool[i])
			if b then
				S.InitPlayer(b)
				bots[#bots + 1] = b
			end
		end
		check(#bots == 4, "spawned 4 bots for tier " .. diff .. " simulation")
		for step = 1, steps do
			sc.__time = step * 32
			S.Tick(sc, 32)
			for _, b in ipairs(bots) do
				if b.__alive then
					SceneAI.Think(sc, b, 32)
					SceneSim.step_player(sc, b, 32)
				else
					M.Respawn(sc, b)
				end
			end
		end
		local total_area = 0
		for _, b in ipairs(bots) do
			total_area = total_area + (b.__manor and b.__manor.count or 0)
		end
		return total_area
	end

	local area1 = run_sim(1, 200) -- ~6.4s simulated
	local area8 = run_sim(8, 200) -- ~6.4s simulated
	check(area8 > area1, "tier 8 AIs claim substantially more territory than tier 1 (" .. tostring(area8) .. " > " .. tostring(area1) .. ")")

	-- 5. Stealth (skill 7) hides player trail and presence from AI targeting and threat detection
	local sc_st = make_scene(8)
	local hunter8 = sc_st:SpawnAI(35)
	local stealth_p = sc_st:AddPlayer(sc_st:AllocObjectID(true), { nickName = "stealth", equipID = 1 }, CPos16:new(40 * 16 + 8, 40 * 16 + 8), 80)
	stealth_p:StartUp(1)
	local W_st = sc_st.__W
	for yy = 28, 36 do
		for xx = 26, 36 do
			local idx = yy * W_st + xx
			sc_st.__owner[idx] = 0
			sc_st.__trail[idx] = 0
		end
	end
	hunter8.__x, hunter8.__y = 30 * 16 + 8, 30 * 16 + 8
	hunter8.__dir = 2
	hunter8.__trail = { 30 * W_st + 28, 30 * W_st + 29, 30 * W_st + 30 }
	for _, tidx in ipairs(hunter8.__trail) do sc_st.__trail[tidx] = hunter8.__objectID end
	local st_cell = 32 * W_st + 30
	stealth_p.__trail = { 31 * W_st + 31, 32 * W_st + 31, st_cell }
	sc_st.__trail[31 * W_st + 31] = stealth_p.__objectID
	sc_st.__trail[32 * W_st + 31] = stealth_p.__objectID
	sc_st.__trail[st_cell] = stealth_p.__objectID
	stealth_p.__x, stealth_p.__y = 30 * 16 + 8, 31 * 16 + 8
	sc_st.__time = 500
	equal(S.Use(stealth_p, 7), true, "stealth player activates skill 7")
	SceneAI.Think(sc_st, hunter8, 16)
	check(hunter8.__ai_attacking ~= true, "tier 8 AI does not lock onto or cut stealthed enemy trail")
	equal(hunter8.__ai_threatened, false, "tier 8 AI cannot sense proximity of stealthed enemy")
end)

Host = orig_host
S.passives = orig_passives
S.passive_levels = orig_passive_levels
assert(ok, err)
return "ai strength ok: " .. checks .. " checks"
