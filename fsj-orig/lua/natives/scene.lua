-- Game-world natives (CGameScene / CPlayer / CManor / scene switching) for the offline single-player build. Claude.
--
-- The original C++ runs the paper.io-like world: a grid of 16-pixel "nodes", players (painters) that move continuously,
-- draw a trail outside their own manor (territory) and capture the enclosed area when they come home; hitting a trail kills
-- its owner. The original Lua (CGameSceneClientLua, CPlayerClientLua, CWanfaEndless, CGameMainLua ...) sits on top of it.
-- Constants come from config/constant.txt, config/scene_list.xml, config/ai.txt. Rendering is done by scripts/scene_view.gd.

SceneSim = SceneSim or {}   -- shared hooks for natives/scene_move|score|items.lua (GPT modules A/B/C)
local Connections = require("natives.scene_connections")
local NODE = 16                          -- pixels per grid node (constant.txt: "格子=16像素")
local DIRS = {                           -- eDF_* (Left=1 Right=2 Up=4 Bottom=8) -> dx, dy in world pixels.
	[1] = { -1, 0 }, [2] = { 1, 0 }, [4] = { 0, 1 }, [8] = { 0, -1 },   -- engine convention: "up" = +depth (away from the camera)
}
local OPPOSITE = { [1] = 2, [2] = 1, [4] = 8, [8] = 4 }

local CONST_CACHE = {}
local function const(name, default)
	local cached = CONST_CACHE[name]
	if cached ~= nil then return cached end
	local c = CSnakeConstant and CSnakeConstant:Inst()
	local f = c and c["Get" .. name]
	if type(f) == "function" then
		local ok, v = pcall(f, c)
		if ok and type(v) == "number" then
			CONST_CACHE[name] = v
			return v
		end
	end
	return default
end

-- ---------------------------------------------------------------- scene info
local SceneInfo = class()
function SceneInfo:GetWidth() return self.width end
function SceneInfo:GetDepth() return self.depth end
function SceneInfo:IsServer() return false end
function SceneInfo:RandMapID(mask) return 1 end
function SceneInfo:GetMapID() return 1 end
function SceneInfo:GetRoomType() return self.roomType end

-- ---------------------------------------------------------------- manor
function CManor:Ctor() end
function CManor:GetColorID() return self.colorID or 0 end
function CManor:GetManorID() return self.manorID or 0 end
function CManor:GetNodeCount() return self.count or 0 end

-- ---------------------------------------------------------------- scene
local PALETTE_COUNT = 10   -- config/colourtable.txt: 10 manor colours (RGB in map/colour/peise.bmp)

-- NOTE: ShellCommonLua/scene/CGameScene.lua (original Lua) wraps these natives: Ctor/Create/OnSceneCreated/OnSceneDestroy/InsertObject/
-- RemoveObject/CreateObject/DestroyObject/Start (they capture the native functions at load time and dispatch the wanfa events),
-- so the natives below must exist before the original scripts load and must not dispatch those events themselves.
CGameScene.__native_construct = function(self)
	self.__players = {}              -- object id -> player
	self.__order = {}                -- players in insertion order
	self.__nextObjectID = 1
	self.__nextManorID = 1
	self.__time = 0                  -- simulated ms
	self.__started = false
	self.__sceneTime = GetNatureTime()
end

function CGameScene:Create(pRenderer, nRoomType, nAIUseSkill)
	local nSceneID = self.__sceneID or 1
	self.__roomType = nRoomType
	self.__info = setmetatable({ width = 1920, depth = 1920, roomType = nRoomType }, SceneInfo)
	-- scene size from scene_list.xml
	local xml = Host:read_text("config/scene_list.xml")
	for attrs in xml:gmatch("<scene%s+([^>]*)>") do
		if tonumber(attrs:match("nRoomType='(%-?%d+)'")) == 0 and nRoomType == eRT_Endless then
			self.__info.width = tonumber(attrs:match("nWidth='(%d+)'")) or 1920
			self.__info.depth = tonumber(attrs:match("nDepth='(%d+)'")) or 1920
			break
		end
	end
	self.__W = self.__info.width // NODE
	self.__H = self.__info.depth // NODE
	local n = self.__W * self.__H
	self.__owner, self.__trail = {}, {}
	for i = 0, n - 1 do self.__owner[i] = 0; self.__trail[i] = 0 end
	self.__byManor = {}
	Host.scene_view:begin_scene(self.__W, self.__H)
	Host.scene_view.room_type = nRoomType or 0
end

function CGameScene:GetSceneInfo() return self.__info end
function CGameScene:GetSceneID() return self.__sceneID or 0 end
function CGameScene:GetRoomType() return self.__roomType or eRT_Endless end
function CGameScene:GetMusicID() return self.__musicID or 0 end
function CGameScene:GetNodeTotal() return self.__W * self.__H end
function CGameScene:GetSceneTime() return self.__sceneTime end
function CGameScene:GetTimeRemain()
	if self.__timed_match and SceneMatch then return SceneMatch.GetTimeRemain(self) end
	if self.__roomType == eRT_Endless then return 0x7fffffff end
	return math.max(0, (self.__limit or 240000) - self.__time)
end
function CGameScene:GetWanfa() return self.m_pWanfa end
function CGameScene:AllocObjectID(bPlayer)
	local id = self.__nextObjectID; self.__nextObjectID = id + 1
	return id
end
function CGameScene:GetCharacterByID(id) return self.__players[id] end
function CGameScene:GetPlayerByAccountID(acc)
	for _, p in ipairs(self.__order) do if p.__accountID == acc then return p end end
end
function CGameScene:GetObservedPlayerID() return 0 end
function CGameScene:GetObservedPlayer() return nil end
function CGameScene:IsObservedPlayer(p) return false end
function CGameScene:IsObserveredID(id) return false end
function CGameScene:GetAvgLadderStar() return 0 end
function CGameScene:CreateMapItem(nMapID) end        -- map decoration/items: not needed for the 2D placeholder view
function CGameScene:OnSceneCreated() end
function CGameScene:OnSceneDestroy() end
function CGameScene:CreateObject() return nil end
function CGameScene:DestroyObject() end
function CGameScene:InsertObject(pObject, posPixel) end
function CGameScene:RemoveObject(pObject) end
function CGameScene:Start() self.__started = true end

-- SPlayerContex layout written by the original CGameScene:CreatePlayerContex (ShellCommonLua/scene/CGameScene.lua)
local function decode_ctx(buf)
	if type(buf) ~= "table" or not buf.ReadUint64 then return buf or {} end
	buf:SetPosition(0)
	local c = {}
	c.accountID = buf:ReadUint64(); c.manorID = buf:ReadInt32(); c.headID = buf:ReadInt16(); c.equipID = buf:ReadInt16()
	c.musicID = buf:ReadInt16(); c.skillID = buf:ReadInt16()
	for _ = 1, MAX_BattleFace_Count or 0 do buf:ReadInt8() end
	c.starNum = buf:ReadInt32(); c.skillMaxLevel = buf:ReadInt8()
	for _ = 1, Max_Passive_Skill_Num or 0 do buf:ReadInt16() end
	for _ = 1, Max_Passive_Skill_Num or 0 do buf:ReadInt8() end
	c.matchTime = buf:ReadInt32(); c.equipPassiveTop = buf:ReadInt8()
	local nick = buf:ReadUTFBytes((CHARNAME_BYTE_SIZE or 21) + 1) or ""
	c.nickName = (nick:gsub("%z.*", ""))
	return c
end

local FALLBACK_EQUIP_MODELS = {
	[1] = "p_001", [2] = "p_009", [3] = "p_008", [4] = "p_015", [5] = "p_014",
	[6] = "p_021", [7] = "p_024", [8] = "p_025", [9] = "p_004", [10] = "p_002",
	[11] = "p_005", [12] = "p_022", [13] = "p_019", [14] = "p_013", [15] = "p_010",
	[16] = "p_020", [17] = "p_023", [18] = "p_011", [19] = "p_026", [20] = "p_027",
	[21] = "p_016", [22] = "p_018", [23] = "p_017", [24] = "p_003", [25] = "p_029",
	[27] = "p_030", [28] = "p_032", [29] = "p_033", [30] = "p_040", [31] = "p_041",
	[33] = "p_043", [34] = "p_044", [35] = "p_045",
}
local FALLBACK_AI_SKINS = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 28, 29, 30, 31, 33, 34, 35 }

local function model_for_equip(id)
	local path
	pcall(function()
		local row = g_tblTabFile.equip[id]
		if row and row.szModel and row.szModel ~= "" then path = row.szModel end
	end)
	local stem = path and path:match("([^/]+)%.ams$")
	if not stem or stem == "" then
		stem = FALLBACK_EQUIP_MODELS[tonumber(id) or 0] or "p_001"
	end
	return "res://assets/models/" .. stem .. ".glb"
end

-- ---------------------------------------------------------------- players
local COLOUR_ORDER = { 0, 3, 5, 7, 2, 9, 4, 6, 1, 8 }
local TEAM_COLORS = { 0, 3, 7 }            -- 红队(0), 蓝队(3), 黄队(7) — 3 个鲜明不同的色槽
local TEAM_HOME_HALF = 3                   -- 7x7 公共基地（每队 4 人出生在同一个家内）
local TEAM_SPAWN_OFFSETS = {
	{ -2,  0, 2 },                         -- 槽位 1（红队为玩家本人）：中左，向右展开
	{  2,  2, 4 },                         -- 槽位 2：右上，向上展开
	{ -2,  2, 1 },                         -- 槽位 3：左上，向左展开
	{  2, -2, 8 },                         -- 槽位 4：右下，向下展开
}

local function same_team(sc, a, b)
	return sc and sc.__team_mode and a and b and a.__teamID ~= nil and a.__teamID == b.__teamID
end

function CGameScene:GetTeamHome(teamID)
	local W, H = self.__W or 120, self.__H or 120
	local margin = TEAM_HOME_HALF + 3
	local anchors = {
		{ math.floor(W * 0.22), math.floor(H * 0.25) },
		{ math.floor(W * 0.78), math.floor(H * 0.25) },
		{ math.floor(W * 0.50), math.floor(H * 0.78) },
	}
	local a = anchors[teamID] or anchors[1]
	local hx = math.max(margin, math.min(W - margin - 1, a[1]))
	local hy = math.max(margin, math.min(H - margin - 1, a[2]))
	return hx, hy
end

function CGameScene:GetTeamSpawnCell(teamID, slot)
	local hx, hy = self:GetTeamHome(teamID)
	local off = TEAM_SPAWN_OFFSETS[((slot or 1) - 1) % #TEAM_SPAWN_OFFSETS + 1]
	return hx + off[1], hy + off[2], off[3]
end

local function free_player_colour(scene)
	if scene and scene.__team_mode then
		return COLOUR_ORDER[1]
	end
	local used = {}
	for _, player in ipairs(scene.__order) do
		if (player.__alive or player.__colour_reserved) and player.__manor then
			used[player.__manor.colorID] = true
		end
	end
	for _, colour in ipairs(COLOUR_ORDER) do
		if not used[colour] then return colour end
	end
end

local function cell(scene, x, y)
	if x < 0 or y < 0 or x >= scene.__W or y >= scene.__H then return nil end
	return y * scene.__W + x
end

local function expand_manor_bbox(scene, mid, idx)
	local mp = scene.__byManor and scene.__byManor[mid]
	if not mp or not mp.__manor then return end
	local m = mp.__manor
	local x, y = idx % scene.__W, idx // scene.__W
	if m.__minX == nil or x < m.__minX then m.__minX = x end
	if m.__maxX == nil or x > m.__maxX then m.__maxX = x end
	if m.__minY == nil or y < m.__minY then m.__minY = y end
	if m.__maxY == nil or y > m.__maxY then m.__maxY = y end
end

local function set_cell(scene, idx, owner, trail)
	local o, t = scene.__owner[idx], scene.__trail[idx]
	if owner ~= nil then scene.__owner[idx] = owner end
	if trail ~= nil then scene.__trail[idx] = trail end
	if owner ~= nil and owner ~= 0 and o ~= owner then
		expand_manor_bbox(scene, owner, idx)
	end
	if SceneScore and SceneScore.Enabled(scene) and o ~= scene.__owner[idx] then
		SceneScore.OnOwnerChanged(scene, idx, o, scene.__owner[idx])
	end
	if o ~= scene.__owner[idx] or t ~= scene.__trail[idx] then
		Host.scene_view:set_cell(idx, scene.__owner[idx], scene.__trail[idx])
		if SceneItemsC then
			SceneItemsC.OnCellChanged(scene, idx, o, t, scene.__owner[idx], scene.__trail[idx])
		end
	end
end

-- rhythm valuation per cell (0 perfect, 1 excellent, 2 ordinary, 3 fault): decides the cell's HEIGHT (music.txt Height1..5)
-- and whether it bounces to the beat (IsJump1..5). New trail cells start at constant InitLineRhythmID; each judged click
-- re-values the newest trail cell (CPlayerClient::UpdateNodeValuation); the initial manor uses InitRhythmID.
local function set_val(scene, idx, grade)
	scene.__val = scene.__val or {}
	scene.__val[idx] = grade
	Host.scene_view:set_cell_valuation(idx, grade)
end

local function sync_player(p)
	local sc = p.__scene
	Host.scene_view:set_player(p.__objectID, p.__x, p.__y, p.__manor.colorID, p.__nick, p.__alive, sc.m_pDirectorObj == p)
	if Host.scene_view.set_player_dir then
		Host.scene_view:set_player_dir(p.__objectID, p.__dir or 0)
	end
end

function CGameScene:GetOrCreateTeamManor(teamID)
	self.__teamManors = self.__teamManors or {}
	local m = self.__teamManors[teamID]
	if m then return m end
	local manorID = self.__nextManorID; self.__nextManorID = manorID + 1
	local colour = TEAM_COLORS[teamID] or COLOUR_ORDER[((teamID - 1) % #COLOUR_ORDER) + 1]
	m = setmetatable({ manorID = manorID, colorID = colour, count = 0, teamID = teamID }, CManor)
	self.__teamManors[teamID] = m
	Host.scene_view:set_manor_colour(manorID, colour)
	return m
end

function CGameScene:AddPlayer(nObjectID, ctxBuf, posPixel, manorWidth, teamID, teamSlot)
	-- Ten native colours: reserve on allocation, release on death. Object/manor
	-- IDs can keep growing without making two live opponents share a colour.
	local colour = free_player_colour(self)
	if colour == nil then return nil end
	local ctx = decode_ctx(ctxBuf)
	local p = CPlayerClientLua and CPlayerClientLua:new() or CPlayerClient:new()
	p.__scene = self
	p.__objectID = nObjectID
	p.__accountID = ctx.accountID or 0
	p.__nick = ctx.nickName or ""
	p.__equipID = ctx.equipID or 0
	p.__b_headID = ctx.headID or 0
	p.__musicID = ctx.musicID or 0
	p.__skillID = ctx.skillID or 0
	p.__configuredSkillID = ctx.skillID or 0
	p.__alive = false
	p.__kills, p.__deaths = 0, 0
	p.__dir = 2
	p.__trail = {}
	p.__trailUnder = {}
	p.__trailRevision = 0
	p.__colour_reserved = true
	p.__stats = { allScore = 0, allCoin = 0, areaScore = 0, comboScore = 0, killScore = 0, killCount = 0, pickUpCoin = 0,
		maxGrade = { 0, 0, 0, 0 }, serialKillType = 0, serialKillCoin = 0, maxKillCoin = 0 }
	p.__rhythm = { maxCombo = 0, total = 0, count = { 0, 0, 0, 0 }, combo = 0 }
	self.__byManor = self.__byManor or {}
	if self.__team_mode then
		local tid = teamID or 1
		local slot = teamSlot or 1
		p.__teamID = tid
		p.__teamSlot = slot
		p.__manor = self:GetOrCreateTeamManor(tid)
		if not self.__byManor[p.__manor.manorID] then
			self.__byManor[p.__manor.manorID] = p
		end
		local sx, sy, sdir = self:GetTeamSpawnCell(tid, slot)
		p.__x, p.__y = (sx + 0.5) * NODE, (sy + 0.5) * NODE
		p.__dir = sdir
		p.__manorWidth = (TEAM_HOME_HALF * 2 + 1) * NODE
		posPixel = CPos16:new(math.floor(p.__x), math.floor(p.__y))
	else
		local manorID = self.__nextManorID; self.__nextManorID = manorID + 1
		p.__manor = setmetatable({ manorID = manorID, colorID = colour, count = 0 }, CManor)
		self.__byManor[manorID] = p
		Host.scene_view:set_manor_colour(manorID, colour)
		p.__x, p.__y = posPixel:x() + 0.0, posPixel:y() + 0.0
		p.__manorWidth = manorWidth or 80
	end
	self.__players[nObjectID] = p
	self.__order[#self.__order + 1] = p
	if p.OnAlloc then p:OnAlloc() end
	self:InsertObject(p, posPixel)   -- (the original Lua wrapper dispatches the wanfa "OnInsertObject" event)
	if SceneSkills then SceneSkills.InitPlayer(p) end
	return p
end

-- claim the initial square manor around the player and start moving
function CPlayerClient:StartUp(nEquipID)
	local sc = self.__scene
	Connections.Clear(sc, self)
	if sc.__team_mode and self.__teamID then
		local m = self.__manor
		-- First spawn paints the shared 7x7 team home; if the entire team's
		-- territory was wiped to 0, re-seed a 5x5 home around the respawn spot.
		if not m.__homeSeeded then
			m.__homeSeeded = true
			local hx, hy = sc:GetTeamHome(self.__teamID)
			for yy = hy - TEAM_HOME_HALF, hy + TEAM_HOME_HALF do
				for xx = hx - TEAM_HOME_HALF, hx + TEAM_HOME_HALF do
					local idx = cell(sc, xx, yy)
					if idx and sc.__owner[idx] == 0 then
						set_val(sc, idx, const("InitRhythmID", 0))
						set_cell(sc, idx, m.manorID, 0)
						m.count = m.count + 1
					end
				end
			end
		elseif m.count <= 0 then
			local half = 2
			local cx, cy = math.floor(self.__x / NODE), math.floor(self.__y / NODE)
			cx = math.max(half, math.min(sc.__W - half - 1, cx))
			cy = math.max(half, math.min(sc.__H - half - 1, cy))
			self.__x, self.__y = (cx + 0.5) * NODE, (cy + 0.5) * NODE
			for yy = cy - half, cy + half do
				for xx = cx - half, cx + half do
					local idx = cell(sc, xx, yy)
					if idx and sc.__owner[idx] == 0 then
						set_val(sc, idx, const("InitRhythmID", 0))
						set_cell(sc, idx, m.manorID, 0)
						m.count = m.count + 1
					end
				end
			end
		end
		local sx, sy, sdir = sc:GetTeamSpawnCell(self.__teamID, self.__teamSlot or 1)
		if not self.__dir or not DIRS[self.__dir] then self.__dir = sdir end
	else
		local half = math.max(1, (self.__manorWidth // NODE) // 2)
		local cx, cy = math.floor(self.__x / NODE), math.floor(self.__y / NODE)
		cx = math.max(half, math.min(sc.__W - half - 1, cx)); cy = math.max(half, math.min(sc.__H - half - 1, cy))
		self.__x, self.__y = (cx + 0.5) * NODE, (cy + 0.5) * NODE
		for yy = cy - half, cy + half do
			for xx = cx - half, cx + half do
				local idx = cell(sc, xx, yy)
				if idx and sc.__owner[idx] == 0 then
					set_val(sc, idx, const("InitRhythmID", 0))
					set_cell(sc, idx, self.__manor.manorID, 0)
					self.__manor.count = self.__manor.count + 1
				end
			end
		end
		self.__dir = ({ 1, 2, 4, 8 })[math.random(1, 4)]
	end
	self.__alive = true
	self.__colour_reserved = false
	Host.scene_view:set_player_model(self.__objectID, model_for_equip(self.__equipID))
	sync_player(self)
	if sc.OnInsertPlayer then sc:OnInsertPlayer(self, CPos16:new(math.floor(self.__x), math.floor(self.__y))) end
	self:OnInsertToScene()
end

function CPlayerClient:OnInsertToScene() end
function CPlayerClient:OnRemoveFrScene() end
function CPlayerClient:OnObjectDestroy() end
function CPlayerClient:OnAlloc() end
function CPlayerClient:OnFree() end
function CPlayerClient:OnDie(killer, bCollide) end
function CPlayerClient:NotifySimple32PropertyChanged(t, v, pre) end
function CPlayerClient:GetScene() return self.__scene end
function CPlayerClient:GetManor() return self.__manor end
function CPlayerClient:GetObjectID() return self.__objectID end
function CPlayerClient:GetAccountID() return self.__accountID end
function CPlayerClient:GetNickName() return self.__nick end
function CPlayerClient:GetEquipID() return self.__equipID end
function CPlayerClient:SetEquipID(id)
	self.__equipID = id
	if self.__objectID then Host.scene_view:set_player_model(self.__objectID, model_for_equip(id)) end
end
function CPlayerClient:GetMusicID() return self.__musicID end
function CPlayerClient:IsAlive() return self.__alive end
function CPlayerClient:GetKillName() return self.__killedBy or "" end
function CPlayerClient:GetSceneSkillTopLevel(id, lv) return 1 end
function CPlayerClient:UseSkill(id) end
function CPlayerClient:GetRenderObject() self.__ro = self.__ro or NullObject() return self.__ro end
function CPlayerClient:GetSimple32Property(t)
	if t == eSPT32_KillCount then return self.__stats.killCount end
	if t == eSPT32_DeathCount then return self.__deaths end
	if t == eSPT32_Level then return 1 end
	if t == eSPT32_Exp then return 0 end
	return 0
end
function CPlayerClient:GetPassiveSkill(i) return 0 end

function CPlayerClient:GetScoreInfo(buf)
	local st = self.__stats
	buf:WriteUint32(st.areaScore + st.comboScore + st.killScore); buf:WriteUint32(st.allCoin)
	buf:WriteUint32(st.areaScore); buf:WriteUint32(st.comboScore); buf:WriteUint32(st.killScore)
	buf:WriteUint8(math.min(255, st.killCount)); buf:WriteUint32(self.__manor.count); buf:WriteUint32(st.pickUpCoin)
	for n = 1, eHG_Count or 4 do buf:WriteUint32(st.maxGrade[n] or 0) end
	buf:WriteUint8(st.serialKillType); buf:WriteUint32(st.serialKillCoin); buf:WriteUint32(st.maxKillCoin)
	buf:SetPosition(0)
end
function CPlayerClient:GetRhythmData(buf)
	local r = self.__rhythm
	buf:WriteUint32(r.maxCombo); buf:WriteUint32(r.total); buf:WriteUint8(0)
	for n = 1, eVal_Count or 4 do buf:WriteUint32(r.count[n] or 0) end
	buf:SetPosition(0)
end

-- ---------------------------------------------------------------- simulation
-- sounds the native scene plays itself (paths are hard-coded in libShellClient.so)
local function scene_sound(path, volume)
	local a = NativeAudio and NativeAudio()
	if a then pcall(a.PlaySound, a, path, volume or 1) end
end

local function restore_teammate_trail(sc, p, idx)
	if sc.__trail[idx] ~= p.__objectID then return end
	if sc.__team_mode then
		for _, other in ipairs(sc.__order or {}) do
			if other ~= p and other.__alive and same_team(sc, p, other) and other.__trail then
				for _, tidx in ipairs(other.__trail) do
					if tidx == idx then
						set_cell(sc, idx, nil, other.__objectID)
						return
					end
				end
			end
		end
	end
	set_cell(sc, idx, nil, 0)
end

local function kill_player(sc, victim, killer, collide, reason, contact)
	if not victim.__alive or sc.__match_finished then return false end
	if killer and killer ~= victim and same_team(sc, victim, killer) then return false end
	reason = reason or "unknown"
	if SceneSkills and SceneSkills.BeforeDeath(sc, victim, killer, collide, reason) == false then return false end
	if SceneScore then SceneScore.BeforeKill(sc, victim) end
	local killer_hidden = false
	if killer and killer ~= victim then
		for _, magic in ipairs(killer.__skill_effects or {}) do
			if magic.id == 12 then killer_hidden = true; break end
		end
	end
	victim.__last_death = {reason=reason,killer=killer and killer.__nick or "",
		killerID=(killer and killer ~= victim) and killer.__objectID or 0,
		killerHidden=killer_hidden,time=sc.__time,
		x=victim.__x,y=victim.__y,trail=#victim.__trail,area=victim.__manor.count}
	if contact then
		victim.__last_death.contactCell = contact.cell
		victim.__last_death.previousOwner = contact.previousOwner
		victim.__last_death.source = contact.source
		victim.__last_death.peerLineCell = contact.peerLineCell
		victim.__last_death.peerDirection = contact.peerDirection
	end
	if victim == sc.m_pDirectorObj then
		if killer then
			victim.__last_death.killerX,victim.__last_death.killerY=killer.__x,killer.__y
			victim.__last_death.headDistance=math.sqrt((killer.__x-victim.__x)^2+(killer.__y-victim.__y)^2)
			local nearest=math.huge
			for _,idx in ipairs(victim.__trail) do
				nearest=math.min(nearest,(killer.__x-(idx%sc.__W+.5)*NODE)^2+(killer.__y-(idx//sc.__W+.5)*NODE)^2)
			end
			if nearest<math.huge then victim.__last_death.trailContactDistance=math.sqrt(nearest) end
		end
		if SceneSkills and Host and (type(Host.write_text)=="function" or type(Host.write_text)=="userdata") then
			Host:write_text(sc.__death_report_path or 'user://last_death.json',SceneSkills.EncodeJSON(victim.__last_death))
		end
		print("[MATCH DEATH] reason="..victim.__last_death.reason.." killer="..victim.__last_death.killer.." time="..tostring(sc.__time).." trail="..#victim.__trail.." area="..victim.__manor.count)
	end
	victim.__alive = false
	Connections.Clear(sc, victim)
	if SceneSim.a_on_die then SceneSim.a_on_die(sc, victim) end
	victim.__deaths = victim.__deaths + 1
	victim.__killedBy = killer and killer.__nick or ""
	victim.__killedByID = (killer and killer ~= victim) and killer.__objectID or 0
	-- remove trail and territory
	for _, idx in ipairs(victim.__trail) do
		restore_teammate_trail(sc, victim, idx)
	end
	victim.__trail = {}
	victim.__trailUnder = {}
	victim.__trailRevision = (victim.__trailRevision or 0) + 1
	victim.__segStart = 1
	if not sc.__team_mode then
		local mid = victim.__manor.manorID
		local m = victim.__manor
		local x0 = m.__minX and math.max(0, m.__minX) or 0
		local x1 = m.__maxX and math.min(sc.__W - 1, m.__maxX) or (sc.__W - 1)
		local y0 = m.__minY and math.max(0, m.__minY) or 0
		local y1 = m.__maxY and math.min(sc.__H - 1, m.__maxY) or (sc.__H - 1)
		local W = sc.__W
		local sc_owner = sc.__owner
		if m.__minX ~= nil then
			for y = y0, y1 do
				local row = y * W
				for x = x0, x1 do
					local idx = row + x
					if sc_owner[idx] == mid then set_cell(sc, idx, 0, nil) end
				end
			end
		else
			for idx = 0, W * sc.__H - 1 do
				if sc_owner[idx] == mid then set_cell(sc, idx, 0, nil) end
			end
		end
		m.__minX, m.__maxX, m.__minY, m.__maxY = nil, nil, nil, nil
		victim.__manor.count = 0
	end
	if SceneItemsC then SceneItemsC.OnPlayerDeath(sc, victim, killer, collide) end
	sync_player(victim)
	local firstKill = false
	if killer and killer ~= victim then
		killer.__kills = killer.__kills + 1
		killer.__stats.killCount = killer.__stats.killCount + 1
		if SceneScore and SceneScore.Enabled(sc) then
			SceneScore.OnKill(sc, killer, victim)
		else
			killer.__stats.killScore = killer.__stats.killScore + 300
		end
		if not sc.__firstKillDone then sc.__firstKillDone = true; firstKill = true end
		if sc.OnPlayerKill then
			sc:OnPlayerKill(killer.__objectID, victim.__objectID, killer.__stats.killCount, victim.__deaths, firstKill)
		end
		if not (SceneScore and SceneScore.Enabled(sc)) then
			killer:NotifySimple32PropertyChanged(eSPT32_KillCount, killer.__stats.killCount, killer.__stats.killCount - 1)
		end
	end
	if victim == sc.m_pDirectorObj then
		scene_sound("sound/selfdeath.mp3", 1)
	elseif killer == sc.m_pDirectorObj then
		scene_sound("music/otherdeath_01.mp3", 0.8)
	end
	victim:OnDie(killer, collide)
	if SceneScore and SceneScore.Enabled(sc) then
		SceneScore.AfterKill(sc, victim)
	else
		victim:NotifySimple32PropertyChanged(eSPT32_DeathCount, victim.__deaths, victim.__deaths - 1)
	end
	sc:RemoveObject(victim)
	if SceneSkills then SceneSkills.OnKilled(sc, victim, killer) end
	if SceneMatch then SceneMatch.OnPlayerDeath(sc, victim, killer) end
	return true
end

-- APK CManor::AddManorUnit 0x33e580..0x33e5f0: after removing a
-- foreign manor cell, inspect that manor's registered players and kill a
-- valid player whose logical head is exactly at the cell being claimed.
-- The earlier native peer-connection branch is evaluated before removing the
-- old manor cell. Only recorded cross-layer links qualify, not nearby lines.
local function claim_cell(sc, p, idx, grade, source)
	local mid, previous = p.__manor.manorID, sc.__owner[idx] or 0
	if previous == mid then return false end
	Connections.BeforeClaim(sc, p, idx, source)
	-- A peer death can clear the old manor, including this very cell.
	previous = sc.__owner[idx] or 0
	if previous ~= 0 then
		local victim = sc.__byManor and sc.__byManor[previous]
		if not victim then
			for _, other in ipairs(sc.__order or {}) do
				if other.__manor.manorID == previous then victim = other; break end
			end
		end
		if victim then
			if same_team(sc, p, victim) then return false end
			victim.__manor.count = math.max(0, victim.__manor.count - 1)
			if sc.__team_mode then
				for _, other in ipairs(sc.__order or {}) do
					if other ~= p and other.__alive and other.__manor and other.__manor.manorID == previous
						and other.__x and other.__y
						and cell(sc, math.floor(other.__x / NODE), math.floor(other.__y / NODE)) == idx then
						kill_player(sc, other, p, false, "capture", {cell=idx,previousOwner=previous,source=source})
					end
				end
			elseif victim ~= p and victim.__alive and victim.__x and victim.__y
				and cell(sc, math.floor(victim.__x / NODE), math.floor(victim.__y / NODE)) == idx then
				kill_player(sc, victim, p, false, "capture", {cell=idx,previousOwner=previous,source=source})
			end
		end
	end
	-- Re-read the trail AFTER death: victim cleanup may have removed it.
	local foreign = (sc.__trail[idx] or 0) ~= 0 and sc.__trail[idx] ~= p.__objectID
	if not foreign then set_val(sc, idx, grade) end
	set_cell(sc, idx, mid, foreign and sc.__trail[idx] or 0)
	return true
end

local function close_loop(sc, p)
	local W, H = sc.__W, sc.__H
	local mid = p.__manor.manorID
	local score_before = (SceneScore and SceneScore.Enabled(sc)) and SceneScore.GetManorScore(sc, mid) or 0
	if SceneScore then SceneScore.BeginCapture(sc, p) end
	-- Native EnterHome removes the closing line and its cross-layer links
	-- before transferring the enclosed manor cells. Keep geometry for filling.
	Connections.Clear(sc, p)
	-- Everything that the own territory + this trail cut off from the map border becomes ours (also pockets that were
	-- already enclosed by older territory). Flood "outside" within the 1-cell-padded bounding box of manor + trail
	-- (mathematically identical to full-board flood since every cell outside the box is unblocked and reaches the border).
	local owner_arr = sc.__owner
	local trail_arr = sc.__trail
	local pid = p.__objectID
	local m = p.__manor
	local minX, maxX, minY, maxY = m.__minX, m.__maxX, m.__minY, m.__maxY
	if minX == nil or maxX == nil or minY == nil or maxY == nil then
		minX, maxX, minY, maxY = 0, W - 1, 0, H - 1
	else
		for _, idx in ipairs(p.__trail) do
			local tx, ty = idx % W, idx // W
			if tx < minX then minX = tx end
			if tx > maxX then maxX = tx end
			if ty < minY then minY = ty end
			if ty > maxY then maxY = ty end
		end
	end
	local bx0 = minX > 0 and (minX - 1) or 0
	local bx1 = maxX < W - 1 and (maxX + 1) or (W - 1)
	local by0 = minY > 0 and (minY - 1) or 0
	local by1 = maxY < H - 1 and (maxY + 1) or (H - 1)
	local outside = {}
	local my_trail = {}
	for _, tidx in ipairs(p.__trail) do my_trail[tidx] = true end
	local stack = {}
	local top = 0
	for x = bx0, bx1 do
		local i0 = by0 * W + x
		if not outside[i0] and not my_trail[i0] and owner_arr[i0] ~= mid then
			outside[i0] = true; top = top + 1; stack[top] = i0
		end
		local i1 = by1 * W + x
		if not outside[i1] and not my_trail[i1] and owner_arr[i1] ~= mid then
			outside[i1] = true; top = top + 1; stack[top] = i1
		end
	end
	for y = by0, by1 do
		local i0 = y * W + bx0
		if not outside[i0] and not my_trail[i0] and owner_arr[i0] ~= mid then
			outside[i0] = true; top = top + 1; stack[top] = i0
		end
		local i1 = y * W + bx1
		if not outside[i1] and not my_trail[i1] and owner_arr[i1] ~= mid then
			outside[i1] = true; top = top + 1; stack[top] = i1
		end
	end
	while top > 0 do
		local idx = stack[top]; stack[top] = nil; top = top - 1
		local x, y = idx % W, idx // W
		if x > bx0 then
			local ni = idx - 1
			if not outside[ni] and not my_trail[ni] and owner_arr[ni] ~= mid then
				outside[ni] = true; top = top + 1; stack[top] = ni
			end
		end
		if x < bx1 then
			local ni = idx + 1
			if not outside[ni] and not my_trail[ni] and owner_arr[ni] ~= mid then
				outside[ni] = true; top = top + 1; stack[top] = ni
			end
		end
		if y > by0 then
			local ni = idx - W
			if not outside[ni] and not my_trail[ni] and owner_arr[ni] ~= mid then
				outside[ni] = true; top = top + 1; stack[top] = ni
			end
		end
		if y < by1 then
			local ni = idx + W
			if not outside[ni] and not my_trail[ni] and owner_arr[ni] ~= mid then
				outside[ni] = true; top = top + 1; stack[top] = ni
			end
		end
	end
	-- Merely enclosing a route middle does not create a peer connection. The
	-- actual departure links and occupied home cells are checked by claim_cell.
	-- CManorLine::GetValuation (0x33dd4c): the enclosed area takes the most frequent judged grade 0..3 of the closing
	-- line, cells still at InitLineRhythmID not counted; ties favour the better (lower) grade
	local initLine = const("InitLineRhythmID", 3)
	local counts = { [0] = 0, 0, 0, 0 }
	for _, idx in ipairs(p.__trail) do
		local g = sc.__val and sc.__val[idx]
		if g and g ~= initLine and counts[g] then counts[g] = counts[g] + 1 end
	end
	local lineVal, best = initLine, 0
	for g = 0, 3 do if counts[g] > best then best = counts[g]; lineVal = g end end
	local gained = 0
	for y = by0, by1 do
		for x = bx0, bx1 do
			local idx = y * W + x
			if not outside[idx] and sc.__owner[idx] ~= mid then
				if claim_cell(sc, p, idx, lineVal, "loop") then gained = gained + 1 end
			end
		end
	end
	for _, idx in ipairs(p.__trail) do
		if sc.__owner[idx] ~= mid then
			if claim_cell(sc, p, idx, lineVal, "loop") then gained = gained + 1 end
		else
			restore_teammate_trail(sc, p, idx)
		end
	end
	p.__trail = {}
	p.__trailUnder = {}
	p.__trailRevision = (p.__trailRevision or 0) + 1
	p.__segStart = 1
	if gained > 0 and p == sc.m_pDirectorObj then scene_sound("sound/lingdi.mp3", 1) end
	p.__manor.count = p.__manor.count + gained
	if p.__manor.count > (p.__maxCount or 0) then p.__maxCount = p.__manor.count end
	if SceneScore and SceneScore.Enabled(sc) then
		SceneScore.EndCapture(sc, p, gained)
	else
		p.__stats.areaScore = p.__stats.areaScore + gained
	end
	if gained > 0 and sc.__timed_match and SceneMatch and type(SceneMatch.AddCaptureScore) == "function" then
		local score_after = (SceneScore and SceneScore.Enabled(sc)) and SceneScore.GetManorScore(sc, mid) or 0
		local gained_pts = math.max(gained * 10, score_after - score_before)
		SceneMatch.AddCaptureScore(p, gained_pts)
	end
	-- players that lost everything die
	for _, o in ipairs(sc.__order) do
		if o ~= p and o.__alive and not same_team(sc, o, p) and o.__manor.count <= 0 then kill_player(sc, o, p, false,"territory") end
	end
end

local function rollback_trail(sc, p, crossing)
	local trail = p.__trail or {}
	local keep
	for index = #trail, 1, -1 do
		if trail[index] == crossing then keep = index; break end
	end
	if not keep then return false end
	local under = p.__trailUnder or {}
	for index = #trail, keep + 1, -1 do
		local idx = trail[index]
		if sc.__trail[idx] == p.__objectID then
			restore_teammate_trail(sc, p, idx)
			if sc.__trail[idx] == 0 then
				set_val(sc, idx, under[idx] or 0)
				Host.scene_view:clear_trail_cell(idx)
			end
		end
		under[idx] = nil
		trail[index] = nil
	end
	p.__trailUnder = under
	p.__segStart = math.min(p.__segStart or 1, keep + 1)
	p.__trailRevision = (p.__trailRevision or 0) + 1
	-- Discard optional manual trace-back caches after the route topology changes.
	p.__a_path, p.__a_cells, p.__a_visits, p.__a_home = nil, nil, nil, nil
	p.__a_under = {}
	return true
end

local function enter_node(sc, p, x, y, previous_idx)
	local idx = cell(sc, x, y)
	if not idx then return end
	local t = sc.__trail[idx]
	if t ~= 0 then
		local owner = sc.__players[t]
		-- Applies identically to the director and every AI: retain the route to
		-- the crossing, erase only the suffix, and award no enclosed territory.
		if owner == p then
			rollback_trail(sc, p, idx)
			return
		end
		if owner and owner.__alive and not same_team(sc, owner, p) then kill_player(sc, owner, p, true, "trail") end
	end
	local owner_mid = sc.__owner[idx] or 0
	local owner_p = owner_mid ~= 0 and sc.__byManor and sc.__byManor[owner_mid] or nil
	if owner_mid == p.__manor.manorID or (owner_p and same_team(sc, p, owner_p)) then
		if #p.__trail > 0 then close_loop(sc, p) end
	else
		if sc.__trail[idx] ~= p.__objectID then
			p.__trailUnder = p.__trailUnder or {}
			p.__trailUnder[idx] = sc.__val and sc.__val[idx] or 0
			p.__trail[#p.__trail + 1] = idx
			local live_grade = p.__lastGrade ~= nil and p.__lastGrade or const("InitLineRhythmID", 3)
			set_cell(sc, idx, nil, p.__objectID)
			set_val(sc, idx, live_grade)
			if #p.__trail == 1 then Connections.Connect(sc, p, previous_idx, idx) end
		end
	end
end

-- called by the rhythm window (natives/rhythm_wnd.lua) for every judgement of this player's clicks / missed beats
function CPlayerClient:RhythmSpeed(grade)
	self.__speedup = (grade ~= 3)
	local sc = self.__scene
	-- the judgement belongs to the line unit laid since the previous click (CManorNode::GetLast -> CManorUnit::SetValuation)
	local trail = self.__trail or {}
	local from = math.min(self.__segStart or 1, #trail + 1)
	if sc then
		for k = from, #trail do
			local idx = trail[k]
			if sc.__trail[idx] == self.__objectID then set_val(sc, idx, grade) end
		end
	end
	self.__segStart = #trail + 1
	self.__lastGrade = grade
end

function CPlayerClient:SetDirection(dir)
	if DIRS[dir] and dir ~= OPPOSITE[self.__dir] then self.__dir = dir end
end

local function step_player(sc, p, dtMs)
	if not p.__alive then return end
	-- CPlayerClient::RhythmSpeed -> SpeedUp: on-beat clicks run at HighSpeed, a fault/missed beat drops back to MoveSpeed
	local speed = SceneSim.a_move_speed and SceneSim.a_move_speed(p)
		or (p.__speedup and const("HighSpeed", 180) or const("MoveSpeed", 80))
	local dist = speed * dtMs / 1000.0
	local dx, dy = DIRS[p.__dir][1], DIRS[p.__dir][2]
	while dist > 0 and p.__alive do
		local s = math.min(dist, 4.0)
		dist = dist - s
		local ox, oy = math.floor(p.__x / NODE), math.floor(p.__y / NODE)
		local tx, ty = p.__x + dx * s, p.__y + dy * s
		local nx, ny = math.floor(tx / NODE), math.floor(ty / NODE)
		-- the map border is a wall: the painter stops in front of it (no death) until it turns
		if (nx ~= ox or ny ~= oy) and not cell(sc, nx, ny) then break end
		p.__x, p.__y = tx, ty
		if nx ~= ox or ny ~= oy then SceneSim.enter_node(sc, p, nx, ny, cell(sc, ox, oy)) end
		if SceneSim.a_after_position then
			SceneSim.a_after_position(sc, p, tx - dx * s, ty - dy * s, tx, ty)
		end
		if p.__alive and SceneItemsC then
			SceneItemsC.OnPlayerMoved(sc, p, tx - dx * s, ty - dy * s, tx, ty)
		end
	end
	if p.__alive then sync_player(p) end
end

local AI_RHYTHM_BY_TIER = {
	[1] = { fault = 0.40, ordinary = 0.35, excellent = 0.18 },
	[2] = { fault = 0.26, ordinary = 0.34, excellent = 0.26 },
	[3] = { fault = 0.14, ordinary = 0.26, excellent = 0.34 },
	[4] = { fault = 0.07, ordinary = 0.15, excellent = 0.38 },
	[5] = { fault = 0.02, ordinary = 0.08, excellent = 0.26 },
	[6] = { fault = 0.00, ordinary = 0.03, excellent = 0.15 },
	[7] = { fault = 0.00, ordinary = 0.01, excellent = 0.09 },
	[8] = { fault = 0.00, ordinary = 0.00, excellent = 0.04 },
}

local function sample_ai_rhythm_grade(tier, cfg)
	if tier then
		local t = AI_RHYTHM_BY_TIER[math.max(1, math.min(8, math.floor(tier)))]
		if t then
			local r = math.random()
			if r < t.fault then return 3 end
			r = r - t.fault
			if r < t.ordinary then return 2 end
			r = r - t.ordinary
			if r < t.excellent then return 1 end
			return 0
		end
	end
	local mean, sigma = (cfg and cfg.rhythmMean) or 1, (cfg and cfg.rhythmSigma) or 1
	local g
	for _ = 1, 32 do
		local u1, u2 = math.max(1e-9, math.random()), math.random()
		local z = math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
		g = math.floor(mean + z * sigma + 0.5)
		if g >= 0 and g <= 3 then break end
	end
	if g < 0 or g > 3 then g = math.max(0, math.min(3, g)) end
	return g
end

function CGameScene:Update(dtMs)
	if not self.__started or self.__match_finished then return end
	if self.__timed_match and SceneMatch then dtMs = math.min(dtMs, SceneMatch.GetTimeRemain(self)) end
	self.__time = self.__time + dtMs
	if SceneSkills then SceneSkills.Tick(self, dtMs) end
	if self.__byManor == nil then self.__byManor = {} end
	for _, p in ipairs(self.__order) do self.__byManor[p.__manor.manorID] = p end
	-- AI "clicks" on every beat of the song: a random judgement (mostly on-beat) drives its speed and cell heights
	local view = Host.scene_view
	local now = view:music_ms()
	local n = view:beat_count()
	self.__beatIdx = self.__beatIdx or 0
	if n > 0 then
		local fired = false
		while self.__beatIdx < n and view:beat_at(self.__beatIdx) <= now do self.__beatIdx = self.__beatIdx + 1; fired = true end
		if self.__beatIdx >= n and now < view:beat_at(0) then self.__beatIdx = 0 end   -- looped song
		if fired then
			for _, p in ipairs(self.__order) do
				if p.__ai and p.__alive and not self.__planner_pause_ai then
					p:RhythmSpeed(sample_ai_rhythm_grade(self.__match_rank_tier, p.__aiCfg))
				end
			end
		end
	end
	for _, p in ipairs(self.__order) do
		if not (p.__ai and self.__planner_pause_ai) then
			if p.__ai then p.__ai(p, dtMs) end
			SceneSim.step_player(self, p, dtMs)
		end
	end
	-- The shield's original description permits head contact kills. Plain
	-- unshielded bodies do not acquire a new collision rule here.
	for i = 1, #self.__order do
		local a = self.__order[i]
		if a.__alive then
			for j = i + 1, #self.__order do
				local b = self.__order[j]
				if a.__alive and b.__alive and not same_team(self, a, b) and (a.__x - b.__x)^2 + (a.__y - b.__y)^2 < NODE^2 then
					local aa, ba = a:GetSimple32Property(9), b:GetSimple32Property(9)
					if aa > ba and aa > 0 then kill_player(self, b, a, true, "body")
					elseif ba > aa and ba > 0 then kill_player(self, a, b, true, "body") end
				end
			end
		end
	end
	-- camera height follows the director's share of the board (constant.txt Min/MaxAreaRatio -> Min/MaxCameraY)
	local d = self.m_pDirectorObj
	if d and d.__manor and self.__W then
		Host.scene_view:set_area_ratio(d.__manor.count / (self.__W * self.__H))
	end
	if SceneMatch then SceneMatch.Tick(self, dtMs) end
end

-- score list for the HUD: 6 bytes per player (objectID u16, score u32)
function CGameScene:UpdateRank()
	local gm = g_App and g_App:GetGameMain()
	if not gm or not self.m_pDirectorObj then return end
	if self.__timed_match and SceneMatch and type(SceneMatch.SyncPlayerScore) == "function" then
		for _, p in ipairs(self.__order or {}) do
			SceneMatch.SyncPlayerScore(p)
		end
		local entries = {}
		if self.__team_mode then
			for tid = 1, 3 do
				local rep, fallback_rep
				for _, p in ipairs(self.__order or {}) do
					if (p.__teamID or 1) == tid then
						if not fallback_rep then fallback_rep = p end
						if tid == 1 and p == self.m_pDirectorObj then rep = p; break end
						if tid ~= 1 and p.__alive and not rep then rep = p end
					end
				end
				rep = rep or fallback_rep
				if rep then
					entries[#entries + 1] = {
						id = rep.__objectID,
						score = math.max(0, math.floor(SceneMatch.GetTeamArea(self, tid) or 0)),
					}
				end
			end
		else
			for _, p in ipairs(self.__order or {}) do
				local area = (p.__alive and p.__manor and math.max(0, math.floor(p.__manor.count or 0))) or 0
				entries[#entries + 1] = {
					id = p.__objectID,
					score = area,
				}
			end
		end
		if #entries == 0 then return end
		local buf = CBufferStream:new()
		for _, row in ipairs(entries) do
			buf:WriteUint16(row.id)
			buf:WriteUint32(row.score)
		end
		buf:SetPosition(0)
		gm:UpdateRank(self.m_pDirectorObj.__objectID, buf, #entries, true)
		return
	end
	local list = {}
	for _, p in ipairs(self.__order) do if p.__alive then list[#list + 1] = p end end
	local buf = CBufferStream:new()
	for _, p in ipairs(list) do
		buf:WriteUint16(p.__objectID)
		buf:WriteUint32(p.__manor.count)
	end
	buf:SetPosition(0)
	gm:UpdateRank(self.m_pDirectorObj.__objectID, buf, #list, true)
end

-- ---------------------------------------------------------------- AI
local AI_TABLE
local function load_ai()
	if AI_TABLE then return end
	AI_TABLE = {}
	local text = Host:read_text("config/ai.txt")
	local first = true
	for line in text:gmatch("[^\r\n]+") do
		if first then first = false else
			local c = {}
			for cellv in (line .. "\t"):gmatch("([^\t]*)\t") do c[#c + 1] = cellv end
			local function num(i) return tonumber((c[i] or ""):match("^[^;]+")) or 0 end
			local rg1, rg2 = (c[11] or ""):match("^%s*([%d%.%-]+)%s*;%s*([%d%.%-]+)")
			AI_TABLE[tonumber(c[1])] = { think = num(3), changeDir = num(4), enclose = num(5), expand = num(6), attack = num(7),
				rhythmMean = tonumber(rg1) or 1, rhythmSigma = tonumber(rg2) or 1 }
		end
	end
end

if SceneSim then
	SceneSim.get_ai_cfg = function(nAIID)
		load_ai()
		return AI_TABLE[nAIID] or AI_TABLE[1]
	end
end

local function ai_think(p, dtMs)
	local sc = p.__scene
	local cfg = p.__aiCfg
	p.__aiTimer = (p.__aiTimer or 0) + dtMs
	if p.__aiTimer < math.max(100, cfg.changeDir * 0.5) then return end
	p.__aiTimer = 0
	local cx, cy = math.floor(p.__x / NODE), math.floor(p.__y / NODE)
	local dx, dy = DIRS[p.__dir][1], DIRS[p.__dir][2]
	local function free(x, y)
		local idx = cell(sc, x, y)
		return idx ~= nil and sc.__trail[idx] ~= p.__objectID
	end
	local home = p.__manor.count > 0
	local inside = sc.__owner[cell(sc, cx, cy) or 0] == p.__manor.manorID
	p.__leg = p.__leg or 0
	if inside and #p.__trail == 0 then
		-- start an excursion: pick a direction away from walls
		local choices = {}
		for d, v in pairs(DIRS) do
			if d ~= OPPOSITE[p.__dir] or true then
				local ok = true
				for k = 1, 4 do if not free(cx + v[1] * k, cy + v[2] * k) then ok = false break end end
				if ok then choices[#choices + 1] = d end
			end
		end
		if #choices > 0 then p.__dir = choices[math.random(1, #choices)] end
		local span = math.max(3, (cfg.expand // NODE) * (0.6 + math.random() * 0.9))
		p.__plan = { out = math.floor(span), side = math.floor(span * (0.6 + math.random() * 0.8)), stage = 0, count = 0, dir0 = p.__dir }
		p.__aiTimer = 0
		return
	end
	local plan = p.__plan
	if plan and not inside then
		plan.count = plan.count + 1
		local function turn(left)
			local d = p.__dir
			local map = left and { [1] = 8, [8] = 2, [2] = 4, [4] = 1 } or { [1] = 4, [4] = 2, [2] = 8, [8] = 1 }
			p.__dir = map[d]
		end
		local limit = plan.stage == 0 and plan.out or plan.stage == 1 and plan.side or plan.out + 2
		if plan.count >= limit and plan.stage < 3 then
			plan.stage = plan.stage + 1; plan.count = 0
			turn(plan.left == nil and (math.random() < 0.5) or plan.left)
			if plan.left == nil then plan.left = (math.random() < 0.5) end
		end
		-- avoid walls / own trail directly ahead
		local nx, ny = cx + DIRS[p.__dir][1] * 2, cy + DIRS[p.__dir][2] * 2
		if not free(nx, ny) then
			p.__dir = ({ 1, 2, 4, 8 })[math.random(1, 4)]
			if p.__dir == OPPOSITE[dir] then p.__dir = OPPOSITE[p.__dir] end
		end
		if plan.stage >= 3 then
			-- head back toward the manor centre
			local mx, my
			for _, idx in ipairs(p.__trail) do end
			p.__dir = math.abs(p.__homeX - cx) > math.abs(p.__homeY - cy) and ((p.__homeX > cx) and 2 or 1) or ((p.__homeY > cy) and 4 or 8)
		end
	elseif not inside and not plan then
		p.__dir = ({ 1, 2, 4, 8 })[math.random(1, 4)]
	end
end

function CGameScene:SpawnAI(nAIID, teamID, teamSlot)
	if free_player_colour(self) == nil then return nil end
	load_ai()
	local cfg = AI_TABLE[nAIID] or AI_TABLE[1]
	local W, H = self.__W, self.__H
	local function pick_ai_equip(oid)
		local eid = 0
		if CAIEquipConfig and CAIEquipConfig.Inst then
			local ok, inst = pcall(CAIEquipConfig.Inst, CAIEquipConfig)
			if ok and inst and type(inst.GetAIEquipID) == "function" then
				local ok2, v = pcall(inst.GetAIEquipID, inst, 0, 0, oid, false)
				if ok2 and tonumber(v) and tonumber(v) > 0 then eid = tonumber(v) end
			end
		end
		if eid == 0 then
			eid = FALLBACK_AI_SKINS[((oid - 1) % #FALLBACK_AI_SKINS) + 1]
		end
		return eid
	end
	if self.__team_mode and teamID then
		local hx, hy = self:GetTeamHome(teamID)
		local sx, sy = self:GetTeamSpawnCell(teamID, teamSlot or 1)
		local id = self:AllocObjectID(true)
		local prof = (SceneMatch and type(SceneMatch.GetTeamSlotProfile) == "function")
			and SceneMatch.GetTeamSlotProfile(teamID, teamSlot) or nil
		local equip_id = (prof and tonumber(prof.equipID) and tonumber(prof.equipID) > 0) and tonumber(prof.equipID) or pick_ai_equip(id)
		local names = { "小粉刷", "油漆匠", "涂鸦王", "刷刷刷", "彩虹侠", "大漆桶", "墙绘师", "喷漆手", "调色盘", "滚筒哥" }
		local ai_nick = (prof and prof.nick and prof.nick ~= "") and prof.nick or (names[(id % #names) + 1] .. id)
		local ai_skill = (prof and tonumber(prof.skillID)) or 0
		local ctx = self:CreatePlayerContex(0, 0, 0, equip_id, 0, ai_skill, {}, 0, 1, {}, {}, ai_nick, 0, 1)
		local p = self:AddPlayer(id, ctx, CPos16:new(sx * NODE + 8, sy * NODE + 8), 80, teamID, teamSlot)
		if not p then return nil end
		if SceneAI then
			p.__aiCfg = cfg; p.__homeX, p.__homeY = hx, hy
			SceneAI.SetPlayerConfig(p, nAIID)
			p.__ai = SceneAI.Think
		else
			p.__ai = ai_think; p.__aiCfg = cfg; p.__homeX, p.__homeY = hx, hy
		end
		p:StartUp(equip_id)
		local tier = tonumber(self.__match_rank_tier) or 0
		if tier >= 4 then
			p.__speedup = true
			p.__lastGrade = tier >= 7 and 0 or 1
		end
		return p
	end
	for _ = 1, 30 do
		local x, y = math.random(6, W - 7), math.random(6, H - 7)
		local ok = true
		for yy = y - 4, y + 4 do for xx = x - 4, x + 4 do
			if self.__owner[yy * W + xx] ~= 0 or self.__trail[yy * W + xx] ~= 0 then ok = false end
		end end
		if ok then
			local id = self:AllocObjectID(true)
			local equip_id = pick_ai_equip(id)
			local names = { "小粉刷", "油漆匠", "涂鸦王", "刷刷刷", "彩虹侠", "大漆桶", "墙绘师", "喷漆手", "调色盘", "滚筒哥" }
			local ctx = self:CreatePlayerContex(0, 0, 0, equip_id, 0, 0, {}, 0, 1, {}, {}, names[(id % #names) + 1] .. id, 0, 1)
			local p = self:AddPlayer(id, ctx, CPos16:new(x * NODE + 8, y * NODE + 8), 80)
			if SceneAI then
				p.__aiCfg = cfg; p.__homeX, p.__homeY = x, y
				SceneAI.SetPlayerConfig(p, nAIID)
				p.__ai = SceneAI.Think
			else
				p.__ai = ai_think; p.__aiCfg = cfg; p.__homeX, p.__homeY = x, y
			end
			p:StartUp(equip_id)
			local tier = tonumber(self.__match_rank_tier) or 0
			if tier >= 4 then
				p.__speedup = true
				p.__lastGrade = tier >= 7 and 0 or 1
			end
			return p
		end
	end
end

function CGameScene:CreateConfigAI()
	local xml = Host:read_text("config/scene_list.xml")
	self.__aiPlan = {}
	for attrs, body in xml:gmatch("<scene%s+([^>]*)>(.-)</scene>") do
		if tonumber(attrs:match("nRoomType='(%-?%d+)'")) == 0 then
			local cfg = body:match("<aiconfig>(.-)</aiconfig>") or ""
			for t, blk in cfg:gmatch("<time%s+nGameTime='(%d+)'>(.-)</time>") do
				local entry = { time = tonumber(t), ais = {} }
				for id, cnt in blk:gmatch("<AI%s+nID='(%d+)'%s+nCount='(%d+)'") do
					entry.ais[#entry.ais + 1] = { id = tonumber(id), count = tonumber(cnt) }
				end
				self.__aiPlan[#self.__aiPlan + 1] = entry
			end
			self.__maxCount = tonumber(body:match("nMaxCount='(%d+)'")) or 10
			self.__addAiInterval = tonumber(body:match("nAddAiInterval='(%d+)'")) or 2000
			break
		end
	end
	self.__aiTimer = self.__addAiInterval or 2000
end

-- called by CWanfaEndless every 100 ms: keep the number of AI up with the plan for the elapsed game time
function CGameScene:OnAddAiTick(interval)
	if not self.__aiPlan then return end
	self.__aiTimer = (self.__aiTimer or 0) + interval
	if self.__aiTimer < (self.__addAiInterval or 2000) then return end
	self.__aiTimer = 0
	local alive = 0
	for _, p in ipairs(self.__order) do if p.__alive then alive = alive + 1 end end
	if alive >= (self.__maxCount or 10) then return end
	local want = 0
	local plan
	for _, e in ipairs(self.__aiPlan) do if e.time <= self.__time then plan = e end end
	if not plan then return end
	local ai_alive = 0
	for _, p in ipairs(self.__order) do if p.__alive and p.__ai then ai_alive = ai_alive + 1 end end
	local total = 0
	local firstID = 1
	for i, a in ipairs(plan.ais) do total = total + a.count; if i == 1 then firstID = a.id end end
	if ai_alive < total then
		local pick = plan.ais[math.random(1, #plan.ais)]
		self:SpawnAI(pick.id or firstID)
	end
end

-- ---------------------------------------------------------------- app: scene switching, director, input
function CGameAppClient:SwitchGame(nSceneID, nRoomType, nMusicID)
	local scene = CGameSceneClientLua:new()
	scene.__sceneID = nSceneID
	scene.__musicID = nMusicID
	self.__scene = scene
	self:OnSceneAlloc(scene)
	scene:Create(nil, nRoomType, false)       -- original wrapper creates the wanfa, then the native part
	self:GetGameStart():ShowWnd(false)
	local gm = self:GetGameMain()
	gm:ShowWnd(true)
	scene:OnSceneCreated()                    -- Lua override -> wrapper dispatches "OnSceneCreated" to the wanfa
	scene:Start()                             -- wrapper dispatches "OnSceneStart"
	gm:Start()
	Host:start_music(nMusicID)
	return scene
end

function CGameAppClient:SwitchStart()
	local scene = self.__scene
	if scene then
		scene:OnSceneDestroy()
		Host.scene_view:end_scene()
		if self.OnSceneFree then self:OnSceneFree(scene) end
		self.__scene = nil
		self.m_Scene = nil
	end
	local gm = self:GetGameMain()
	if gm then gm:ShowWnd(false) end
	self:GetGameStart():ShowWnd(true)
	if self.PlayBGMusic then pcall(self.PlayBGMusic, self) end
end

function CGameAppClient:GetScene() return self.__scene end
function CGameAppClient:GetManorColor(id)
	local c = Host.scene_view:palette_argb(id or 0)
	return c
end

-- hooks that need the ORIGINAL scripts to be loaded (called from lua/start_game.lua after GameClientRequire)
function SceneInstallHooks()
	-- the original CGameClient:SetDirector stores the director on the Lua side; we also tell the scene (for HUD/camera)
	local orig_set_director = CGameClient.SetDirector
	function CGameClient:SetDirector(pObject)
		if orig_set_director then orig_set_director(self, pObject) end
		if pObject and pObject.__scene then
			pObject.__scene.m_pDirectorObj = pObject
			Host.scene_view:set_follow(pObject.__objectID)
			sync_player(pObject)
		end
	end
end

-- ---------------------------------------------------------------- game main (HUD) natives: input + rhythm
local function director() return g_App and g_App:GetDirector() end

local GRADE = { PERFECT = 1, EXCELLENT = 2, ORDINARY = 3, FAULT = 4 }
function CGameMain:ClickDir(dir)
	if not g_App or not g_App.__scene or g_App.__scene.__match_finished then return false end
	local p = director()
	if not p or not p.__alive then return end
	-- judgement, combo and feedback belong to the original rhythm window (natives/rhythm_wnd.lua)
	local rhythm = self:GetRhythmWnd()
	if rhythm.EnableRhythm then rhythm:EnableRhythm(true) end
	local grade, notified = rhythm:ClickRhythm()
	p:SetDirection(dir)
	return grade, notified
end
function CGameMain:GetCamera() return self.__camera end
function CGameMain:OnKeyDownEvent(Event) end

local Rhythm = class()
function Rhythm:Start(noticeBarID) end
function Rhythm:ShowWnd(b) end
function Rhythm:IsShow() return true end
local Camera = class()
function Camera:GetScale() return 1 end
function Camera:ScenePosToUIPos(x, y, vOut) return vOut end
function Camera:GetRadian() return 0 end
CGameMain.__native_construct = (function(prev)
	return function(self, ...)
		if prev then prev(self, ...) end
		self.__rhythmWnd = nil   -- natives/rhythm_wnd.lua creates the original CRhythmWnd on demand
		self.__camera = setmetatable({}, Camera)
	end
end)(CGameMain.__native_construct)
function CGameAppClient:GetCamera() return CGameMain.__cameraObj or setmetatable({}, Camera) end
function CGameMain:PlaySound(t) end
function CGameMain:DestoryAllSound() end

-- per-frame simulation driver
local _tick_scene = NativeTickUpdate
function NativeTickUpdate(dt)
	local sc = g_App and g_App.__scene
	if sc then
		local step = math.min(dt, 100)
		sc:Update(step)
	end
	if _tick_scene then _tick_scene(dt) end
end

-- keyboard direction keys (SceneView._unhandled_key_input) -> the same path as the on-screen direction buttons
function NativeKeyDir(dir)
	local gm = g_App and g_App:GetGameMain()
	if gm and g_App.__scene and not g_App.__scene.__match_finished then gm:ClickDir(dir) end
end

function CPlayerClient:GetWaypointListCount() return #(self.__trail or {}) end

-- positions / camera used by the HUD (track tips, kill info ...)
function CPlayerClient:GetPixelPos() return CVector2f:new(self.__x, self.__y) end
local SceneCamera = class()
function SceneCamera:GetScene() return g_App and g_App.__scene end
function SceneCamera:GetScale() return 1 end
function SceneCamera:GetRadian() return 0 end
local sceneCamera = setmetatable({}, SceneCamera)
function CGameAppClient:GetCamera() return sceneCamera end
function CGameMain:GetCamera() return sceneCamera end
-- world position (x, *, z) -> UI pixel position
function CGameAppClient:ScenePosToUIPos(v3, pCamera, vOut)
	local p = Host.scene_view:world_to_screen(v3:x(), v3:z())
	if vOut then vOut:x(p.x); vOut:y(p.y) end
	return vOut
end

-- native part of CGameMain:Start (the Lua override calls CGameMain.Start(self) first): hide the engine's debug FPS readout
function CGameMain:Start()
	local w = self:GetDlgChild("W_fps")
	if w then w:ShowWnd(false) end
end

-- largest territory the director reached this match (used by the daily-task scoring in CWanfaEndless:Balance)
function CGameMain:GetMaxNodeCount()
	local d = g_App and g_App:GetDirector()
	return d and math.max(d.__maxCount or 0, d.__manor and d.__manor.count or 0) or 0
end

-- exports + extension modules (GPT A: movement/trace-back, B: score/settlement, C: coins/exp crystals); Claude
SceneSim.const = const
SceneSim.cell = cell
SceneSim.set_cell = set_cell
SceneSim.set_val = set_val
SceneSim.sync_player = sync_player
SceneSim.enter_node = enter_node
SceneSim.kill_player = kill_player
SceneSim.claim_cell = claim_cell
SceneSim.connections = Connections
SceneSim.rollback_trail = rollback_trail
SceneSim.step_player = step_player
require("natives.scene_move")
require("natives.scene_score")
SceneItemsC = require("natives.scene_items")
