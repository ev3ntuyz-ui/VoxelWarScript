--[[
	REMOTIO PRODUCT  |  UI shell  |  Voxel War (PlaceId 78884249003161)
	Только интерфейс: контролы, флаги, конфиги, анимации. Боевой/визуальной логики здесь нет.

	API (коротко):
	  local Gui = getgenv().REMOTIO_UI            -- после запуска скрипта
	  Gui:Get("aim_fov")                          -- значение флага
	  Gui:Set("aim_fov", 200)                     -- выставить значение
	  Gui:GetColor("esp_box_color")               -- Color3, alpha(0..1)
	  Gui:IsActive("aim_key")                     -- состояние бинда (Hold/Toggle/Always)
	  Gui:OnChanged("aim_enabled", function(v) end, true)   -- true = вызвать сразу
	  Gui:OnAction("cfg_save", function() end)    -- нажатия кнопок по Id
	  Gui:OnUnload(function() end)
	  Gui:Notify(title, text, seconds, "info"|"good"|"bad")
	  Gui:SetOpen(true/false/nil), Gui:Unload(), Gui:DumpFlags()
	Типы значений: toggle=bool, slider=number, dropdown=string, multi=таблица {Option=true},
	  color={H,S,V,A,Color,Transparency}, keybind={Key="RightShift"|"MouseButton2"|"None", Mode="Hold"|"Toggle"|"Always"}
]]

------------------------------------------------------------ bundled modules
-- Объявлена ДО кода ClickGui: тела модулей не видят его локальные переменные.
local BUNDLED_MODULES = {
	[ "ESP" ] = function(...)
	--[[
		REMOTIO | ESP.lua | Voxel War (PlaceId 78884249003161) | Potassium (Drawing API)

		Встроен в bundle.lua, запускается ClickGui и получает Gui первым аргументом (...).

		Что здесь: цели (игроки + боты), фильтры esp_teams/esp_targets/..., режимы цвета, весь Drawing-рендер
		и общий Core (список целей, видимость), который использует Chams.lua.

		Источники данных:
		  [dump]  измерено по dump_voxelwar.txt: команды Reds/Blues, Team == nil, R15, части тела, Gear_*,
		          атрибуты персонажа (Protected, Scoped, Crouch, Riding), ReplicatedStorage.Bots.Roster.
		  [gui]   имена флагов и формат значений взяты из ClickGui.lua.
		  [guess] не подтверждено дампом, помечено в блоке GAME ниже.
	]]

	local PLACE_ID = 78884249003161

	------------------------------------------------------------ boot
	local ENV
	do
		local ok, g = pcall(function() return getgenv() end)
		ENV = (ok and type(g) == "table") and g or _G
	end
	local function ex(name)
		local v
		pcall(function() v = ENV[name] end)
		if v == nil then pcall(function() v = getfenv(0)[name] end) end
		return v
	end

	local Gui = (...)
	if type(Gui) ~= "table" then Gui = ENV.REMOTIO_UI end
	if type(Gui) ~= "table" or Gui._dead then
		warn("[REMOTIO ESP] REMOTIO_UI не найден или уже выгружен")
		return nil
	end
	local function notify(text, kind)
		pcall(function() Gui:Notify("ESP", text, 5, kind or "info") end)
	end

	-- защита от повторного запуска: предыдущий экземпляр выгружается целиком
	do
		local prev = ENV.REMOTIO_ESP
		if type(prev) == "table" and type(prev.Unload) == "function" then pcall(prev.Unload) end
		ENV.REMOTIO_ESP = nil
	end

	if game.PlaceId ~= PLACE_ID then
		notify("Модуль рассчитан на Voxel War (" .. tostring(PLACE_ID) .. ")", "bad")
		return nil
	end

	local DrawingLib = ex("Drawing")
	local DrawingNew = (type(DrawingLib) == "table" and type(DrawingLib.new) == "function") and DrawingLib.new or nil
	if not DrawingNew then
		notify("Drawing API недоступен в этом экзекуторе", "bad")
		return nil
	end

	local cloneref = ex("cloneref") or function(x) return x end
	local function svc(n)
		local ok, s = pcall(function() return cloneref(game:GetService(n)) end)
		if ok and s then return s end
		return game:GetService(n)
	end
	local Players, RunService, UIS = svc("Players"), svc("RunService"), svc("UserInputService")
	local Workspace, RepStorage = svc("Workspace"), svc("ReplicatedStorage")
	local LocalPlayer = Players.LocalPlayer

	------------------------------------------------------------ GAME: всё, что зависит от билда игры
	local GAME = {
		-- [dump] команды и имена атрибутов персонажа
		TeamReds = "Reds", TeamBlues = "Blues",
		AttrProtected = "Protected", AttrScoped = "Scoped", AttrCrouch = "Crouch", AttrRiding = "Riding",
		GearPrefix = "Gear_",
		-- [dump] ростер ботов: ReplicatedStorage.Bots.Roster.<Bxx> (Configuration) с атрибутами Alive/Team/Name/Gun/Id/Protected
		BotsFolder = "Bots", BotsRoster = "Roster",
		BotAttrAlive = "Alive", BotAttrTeam = "Team", BotAttrName = "Name", BotAttrGun = "Gun", BotAttrId = "Id", BotAttrProtected = "Protected",
		-- [dump] папка Workspace.BotRigs существует; её содержимое в дампе НЕ раскрыто (имена моделей ботов не измерены).
		-- Привязка модели к записи ростера: по имени модели, по атрибутам Id/BotId/Name модели, иначе Workspace.<Name>.
		BotRigsFolder = "BotRigs",
		-- [guess] атрибуты не встречаются в дампе (снимок мог быть сделан без перезарядки / с пустым Tool)
		ReloadAttrs = { "Reloading" },
		WeaponAttrs = { "Weapon", "Gun", "Equipped" },
		-- AimFlags принимает значения 0/1/2/4 (битовая маска?), но смысл бит из дампа не выводится.
		-- unset: пока nil, "Aiming" определяется только по Scoped == true. Если выяснишь бит ADS, поставь число.
		AimFlagsAdsMask = nil,
		-- [gui] ClickGui.lua показывает 508 st = 142 m, то есть 0.28 м на stud
		StudToMeter = 0.28,
		LowHealthFraction = 0.35,
	}

	local MAX_PARTS = 64
	local VIS_INTERVAL = 0.12
	local PARTS_REBUILD = 0.25
	local EXTRA_REBUILD = 0.5
	local HP_SEGMENTS = 8
	local MAX_FLAG_LINES = 8
	local MAX_LOGGED_ERRORS = 5

	local R15_PARTS = {
		"Head", "UpperTorso", "LowerTorso", "LeftUpperArm", "LeftLowerArm", "LeftHand", "RightUpperArm", "RightLowerArm", "RightHand",
		"LeftUpperLeg", "LeftLowerLeg", "LeftFoot", "RightUpperLeg", "RightLowerLeg", "RightFoot",
	}
	local R6_PARTS = { "Head", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg" }

	-- кость = { части A, якорь A, части B, якорь B }; якорь: c = центр, t = верх (+Y части), b = низ
	local RIG_BONES = {
		R15 = {
			{ "Head", "c", "UpperTorso", "t" }, { "UpperTorso", "t", "LowerTorso", "c" },
			{ "UpperTorso", "t", "LeftUpperArm", "t" }, { "LeftUpperArm", "t", "LeftLowerArm", "t" }, { "LeftLowerArm", "t", "LeftHand", "c" },
			{ "UpperTorso", "t", "RightUpperArm", "t" }, { "RightUpperArm", "t", "RightLowerArm", "t" }, { "RightLowerArm", "t", "RightHand", "c" },
			{ "LowerTorso", "c", "LeftUpperLeg", "t" }, { "LeftUpperLeg", "t", "LeftLowerLeg", "t" }, { "LeftLowerLeg", "t", "LeftFoot", "c" },
			{ "LowerTorso", "c", "RightUpperLeg", "t" }, { "RightUpperLeg", "t", "RightLowerLeg", "t" }, { "RightLowerLeg", "t", "RightFoot", "c" },
		},
		R6 = {
			{ "Head", "c", "Torso", "t" }, { "Torso", "t", "Torso", "b" },
			{ "Torso", "t", "Left Arm", "t" }, { "Left Arm", "t", "Left Arm", "b" },
			{ "Torso", "t", "Right Arm", "t" }, { "Right Arm", "t", "Right Arm", "b" },
			{ "Torso", "b", "Left Leg", "t" }, { "Left Leg", "t", "Left Leg", "b" },
			{ "Torso", "b", "Right Leg", "t" }, { "Right Leg", "t", "Right Leg", "b" },
		},
	}

	-- [gui] выпадающий список шрифтов ClickGui -> шрифты Drawing (UI, System, Plex, Monospace)
	local DFONTS = type(DrawingLib.Fonts) == "table" and DrawingLib.Fonts or nil
	local FONT_MAP = {
		Gotham = (DFONTS and DFONTS.UI) or 0, Arial = (DFONTS and DFONTS.System) or 1,
		Ubuntu = (DFONTS and DFONTS.Plex) or 2, Code = (DFONTS and DFONTS.Monospace) or 3,
	}

	local BLACK, WHITE = Color3.new(0, 0, 0), Color3.new(1, 1, 1)
	local TAG_COLOR = {
		FF = Color3.fromRGB(255, 220, 90), LOW = Color3.fromRGB(255, 90, 90), RELOAD = Color3.fromRGB(255, 160, 60),
		ADS = Color3.fromRGB(120, 200, 255), BOT = Color3.fromRGB(190, 190, 200), RIDE = Color3.fromRGB(170, 150, 255),
		CROUCH = Color3.fromRGB(150, 230, 200),
	}
	local DEFAULT_TEAMS = { Reds = true, Blues = true, Neutral = true }
	local DEFAULT_TARGETS = { Players = true, Bots = true }
	local EMPTY_SET = {}

	------------------------------------------------------------ PURE (без Roblox-типов, проверяется отдельно)
	--[[ PURE BEGIN ]]
	local Pure = {}
	local NEAR = 0.05
	local HUGE = 1e6

	function Pure.clamp(v, lo, hi)
		if v ~= v then return lo end
		if v < lo then return lo end
		if v > hi then return hi end
		return v
	end

	-- камера: c.r00..c.r22 и c.tx,ty,tz переводят мировые координаты в пространство камеры (X вправо, Y вверх, взгляд по -Z);
	-- c.cx,cy центр экрана, c.k = (высота/2) / tan(fov/2), FOV вертикальный.
	function Pure.toCam(c, x, y, z)
		return c.r00 * x + c.r01 * y + c.r02 * z + c.tx,
			c.r10 * x + c.r11 * y + c.r12 * z + c.ty,
			c.r20 * x + c.r21 * y + c.r22 * z + c.tz
	end

	function Pure.dirToCam(c, x, y, z)
		return c.r00 * x + c.r01 * y + c.r02 * z,
			c.r10 * x + c.r11 * y + c.r12 * z,
			c.r20 * x + c.r21 * y + c.r22 * z
	end

	-- точка в пространстве камеры -> экран; nil, если точка за ближней плоскостью
	function Pure.project(c, x, y, z)
		local depth = -z
		if not (depth > NEAR) then return nil end
		local s = c.k / depth
		local sx, sy = c.cx + x * s, c.cy - y * s
		if not (sx > -HUGE and sx < HUGE and sy > -HUGE and sy < HUGE) then return nil end
		return sx, sy, depth
	end

	-- pi[1..3] центр части в камере, pi[4..6] / pi[7..9] / pi[10..12] полуоси X / Y / Z части в камере
	function Pure.fillPartInfo(c, out, px, py, pz, r00, r01, r02, r10, r11, r12, r20, r21, r22, hx, hy, hz)
		local cx, cy, cz = Pure.toCam(c, px, py, pz)
		out[1], out[2], out[3] = cx, cy, cz
		out[4], out[5], out[6] = Pure.dirToCam(c, r00 * hx, r10 * hx, r20 * hx)
		out[7], out[8], out[9] = Pure.dirToCam(c, r01 * hy, r11 * hy, r21 * hy)
		out[10], out[11], out[12] = Pure.dirToCam(c, r02 * hz, r12 * hz, r22 * hz)
	end

	-- дополняет экранный ббокс b = {minx,miny,maxx,maxy,n} углами части; углы за камерой пропускаются
	function Pure.accumCorners(c, pi, b)
		local cx, cy, cz = pi[1], pi[2], pi[3]
		for i = 0, 7 do
			local s1 = (i % 2 == 0) and 1 or -1
			local s2 = (math.floor(i / 2) % 2 == 0) and 1 or -1
			local s3 = (i < 4) and 1 or -1
			local sx, sy = Pure.project(c,
				cx + s1 * pi[4] + s2 * pi[7] + s3 * pi[10],
				cy + s1 * pi[5] + s2 * pi[8] + s3 * pi[11],
				cz + s1 * pi[6] + s2 * pi[9] + s3 * pi[12])
			if sx then
				if sx < b.minx then b.minx = sx end
				if sy < b.miny then b.miny = sy end
				if sx > b.maxx then b.maxx = sx end
				if sy > b.maxy then b.maxy = sy end
				b.n = b.n + 1
			end
		end
	end

	function Pure.anchor(pi, a)
		if a == "t" then return pi[1] + pi[7], pi[2] + pi[8], pi[3] + pi[9] end
		if a == "b" then return pi[1] - pi[7], pi[2] - pi[8], pi[3] - pi[9] end
		return pi[1], pi[2], pi[3]
	end

	-- 8 отрезков уголков; out[i] = {ax, ay, bx, by}
	function Pure.cornerSegments(x1, y1, x2, y2, len, out)
		local d = {
			{ x1, y1, x1 + len, y1 }, { x1, y1, x1, y1 + len }, { x2, y1, x2 - len, y1 }, { x2, y1, x2, y1 + len },
			{ x1, y2, x1 + len, y2 }, { x1, y2, x1, y2 - len }, { x2, y2, x2 - len, y2 }, { x2, y2, x2, y2 - len },
		}
		for i = 1, 8 do
			local s = out[i]
			if not s then s = {}; out[i] = s end
			s[1], s[2], s[3], s[4] = d[i][1], d[i][2], d[i][3], d[i][4]
		end
		return 8
	end

	-- скруглённая рамка: 4 стороны + по 2 отрезка на угол (дуга 45 градусов), всего 12
	function Pure.roundedSegments(x1, y1, x2, y2, r, out)
		r = Pure.clamp(r, 0, math.min(x2 - x1, y2 - y1) * 0.5)
		local m = r * (1 - 0.70710678118)
		local d = {
			{ x1 + r, y1, x2 - r, y1 }, { x2, y1 + r, x2, y2 - r }, { x2 - r, y2, x1 + r, y2 }, { x1, y2 - r, x1, y1 + r },
			{ x1, y1 + r, x1 + m, y1 + m }, { x1 + m, y1 + m, x1 + r, y1 },
			{ x2 - r, y1, x2 - m, y1 + m }, { x2 - m, y1 + m, x2, y1 + r },
			{ x2, y2 - r, x2 - m, y2 - m }, { x2 - m, y2 - m, x2 - r, y2 },
			{ x1 + r, y2, x1 + m, y2 - m }, { x1 + m, y2 - m, x1, y2 - r },
		}
		for i = 1, 12 do
			local s = out[i]
			if not s then s = {}; out[i] = s end
			s[1], s[2], s[3], s[4] = d[i][1], d[i][2], d[i][3], d[i][4]
		end
		return 12
	end

	-- сегменты градиентной полоски HP: сегмент i имеет позицию цвета ct (0 пусто .. 1 полно), vis = виден ли при данном frac
	function Pure.hpSegments(frac, n, horizontal, x, y, w, h, out)
		frac = Pure.clamp(frac, 0, 1)
		local count = 0
		for i = 1, n do
			local seg = out[i]
			if not seg then seg = {}; out[i] = seg end
			local part = Pure.clamp((frac - (i - 1) / n) * n, 0, 1)
			seg.ct = (i - 0.5) / n
			if part > 0 then
				if horizontal then
					local sw = w / n
					seg.x, seg.y, seg.w, seg.h = x + (i - 1) * sw, y, sw * part, h
				else
					local sh = h / n
					local segh = sh * part
					seg.x, seg.y, seg.w, seg.h = x, y + h - (i - 1) * sh - segh, w, segh
				end
				seg.vis = true
				count = count + 1
			else
				seg.vis = false
			end
		end
		return count
	end

	-- треугольник-стрелка: (dx,dy) направление на экране, центр (cx,cy), радиус от центра, size; возвращает 6 чисел
	function Pure.arrowPoints(dx, dy, cx, cy, radius, size)
		local len = math.sqrt(dx * dx + dy * dy)
		if not (len > 1e-6) or len == math.huge then dx, dy, len = 0, 1, 1 end
		dx, dy = dx / len, dy / len
		local px, py = cx + dx * radius, cy + dy * radius
		local nx, ny = -dy, dx
		return px + dx * size, py + dy * size,
			px - dx * size * 0.5 + nx * size * 0.6, py - dy * size * 0.5 + ny * size * 0.6,
			px - dx * size * 0.5 - nx * size * 0.6, py - dy * size * 0.5 - ny * size * 0.6
	end

	function Pure.formatDistance(studs, units, studToMeter)
		if not (studs == studs) or studs == math.huge or studs == -math.huge then return "[ ? ]" end
		if units == "Meters" then return string.format("[ %d m ]", math.floor(studs * studToMeter + 0.5)) end
		return string.format("[ %d st ]", math.floor(studs + 0.5))
	end

	function Pure.fadeFactor(dist, maxDist, enabled)
		if not enabled or not (maxDist > 0) then return 1 end
		return Pure.clamp((maxDist - dist) / (maxDist * 0.4), 0.15, 1)
	end

	function Pure.normTeam(name)
		if name == GAME.TeamReds or name == GAME.TeamBlues then return name end
		return "Neutral"
	end

	-- Team == nil у локального игрока: тиммейтов нет
	function Pure.isTeammate(localRaw, entRaw)
		return localRaw ~= nil and entRaw ~= nil and localRaw == entRaw
	end

	-- info: kind, team, teammate, alive, protected, dist, visible; S: targets, teams, showTeam, hideDead, hideFF, maxDist, visFilter
	function Pure.decide(info, S)
		if info.kind == "Bot" then
			if not S.targets.Bots then return false end
		elseif not S.targets.Players then
			return false
		end
		if not S.teams[info.team] then return false end
		if info.teammate and not S.showTeam then return false end
		if S.hideDead and not info.alive then return false end
		if S.hideFF and info.protected then return false end
		local d = info.dist
		if d == nil or d ~= d or d > S.maxDist then return false end
		if S.visFilter == "Visible Only" and info.visible ~= true then return false end
		if S.visFilter == "Hidden Only" and info.visible == true then return false end
		return true
	end

	-- sel: множество выбранных флагов esp_flags; st: protected, hp, lowHp, reloading, aiming, bot, team, riding, crouch
	function Pure.statusTags(sel, st)
		local out = {}
		if sel.ForceField and st.protected then out[#out + 1] = "FF" end
		if sel["Low Health"] and st.hp ~= nil and st.hp <= st.lowHp then out[#out + 1] = "LOW" end
		if sel.Reloading and st.reloading then out[#out + 1] = "RELOAD" end
		if sel.Aiming and st.aiming then out[#out + 1] = "ADS" end
		if sel.Bot and st.bot then out[#out + 1] = "BOT" end
		if sel.Team and st.team then out[#out + 1] = string.upper(st.team) end
		if sel.Riding and st.riding then out[#out + 1] = "RIDE" end
		if sel.Crouching and st.crouch then out[#out + 1] = "CROUCH" end
		return out
	end
	--[[ PURE END ]]

	------------------------------------------------------------ Maid
	local Maid = {}
	Maid.__index = Maid
	function Maid.new() return setmetatable({ t = {} }, Maid) end
	function Maid:Give(x) self.t[#self.t + 1] = x; return x end
	function Maid:Clean()
		local t = self.t
		self.t = {}
		for i = #t, 1, -1 do
			local x = t[i]
			local k = typeof(x)
			pcall(function()
				if k == "RBXScriptConnection" then x:Disconnect()
				elseif k == "Instance" then x:Destroy()
				elseif k == "function" then x()
				elseif k == "table" then
					if x.Disconnect then x:Disconnect() elseif x.Destroy then x:Destroy() end
				end
			end)
		end
	end
	local maid = Maid.new()

	------------------------------------------------------------ Drawing-обёртка
	local liveDraws = {}
	local BAD_PROP = {}
	local function setProp(o, k, v) o[k] = v end

	local Draw = {}
	Draw.__index = Draw
	local NULL_DRAW = setmetatable({ o = {}, c = {}, class = "Null", dead = true }, Draw)

	local function newDraw(class, props)
		local ok, obj = pcall(DrawingNew, class)
		if not ok or obj == nil then return NULL_DRAW end
		local self = setmetatable({ o = obj, c = {}, class = class }, Draw)
		liveDraws[self] = true
		self:set("Visible", false)
		if props then for k, v in pairs(props) do self:set(k, v) end end
		return self
	end

	function Draw:set(k, v)
		if self.dead then return end
		local c = self.c
		if c[k] ~= v then
			if BAD_PROP[self.class .. k] then return end
			c[k] = v
			if not pcall(setProp, self.o, k, v) then BAD_PROP[self.class .. k] = true end
		end
	end
	function Draw:show(b) self:set("Visible", b) end
	function Draw:textWidth(str, size)
		local ok, tb = pcall(function() return self.o.TextBounds end)
		if ok and typeof(tb) == "Vector2" and tb.X > 0 then return tb.X end
		return #str * size * 0.55
	end
	function Draw:remove()
		if self.dead then return end
		self.dead = true
		liveDraws[self] = nil
		if not pcall(function() self.o:Remove() end) then pcall(function() self.o:Destroy() end) end
	end

	local function group(ent, name, n, class, props)
		local g = ent.g[name]
		if g then return g end
		g = {}
		for i = 1, n do g[i] = newDraw(class, props) end
		ent.g[name] = g
		return g
	end
	local function hideGroup(g)
		if g then for i = 1, #g do g[i]:show(false) end end
	end

	------------------------------------------------------------ Core / состояние
	local S = {}
	local CS = { r00 = 1, r01 = 0, r02 = 0, r10 = 0, r11 = 1, r12 = 0, r20 = 0, r21 = 0, r22 = 1, tx = 0, ty = 0, tz = 0, vx = 1, vy = 1, cx = 0, cy = 0, k = 1, mx = 0, my = 0 }
	local B = { minx = 0, miny = 0, maxx = 0, maxy = 0, n = 0 }
	local SCRATCH = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
	local SEGS_RECT, SEGS_CORNER, SEGS_HP = {}, {}, {}

	local entities = {}
	local Core = { List = {}, frame = 0, camOk = false, wantESP = false, wantChams = false, dead = false, unloadHooks = {}, Cam = CS }
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.RespectCanCollide = true
	local rayKey1, rayKey2 = nil, nil
	local errorsLogged = 0

	local function logError(where, err)
		if errorsLogged < MAX_LOGGED_ERRORS then
			errorsLogged = errorsLogged + 1
			warn("[REMOTIO ESP] " .. where .. ": " .. tostring(err))
		end
	end

	------------------------------------------------------------ настройки (читаются из Gui раз в кадр)
	local function flag(name, def)
		local v = Gui:Get(name)
		if v == nil then return def end
		return v
	end
	local function setFlag(name, def)
		local v = Gui:Get(name)
		if type(v) == "table" then return v end
		return def
	end
	local function colorFlag(name, def)
		local c, a = Gui:GetColor(name)
		if c == nil then return def, 1 end
		return c, a or 1
	end

	local function readSettings()
		local s = S
		-- esp_key: пока клавиша не назначена (None) или режим Always, бинд ничего не ограничивает
		local key = Gui:Get("esp_key")
		local keyOk = true
		if type(key) == "table" and key.Mode ~= "Always" and key.Key ~= nil and key.Key ~= "None" then
			keyOk = Gui:IsActive("esp_key") == true
		end
		s.enabled = flag("esp_enabled", true) == true and keyOk
		s.chamsOn = flag("chm_enabled", false) == true
		s.chamsVis = flag("chm_vis_colors", false) == true

		s.box, s.boxStyle, s.boxThick = flag("esp_box", true) == true, flag("esp_box_style", "Full"), math.floor(Pure.clamp(flag("esp_box_thick", 1), 1, 4))
		s.fill, s.outline = flag("esp_fill", false) == true, flag("esp_outline", true) == true
		s.skel, s.boneThick = flag("esp_skel", false) == true, math.floor(Pure.clamp(flag("esp_bone_thick", 1), 1, 4))
		s.head, s.headStyle, s.headSize = flag("esp_head", false) == true, flag("esp_head_style", "Circle"), Pure.clamp(flag("esp_head_size", 8), 3, 20)
		s.hp, s.hpPos, s.hpText = flag("esp_hp", true) == true, flag("esp_hp_pos", "Left"), flag("esp_hp_text", true) == true
		s.name, s.nameSrc = flag("esp_name", true) == true, flag("esp_name_src", "Display Name")
		s.dist, s.units = flag("esp_dist", true) == true, flag("esp_units", "Studs")
		s.weapon = flag("esp_weapon", false) == true
		s.flags = setFlag("esp_flags", EMPTY_SET)
		s.snap, s.snapOrigin = flag("esp_snap", false) == true, flag("esp_snap_origin", "Bottom")
		s.arrows, s.arrowSize, s.arrowRadius = flag("esp_arrows", false) == true, Pure.clamp(flag("esp_arrow_size", 14), 6, 30), Pure.clamp(flag("esp_arrow_radius", 180), 40, 400)
		s.textSize, s.font = math.floor(Pure.clamp(flag("esp_text_size", 12), 10, 18)), FONT_MAP[flag("esp_font", "Gotham")] or FONT_MAP.Gotham
		s.ignoreGear = flag("esp_ignore_gear", true) == true

		s.teams, s.targets = setFlag("esp_teams", DEFAULT_TEAMS), setFlag("esp_targets", DEFAULT_TARGETS)
		s.showTeam, s.visFilter = flag("esp_show_team", false) == true, flag("esp_vis_filter", "All")
		s.maxDist, s.fade = flag("esp_maxdist", 1000), flag("esp_fade", true) == true
		s.hideDead, s.hideFF = flag("esp_hide_dead", true) == true, flag("esp_hide_ff", false) == true
		s.colorMode = flag("esp_color_mode", "Static")

		s.boxC = colorFlag("esp_box_color", WHITE)
		s.fillC, s.fillA = colorFlag("esp_fill_color", Color3.fromRGB(150, 80, 255))
		s.outlineC = colorFlag("esp_outline_color", BLACK)
		s.skelC = colorFlag("esp_skel_color", WHITE)
		s.headC = colorFlag("esp_head_color", Color3.fromRGB(255, 90, 120))
		s.hpLow = colorFlag("esp_hp_low", Color3.fromRGB(255, 70, 70))
		s.hpHigh = colorFlag("esp_hp_high", Color3.fromRGB(90, 255, 140))
		s.nameC = colorFlag("esp_name_color", WHITE)
		s.distC = colorFlag("esp_dist_color", Color3.fromRGB(190, 180, 220))
		s.weaponC = colorFlag("esp_weapon_color", Color3.fromRGB(200, 190, 240))
		s.snapC = colorFlag("esp_snap_color", Color3.fromRGB(150, 80, 255))
		s.arrowC = colorFlag("esp_arrow_color", Color3.fromRGB(255, 90, 120))
		s.colVisible = colorFlag("esp_col_visible", Color3.fromRGB(120, 255, 160))
		s.colHidden = colorFlag("esp_col_hidden", Color3.fromRGB(255, 90, 120))
		s.colReds = colorFlag("esp_col_reds", Color3.fromRGB(255, 80, 80))
		s.colBlues = colorFlag("esp_col_blues", Color3.fromRGB(80, 140, 255))
		s.colNeutral = colorFlag("esp_col_neutral", Color3.fromRGB(200, 200, 210))
		s.colTeam = colorFlag("esp_col_team", Color3.fromRGB(110, 230, 170))

		-- видимость нужна фильтру, цветовому режиму или хамсам с цветами видимости
		local wantAny = s.enabled or s.chamsOn
		s.needVisFilter = wantAny and s.visFilter ~= "All"
		s.needVisColor = (s.enabled and s.colorMode == "Visibility") or (s.chamsOn and s.chamsVis)
	end

	------------------------------------------------------------ боты: привязка записи ростера к модели
	local botMap, botMapAt = {}, -10

	local function indexBotInstance(inst)
		if inst:IsA("Model") then
			botMap[inst.Name] = inst
			local id = inst:GetAttribute("Id")
			if id ~= nil then botMap[tostring(id)] = inst end
			local bid = inst:GetAttribute("BotId")
			if bid ~= nil then botMap[tostring(bid)] = inst end
			local nm = inst:GetAttribute("Name")
			if type(nm) == "string" then botMap[nm] = inst end
		end
	end

	local function rebuildBotMap(now)
		botMapAt = now
		botMap = {}
		local folder = Workspace:FindFirstChild(GAME.BotRigsFolder)
		if folder then
			for _, ch in ipairs(folder:GetChildren()) do
				if ch:IsA("Model") then indexBotInstance(ch)
				else for _, sub in ipairs(ch:GetChildren()) do indexBotInstance(sub) end end
			end
		end
	end

	local function resolveBotModel(cfg)
		local id = cfg:GetAttribute(GAME.BotAttrId)
		local nm = cfg:GetAttribute(GAME.BotAttrName)
		local m = botMap[cfg.Name]
		if not m and id ~= nil then m = botMap[tostring(id)] or botMap["Bot" .. tostring(id)] end
		if not m and type(nm) == "string" then
			m = botMap[nm]
			if not m then
				local w = Workspace:FindFirstChild(nm)
				if w and w:IsA("Model") then m = w end
			end
		end
		if m and m.Parent then return m end
		return nil
	end

	------------------------------------------------------------ Entity
	local Entity = {}
	Entity.__index = Entity

	function Entity.new(kind, key)
		return setmetatable({
			kind = kind, key = key, g = {}, pi = {}, bodyParts = {}, partIdx = {}, partsAt = -10, extraAt = -10,
			team = "Neutral", alive = false, protected = false, dist = math.huge, teammate = false, name = "?", display = "?",
		}, Entity)
	end

	function Entity:SetChar(char)
		if char == self.char then return end
		self.char, self.hum, self.root, self.head = char, nil, nil, nil
		self.rig, self.bodyParts, self.partIdx, self.pi, self.extraParts = nil, {}, {}, {}, nil
		self.partsAt, self.extraAt = -10, -10
		self.visAt, self.visible = nil, nil
	end

	-- true, если у цели есть живая модель с опорной частью
	function Entity:Resolve()
		local char = self.char
		if not char or not char.Parent then return false end
		local hum = self.hum
		if not hum or hum.Parent ~= char then
			hum = char:FindFirstChildOfClass("Humanoid")
			self.hum = hum
		end
		local root = self.root
		if not root or root.Parent ~= char then
			root = char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("UpperTorso") or char:FindFirstChild("Torso")
			if root and not root:IsA("BasePart") then root = nil end
			self.root = root
		end
		local head = self.head
		if not head or head.Parent ~= char then
			head = char:FindFirstChild("Head")
			if head and not head:IsA("BasePart") then head = nil end
			self.head = head
		end
		return root ~= nil
	end

	function Entity:UpdateState()
		local hum = self.hum
		local hpFrac, health = nil, nil
		local humAlive = true
		if hum then
			local mh, h = hum.MaxHealth, hum.Health
			if mh == mh and h == h and mh > 0 and mh < 1e9 and h > -1e9 and h < 1e9 then
				hpFrac, health = Pure.clamp(h / mh, 0, 1), h
				humAlive = h > 0
			end
		end
		self.hp, self.health = hpFrac, health
		local char = self.char
		if self.kind == "Bot" then
			self.alive = self.cfgAlive ~= false and humAlive
			self.protected = self.cfgProtected == true or char:GetAttribute(GAME.AttrProtected) == true
		else
			self.alive = humAlive
			self.protected = char:GetAttribute(GAME.AttrProtected) == true or char:FindFirstChildOfClass("ForceField") ~= nil
		end
	end

	function Entity:BuildBody()
		local char = self.char
		local rig = nil
		if char:FindFirstChild("UpperTorso") then rig = "R15" elseif char:FindFirstChild("Torso") then rig = "R6" end
		local body, idx = {}, {}
		if rig then
			local names = (rig == "R15") and R15_PARTS or R6_PARTS
			for _, n in ipairs(names) do
				local p = char:FindFirstChild(n)
				if p and p:IsA("BasePart") then body[#body + 1] = p; idx[n] = #body end
			end
		else
			for _, ch in ipairs(char:GetChildren()) do
				if ch:IsA("BasePart") and ch.Name ~= "HumanoidRootPart" and ch.Name ~= "Handle" and string.sub(ch.Name, 1, #GAME.GearPrefix) ~= GAME.GearPrefix then
					body[#body + 1] = ch
					idx[ch.Name] = #body
					if #body >= MAX_PARTS then break end
				end
			end
		end
		self.rig, self.bodyParts, self.partIdx, self.pi = rig, body, idx, {}
		self.extraAt = -10
	end

	-- всё, что не части тела (Gear_*, оружие, аксессуары): нужно, когда esp_ignore_gear выключен
	function Entity:BuildExtra()
		local extra, inBody = {}, {}
		for _, p in ipairs(self.bodyParts) do inBody[p] = true end
		for _, d in ipairs(self.char:GetDescendants()) do
			if d:IsA("BasePart") and not inBody[d] and d.Name ~= "HumanoidRootPart" and d.Transparency < 0.99 then
				extra[#extra + 1] = d
				if #extra >= MAX_PARTS then break end
			end
		end
		self.extraParts = extra
	end

	function Entity:RefreshParts(now, wantExtra)
		local char, body = self.char, self.bodyParts
		local stale = (#body == 0)
		if not stale then
			for i = 1, #body do
				if body[i].Parent ~= char then stale = true; break end
			end
		end
		if stale and now - self.partsAt >= PARTS_REBUILD then
			self.partsAt = now
			self:BuildBody()
		end
		if wantExtra and now - self.extraAt >= EXTRA_REBUILD then
			self.extraAt = now
			self:BuildExtra()
		end
	end

	local function destroyEnt(ent)
		for _, g in pairs(ent.g) do
			for i = 1, #g do g[i]:remove() end
		end
		ent.g = {}
		entities[ent.key] = nil
	end

	local function hideEnt(ent, except)
		for name, g in pairs(ent.g) do
			if name ~= except then hideGroup(g) end
		end
		if not except then ent.drawn = false end
	end

	------------------------------------------------------------ скан целей
	function Core.IsVisible(ent, now)
		local at = ent.visAt
		if at and now - at < VIS_INTERVAL then return ent.visible end
		ent.visAt = now
		local origin = CS.pos
		local char = ent.char
		local vis = false
		if origin and char then
			for i = 1, 2 do
				local part = (i == 1) and ent.head or ent.root
				if part and part.Parent then
					local target = part.Position
					local res = Workspace:Raycast(origin, target - origin, rayParams)
					if res == nil or res.Instance:IsDescendantOf(char) then vis = true; break end
				end
			end
		end
		ent.visible = vis
		return vis
	end

	local function refreshPlayers(frame)
		for _, plr in ipairs(Players:GetPlayers()) do
			if plr ~= LocalPlayer then
				local key = "P" .. tostring(plr.UserId)
				local ent = entities[key]
				if not ent then ent = Entity.new("Player", key); entities[key] = ent end
				ent.player, ent.seen = plr, frame
				ent:SetChar(plr.Character)
				local t = plr.Team
				ent.rawTeam = t and t.Name or nil
				ent.team = Pure.normTeam(ent.rawTeam)
				ent.name, ent.display = plr.Name, plr.DisplayName
			end
		end
	end

	local function refreshBots(frame, now)
		local bots = RepStorage:FindFirstChild(GAME.BotsFolder)
		local roster = bots and bots:FindFirstChild(GAME.BotsRoster)
		if not roster then return end
		if now - botMapAt > 0.5 then rebuildBotMap(now) end
		for _, cfg in ipairs(roster:GetChildren()) do
			local key = "B" .. cfg.Name
			local ent = entities[key]
			if not ent then ent = Entity.new("Bot", key); entities[key] = ent end
			ent.cfg, ent.seen = cfg, frame
			local raw = cfg:GetAttribute(GAME.BotAttrTeam)
			if type(raw) ~= "string" or raw == "" then raw = nil end
			ent.rawTeam, ent.team = raw, Pure.normTeam(raw)
			local nm = cfg:GetAttribute(GAME.BotAttrName)
			ent.name = type(nm) == "string" and nm or cfg.Name
			ent.display = ent.name
			ent.cfgAlive = cfg:GetAttribute(GAME.BotAttrAlive)
			ent.cfgProtected = cfg:GetAttribute(GAME.BotAttrProtected) == true
			ent.gun = cfg:GetAttribute(GAME.BotAttrGun)
			ent:SetChar(resolveBotModel(cfg))
		end
	end

	local function byDist(a, b) return a.dist < b.dist end

	local scanCtx = { frame = 0, now = 0, dpos = nil, localRaw = nil }

	local function processEnt(ent)
		local ctx = scanCtx
		if not ent:Resolve() then return end
		ent:UpdateState()
		local rp = ent.root.Position
		ent.rootPos = rp
		ent.dist = (rp - ctx.dpos).Magnitude
		ent.teammate = Pure.isTeammate(ctx.localRaw, ent.rawTeam)
		if S.needVisFilter and ent.dist <= S.maxDist then Core.IsVisible(ent, ctx.now) end
		if Pure.decide(ent, S) then
			if S.needVisColor and not S.needVisFilter then Core.IsVisible(ent, ctx.now) end
			ent:RefreshParts(ctx.now, S.enabled and not S.ignoreGear)
			local list = Core.List
			list[#list + 1] = ent
			ent.listFrame = ctx.frame
		end
	end

	local function scan()
		if Core.dead then return end
		if Gui._dead then Core.Unload(); return end
		local now = os.clock()
		readSettings()
		Core.frame = Core.frame + 1
		local frame = Core.frame
		Core.wantESP, Core.wantChams = S.enabled, S.chamsOn
		local list = Core.List
		for i = #list, 1, -1 do list[i] = nil end

		local cam = Workspace.CurrentCamera
		local vp = cam and cam.ViewportSize
		if not (S.enabled or S.chamsOn) or not cam or vp.X < 2 or vp.Y < 2 then
			Core.camOk = false
			return
		end
		Core.camOk = true

		local cf = cam.CFrame
		local ix, iy, iz, i00, i01, i02, i10, i11, i12, i20, i21, i22 = cf:Inverse():GetComponents()
		CS.tx, CS.ty, CS.tz = ix, iy, iz
		CS.r00, CS.r01, CS.r02, CS.r10, CS.r11, CS.r12, CS.r20, CS.r21, CS.r22 = i00, i01, i02, i10, i11, i12, i20, i21, i22
		CS.vx, CS.vy, CS.cx, CS.cy = vp.X, vp.Y, vp.X * 0.5, vp.Y * 0.5
		CS.k = (vp.Y * 0.5) / math.tan(math.rad(cam.FieldOfView) * 0.5)
		CS.pos = cf.Position
		if S.enabled and S.snap and S.snapOrigin == "Mouse" then
			local m = UIS:GetMouseLocation()
			CS.mx, CS.my = m.X, m.Y
		end

		local lchar = LocalPlayer.Character
		local lroot = lchar and lchar:FindFirstChild("HumanoidRootPart")
		scanCtx.dpos = (lroot and lroot:IsA("BasePart")) and lroot.Position or CS.pos
		local lt = LocalPlayer.Team
		scanCtx.localRaw = lt and lt.Name or nil
		scanCtx.frame, scanCtx.now = frame, now
		if rayKey1 ~= lchar or rayKey2 ~= cam then
			rayKey1, rayKey2 = lchar, cam
			local ign = { cam }
			if lchar then ign[2] = lchar end
			rayParams.FilterDescendantsInstances = ign
		end

		refreshPlayers(frame)
		refreshBots(frame, now)
		for key, ent in pairs(entities) do
			if ent.seen ~= frame then
				destroyEnt(ent)
			else
				local ok, err = pcall(processEnt, ent)
				if not ok then logError("scan " .. key, err) end
			end
		end
		if S.chamsOn and #list > 1 then table.sort(list, byDist) end
	end

	------------------------------------------------------------ статусы / оружие
	local function readReloading(ent)
		local char = ent.char
		for _, a in ipairs(GAME.ReloadAttrs) do
			if char:GetAttribute(a) == true then return true end
		end
		local tool = char:FindFirstChildOfClass("Tool")
		if tool then
			for _, a in ipairs(GAME.ReloadAttrs) do
				if tool:GetAttribute(a) == true then return true end
			end
		end
		return false
	end

	local function readAiming(char)
		if char:GetAttribute(GAME.AttrScoped) == true then return true end
		local mask = GAME.AimFlagsAdsMask
		if type(mask) == "number" then
			local f = char:GetAttribute("AimFlags")
			if type(f) == "number" and bit32.band(f, mask) ~= 0 then return true end
		end
		return false
	end

	local function weaponName(ent)
		if ent.kind == "Bot" then
			local g = ent.gun
			if type(g) == "string" and g ~= "" then
				if #g <= 3 then return string.upper(g) end
				return string.upper(string.sub(g, 1, 1)) .. string.sub(g, 2)
			end
		end
		local char = ent.char
		local tool = char:FindFirstChildOfClass("Tool")
		if tool then return tool.Name end
		for _, a in ipairs(GAME.WeaponAttrs) do
			local v = char:GetAttribute(a)
			if type(v) == "string" and v ~= "" then return v end
		end
		if char:FindFirstChild("Handle") then return "Armed" end
		return nil
	end

	local statusScratch = {}
	local function entTags(ent)
		local char, st = ent.char, statusScratch
		st.protected, st.hp, st.lowHp = ent.protected, ent.hp, GAME.LowHealthFraction
		st.team, st.bot = ent.team, ent.kind == "Bot"
		st.aiming = readAiming(char)
		st.reloading = S.flags.Reloading and readReloading(ent) or false
		st.riding = char:GetAttribute(GAME.AttrRiding) == true
		st.crouch = char:GetAttribute(GAME.AttrCrouch) == true
		return Pure.statusTags(S.flags, st)
	end

	------------------------------------------------------------ рендер
	local function partInfo(part, out)
		local px, py, pz, r00, r01, r02, r10, r11, r12, r20, r21, r22 = part.CFrame:GetComponents()
		local sz = part.Size
		Pure.fillPartInfo(CS, out, px, py, pz, r00, r01, r02, r10, r11, r12, r20, r21, r22, sz.X * 0.5, sz.Y * 0.5, sz.Z * 0.5)
	end

	local function measure(ent)
		B.minx, B.miny, B.maxx, B.maxy, B.n = math.huge, math.huge, -math.huge, -math.huge, 0
		local body = ent.bodyParts
		local n = #body
		if n > MAX_PARTS then n = MAX_PARTS end
		local pis = ent.pi
		for i = 1, n do
			local pi = pis[i]
			if not pi then pi = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }; pis[i] = pi end
			partInfo(body[i], pi)
			Pure.accumCorners(CS, pi, B)
		end
		if n == 0 and ent.root then
			partInfo(ent.root, SCRATCH)
			Pure.accumCorners(CS, SCRATCH, B)
		end
		if not S.ignoreGear and ent.extraParts then
			local extra = ent.extraParts
			for i = 1, #extra do
				local p = extra[i]
				if p.Parent then
					partInfo(p, SCRATCH)
					Pure.accumCorners(CS, SCRATCH, B)
				end
			end
		end
	end

	local function putText(d, str, x, y, ts, color, op, center)
		d:set("Text", str)
		d:set("Size", ts)
		d:set("Font", S.font)
		d:set("Center", center)
		d:set("Outline", true)
		d:set("OutlineColor", BLACK)
		d:set("Color", color)
		d:set("Transparency", op)
		d:set("Position", Vector2.new(x, y))
		d:show(true)
		return d
	end

	local function drawLines(g, segs, count, thick, color, op)
		for i = 1, #g do
			local d, s = g[i], segs[i]
			if i <= count and s then
				d:set("From", Vector2.new(s[1], s[2]))
				d:set("To", Vector2.new(s[3], s[4]))
				d:set("Thickness", thick)
				d:set("Color", color)
				d:set("Transparency", op)
				d:show(true)
			else
				d:show(false)
			end
		end
	end

	local function renderArrow(ent, rx, ry, color, fade)
		local sz = S.arrowSize
		local radius = math.min(S.arrowRadius, math.min(CS.vx, CS.vy) * 0.5 - sz * 2)
		if radius < 10 then radius = 10 end
		local ax, ay, bx, by, cx, cy = Pure.arrowPoints(rx, -ry, CS.cx, CS.cy, radius, sz)
		local d = group(ent, "arrow", 1, "Triangle", { Filled = true, Thickness = 1, ZIndex = 3 })[1]
		d:set("PointA", Vector2.new(ax, ay))
		d:set("PointB", Vector2.new(bx, by))
		d:set("PointC", Vector2.new(cx, cy))
		d:set("Color", color)
		d:set("Transparency", fade)
		d:show(true)
	end

	local function renderEnt(ent)
		local fade = Pure.fadeFactor(ent.dist, S.maxDist, S.fade)
		local base = nil
		local mode = S.colorMode
		if mode == "Team" then
			if ent.teammate then base = S.colTeam
			elseif ent.team == GAME.TeamReds then base = S.colReds
			elseif ent.team == GAME.TeamBlues then base = S.colBlues
			else base = S.colNeutral end
		elseif mode == "Visibility" then
			base = (ent.visible == true) and S.colVisible or S.colHidden
		end

		measure(ent)
		local rp = ent.rootPos
		local rx, ry = Pure.toCam(CS, rp.X, rp.Y, rp.Z)

		local vx, vy = CS.vx, CS.vy
		local on = false
		local x1, y1, x2, y2, w, h = 0, 0, 0, 0, 0, 0
		if B.n > 0 then
			x1, y1 = math.floor(B.minx + 0.5), math.floor(B.miny + 0.5)
			x2, y2 = math.floor(B.maxx + 0.5), math.floor(B.maxy + 0.5)
			w, h = x2 - x1, y2 - y1
			on = w >= 2 and h >= 2 and w <= vx * 8 and h <= vy * 8 and x2 >= 0 and x1 <= vx and y2 >= 0 and y1 <= vy
		end

		if not on then
			hideEnt(ent, "arrow")
			if S.arrows then renderArrow(ent, rx, ry, base or S.arrowC, fade) else hideGroup(ent.g.arrow) end
			return
		end
		hideGroup(ent.g.arrow)

		local cx = math.floor((x1 + x2) * 0.5)
		local th = S.boxThick
		local ts = S.textSize

		-- заливка
		if S.fill then
			local d = group(ent, "fill", 1, "Square", { Filled = true, Thickness = 1, ZIndex = 1 })[1]
			d:set("Position", Vector2.new(x1, y1))
			d:set("Size", Vector2.new(w, h))
			d:set("Color", S.fillC)
			d:set("Transparency", S.fillA * fade)
			d:show(true)
		else
			hideGroup(ent.g.fill)
		end

		-- рамка
		if S.box then
			local style = S.boxStyle
			if style == "Full" then
				local sq = group(ent, "sqMain", 1, "Square", { Filled = false, ZIndex = 3 })[1]
				sq:set("Position", Vector2.new(x1, y1))
				sq:set("Size", Vector2.new(w, h))
				sq:set("Thickness", th)
				sq:set("Color", base or S.boxC)
				sq:set("Transparency", fade)
				sq:show(true)
				if S.outline then
					local so = group(ent, "sqOut", 1, "Square", { Filled = false, ZIndex = 2 })[1]
					so:set("Position", Vector2.new(x1, y1))
					so:set("Size", Vector2.new(w, h))
					so:set("Thickness", th + 2)
					so:set("Color", S.outlineC)
					so:set("Transparency", fade)
					so:show(true)
				else
					hideGroup(ent.g.sqOut)
				end
				hideGroup(ent.g.mainL)
				hideGroup(ent.g.outL)
			elseif style == "Corner" then
				local len = math.floor(Pure.clamp(math.min(w, h) * 0.25, 3, 24))
				local cnt = Pure.cornerSegments(x1, y1, x2, y2, len, SEGS_CORNER)
				drawLines(group(ent, "mainL", 12, "Line", { ZIndex = 3 }), SEGS_CORNER, cnt, th, base or S.boxC, fade)
				hideGroup(ent.g.sqMain)
				hideGroup(ent.g.sqOut)
				hideGroup(ent.g.outL)
			else
				local r = Pure.clamp(math.min(w, h) * 0.15, 3, 10)
				local cnt = Pure.roundedSegments(x1, y1, x2, y2, r, SEGS_RECT)
				drawLines(group(ent, "mainL", 12, "Line", { ZIndex = 3 }), SEGS_RECT, cnt, th, base or S.boxC, fade)
				if S.outline then
					drawLines(group(ent, "outL", 12, "Line", { ZIndex = 2 }), SEGS_RECT, cnt, th + 2, S.outlineC, fade)
				else
					hideGroup(ent.g.outL)
				end
				hideGroup(ent.g.sqMain)
				hideGroup(ent.g.sqOut)
			end
		else
			hideGroup(ent.g.sqMain); hideGroup(ent.g.sqOut); hideGroup(ent.g.mainL); hideGroup(ent.g.outL)
		end

		-- скелет (R15 / R6 по фактическим частям)
		local boneKey = ent.rig and ("bones" .. ent.rig) or nil
		if ent.boneKey and ent.boneKey ~= boneKey then hideGroup(ent.g[ent.boneKey]) end
		ent.boneKey = boneKey
		if S.skel and boneKey then
			local bones = RIG_BONES[ent.rig]
			local g = group(ent, boneKey, #bones, "Line", { ZIndex = 3 })
			local col = base or S.skelC
			for i = 1, #bones do
				local b, d = bones[i], g[i]
				local ia, ib = ent.partIdx[b[1]], ent.partIdx[b[3]]
				local pa, pb = ia and ent.pi[ia], ib and ent.pi[ib]
				local drawn = false
				if pa and pb then
					local ax, ay, az = Pure.anchor(pa, b[2])
					local bx, by, bz = Pure.anchor(pb, b[4])
					local sx1, sy1 = Pure.project(CS, ax, ay, az)
					local sx2, sy2 = Pure.project(CS, bx, by, bz)
					if sx1 and sx2 then
						d:set("From", Vector2.new(sx1, sy1))
						d:set("To", Vector2.new(sx2, sy2))
						d:set("Thickness", S.boneThick)
						d:set("Color", col)
						d:set("Transparency", fade)
						drawn = true
					end
				end
				d:show(drawn)
			end
		elseif boneKey then
			hideGroup(ent.g[boneKey])
		end

		-- голова
		local hx, hy = nil, nil
		if S.head and ent.partIdx.Head and ent.pi[ent.partIdx.Head] then
			local hp0 = ent.pi[ent.partIdx.Head]
			hx, hy = Pure.project(CS, hp0[1], hp0[2], hp0[3])
		end
		if hx then
			local col = base or S.headC
			if S.headStyle ~= "Dot" then
				local d = group(ent, "headC", 1, "Circle", { Filled = false, NumSides = 20, Thickness = 1, ZIndex = 4 })[1]
				d:set("Position", Vector2.new(hx, hy))
				d:set("Radius", S.headSize)
				d:set("Color", col)
				d:set("Transparency", fade)
				d:show(true)
			else
				hideGroup(ent.g.headC)
			end
			if S.headStyle ~= "Circle" then
				local d = group(ent, "headD", 1, "Circle", { Filled = true, NumSides = 10, Thickness = 1, ZIndex = 4 })[1]
				d:set("Position", Vector2.new(hx, hy))
				d:set("Radius", 2.5)
				d:set("Color", col)
				d:set("Transparency", fade)
				d:show(true)
			else
				hideGroup(ent.g.headD)
			end
		else
			hideGroup(ent.g.headC)
			hideGroup(ent.g.headD)
		end

		-- полоска HP (градиент low -> high вдоль полоски) + число
		local hpRight, hpBottom = false, false
		if S.hp and ent.hp ~= nil then
			local pos = S.hpPos
			hpBottom, hpRight = pos == "Bottom", pos == "Right"
			local tx, ty, tw, tth, bx, by, bw, bh
			if hpBottom then
				tx, ty, tw, tth = x1 - 1, y2 + 2, w + 2, 5
				bx, by, bw, bh = x1, y2 + 3, w, 3
			else
				tx, ty, tw, tth = hpRight and (x2 + 2) or (x1 - 7), y1 - 1, 5, h + 2
				bx, by, bw, bh = tx + 1, y1, 3, h
			end
			local track = group(ent, "hpTrack", 1, "Square", { Filled = true, Thickness = 1, ZIndex = 3 })[1]
			track:set("Position", Vector2.new(tx, ty))
			track:set("Size", Vector2.new(tw, tth))
			track:set("Color", BLACK)
			track:set("Transparency", 0.65 * fade)
			track:show(true)
			Pure.hpSegments(ent.hp, HP_SEGMENTS, hpBottom, bx, by, bw, bh, SEGS_HP)
			local sg = group(ent, "hpSeg", HP_SEGMENTS, "Square", { Filled = true, Thickness = 1, ZIndex = 4 })
			for i = 1, HP_SEGMENTS do
				local d, seg = sg[i], SEGS_HP[i]
				if seg.vis then
					d:set("Position", Vector2.new(seg.x, seg.y))
					d:set("Size", Vector2.new(seg.w, seg.h))
					d:set("Color", S.hpLow:Lerp(S.hpHigh, seg.ct))
					d:set("Transparency", fade)
					d:show(true)
				else
					d:show(false)
				end
			end
			if S.hpText and not hpBottom then
				local num = ent.health and math.floor(ent.health + 0.5) or math.floor(ent.hp * 100 + 0.5)
				local str = tostring(num)
				local td = group(ent, "hpText", 1, "Text", { ZIndex = 5 })[1]
				local ty2 = Pure.clamp(y1 + (1 - ent.hp) * h - ts * 0.5, y1 - 2, y2 - ts)
				local tcol = S.hpLow:Lerp(S.hpHigh, ent.hp)
				if hpRight then
					putText(td, str, x2 + 9, ty2, ts, tcol, fade, false)
				else
					putText(td, str, x1 - 9 - td:textWidth(str, ts), ty2, ts, tcol, fade, false)
				end
			else
				hideGroup(ent.g.hpText)
			end
		else
			hideGroup(ent.g.hpTrack); hideGroup(ent.g.hpSeg); hideGroup(ent.g.hpText)
		end

		-- текст: имя сверху, дистанция и оружие снизу, флаги справа
		if S.name then
			local nm = (S.nameSrc == "Username") and ent.name or ent.display
			putText(group(ent, "name", 1, "Text", { ZIndex = 5 })[1], nm, cx, y1 - ts - 3, ts, base or S.nameC, fade, true)
		else
			hideGroup(ent.g.name)
		end
		local ty = y2 + (hpBottom and 8 or 3)
		if S.dist then
			putText(group(ent, "dist", 1, "Text", { ZIndex = 5 })[1], Pure.formatDistance(ent.dist, S.units, GAME.StudToMeter), cx, ty, ts, base or S.distC, fade, true)
			ty = ty + ts + 1
		else
			hideGroup(ent.g.dist)
		end
		if S.weapon then
			local wn = weaponName(ent)
			if wn then
				putText(group(ent, "weapon", 1, "Text", { ZIndex = 5 })[1], wn, cx, ty, ts, base or S.weaponC, fade, true)
			else
				hideGroup(ent.g.weapon)
			end
		else
			hideGroup(ent.g.weapon)
		end
		local tags = nil
		if next(S.flags) ~= nil then tags = entTags(ent) end
		if tags and #tags > 0 then
			local fg = group(ent, "flags", MAX_FLAG_LINES, "Text", { ZIndex = 5 })
			local fx = x2 + ((hpRight and S.hpText) and 30 or (hpRight and 12 or 5))
			for i = 1, MAX_FLAG_LINES do
				local tag = tags[i]
				if tag then
					local col = TAG_COLOR[tag]
					if not col then
						if ent.team == GAME.TeamReds then col = S.colReds elseif ent.team == GAME.TeamBlues then col = S.colBlues else col = S.colNeutral end
					end
					putText(fg[i], tag, fx, y1 + (i - 1) * (ts - 1), ts - 1, col, fade, false)
				else
					fg[i]:show(false)
				end
			end
		else
			hideGroup(ent.g.flags)
		end

		-- снаплайн
		if S.snap then
			local o = S.snapOrigin
			local ox, oy
			if o == "Top" then ox, oy = CS.cx, 0
			elseif o == "Center" then ox, oy = CS.cx, CS.cy
			elseif o == "Mouse" then ox, oy = CS.mx, CS.my
			else ox, oy = CS.cx, vy end
			local tyy = (o == "Bottom") and y2 or ((o == "Top") and y1 or (y1 + y2) * 0.5)
			local d = group(ent, "snap", 1, "Line", { ZIndex = 2 })[1]
			d:set("From", Vector2.new(ox, oy))
			d:set("To", Vector2.new(cx, tyy))
			d:set("Thickness", 1)
			d:set("Color", base or S.snapC)
			d:set("Transparency", fade)
			d:show(true)
		else
			hideGroup(ent.g.snap)
		end
	end

	local function drawStep()
		if Core.dead or Gui._dead then return end
		if not S.enabled or not Core.camOk then
			if Core.anyDrawn then
				for _, ent in pairs(entities) do
					if ent.drawn then hideEnt(ent) end
				end
				Core.anyDrawn = false
			end
			return
		end
		local frame = Core.frame
		local list = Core.List
		for i = 1, #list do
			local ent = list[i]
			local ok, err = pcall(renderEnt, ent)
			if ok then
				ent.drawn, Core.anyDrawn = true, true
			else
				hideEnt(ent)
				logError("render " .. ent.key, err)
			end
		end
		for _, ent in pairs(entities) do
			if ent.drawn and ent.listFrame ~= frame then hideEnt(ent) end
		end
	end

	------------------------------------------------------------ выгрузка
	local M = { Version = "1.0.0", Core = Core }

	function Core.OnUnload(fn)
		Core.unloadHooks[#Core.unloadHooks + 1] = fn
	end

	function Core.Unload()
		if Core.dead then return end
		Core.dead = true
		for i = #Core.unloadHooks, 1, -1 do pcall(Core.unloadHooks[i]) end
		Core.unloadHooks = {}
		pcall(function() RunService:UnbindFromRenderStep("REMOTIO_ESP_SCAN") end)
		pcall(function() RunService:UnbindFromRenderStep("REMOTIO_ESP_DRAW") end)
		maid:Clean()
		for _, ent in pairs(entities) do destroyEnt(ent) end
		for d in pairs(liveDraws) do d:remove() end
		liveDraws = {}
		Core.List = {}
		if ENV.REMOTIO_ESP == M then ENV.REMOTIO_ESP = nil end
	end
	M.Unload = Core.Unload

	-- диагностика привязки ботов: сверь вывод с тем, что видишь в Workspace.BotRigs
	function M.DumpBots()
		local bots = RepStorage:FindFirstChild(GAME.BotsFolder)
		local roster = bots and bots:FindFirstChild(GAME.BotsRoster)
		if not roster then print("[REMOTIO ESP] ростер ботов не найден: ReplicatedStorage." .. GAME.BotsFolder .. "." .. GAME.BotsRoster); return end
		rebuildBotMap(os.clock())
		local folder = Workspace:FindFirstChild(GAME.BotRigsFolder)
		print(("[REMOTIO ESP] ростер: %d, Workspace.%s: %s"):format(#roster:GetChildren(), GAME.BotRigsFolder, folder and (#folder:GetChildren() .. " детей") or "нет"))
		if folder then
			for i, ch in ipairs(folder:GetChildren()) do
				if i > 8 then break end
				print(("  rig[%d] %s (%s)"):format(i, ch.Name, ch.ClassName))
			end
		end
		for _, cfg in ipairs(roster:GetChildren()) do
			local m = resolveBotModel(cfg)
			print(("  %s Name=%s Id=%s Team=%s Alive=%s -> %s"):format(cfg.Name, tostring(cfg:GetAttribute(GAME.BotAttrName)), tostring(cfg:GetAttribute(GAME.BotAttrId)),
				tostring(cfg:GetAttribute(GAME.BotAttrTeam)), tostring(cfg:GetAttribute(GAME.BotAttrAlive)), m and m:GetFullName() or "модель НЕ найдена"))
		end
	end

	------------------------------------------------------------ запуск
	local PRIO = Enum.RenderPriority.Camera.Value
	pcall(function() RunService:UnbindFromRenderStep("REMOTIO_ESP_SCAN") end)
	pcall(function() RunService:UnbindFromRenderStep("REMOTIO_ESP_DRAW") end)
	RunService:BindToRenderStep("REMOTIO_ESP_SCAN", PRIO + 1, function()
		local ok, err = pcall(scan)
		if not ok then logError("scan", err) end
	end)
	RunService:BindToRenderStep("REMOTIO_ESP_DRAW", PRIO + 2, function()
		local ok, err = pcall(drawStep)
		if not ok then logError("draw", err) end
	end)

	-- выключение ESP / смена критичных флагов: скрыть рисунки сразу, не дожидаясь кадра
	maid:Give(Gui:OnChanged("esp_enabled", function(v)
		if v ~= true and not Core.dead then
			for _, ent in pairs(entities) do
				if ent.drawn then hideEnt(ent) end
			end
			Core.anyDrawn = false
		end
	end))
	maid:Give(Gui:OnChanged("esp_box_style", function()
		-- при смене стиля рамки старые линии/квадраты не должны остаться на экране до следующего кадра
		for _, ent in pairs(entities) do
			hideGroup(ent.g.sqMain); hideGroup(ent.g.sqOut); hideGroup(ent.g.mainL); hideGroup(ent.g.outL)
		end
	end))

	ENV.REMOTIO_ESP = M
	maid:Give(Gui:OnUnload(Core.Unload))

	return M
	end,
	[ "World" ] = function(...)
	--[[
		REMOTIO PRODUCT  |  World module  |  Voxel War (PlaceId 78884249003161)
		Делает рабочей страницу Visual > World из ClickGui.lua.
		Встроен в bundle.lua, запускается ClickGui.

		Откуда данные (dump_voxelwar.txt, измерено): Lighting.Atmosphere / Grade / Bloom / SunRays / BlastExposure,
		Workspace.VoxelWorld, Workspace.PlayerSpawnPads (SpawnLocation), Workspace.BotRigs, команды Teams "Reds"/"Blues",
		атрибут персонажа Scoped, часть "Barrel" в персонаже, RemoteEvent HitConfirm.
		НЕ измерено (допущения, помечены в CFG): аргументы HitConfirm, пути гуманоидов ботов, TeamColor у SpawnLocation,
		то, как игра двигает камеру. World.Check() печатает, какие цели нашлись на этом запуске.
	]]

	local ENV
	do
		local ok, g = pcall(function() return getgenv() end)
		ENV = (ok and type(g) == "table") and g or _G
	end
	local Gui = ENV.REMOTIO_UI
	if type(Gui) ~= "table" or Gui._dead then
		error("[World] сначала запусти ClickGui.lua (getgenv().REMOTIO_UI не найден)", 0)
	end
	if type(ENV.REMOTIO_WORLD) == "table" and ENV.REMOTIO_WORLD.Unload then pcall(ENV.REMOTIO_WORLD.Unload) end

	local cloneref = ENV.cloneref or function(x) return x end
	local function svc(n)
		local ok, s = pcall(function() return cloneref(game:GetService(n)) end)
		return (ok and s) or game:GetService(n)
	end
	local Players, RunService, Lighting, UIS = svc("Players"), svc("RunService"), svc("Lighting"), svc("UserInputService")
	local Teams, TweenService, Debris, SoundService = svc("Teams"), svc("TweenService"), svc("Debris"), svc("SoundService")
	local ReplicatedStorage, CoreGui, HttpService = svc("ReplicatedStorage"), svc("CoreGui"), svc("HttpService")
	local LP = Players.LocalPlayer

	------------------------------------------------------------ config (всё, что зависит от билда/игры)
	local CFG = {
		PlaceId = 78884249003161,               -- measured: dump SESSION
		Atmosphere = "Atmosphere",              -- measured: Lighting children
		GradeEffect = "Grade",                  -- measured: ColorCorrectionEffect в Lighting
		BloomEffect = "Bloom",                  -- measured
		SunRaysEffect = "SunRays",              -- measured
		FlashEffects = { BlastExposure = true },-- measured имя; что это именно вспышка от взрыва, это ДОПУЩЕНИЕ
		WorldFolder = "VoxelWorld",             -- measured (Workspace top folder)
		WorldMaxChildren = 20000,               -- защита от зависания на миллионах вокселей (8.3M в дампе)
		WorldMaxParts = 120000,
		SpawnFolder = "PlayerSpawnPads",        -- measured
		TeamReds = "Reds",                      -- measured: Teams
		TeamBlues = "Blues",                    -- measured: Teams
		BotFolder = "BotRigs",                  -- measured имя папки; что гуманоиды ботов лежат в ней, ДОПУЩЕНИЕ
		HitRemote = "HitConfirm",               -- measured имя; смысл "мой выстрел попал", ДОПУЩЕНИЕ, аргументы неизвестны
		ScopedAttr = "Scoped",                  -- measured: атрибут Character
		MuzzlePart = "Barrel",                  -- measured: часть оружия в Character
		HitWindow = 0.4,                        -- сек: окно сопоставления HitConfirm и падения HP (эвристика)
		TracerInterval = 0.09,                  -- сек между трассерами при зажатой ЛКМ (НЕ откалибровано под темп стрельбы)
	}
	local SOUNDS = { -- rbxasset клиента, НЕ проверены на этом билде; при пустом звуке придёт уведомление
		Pop = "rbxasset://sounds/snap.mp3",
		Bell = "rbxasset://sounds/electronicpingshort.wav",
		Click = "rbxasset://sounds/clickfast.wav",
		Bonk = "rbxasset://sounds/impact_water.mp3",
	}

	------------------------------------------------------------ base
	local World = { Version = "1.0.0", LastHit = -1, LastHitArgs = nil }
	ENV.REMOTIO_WORLD = World
	local alive = true
	local BIND = "REMOTIO_WORLD_" .. HttpService:GenerateGUID(false):sub(1, 8)
	local conns, owned = {}, {}
	local fxSet = setmetatable({}, { __mode = "k" })
	local function bind(c) conns[#conns + 1] = c; return c end

	local errSeen = {}
	local function safe(name, fn, ...)
		local ok, err = pcall(fn, ...)
		if not ok and not errSeen[name] then
			errSeen[name] = true
			warn(("[REMOTIO World] %s: %s"):format(name, tostring(err)))
			pcall(Gui.Notify, Gui, "World: " .. name, "Ошибка, смотри консоль (F9).", 4, "bad")
		end
	end

	local function F(flag) return Gui.Flags[flag] end
	local function on(flag) return Gui.Flags[flag] == true end
	local function col(flag)
		local c, a = Gui:GetColor(flag)
		return c or Color3.new(1, 1, 1), a or 1
	end
	-- тумблер + необязательный бинд: Key="None" -> решает один тумблер
	local function keyed(toggle, keyFlag)
		if not on(toggle) then return false end
		local k = F(keyFlag)
		if type(k) ~= "table" or k.Key == "None" then return true end
		return Gui:IsActive(keyFlag)
	end

	------------------------------------------------------------ property holder (держим значение, помним оригинал игры)
	local frame = 0
	local held = {}
	local function near(a, b)
		if a == nil or b == nil then return false end
		local t = typeof(a)
		if t == "number" then return math.abs(a - b) < 1e-3 end
		if t == "Color3" then return math.abs(a.R - b.R) + math.abs(a.G - b.G) + math.abs(a.B - b.B) < 3e-3 end
		return a == b
	end
	local function getp(i, p) return i[p] end
	local function setp(i, p, v) i[p] = v end
	local function hold(inst, prop, want)
		if not inst or want == nil then return end
		local ok, cur = pcall(getp, inst, prop)
		if not ok then return end
		local rec = held[inst]
		if not rec then rec = {}; held[inst] = rec end
		local p = rec[prop]
		if not p then p = { orig = cur }; rec[prop] = p
		elseif not near(cur, p.last) then p.orig = cur end -- игра сама поменяла значение: это новый оригинал
		if not near(cur, want) then pcall(setp, inst, prop, want) end
		p.last, p.seen = want, frame
	end
	local function release(all)
		for inst, rec in pairs(held) do
			if not inst.Parent and not all then held[inst] = nil
			else
				for prop, p in pairs(rec) do
					if all or p.seen ~= frame then pcall(setp, inst, prop, p.orig); rec[prop] = nil end
				end
				if next(rec) == nil then held[inst] = nil end
			end
		end
	end

	local ecache = {}
	local function effect(class, name)
		local c = ecache[name]
		if c and c.Parent then return c end
		local e = Lighting:FindFirstChild(name)
		if not (e and e.ClassName == class) then
			e = Instance.new(class); e.Name = name; e.Enabled = false; e.Parent = Lighting
			owned[#owned + 1] = e
		end
		ecache[name] = e
		return e
	end

	------------------------------------------------------------ overlay (ScreenGui как в ClickGui)
	local Overlay = Instance.new("ScreenGui")
	Overlay.Name = HttpService:GenerateGUID(false); Overlay.ResetOnSpawn = false; Overlay.IgnoreGuiInset = true; Overlay.DisplayOrder = 9990
	do
		if ENV.protect_gui then pcall(ENV.protect_gui, Overlay) end
		local mounted = false
		if ENV.gethui then
			local ok, p = pcall(ENV.gethui)
			if ok and typeof(p) == "Instance" then Overlay.Parent = p; mounted = true end
		end
		if not mounted then pcall(function() Overlay.Parent = CoreGui end); mounted = Overlay.Parent == CoreGui end
		if not mounted then Overlay.Parent = LP:WaitForChild("PlayerGui", 10) end
	end
	local HLF = Instance.new("Folder") -- контейнер для Highlight
	HLF.Name = HttpService:GenerateGUID(false)
	HLF.Parent = Overlay.Parent

	local function fxParent() return workspace.CurrentCamera or workspace end
	local function trackFx(i, life) fxSet[i] = true; Debris:AddItem(i, life); return i end
	local function newPart(pos, color, size)
		local p = Instance.new("Part")
		p.Anchored, p.CanCollide, p.CanQuery, p.CanTouch, p.CastShadow = true, false, false, false, false
		p.Material, p.Color, p.Size, p.CFrame = Enum.Material.Neon, color, size, CFrame.new(pos)
		return p
	end

	------------------------------------------------------------ Lighting / Sky / Fog / Atmosphere
	local function stepLighting()
		local fb = on("world_fullbright")
		if fb then
			hold(Lighting, "Ambient", Color3.new(1, 1, 1)); hold(Lighting, "OutdoorAmbient", Color3.new(1, 1, 1))
			hold(Lighting, "GlobalShadows", false)
		else
			if on("world_ambient") then
				hold(Lighting, "Ambient", (col("world_ambient_color")))
				hold(Lighting, "OutdoorAmbient", (col("world_outdoor_color")))
			end
			if F("world_shadows") == false then hold(Lighting, "GlobalShadows", false) end
		end
		if on("world_bright_on") then hold(Lighting, "Brightness", F("world_brightness")) end
		if on("world_exp_on") then hold(Lighting, "ExposureCompensation", F("world_exposure")) end
		if on("world_clock") then hold(Lighting, "ClockTime", F("world_clock_time")) end

		local atmo = Lighting:FindFirstChildOfClass("Atmosphere")
		if on("world_fog") then
			local fs = F("world_fog_start") or 0
			local fc = col("world_fog_color")
			hold(Lighting, "FogColor", fc); hold(Lighting, "FogStart", fs)
			hold(Lighting, "FogEnd", math.max(F("world_fog_end") or 1000, fs + 1))
			if atmo then hold(atmo, "Color", fc) end -- при наличии Atmosphere туман рисует она (допущение)
		end
		if atmo then
			if on("world_sky") then hold(atmo, "Decay", (col("world_sky_color"))) end -- цвет неба через Decay (допущение)
			if on("world_atmo") then
				hold(atmo, "Density", F("world_atmo_density")); hold(atmo, "Haze", F("world_atmo_haze")); hold(atmo, "Glare", F("world_atmo_glare"))
			end
		end
	end

	------------------------------------------------------------ Post effects
	local function killFx(parent)
		for _, c in ipairs(parent:GetChildren()) do
			if c:IsA("BlurEffect") or c:IsA("DepthOfFieldEffect") or (c:IsA("ColorCorrectionEffect") and CFG.FlashEffects[c.Name]) then
				hold(c, "Enabled", false)
			end
		end
	end
	local function stepPost()
		if on("world_cc") then
			local e = effect("ColorCorrectionEffect", CFG.GradeEffect)
			hold(e, "Enabled", true); hold(e, "Saturation", F("world_cc_sat")); hold(e, "Contrast", F("world_cc_con"))
			hold(e, "TintColor", (col("world_cc_tint")))
		end
		if on("world_bloom") then
			local e = effect("BloomEffect", CFG.BloomEffect)
			hold(e, "Enabled", true); hold(e, "Intensity", F("world_bloom_int")); hold(e, "Size", F("world_bloom_size"))
		end
		if on("world_sunrays") then
			local e = effect("SunRaysEffect", CFG.SunRaysEffect)
			hold(e, "Enabled", true); hold(e, "Intensity", F("world_sunrays_int"))
		end
		if on("world_noblur") then
			killFx(Lighting)
			local cam = workspace.CurrentCamera
			if cam then killFx(cam) end
		end
	end

	------------------------------------------------------------ Camera: FOV / zoom / third person / no shake
	local fov = { cur = nil, last = nil, base = nil }
	local function stepFov(cam, dt)
		local zoom, custom = keyed("cam_zoom", "cam_zoom_key"), on("cam_fov_on")
		local ch = LP.Character
		local scoped = ch and ch:GetAttribute(CFG.ScopedAttr) == true
		local cur = cam.FieldOfView
		if fov.last == nil then fov.base, fov.cur = cur, cur
		elseif not near(cur, fov.last) then fov.base = cur end
		if (scoped and not zoom) or (not zoom and not custom and near(fov.cur, fov.base)) then fov.last = nil; return end
		local target
		if zoom then target = F("cam_zoom_fov") or 25
		elseif custom and not scoped then target = F("cam_fov") or 90
		else target = fov.base end
		if zoom or not custom then
			local s = math.clamp(F("cam_zoom_smooth") or 40, 1, 99) / 100 -- выше = плавнее
			fov.cur += (target - fov.cur) * (1 - s ^ (dt * 60))
			if math.abs(target - fov.cur) < 0.05 then fov.cur = target end
		else
			fov.cur = target
		end
		cam.FieldOfView = fov.cur
		fov.last = fov.cur
	end

	local tpParams, tpChar
	local function stepThirdPerson(cam)
		if not keyed("cam_tp", "cam_tp_key") then return end
		local ch = LP.Character
		if not ch or not ch:FindFirstChild("HumanoidRootPart") then return end
		if tpChar ~= ch then
			tpChar = ch
			tpParams = RaycastParams.new()
			tpParams.FilterType = Enum.RaycastFilterType.Exclude
			tpParams.FilterDescendantsInstances = { ch }
			tpParams.RespectCanCollide = true
		end
		local dist = F("cam_tp_dist") or 10
		local cf = cam.CFrame
		local hit = workspace:Raycast(cf.Position, -cf.LookVector * dist, tpParams)
		cam.CFrame = cf * CFrame.new(0, 0, hit and math.max(hit.Distance - 0.4, 0) or dist)
		for _, d in ipairs(ch:GetDescendants()) do
			if d:IsA("BasePart") and d.LocalTransparencyModifier ~= 0 then d.LocalTransparencyModifier = 0 end
		end
	end

	local function stepCamera(dt)
		local cam = workspace.CurrentCamera
		if not cam then return end
		stepFov(cam, dt)
		stepThirdPerson(cam)
		if on("cam_noshake") then -- убираем только Humanoid.CameraOffset; если игра трясёт иначе, см. рецепт в отчёте
			local ch = LP.Character
			local hum = ch and ch:FindFirstChildOfClass("Humanoid")
			if hum then hold(hum, "CameraOffset", Vector3.zero) end
		end
	end

	------------------------------------------------------------ Spawns highlight
	local spawnHL, spawnWarned, spawnAcc = {}, {}, 0
	local SPAWN_TEAMS = {
		{ CFG.TeamReds, "world_spawn_reds", "world_spawn_reds_c" },
		{ CFG.TeamBlues, "world_spawn_blues", "world_spawn_blues_c" },
	}
	local function stepSpawns(dt)
		spawnAcc += dt
		if spawnAcc < 0.5 then return end
		spawnAcc = 0
		local pads = workspace:FindFirstChild(CFG.SpawnFolder)
		local want = {}
		for _, t in ipairs(SPAWN_TEAMS) do
			if pads and on(t[2]) then
				local team, n = Teams:FindFirstChild(t[1]), 0
				local c, a = col(t[3])
				if team then
					for _, pad in ipairs(pads:GetChildren()) do
						if pad:IsA("SpawnLocation") and not pad.Neutral and pad.TeamColor == team.TeamColor then
							want[pad] = { c, a }; n += 1
						end
					end
				end
				if n == 0 and not spawnWarned[t[1]] then
					spawnWarned[t[1]] = true
					Gui:Notify("World", "Spawns " .. t[1] .. ": пады с TeamColor команды не найдены (возможно Neutral).", 5, "bad")
				end
			else
				spawnWarned[t[1]] = nil
			end
		end
		for pad, v in pairs(want) do
			local h = spawnHL[pad]
			if not h or not h.Parent then
				h = Instance.new("Highlight")
				h.Adornee, h.DepthMode, h.OutlineTransparency, h.Parent = pad, Enum.HighlightDepthMode.AlwaysOnTop, 0, HLF
				spawnHL[pad] = h
			end
			h.FillColor, h.OutlineColor, h.FillTransparency = v[1], v[1], 1 - v[2]
		end
		for pad, h in pairs(spawnHL) do
			if not want[pad] then pcall(h.Destroy, h); spawnHL[pad] = nil end
		end
	end

	------------------------------------------------------------ World transparency (VoxelWorld)
	local wt = { tracked = setmetatable({}, { __mode = "k" }), conn = nil, level = 0, token = 0, want = 0, applied = 0, last = 0 }
	local function wtSet(p, v) pcall(setp, p, "LocalTransparencyModifier", v) end
	local function wtApply(v)
		if v <= 0 then
			wt.token += 1
			if wt.conn then wt.conn:Disconnect(); wt.conn = nil end
			for p in pairs(wt.tracked) do wtSet(p, 0) end
			table.clear(wt.tracked); wt.level = 0
			return
		end
		wt.level = v
		if wt.conn then for p in pairs(wt.tracked) do wtSet(p, v) end return end
		local root = workspace:FindFirstChild(CFG.WorldFolder)
		if not root then Gui:Notify("World", "Workspace." .. CFG.WorldFolder .. " не найден.", 4, "bad"); Gui:Set("world_transp", 0); return end
		if #root:GetChildren() > CFG.WorldMaxChildren then
			Gui:Notify("World", "VoxelWorld слишком большой для World Transparency.", 5, "bad"); Gui:Set("world_transp", 0); return
		end
		wt.token += 1
		local tok = wt.token
		wt.conn = root.DescendantAdded:Connect(function(d)
			if d:IsA("BasePart") then wt.tracked[d] = true; wtSet(d, wt.level) end
		end)
		task.spawn(function()
			local list = root:GetDescendants()
			if #list > CFG.WorldMaxParts then
				Gui:Notify("World", "VoxelWorld: " .. #list .. " инстансов, лимит " .. CFG.WorldMaxParts .. ".", 5, "bad")
				Gui:Set("world_transp", 0); return
			end
			for i, d in ipairs(list) do
				if tok ~= wt.token then return end
				if d:IsA("BasePart") then wt.tracked[d] = true; wtSet(d, wt.level) end
				if i % 3000 == 0 then task.wait() end
			end
		end)
	end
	local function stepTransp(now)
		if wt.want ~= wt.applied and now - wt.last > 0.15 then
			wt.applied, wt.last = wt.want, now
			wtApply(wt.applied)
		end
	end

	------------------------------------------------------------ Effects: hit marker / sound / damage numbers / kill fx / tracers
	local HM = Instance.new("Frame")
	HM.AnchorPoint, HM.Position, HM.Size, HM.BackgroundTransparency, HM.Visible = Vector2.new(0.5, 0.5), UDim2.fromScale(0.5, 0.5), UDim2.fromOffset(40, 40), 1, false
	HM.Parent = Overlay
	local HMB, hmToken = {}, 0
	for _, d in ipairs({ { 1, -1, 45 }, { -1, 1, 45 }, { 1, 1, -45 }, { -1, -1, -45 } }) do
		local f = Instance.new("Frame")
		f.AnchorPoint, f.BorderSizePixel, f.Size, f.Rotation = Vector2.new(0.5, 0.5), 0, UDim2.fromOffset(2, 9), d[3]
		f.Position = UDim2.new(0.5, d[1] * 10, 0.5, d[2] * 10)
		f.Parent = HM
		HMB[#HMB + 1] = f
	end
	local function hitMarker()
		hmToken += 1
		local tok, c = hmToken, col("fx_hit_color")
		HM.Visible = true
		for _, f in ipairs(HMB) do
			f.BackgroundColor3, f.BackgroundTransparency = c, 0
			TweenService:Create(f, TweenInfo.new(0.3), { BackgroundTransparency = 1 }):Play()
		end
		task.delay(0.32, function() if tok == hmToken then HM.Visible = false end end)
	end

	local soundWarned = {}
	local function hitSound()
		local name = F("fx_hit_sound")
		local id = name and SOUNDS[name]
		if not id then return end
		local s = Instance.new("Sound")
		s.SoundId, s.Volume, s.Parent = id, (F("fx_hit_vol") or 50) / 100, SoundService
		s:Play()
		Debris:AddItem(s, 3)
		task.delay(1, function()
			if s.Parent and s.TimeLength == 0 and not soundWarned[name] then
				soundWarned[name] = true
				Gui:Notify("World", "Звук '" .. name .. "' не загрузился (поправь SOUNDS в World.lua).", 5, "bad")
			end
		end)
	end

	local nums = {}
	local function dmgNumber(pos, amount)
		local l = Instance.new("TextLabel")
		l.AnchorPoint, l.Size, l.Font, l.TextSize = Vector2.new(0.5, 0.5), UDim2.fromOffset(80, 22), Enum.Font.GothamBold, 18
		l.BackgroundTransparency, l.TextStrokeTransparency, l.TextColor3 = 1, 0.5, (col("fx_dmg_color"))
		l.Text = tostring(math.floor(amount + 0.5))
		l.Parent = Overlay
		nums[#nums + 1] = { l = l, pos = pos, t = os.clock() }
	end
	local function stepNums(now)
		local cam = workspace.CurrentCamera
		for i = #nums, 1, -1 do
			local n, e = nums[i], now - nums[i].t
			if e > 0.9 or not cam then
				n.l:Destroy(); table.remove(nums, i)
			else
				local v, vis = cam:WorldToViewportPoint(n.pos + Vector3.new(0, 1.5 + e * 3, 0))
				n.l.Visible, n.l.Position, n.l.TextTransparency = vis, UDim2.fromOffset(v.X, v.Y), (e / 0.9) ^ 2
			end
		end
	end

	local function tween(i, t, props) TweenService:Create(i, TweenInfo.new(t, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), props):Play() end
	local function killEffect(kind, pos)
		local c = col("fx_hit_color")
		if kind == "Neon Burst" then
			local p = newPart(pos, c, Vector3.one); p.Shape = Enum.PartType.Ball
			p.Parent = fxParent(); trackFx(p, 1)
			tween(p, 0.5, { Size = Vector3.one * 14, Transparency = 1 })
		elseif kind == "Lightning" then
			local top, pts, N = pos + Vector3.new(0, 70, 0), {}, 9
			for i = 0, N do
				local j = (i == 0 or i == N) and 0 or 3.5
				pts[i + 1] = top:Lerp(pos, i / N) + Vector3.new((math.random() - 0.5) * 2 * j, 0, (math.random() - 0.5) * 2 * j)
			end
			for i = 1, N do
				local a, b = pts[i], pts[i + 1]
				local seg = newPart(a:Lerp(b, 0.5), c, Vector3.new(0.35, 0.35, (b - a).Magnitude))
				seg.CFrame = CFrame.lookAt(a:Lerp(b, 0.5), b)
				seg.Parent = fxParent(); trackFx(seg, 0.6)
				tween(seg, 0.4, { Transparency = 1 })
			end
		elseif kind == "Confetti" then
			local p = newPart(pos + Vector3.new(0, 2, 0), c, Vector3.one); p.Transparency = 1
			local e = Instance.new("ParticleEmitter")
			e.Rate, e.Lifetime, e.Speed, e.SpreadAngle = 0, NumberRange.new(1.2, 2), NumberRange.new(18, 34), Vector2.new(60, 60)
			e.Acceleration, e.Size, e.LightEmission = Vector3.new(0, -45, 0), NumberSequence.new(0.5), 0.4
			e.Rotation, e.RotSpeed = NumberRange.new(0, 360), NumberRange.new(-200, 200)
			e.Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 80, 120)), ColorSequenceKeypoint.new(0.33, Color3.fromRGB(255, 220, 90)),
				ColorSequenceKeypoint.new(0.66, Color3.fromRGB(90, 220, 255)), ColorSequenceKeypoint.new(1, Color3.fromRGB(170, 110, 255)),
			})
			e.Parent = p; p.Parent = fxParent(); trackFx(p, 2.5)
			e:Emit(70)
		end
	end

	-- HitConfirm -> попадание; падение HP чужого гуманоида в окне HitWindow -> урон/килл. Эвристика, не данные игры.
	local hitT, hitUsed, drops = -1, true, {}
	local function credit(d)
		if on("fx_dmg") then dmgNumber(d.pos, d.amount) end
		local k = F("fx_kill")
		if d.dead and k and k ~= "None" then killEffect(k, d.pos) end
	end
	local function matchHit()
		local now = os.clock()
		for i = #drops, 1, -1 do if now - drops[i].t > CFG.HitWindow then table.remove(drops, i) end end
		local cam = workspace.CurrentCamera
		if hitUsed or now - hitT > CFG.HitWindow or #drops == 0 or not cam then return end
		local center, best, bd = cam.ViewportSize / 2, nil, nil
		for _, d in ipairs(drops) do
			local v, vis = cam:WorldToViewportPoint(d.pos)
			if vis then
				local m = (Vector2.new(v.X, v.Y) - center).Magnitude
				if not bd or m < bd then best, bd = d, m end
			end
		end
		if not best then return end
		hitUsed = true
		table.remove(drops, table.find(drops, best))
		credit(best)
	end
	local function onHit()
		hitT, hitUsed, World.LastHit = os.clock(), false, os.clock()
		if on("fx_hit") then hitMarker() end
		hitSound()
		matchHit()
	end

	local hum = setmetatable({}, { __mode = "k" })
	local function trackHum(h)
		if hum[h] then return end
		local rec = { hp = h.Health }
		hum[h] = rec
		rec.c = h.HealthChanged:Connect(function(nv)
			local old = rec.hp
			rec.hp = nv
			if nv >= old or (LP.Character and h:IsDescendantOf(LP.Character)) then return end
			local m = h.Parent
			local root = m and (m:FindFirstChild("Head") or m:FindFirstChild("HumanoidRootPart"))
			if not root then return end
			drops[#drops + 1] = { t = os.clock(), amount = old - nv, dead = nv <= 0, pos = root.Position }
			matchHit()
		end)
	end
	local function watchPlayer(p)
		if p == LP then return end
		local function onChar(ch) task.spawn(function() local h = ch:WaitForChild("Humanoid", 5); if h then trackHum(h) end end) end
		bind(p.CharacterAdded:Connect(onChar))
		if p.Character then onChar(p.Character) end
	end

	local fireHeld, lastTracer = false, 0
	local function tracer()
		local ch, cam = LP.Character, workspace.CurrentCamera
		local h = ch and ch:FindFirstChildOfClass("Humanoid")
		if not h or h.Health <= 0 or not cam then return end
		local muzzle = ch:FindFirstChild(CFG.MuzzlePart, true) or ch:FindFirstChild("Handle")
		if not muzzle then return end
		local rp = RaycastParams.new()
		rp.FilterType, rp.FilterDescendantsInstances = Enum.RaycastFilterType.Exclude, { ch }
		local o, dir = cam.CFrame.Position, cam.CFrame.LookVector * 1000
		local r = workspace:Raycast(o, dir, rp)
		local a, b = muzzle.Position, r and r.Position or (o + dir)
		local w = (F("fx_tracer_width") or 2) * 0.05
		local p = newPart(a:Lerp(b, 0.5), (col("fx_tracer_color")), Vector3.new(w, w, (b - a).Magnitude))
		p.CFrame = CFrame.lookAt(a:Lerp(b, 0.5), b)
		local life = F("fx_tracer_life") or 1
		p.Parent = fxParent(); trackFx(p, life + 0.5)
		tween(p, life, { Transparency = 1 })
	end
	local function stepFx(now)
		stepNums(now)
		if fireHeld and on("fx_tracer") and not Gui.Open and now - lastTracer >= CFG.TracerInterval then
			lastTracer = now
			tracer()
		end
	end
	bind(UIS.InputBegan:Connect(function(i, gp)
		if gp or Gui.Open or i.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
		fireHeld = true
		if on("fx_tracer") then lastTracer = os.clock(); safe("tracer", tracer) end
	end))
	bind(UIS.InputEnded:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 then fireHeld = false end
	end))

	------------------------------------------------------------ main loop / unload
	local function step(dt)
		if not alive then return end
		frame += 1
		local now = os.clock()
		safe("lighting", stepLighting)
		safe("post effects", stepPost)
		safe("camera", stepCamera, dt)
		safe("spawns", stepSpawns, dt)
		safe("world transparency", stepTransp, now)
		safe("effects", stepFx, now)
		release(false)
	end
	RunService:BindToRenderStep(BIND, Enum.RenderPriority.Last.Value, step)

	function World.Unload()
		if not alive then return end
		alive = false
		pcall(function() RunService:UnbindFromRenderStep(BIND) end)
		release(true)
		for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
		for _, rec in pairs(hum) do pcall(function() rec.c:Disconnect() end) end
		wtApply(0)
		for _, h in pairs(spawnHL) do pcall(h.Destroy, h) end
		for i in pairs(fxSet) do pcall(i.Destroy, i) end
		for _, e in ipairs(owned) do pcall(e.Destroy, e) end
		pcall(Overlay.Destroy, Overlay); pcall(HLF.Destroy, HLF)
		if ENV.REMOTIO_WORLD == World then ENV.REMOTIO_WORLD = nil end
	end

	function World.Check()
		local function ok(v) return v and "ok" or "MISSING" end
		local rs = ReplicatedStorage:FindFirstChild(CFG.HitRemote, true)
		local line = ("Atmosphere=%s Grade=%s Bloom=%s SunRays=%s VoxelWorld=%s SpawnPads=%s BotRigs=%s HitConfirm=%s Reds=%s Blues=%s"):format(
			ok(Lighting:FindFirstChildOfClass("Atmosphere")), ok(Lighting:FindFirstChild(CFG.GradeEffect)), ok(Lighting:FindFirstChild(CFG.BloomEffect)),
			ok(Lighting:FindFirstChild(CFG.SunRaysEffect)), ok(workspace:FindFirstChild(CFG.WorldFolder)), ok(workspace:FindFirstChild(CFG.SpawnFolder)),
			ok(workspace:FindFirstChild(CFG.BotFolder)), ok(rs and rs:IsA("RemoteEvent")), ok(Teams:FindFirstChild(CFG.TeamReds)), ok(Teams:FindFirstChild(CFG.TeamBlues)))
		print("[REMOTIO World] targets: " .. line)
		return line
	end

	------------------------------------------------------------ wiring
	Gui:OnUnload(World.Unload)
	Gui:OnChanged("world_transp", function(v) wt.want = (tonumber(v) or 0) / 100 end, true)

	do -- источники HP и HitConfirm
		for _, p in ipairs(Players:GetPlayers()) do watchPlayer(p) end
		bind(Players.PlayerAdded:Connect(watchPlayer))
		local bots = workspace:FindFirstChild(CFG.BotFolder)
		if bots then
			for _, d in ipairs(bots:GetDescendants()) do if d:IsA("Humanoid") then trackHum(d) end end
			bind(bots.DescendantAdded:Connect(function(d) if d:IsA("Humanoid") then trackHum(d) end end))
		end
		local hr = ReplicatedStorage:FindFirstChild(CFG.HitRemote, true)
		if hr and hr:IsA("RemoteEvent") then
			bind(hr.OnClientEvent:Connect(function(...) World.LastHitArgs = table.pack(...); onHit() end))
		else
			Gui:Notify("World", CFG.HitRemote .. " не найден: hit marker/sound/damage/kill выключены.", 5, "bad")
		end
	end

	if game.PlaceId ~= CFG.PlaceId then Gui:Notify("World", "PlaceId не совпал: модуль писался под Voxel War.", 5, "bad") end
	World.Check()
	Gui:Notify("World", "Модуль World загружен.", 3, "good")
	return World
	end,
	[ "Aim" ] = function(...)
	--[[
		REMOTIO PRODUCT  |  Aim module  |  Voxel War (PlaceId 78884249003161)
		Делает рабочей страницу Combat > Aim: Aim Assist, Target Checks, FOV Circle, Target Indicator.
		Грузится из ClickGui (имя "Aim" в списке модулей) или вручную после ClickGui.

		Как целится: после камеры игры (RenderPriority.Last) поворачивает Camera.CFrame к точке цели.
		Не измерено на билде: читает ли игра направление выстрела из камеры (проверить стрельбой),
		лежат ли боты в workspace.BotRigs как Model с Humanoid (допущение), ClassName/семантика атрибута Protected (измерено имя).
		Рисование (FOV, линия, инфо) идёт через Drawing API (его уже использует ESP). Без Drawing работают только аим и Highlight.
	]]

	local ENV
	do
		local ok, g = pcall(function() return getgenv() end)
		ENV = (ok and type(g) == "table") and g or _G
	end
	local Gui = (...) or ENV.REMOTIO_UI
	if type(Gui) ~= "table" or Gui._dead then
		error("[Aim] сначала запусти ClickGui.lua (REMOTIO_UI не найден)", 0)
	end
	if type(ENV.REMOTIO_AIM) == "table" and ENV.REMOTIO_AIM.Unload then pcall(ENV.REMOTIO_AIM.Unload) end

	local cloneref = ENV.cloneref or function(x) return x end
	local function svc(n)
		local ok, s = pcall(function() return cloneref(game:GetService(n)) end)
		return (ok and s) or game:GetService(n)
	end
	local Players, RunService, UIS, HttpService = svc("Players"), svc("RunService"), svc("UserInputService"), svc("HttpService")
	local CoreGui = svc("CoreGui")
	local LP = Players.LocalPlayer
	local DrawingLib = ENV.Drawing or Drawing

	------------------------------------------------------------ config (данные игры, источник в комментариях)
	local CFG = {
		BotFolder = "BotRigs",            -- measured: top folder Workspace; что боты лежат в нём (Model с Humanoid), ДОПУЩЕНИЕ
		ProtectedAttr = "Protected",      -- measured: атрибут персонажа (spawn protection), семантика допущение
		IgnoreFolders = { "VoxelFireFX", "SniperRounds", "VoxelFalling", "VoxelLoose", "VoxelGrenades", "VoxelChips", "GroundMarks", "VoxelBombs" }, -- measured: эффекты/мусор, не должны блокировать луч
		MaxVelocity = 120,                -- предел скорости для предсказания, st/s
	}
	local PARTS = { -- R15, measured: список частей в дампе
		Head = { "Head" }, UpperTorso = { "UpperTorso" }, LowerTorso = { "LowerTorso" }, HumanoidRootPart = { "HumanoidRootPart" },
		Arms = { "RightUpperArm", "LeftUpperArm", "RightLowerArm", "LeftLowerArm" },
		Legs = { "RightUpperLeg", "LeftUpperLeg", "RightLowerLeg", "LeftLowerLeg" },
	}
	local BODY = { "Head", "UpperTorso", "LowerTorso", "HumanoidRootPart", "RightUpperArm", "LeftUpperArm", "RightLowerArm", "LeftLowerArm", "RightUpperLeg", "LeftUpperLeg", "RightLowerLeg", "LeftLowerLeg" }
	local FALLBACK_ORDER = { "Head", "UpperTorso", "LowerTorso", "HumanoidRootPart", "Arms", "Legs" }
	local RANDOM_SET = { "Head", "UpperTorso", "LowerTorso", "HumanoidRootPart" }

	------------------------------------------------------------ base
	local Aim = { Version = "1.0.0" }
	ENV.REMOTIO_AIM = Aim
	local alive = true
	local BIND = "REMOTIO_AIM_" .. HttpService:GenerateGUID(false):sub(1, 8)
	local errSeen = {}
	local function safe(name, fn, ...)
		local ok, err = pcall(fn, ...)
		if not ok and not errSeen[name] then
			errSeen[name] = true
			warn(("[REMOTIO Aim] %s: %s"):format(name, tostring(err)))
			pcall(Gui.Notify, Gui, "Aim: " .. name, "Ошибка, смотри консоль (F9).", 4, "bad")
		end
	end
	local function F(flag) return Gui.Flags[flag] end
	local function on(flag) return Gui.Flags[flag] == true end
	local function col(flag)
		local c, a = Gui:GetColor(flag)
		return c or Color3.new(1, 1, 1), a or 1
	end
	local function aimActive()
		if not on("aim_enabled") then return false end
		local k = F("aim_key")
		if type(k) ~= "table" or k.Key == "None" then return true end
		return Gui:IsActive("aim_key")
	end

	------------------------------------------------------------ drawing / highlight
	local drawn = {}
	local function draw(class, props)
		if not DrawingLib then return nil end
		local ok, o = pcall(DrawingLib.new, class)
		if not ok or not o then return nil end
		for k, v in pairs(props) do pcall(function() o[k] = v end) end
		drawn[#drawn + 1] = o
		return o
	end
	local fovLine = draw("Circle", { Visible = false, Filled = false })
	local fovFill = draw("Circle", { Visible = false, Filled = true })
	local tgtLine = draw("Line", { Visible = false })
	local tgtText = draw("Text", { Visible = false, Center = true, Outline = true, Size = 14 })
	if not DrawingLib then Gui:Notify("Aim", "Drawing API не найден: FOV/линия/инфо отключены.", 5, "bad") end

	local HL = Instance.new("Highlight")
	HL.Name = HttpService:GenerateGUID(false)
	HL.DepthMode, HL.OutlineTransparency, HL.Enabled = Enum.HighlightDepthMode.AlwaysOnTop, 0, false
	do
		local mounted = false
		if ENV.gethui then
			local ok, p = pcall(ENV.gethui)
			if ok and typeof(p) == "Instance" then HL.Parent = p; mounted = true end
		end
		if not mounted then pcall(function() HL.Parent = CoreGui end) end
	end

	------------------------------------------------------------ targets
	local rnd = setmetatable({}, { __mode = "k" })
	local st = { cur = nil, switchT = 0, released = false, seed = math.random() * 100 }

	local function expand(m, group)
		local out = {}
		for _, n in ipairs(PARTS[group]) do
			local p = m:FindFirstChild(n)
			if p and p:IsA("BasePart") then out[#out + 1] = p end
		end
		return out
	end

	local function primaryPart(m, ctx)
		local h = F("aim_hitbox") or "Head"
		if h == "Closest Part" then
			local best, bd
			for _, n in ipairs(BODY) do
				local p = m:FindFirstChild(n)
				if p and p:IsA("BasePart") then
					local v, vis = ctx.cam:WorldToViewportPoint(p.Position)
					if vis then
						local d = (Vector2.new(v.X, v.Y) - ctx.center).Magnitude
						if not bd or d < bd then best, bd = p, d end
					end
				end
			end
			return best
		end
		if h == "Random" then
			h = rnd[m]
			if not h then h = RANDOM_SET[math.random(#RANDOM_SET)]; rnd[m] = h end
		end
		local p = m:FindFirstChild(h)
		return (p and p:IsA("BasePart")) and p or nil
	end

	local function teamOk(c)
		local pl = c.player
		if not pl then return true end -- бот без Player: признак команды неизвестен, фильтры команд не применяются
		local mine, theirs = LP.Team, pl.Team
		if on("aim_teamcheck") and mine ~= nil and theirs == mine then return false end
		local allowed = F("aim_teams")
		if type(allowed) == "table" and not allowed[theirs and theirs.Name or "Neutral"] then return false end
		return true
	end

	local function visible(m, point, ctx)
		if F("aim_vismethod") == "Camera Occlusion" then
			local ign = table.clone(ctx.ignore)
			ign[#ign + 1] = m
			return #ctx.cam:GetPartsObscuringTarget({ point }, ign) == 0
		end
		local r = workspace:Raycast(ctx.origin, point - ctx.origin, ctx.rp)
		return r == nil or r.Instance:IsDescendantOf(m)
	end

	local function predicted(p, root)
		local ms = F("aim_predict") or 0
		if ms <= 0 then return p.Position end
		local v = root.AssemblyLinearVelocity
		if v.Magnitude > CFG.MaxVelocity then v = v.Unit * CFG.MaxVelocity end
		return p.Position + v * (ms / 1000)
	end

	-- Возвращает таблицу цели или nil. ignoreFov: для sticky-цели.
	local function eval(c, ctx, ignoreFov)
		local m = c.model
		if not m or not m.Parent then return nil end
		local hum, root = m:FindFirstChildOfClass("Humanoid"), m:FindFirstChild("HumanoidRootPart")
		if not hum or not root then return nil end
		if on("aim_ignoredead") and hum.Health <= 0 then return nil end
		if on("aim_ignoreff") and (m:FindFirstChildOfClass("ForceField") or m:GetAttribute(CFG.ProtectedAttr) == true) then return nil end
		if hum.MaxHealth > 0 and hum.Health / hum.MaxHealth * 100 < (F("aim_minhp") or 0) then return nil end
		if not teamOk(c) then return nil end
		local dist = (root.Position - ctx.origin).Magnitude
		if dist > (F("aim_distance") or 500) then return nil end

		local primary, multi = primaryPart(m, ctx), F("aim_vismethod") == "Raycast (Multi)"
		local list = {}
		if primary then list[1] = primary end
		if not primary or multi then
			local fb = F("aim_fallback")
			if type(fb) == "table" then
				for _, g in ipairs(FALLBACK_ORDER) do
					if fb[g] then
						for _, p in ipairs(expand(m, g)) do if p ~= primary then list[#list + 1] = p end end
					end
				end
			end
		end
		local fov, check = F("aim_fov") or 120, on("aim_vischeck")
		for _, p in ipairs(list) do
			local pt = predicted(p, root)
			local v, vis = ctx.cam:WorldToViewportPoint(pt)
			if vis then
				local sd = (Vector2.new(v.X, v.Y) - ctx.center).Magnitude
				if (ignoreFov or sd <= fov) and (not check or visible(m, pt, ctx)) then
					return { c = c, model = m, hum = hum, part = p, point = pt, screen = Vector2.new(v.X, v.Y), sd = sd, dist = dist }
				end
			end
		end
		return nil
	end

	-- Боты: любой Model с Humanoid внутри workspace.BotRigs (на любой глубине) и не-игровые Model с Humanoid прямо в workspace.
	-- Структура BotRigs в дампе не показана, поэтому поиск по Humanoid, а не по именам. Список обновляется раз в 0.5 с.
	local botCache, botSet, botT = {}, {}, -1
	local function refreshBots(now)
		if now - botT < 0.5 then return end
		botT = now
		table.clear(botCache); table.clear(botSet)
		local function add(m)
			if m and m:IsA("Model") and not botSet[m] and m ~= LP.Character and m:FindFirstChildOfClass("Humanoid") then
				botSet[m] = true; botCache[#botCache + 1] = m
			end
		end
		local folder = workspace:FindFirstChild(CFG.BotFolder)
		if folder then
			for _, d in ipairs(folder:GetDescendants()) do
				if d:IsA("Humanoid") then add(d.Parent) end
			end
		end
		for _, m in ipairs(workspace:GetChildren()) do
			if m:IsA("Model") and not Players:GetPlayerFromCharacter(m) then add(m) end
		end
	end

	local function eachCandidate(fn)
		local types = F("aim_targets")
		if type(types) ~= "table" then return end
		refreshBots(os.clock())
		if types.Players then
			for _, pl in ipairs(Players:GetPlayers()) do
				local ch = pl.Character
				if pl ~= LP and ch and not botSet[ch] then fn({ model = ch, player = pl }) end
			end
		end
		if types.Bots then
			for _, m in ipairs(botCache) do fn({ model = m, player = Players:GetPlayerFromCharacter(m), bot = true }) end
		end
	end

	-- Диагностика ботов (только вручную): getgenv().REMOTIO_AIM.InspectBots() -> консоль + уведомление.
	function Aim.InspectBots()
		botT = -1
		refreshBots(os.clock())
		local lines = {}
		for _, m in ipairs(botCache) do
			local h = m:FindFirstChildOfClass("Humanoid")
			local attrs = {}
			for k, v in pairs(m:GetAttributes()) do attrs[#attrs + 1] = k .. "=" .. tostring(v) end
			lines[#lines + 1] = ("bot %s | HP %s | player=%s | %s"):format(m:GetFullName(), h and math.floor(h.Health) or "?",
				tostring(Players:GetPlayerFromCharacter(m)), table.concat(attrs, ", "))
		end
		lines[#lines + 1] = "bots found: " .. #botCache
		for _, l in ipairs(lines) do print("[REMOTIO Aim] " .. l) end
		pcall(Gui.Notify, Gui, "Aim", "Ботов найдено: " .. #botCache, 4, #botCache > 0 and "good" or "bad")
		return #botCache
	end

	local function score(t)
		local sel = F("aim_select")
		if sel == "Closest Distance" then return t.dist end
		if sel == "Lowest Health" then return t.hum.Health + t.sd * 1e-4 end
		if sel == "Highest Health" then return -t.hum.Health + t.sd * 1e-4 end
		return t.sd
	end

	local function pickBest(ctx)
		local best, bs
		eachCandidate(function(c)
			local t = eval(c, ctx, false)
			if t then
				local s = score(t)
				if not bs or s < bs then best, bs = t, s end
			end
		end)
		return best
	end

	------------------------------------------------------------ aiming
	local function aimAt(cam, t, dt, now)
		local o, look = cam.CFrame.Position, cam.CFrame.LookVector
		local pt = t.point
		if on("aim_humanize") then
			local amt = (F("aim_humanize_amt") or 0) / 100
			local nx, ny = math.noise(now * 1.3, st.seed, 0), math.noise(now * 1.1, st.seed + 10, 0)
			pt += (cam.CFrame.RightVector * nx + cam.CFrame.UpVector * ny) * (pt - o).Magnitude * 0.06 * amt
		end
		local dir = (pt - o).Unit
		if t.sd <= (F("aim_deadzone") or 0) then return end
		local ang = math.deg(math.acos(math.clamp(look:Dot(dir), -1, 1)))
		local mode = F("aim_mode")
		local sm = math.clamp((F("aim_smooth") or 35) / 100, 0.01, 0.99) -- выше = плавнее
		local str = math.clamp((F("aim_strength") or 70) / 100, 0.01, 1)
		local newLook
		if mode == "Snap" then
			newLook = dir
		elseif mode == "Linear" then
			local step = (1 - sm) * 8 * str * (dt * 60) -- градусов за кадр при 60 fps, не откалибровано
			newLook = (ang <= step or ang < 1e-3) and dir or look:Lerp(dir, step / ang)
		else
			local a = (1 - sm ^ (dt * 60)) * str
			if mode == "Ease Out" then a *= 0.35 + 0.65 * math.clamp(ang / 10, 0, 1) end
			newLook = look:Lerp(dir, math.clamp(a, 0, 1))
		end
		if newLook.Magnitude < 1e-3 then newLook = dir end
		cam.CFrame = CFrame.lookAt(o, o + newLook.Unit)
	end

	------------------------------------------------------------ overlay
	local function fovCenter(cam)
		if on("aim_fov_follow") then return UIS:GetMouseLocation() end
		return cam.ViewportSize / 2
	end

	local function drawFov(cam, now, locked)
		local show = on("aim_enabled") and on("aim_fov_show")
		if fovLine then fovLine.Visible = show end
		if fovFill then fovFill.Visible = show and on("aim_fov_fill") end
		if not show then return end
		local c, a = col("aim_fov_color")
		local center = fovCenter(cam)
		local r = (F("aim_fov") or 120) * ((locked and on("aim_fov_pulse")) and (1 + 0.03 * math.sin(now * 8)) or 1)
		local sides = F("aim_fov_sides") or 64
		if fovLine then
			fovLine.Position, fovLine.Radius, fovLine.Color, fovLine.Transparency = center, r, c, a
			fovLine.Thickness, fovLine.NumSides = F("aim_fov_thick") or 1, sides
		end
		if fovFill then
			fovFill.Position, fovFill.Radius, fovFill.Color, fovFill.NumSides = center, r, c, sides
			fovFill.Transparency = (F("aim_fov_fill_op") or 12) / 100
		end
	end

	local function hideIndicator()
		HL.Enabled, HL.Adornee = false, nil
		if tgtLine then tgtLine.Visible = false end
		if tgtText then tgtText.Visible = false end
	end

	local function drawIndicator(cam, t)
		if on("aim_ind_hl") then
			local c, a = col("aim_ind_hl_color")
			HL.Adornee, HL.FillColor, HL.OutlineColor, HL.FillTransparency, HL.Enabled = t.model, c, c, 1 - a, true
		else
			HL.Enabled, HL.Adornee = false, nil
		end
		local center = fovCenter(cam)
		if tgtLine then
			tgtLine.Visible = on("aim_ind_line")
			if tgtLine.Visible then
				local c, a = col("aim_ind_line_color")
				tgtLine.From, tgtLine.To, tgtLine.Color, tgtLine.Transparency, tgtLine.Thickness = center, t.screen, c, a, 1.5
			end
		end
		if tgtText then
			tgtText.Visible = on("aim_ind_info")
			if tgtText.Visible then
				local vp, pos = cam.ViewportSize, F("aim_ind_pos")
				tgtText.Position = (pos == "Under Crosshair" and center + Vector2.new(0, 45))
					or (pos == "Left Side" and Vector2.new(center.X - 190, center.Y))
					or (pos == "Right Side" and Vector2.new(center.X + 190, center.Y))
					or Vector2.new(vp.X / 2, 70)
				tgtText.Color = Color3.new(1, 1, 1)
				tgtText.Text = ("%s | HP %d/%d | %d st | %s"):format(t.c.player and t.c.player.DisplayName or t.model.Name,
					math.floor(t.hum.Health + 0.5), math.floor(t.hum.MaxHealth + 0.5), math.floor(t.dist + 0.5), t.part.Name)
			end
		end
	end

	------------------------------------------------------------ main loop
	local function step(dt)
		if not alive then return end
		local cam = workspace.CurrentCamera
		if not cam then return end
		local now = os.clock()
		local ch = LP.Character
		local lh = ch and ch:FindFirstChildOfClass("Humanoid")
		local canAim = aimActive() and lh and lh.Health > 0 and not Gui.Open and not UIS:GetFocusedTextBox()
		if not canAim then
			st.cur, st.released = nil, false
			drawFov(cam, now, false)
			hideIndicator()
			return
		end

		local ignore = { ch, cam }
		for _, n in ipairs(CFG.IgnoreFolders) do
			local f = workspace:FindFirstChild(n)
			if f then ignore[#ignore + 1] = f end
		end
		local rp = RaycastParams.new()
		rp.FilterType, rp.FilterDescendantsInstances, rp.RespectCanCollide = Enum.RaycastFilterType.Exclude, ignore, true
		local ctx = { cam = cam, origin = cam.CFrame.Position, center = fovCenter(cam), rp = rp, ignore = ignore }

		-- release on death
		if st.cur then
			local h = st.cur.model and st.cur.model:FindFirstChildOfClass("Humanoid")
			if not h or h.Health <= 0 then
				if on("aim_release_dead") then st.released = true end
				st.cur = nil
			end
		end

		local target
		if not st.released then
			if st.cur then target = eval(st.cur, ctx, on("aim_sticky")) end
			local keep = target and (on("aim_sticky") or (now - st.switchT) < (F("aim_switch") or 0) / 1000)
			if not keep then
				local best = pickBest(ctx)
				if best and (not target or best.model ~= target.model) then
					st.switchT = now
					rnd[best.model] = nil
				end
				target = best
			end
			st.cur = target and target.c or nil
		end

		drawFov(cam, now, target ~= nil)
		if target then
			aimAt(cam, target, dt, now)
			drawIndicator(cam, target)
		else
			hideIndicator()
		end
	end

	RunService:BindToRenderStep(BIND, Enum.RenderPriority.Last.Value, function(dt) safe("aim", step, dt) end)

	function Aim.Unload()
		if not alive then return end
		alive = false
		pcall(function() RunService:UnbindFromRenderStep(BIND) end)
		for _, o in ipairs(drawn) do
			if not pcall(function() o:Remove() end) then pcall(function() o:Destroy() end) end
		end
		pcall(HL.Destroy, HL)
		if ENV.REMOTIO_AIM == Aim then ENV.REMOTIO_AIM = nil end
	end

	Gui:OnUnload(Aim.Unload)
	print(("[REMOTIO Aim] Drawing=%s BotRigs=%s"):format(DrawingLib and "ok" or "MISSING", workspace:FindFirstChild(CFG.BotFolder) and "ok" or "MISSING"))
	Gui:Notify("Aim", "Модуль Aim загружен.", 3, "good")
	return Aim
	end,
	[ "VoxelWar_NoRecoil_NoSpread" ] = function(...)
	-- Voxel War | NoRecoil + NoSpread | Potassium
	-- Переключатели (можно менять на лету из другого скрипта):
	--   getgenv().NoRecoilEnabled = true/false
	--   getgenv().NoSpreadEnabled = true/false
	-- Полная выгрузка: getgenv().VoxelWarAim_Unload()

	local env = getgenv()
	if type(env.VoxelWarAim_Unload) == "function" then
	    pcall(env.VoxelWarAim_Unload)
	end

	if env.NoRecoilEnabled == nil then env.NoRecoilEnabled = true end
	if env.NoSpreadEnabled == nil then env.NoSpreadEnabled = true end

	-- GsHip в дампе читается как множитель (по умолчанию 1). Как его потребляет код стрельбы, в дампе не видно.
	-- 0 = убрать hip-разброс; если выстрел от бедра сломается, поставь 1 (значение "без модификатора").
	local HIP_SPREAD_VALUE = 0

	local Players = game:GetService("Players")
	local RunService = game:GetService("RunService")
	local LocalPlayer = Players.LocalPlayer

	local alive = true
	local connections = {}
	local cleanups = {}

	local function connect(signal, fn)
	    local c = signal:Connect(fn)
	    table.insert(connections, c)
	    return c
	end

	local function setField(tbl, key, value)
	    local ok = pcall(function() tbl[key] = value end)
	    if ok then return true end
	    if setreadonly then
	        pcall(setreadonly, tbl, false)
	        ok = pcall(function() tbl[key] = value end)
	    end
	    return ok
	end

	local function findModule(scriptName, isShape)
	    local pool = {}
	    local okLoaded, loaded = pcall(getloadedmodules)
	    if okLoaded and type(loaded) == "table" then
	        for _, m in ipairs(loaded) do table.insert(pool, m) end
	    end
	    for _, d in ipairs(game:GetDescendants()) do
	        if d:IsA("ModuleScript") and d.Name == scriptName then table.insert(pool, d) end
	    end
	    for pass = 1, 2 do
	        for _, m in ipairs(pool) do
	            if m:IsA("ModuleScript") and (pass == 2 or m.Name == scriptName) then
	                local ok, res = pcall(require, m)
	                if ok and type(res) == "table" and isShape(res) then
	                    return res, m
	                end
	            end
	        end
	    end
	    return nil
	end

	----------------------------------------------------------------------
	-- NoRecoil: модуль GunRecoil (u40)
	-- u40.shot(self, aimAlpha, pitchMul, yawMul): pendPitch/pendYaw умножаются на pitchMul/yawMul
	-- ("p62 or 1" / "p63 or 1"), поэтому 0 обнуляет вклад выстрела в rawPitch/rawYaw/pitch/yaw/dip/punch/sunk.
	-- Единственное, что не зависит от множителей — self.roll (случайный крен), его обнуляем после вызова.
	----------------------------------------------------------------------
	local GunRecoil = findModule("GunRecoil", function(t)
	    return type(t.shot) == "function" and type(t.step) == "function"
	        and type(t.new) == "function" and type(t.PROFILES) == "table"
	end)

	if GunRecoil then
	    local origShot = GunRecoil.shot
	    local function shotHook(self, aimAlpha, pitchMul, yawMul)
	        if env.NoRecoilEnabled then
	            origShot(self, aimAlpha, 0, 0)
	            self.roll = 0
	            return
	        end
	        return origShot(self, aimAlpha, pitchMul, yawMul)
	    end
	    if setField(GunRecoil, "shot", shotHook) then
	        table.insert(cleanups, function()
	            if rawget(GunRecoil, "shot") == shotHook then
	                setField(GunRecoil, "shot", origShot)
	            end
	        end)
	    else
	        warn("[VoxelWarAim] не удалось подменить GunRecoil.shot")
	    end
	else
	    warn("[VoxelWarAim] модуль GunRecoil не найден")
	end

	----------------------------------------------------------------------
	-- NoSpread, слой 1: методы Gunsmith (u1.moveSpread / u1.hip / u1.bloomAt)
	-- Нейтральные значения взяты из самих дефолтов в дампе:
	--   moveSpread -> 0 (аддитивный), hip -> множитель, bloomAt -> 1 (= без bloom).
	----------------------------------------------------------------------
	local Gunsmith = findModule("Gunsmith", function(t)
	    return type(t.moveSpread) == "function" and type(t.hip) == "function"
	        and type(t.bloomAt) == "function"
	end)

	if Gunsmith then
	    local neutral = {
	        moveSpread = function() return 0 end,
	        hip = function() return HIP_SPREAD_VALUE end,
	        bloomAt = function() return 1 end,
	    }
	    for _, name in ipairs({ "moveSpread", "hip", "bloomAt" }) do
	        local orig = Gunsmith[name]
	        local nval = neutral[name]
	        local function hook(...)
	            if env.NoSpreadEnabled then return nval(...) end
	            return orig(...)
	        end
	        if setField(Gunsmith, name, hook) then
	            table.insert(cleanups, function()
	                if rawget(Gunsmith, name) == hook then setField(Gunsmith, name, orig) end
	            end)
	        else
	            warn("[VoxelWarAim] не удалось подменить Gunsmith." .. name)
	        end
	    end
	else
	    warn("[VoxelWarAim] модуль Gunsmith не найден (работает только слой атрибутов)")
	end

	----------------------------------------------------------------------
	-- NoSpread, слой 2: атрибуты GsMoveSpread / GsBloom / GsHip на Tool'ах игрока
	-- (Gunsmith выставляет их через SetAttribute; перехватываем и при повторной записи).
	----------------------------------------------------------------------
	local SPREAD_ATTRS = { "GsMoveSpread", "GsBloom", "GsHip" }
	local spreadApplied = false
	local tracked = {}

	local function targetFor(name)
	    if name == "GsMoveSpread" then return 0 end
	    if name == "GsBloom" then return 1 end
	    return HIP_SPREAD_VALUE
	end

	local function untrack(tool, restore)
	    local e = tracked[tool]
	    if not e then return end
	    tracked[tool] = nil
	    for _, c in ipairs(e.conns) do c:Disconnect() end
	    if restore then
	        for name, v in pairs(e.orig) do
	            if tool:GetAttribute(name) == targetFor(name) then
	                tool:SetAttribute(name, v)
	            end
	        end
	    end
	end

	local function track(tool)
	    if tracked[tool] then return end
	    local e = { conns = {}, orig = {} }
	    tracked[tool] = e
	    for _, name in ipairs(SPREAD_ATTRS) do
	        local function apply()
	            if not spreadApplied then return end
	            local v = tool:GetAttribute(name)
	            local t = targetFor(name)
	            if type(v) == "number" and v ~= t then
	                e.orig[name] = v
	                tool:SetAttribute(name, t)
	            end
	        end
	        table.insert(e.conns, tool:GetAttributeChangedSignal(name):Connect(apply))
	        apply()
	    end
	    table.insert(e.conns, tool.Destroying:Connect(function() untrack(tool, false) end))
	end

	local function untrackAll()
	    for tool in pairs(tracked) do untrack(tool, true) end
	end

	local function scanContainer(c)
	    if not c then return end
	    for _, ch in ipairs(c:GetChildren()) do
	        if ch:IsA("Tool") then track(ch) end
	    end
	end

	local function scanTools()
	    scanContainer(LocalPlayer.Character)
	    scanContainer(LocalPlayer:FindFirstChildOfClass("Backpack"))
	end

	local function watchContainer(c)
	    if not c then return end
	    connect(c.ChildAdded, function(ch)
	        if spreadApplied and ch:IsA("Tool") then track(ch) end
	    end)
	end

	watchContainer(LocalPlayer.Character)
	watchContainer(LocalPlayer:FindFirstChildOfClass("Backpack"))
	connect(LocalPlayer.CharacterAdded, function(char)
	    watchContainer(char)
	    if spreadApplied then scanTools() end
	end)
	connect(LocalPlayer.ChildAdded, function(ch)
	    if ch:IsA("Backpack") then
	        watchContainer(ch)
	        if spreadApplied then scanContainer(ch) end
	    end
	end)

	-- Один Heartbeat-коннект: реагирует на смену флага NoSpreadEnabled (применить / вернуть атрибуты).
	connect(RunService.Heartbeat, function()
	    local want = env.NoSpreadEnabled == true
	    if want == spreadApplied then return end
	    spreadApplied = want
	    if want then scanTools() else untrackAll() end
	end)

	----------------------------------------------------------------------
	local function unload()
	    if not alive then return end
	    alive = false
	    for _, c in ipairs(connections) do c:Disconnect() end
	    table.clear(connections)
	    spreadApplied = false
	    untrackAll()
	    for i = #cleanups, 1, -1 do pcall(cleanups[i]) end
	    table.clear(cleanups)
	    if env.VoxelWarAim_Unload == unload then env.VoxelWarAim_Unload = nil end
	end
	env.VoxelWarAim_Unload = unload

	print(string.format("[VoxelWarAim] GunRecoil=%s Gunsmith=%s | NoRecoil=%s NoSpread=%s",
	    tostring(GunRecoil ~= nil), tostring(Gunsmith ~= nil),
	    tostring(env.NoRecoilEnabled), tostring(env.NoSpreadEnabled)))
	end,
	[ "Crosshair" ] = function(...)
	-- Voxel War | Custom Crosshair + Hide Default Crosshair | Potassium
	local env
	do
		local ok, g = pcall(function() return getgenv() end)
		env = (ok and type(g) == "table") and g or _G
	end

	if type(env.VoxelWarCrosshair_Unload) == "function" then
		pcall(env.VoxelWarCrosshair_Unload)
	end

	local Players = game:GetService("Players")
	local RunService = game:GetService("RunService")
	local UserInputService = game:GetService("UserInputService")
	local LocalPlayer = Players.LocalPlayer
	local Gui = env.REMOTIO_UI

	local alive = true
	local connections = {}
	local savedDefault = {} -- [Instance] = { Visible = ..., Enabled = ... }

	local function connect(signal, fn)
		if not signal or type(signal.Connect) ~= "function" then return nil end
		local ok, c = pcall(function() return signal:Connect(fn) end)
		if ok and c then
			table.insert(connections, c)
			return c
		end
		return nil
	end

	local function flag(k, d)
		if Gui and Gui.Flags and Gui.Flags[k] ~= nil then
			return Gui.Flags[k]
		end
		if env[k] ~= nil then
			return env[k]
		end
		return d
	end

	local function colorFlag(k, fallback)
		local v = flag(k, nil)
		if typeof(v) == "Color3" then
			return v
		end
		if type(v) == "table" and typeof(v.Color) == "Color3" then
			return v.Color
		end
		return fallback
	end

	------------------------------------------------------------ Drawing objects
	local hasDrawing = type(Drawing) == "table" and type(Drawing.new) == "function"
	local drawings = {
		lines = {},
		outlines = {},
		dot = nil,
		dotOutline = nil,
		circle = nil,
		circleOutline = nil,
	}

	local function makeDrawing(kind, props)
		if not hasDrawing then return nil end
		local ok, obj = pcall(function()
			local d = Drawing.new(kind)
			for k, v in pairs(props or {}) do
				d[k] = v
			end
			return d
		end)
		return ok and obj or nil
	end

	if hasDrawing then
		for i = 1, 4 do
			drawings.outlines[i] = makeDrawing("Line", { Visible = false, ZIndex = 4 })
			drawings.lines[i] = makeDrawing("Line", { Visible = false, ZIndex = 5 })
		end
		drawings.dotOutline = makeDrawing("Circle", { Visible = false, Filled = true, NumSides = 16, ZIndex = 4 })
		drawings.dot = makeDrawing("Circle", { Visible = false, Filled = true, NumSides = 16, ZIndex = 5 })
		drawings.circleOutline = makeDrawing("Circle", { Visible = false, Filled = false, NumSides = 48, ZIndex = 4 })
		drawings.circle = makeDrawing("Circle", { Visible = false, Filled = false, NumSides = 48, ZIndex = 5 })
	end

	local function hideAllDrawings()
		for i = 1, 4 do
			if drawings.lines[i] then drawings.lines[i].Visible = false end
			if drawings.outlines[i] then drawings.outlines[i].Visible = false end
		end
		if drawings.dot then drawings.dot.Visible = false end
		if drawings.dotOutline then drawings.dotOutline.Visible = false end
		if drawings.circle then drawings.circle.Visible = false end
		if drawings.circleOutline then drawings.circleOutline.Visible = false end
	end

	local function destroyAllDrawings()
		hideAllDrawings()
		for i = 1, 4 do
			if drawings.lines[i] then pcall(function() drawings.lines[i]:Remove() end); drawings.lines[i] = nil end
			if drawings.outlines[i] then pcall(function() drawings.outlines[i]:Remove() end); drawings.outlines[i] = nil end
		end
		if drawings.dot then pcall(function() drawings.dot:Remove() end); drawings.dot = nil end
		if drawings.dotOutline then pcall(function() drawings.dotOutline:Remove() end); drawings.dotOutline = nil end
		if drawings.circle then pcall(function() drawings.circle:Remove() end); drawings.circle = nil end
		if drawings.circleOutline then pcall(function() drawings.circleOutline:Remove() end); drawings.circleOutline = nil end
	end

	------------------------------------------------------------ Hide Default Crosshair (PlayerGui.WeaponHud.Crosshair)
	local function setDefaultState(inst, hide)
		if not inst or not inst.Parent then return end
		if hide then
			if savedDefault[inst] == nil then
				local rec = {}
				pcall(function() rec.Visible = inst.Visible end)
				pcall(function() rec.Enabled = inst.Enabled end)
				savedDefault[inst] = rec
			end
			pcall(function() if inst.Visible ~= nil then inst.Visible = false end end)
			pcall(function() if inst.Enabled ~= nil then inst.Enabled = false end end)
		else
			local rec = savedDefault[inst]
			if rec then
				pcall(function() if rec.Visible ~= nil then inst.Visible = rec.Visible end end)
				pcall(function() if rec.Enabled ~= nil then inst.Enabled = rec.Enabled end end)
				savedDefault[inst] = nil
			end
		end
	end

	local function applyDefaultCrosshair(hide)
		local pg = LocalPlayer and LocalPlayer:FindFirstChildOfClass("PlayerGui")
		if not pg then return end
		local weaponHud = pg:FindFirstChild("WeaponHud")
		local xh = weaponHud and weaponHud:FindFirstChild("Crosshair")
		if not xh then return end

		setDefaultState(xh, hide)
		for _, d in ipairs(xh:GetDescendants()) do
			if d:IsA("GuiObject") or d:IsA("LayerCollector") then
				setDefaultState(d, hide)
			end
		end
	end

	local function restoreAllDefaultCrosshair()
		for inst, rec in pairs(savedDefault) do
			if inst and inst.Parent then
				pcall(function() if rec.Visible ~= nil then inst.Visible = rec.Visible end end)
				pcall(function() if rec.Enabled ~= nil then inst.Enabled = rec.Enabled end end)
			end
			savedDefault[inst] = nil
		end
	end

	local function hookPlayerGuiWatchers()
		local function watchWeaponHud(wh)
			if not wh then return end
			connect(wh.DescendantAdded, function()
				if alive and flag("xh_hide_default", false) then
					applyDefaultCrosshair(true)
				end
			end)
			connect(wh.ChildAdded, function(ch)
				if ch.Name == "Crosshair" and alive and flag("xh_hide_default", false) then
					applyDefaultCrosshair(true)
				end
			end)
		end

		local function watchPlayerGui(pg)
			if not pg then return end
			local wh = pg:FindFirstChild("WeaponHud")
			if wh then watchWeaponHud(wh) end
			connect(pg.ChildAdded, function(ch)
				if ch.Name == "WeaponHud" then
					watchWeaponHud(ch)
					if alive and flag("xh_hide_default", false) then
						applyDefaultCrosshair(true)
					end
				end
			end)
		end

		local pg = LocalPlayer and LocalPlayer:FindFirstChildOfClass("PlayerGui")
		if pg then
			watchPlayerGui(pg)
		elseif LocalPlayer then
			connect(LocalPlayer.ChildAdded, function(ch)
				if ch:IsA("PlayerGui") then
					watchPlayerGui(ch)
					if alive and flag("xh_hide_default", false) then
						applyDefaultCrosshair(true)
					end
				end
			end)
		end
	end

	hookPlayerGuiWatchers()

	------------------------------------------------------------ Dynamic Gap (Spread / Movement / Firing)
	local dynamicExtra = 0
	local firingHeld = false

	connect(UserInputService.InputBegan, function(input, gp)
		if gp then return end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			firingHeld = true
		end
	end)

	connect(UserInputService.InputEnded, function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			firingHeld = false
		end
	end)

	local function getSpreadFactor()
		local factor = 0
		local char = LocalPlayer and LocalPlayer.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		if root then
			local speed = root.AssemblyLinearVelocity.Magnitude
			factor += math.clamp(speed / 28, 0, 1) * 6
		end
		if firingHeld then
			factor += 5
		end
		if char then
			for _, tool in ipairs(char:GetChildren()) do
				if tool:IsA("Tool") then
					local moveSp = tool:GetAttribute("GsMoveSpread")
					local bloom = tool:GetAttribute("GsBloom")
					if type(moveSp) == "number" and moveSp > 0 then
						factor += math.clamp(moveSp * 12, 0, 8)
					end
					if type(bloom) == "number" and bloom > 1 then
						factor += math.clamp((bloom - 1) * 10, 0, 8)
					end
				end
			end
		end
		return factor
	end

	------------------------------------------------------------ Render loop
	local angle = 0
	local lastHideState = nil

	connect(RunService.RenderStepped, function(dt)
		if not alive then return end

		local wantHide = flag("xh_hide_default", false) == true
		if wantHide ~= lastHideState then
			lastHideState = wantHide
			applyDefaultCrosshair(wantHide)
		elseif wantHide then
			applyDefaultCrosshair(true)
		end

		local enabled = flag("xh_enabled", false) == true
		if not enabled or not hasDrawing then
			dynamicExtra = 0
			hideAllDrawings()
			return
		end

		local cam = workspace.CurrentCamera
		if not cam then
			hideAllDrawings()
			return
		end

		local vp = cam.ViewportSize
		local cx, cy = vp.X * 0.5, vp.Y * 0.5

		local style = flag("xh_style", "Cross")
		local size = tonumber(flag("xh_size", 8)) or 8
		local baseGap = tonumber(flag("xh_gap", 4)) or 4
		local thick = math.max(1, tonumber(flag("xh_thick", 2)) or 2)
		local opacity = math.clamp((tonumber(flag("xh_opacity", 100)) or 100) / 100, 0, 1)
		local outline = flag("xh_outline", true) == true
		local dynOn = flag("xh_dynamic", false) == true
		local rotSpeed = tonumber(flag("xh_rotate", 0)) or 0

		local targetExtra = dynOn and getSpreadFactor() or 0
		dynamicExtra += (targetExtra - dynamicExtra) * math.clamp(dt * 14, 0, 1)
		local gap = math.max(0, baseGap + dynamicExtra)

		if rotSpeed ~= 0 then
			angle = (angle + math.rad(rotSpeed) * dt) % (math.pi * 2)
		else
			angle = 0
		end

		local mainCol = colorFlag("xh_color", Color3.new(1, 1, 1))
		local outCol = colorFlag("xh_outline_color", Color3.new(0, 0, 0))

		local showBars = (style == "Cross" or style == "Cross + Dot")
		local showDot = (style == "Dot" or style == "Cross + Dot")
		local showCircle = (style == "Circle")

		for i = 1, 4 do
			local line = drawings.lines[i]
			local outLine = drawings.outlines[i]
			if line then
				line.Visible = showBars
				if showBars then
					local baseAngle = angle + (i - 1) * (math.pi * 0.5)
					local dx, dy = math.cos(baseAngle), math.sin(baseAngle)
					local p0 = Vector2.new(cx + dx * gap, cy + dy * gap)
					local p1 = Vector2.new(cx + dx * (gap + size), cy + dy * (gap + size))
					line.From = p0
					line.To = p1
					line.Color = mainCol
					line.Thickness = thick
					line.Transparency = opacity
				end
			end
			if outLine then
				local canOut = showBars and outline
				outLine.Visible = canOut
				if canOut and line then
					local baseAngle = angle + (i - 1) * (math.pi * 0.5)
					local dx, dy = math.cos(baseAngle), math.sin(baseAngle)
					outLine.From = Vector2.new(cx + dx * math.max(0, gap - 1), cy + dy * math.max(0, gap - 1))
					outLine.To = Vector2.new(cx + dx * (gap + size + 1), cy + dy * (gap + size + 1))
					outLine.Color = outCol
					outLine.Thickness = thick + 2
					outLine.Transparency = opacity * 0.85
				end
			end
		end

		if drawings.dot then
			drawings.dot.Visible = showDot
			if showDot then
				drawings.dot.Position = Vector2.new(cx, cy)
				drawings.dot.Radius = math.max(1.5, thick * 0.75)
				drawings.dot.Color = mainCol
				drawings.dot.Transparency = opacity
			end
		end
		if drawings.dotOutline then
			local canDotOut = showDot and outline
			drawings.dotOutline.Visible = canDotOut
			if canDotOut and drawings.dot then
				drawings.dotOutline.Position = Vector2.new(cx, cy)
				drawings.dotOutline.Radius = drawings.dot.Radius + 1.5
				drawings.dotOutline.Color = outCol
				drawings.dotOutline.Transparency = opacity * 0.85
			end
		end

		if drawings.circle then
			drawings.circle.Visible = showCircle
			if showCircle then
				drawings.circle.Position = Vector2.new(cx, cy)
				drawings.circle.Radius = math.max(2, gap + size)
				drawings.circle.Color = mainCol
				drawings.circle.Thickness = thick
				drawings.circle.Transparency = opacity
			end
		end
		if drawings.circleOutline then
			local canCirOut = showCircle and outline
			drawings.circleOutline.Visible = canCirOut
			if canCirOut and drawings.circle then
				drawings.circleOutline.Position = Vector2.new(cx, cy)
				drawings.circleOutline.Radius = drawings.circle.Radius
				drawings.circleOutline.Color = outCol
				drawings.circleOutline.Thickness = thick + 2
				drawings.circleOutline.Transparency = opacity * 0.85
			end
		end
	end)

	------------------------------------------------------------ Unload
	local function unload()
		if not alive then return end
		alive = false
		for _, c in ipairs(connections) do
			pcall(function() c:Disconnect() end)
		end
		table.clear(connections)
		restoreAllDefaultCrosshair()
		destroyAllDrawings()
		if env.VoxelWarCrosshair_Unload == unload then
			env.VoxelWarCrosshair_Unload = nil
		end
	end
	env.VoxelWarCrosshair_Unload = unload

	if Gui and type(Gui.OnUnload) == "function" then
		pcall(Gui.OnUnload, Gui, unload)
	end

	return true
	end,
	[ "Triggerbot" ] = function(...)
	-- Voxel War | Triggerbot | модуль для ClickGui (грузится загрузчиком ClickGui, получает Gui через "...")
	-- Читает флаги trg_* из вкладки Combat -> Trigger. Своё состояние чистится при Gui:Unload().

	local Gui = ...
	if type(Gui) ~= "table" or type(Gui.Get) ~= "function" then
	    warn("[Triggerbot] запущен без Gui (его передаёт загрузчик ClickGui)")
	    return nil
	end

	local env = getgenv()
	if type(env.VoxelWarTrigger_Unload) == "function" then pcall(env.VoxelWarTrigger_Unload) end

	local Players = game:GetService("Players")
	local RunService = game:GetService("RunService")
	local UserInputService = game:GetService("UserInputService")
	local VirtualInputManager = game:GetService("VirtualInputManager")
	local LocalPlayer = Players.LocalPlayer

	----------------------------------------------------------------------
	-- КОНФИГ (значения, зависящие от игры). Источник/статус указан у каждого.
	----------------------------------------------------------------------
	local CONFIG = {
	    -- ИЗ ДАМПА GunRecoil: Viewmodel.current.aimAlpha (0..1) читается в u40.step. Модуль ищется по форме
	    -- (есть padKick, TOUCH_EASE). Если не найден, "Only While Aiming" работает по удержанию ПКМ (не проверено).
	    ViewmodelFields = { aimAlpha = "aimAlpha" },
	    AimThreshold = 0.5,

	    -- НЕИЗВЕСТНО: как Voxel War помечает перезарядку. В дампах этого нет, поэтому список пуст
	    -- и "Pause While Reloading" пока ничего не делает. Рецепт: Dex -> твой Tool/Character -> Attributes
	    -- во время перезарядки, найди изменившийся атрибут и впиши его имя сюда (например { "Reloading" }).
	    ReloadAttributes = {},

	    -- Сколько мс ЛКМ удерживается при выстреле (Single/Burst). Мгновенный клик (down+up в один кадр) оружие,
	    -- опрашивающее кнопку в цикле, не видит. НЕ откалибровано под Voxel War: если не стреляет, увеличь; если двойные выстрелы, уменьши.
	    TapMs = 45,

	    -- true: в консоль пишется причина, по которой триггербот не стреляет (печатается только при смене причины).
	    Debug = true,

	    -- ЭВРИСТИКА (не проверено): команды Reds/Blues определяются по имени Team (содержит red/blue),
	    -- всё остальное, включая отсутствие Team, считается Neutral.
	    TeamNameHints = { Reds = "red", Blues = "blue" },
	}

	local HITBOX_GROUPS = {
	    Head = { Head = true },
	    Torso = { UpperTorso = true, LowerTorso = true, Torso = true, HumanoidRootPart = true },
	    Arms = {
	        LeftUpperArm = true, LeftLowerArm = true, LeftHand = true,
	        RightUpperArm = true, RightLowerArm = true, RightHand = true,
	        ["Left Arm"] = true, ["Right Arm"] = true,
	    },
	    Legs = {
	        LeftUpperLeg = true, LeftLowerLeg = true, LeftFoot = true,
	        RightUpperLeg = true, RightLowerLeg = true, RightFoot = true,
	        ["Left Leg"] = true, ["Right Leg"] = true,
	    },
	}

	----------------------------------------------------------------------
	local connections = {}
	local alive = true

	local state = {
	    pendingAt = nil,   -- когда сработает задержка перед выстрелом
	    nextAllowed = 0,   -- конец кулдауна
	    burstLeft = 0,
	    nextBurstAt = 0,
	    holding = false,
	    down = false,      -- ЛКМ сейчас зажата нами
	    releaseAt = nil,   -- когда отпустить после тапа
	    focused = true,
	    lastReason = nil,
	}

	local function flag(name) return Gui:Get(name) end

	local function dbg(reason)
	    if CONFIG.Debug and state.lastReason ~= reason then
	        state.lastReason = reason
	        print("[Triggerbot] " .. reason)
	    end
	end

	local function inSet(v, key)
	    return type(v) == "table" and v[key] == true
	end

	----------------------------------------------------------------------
	-- Ввод
	----------------------------------------------------------------------
	local mouse1click = env.mouse1click or mouse1click
	local mouse1press = env.mouse1press or mouse1press
	local mouse1release = env.mouse1release or mouse1release

	local function mousePos()
	    local p = UserInputService:GetMouseLocation()
	    return p.X, p.Y
	end

	local function press(down)
	    local ok
	    if down and mouse1press then ok = pcall(mouse1press)
	    elseif not down and mouse1release then ok = pcall(mouse1release)
	    else
	        local x, y = mousePos()
	        ok = pcall(function() VirtualInputManager:SendMouseButtonEvent(x, y, 0, down, game, 0) end)
	    end
	    if ok then state.down = down end
	    return ok
	end

	-- Выстрел: ЛКМ зажимается на durationMs и отпускается в step() (без потоков и task.wait).
	local function tap(now, durationMs)
	    if state.down then return end
	    if press(true) then state.releaseAt = now + durationMs / 1000 end
	end

	local function releaseHold()
	    state.holding = false
	    state.releaseAt = nil
	    if state.down then press(false) end
	end

	local function resetState()
	    state.pendingAt = nil
	    state.burstLeft = 0
	    releaseHold()
	end

	----------------------------------------------------------------------
	-- Viewmodel (ADS)
	----------------------------------------------------------------------
	local Viewmodel
	do
	    local pool = {}
	    local ok, loaded = pcall(getloadedmodules)
	    if ok and type(loaded) == "table" then pool = loaded end
	    for _, m in ipairs(pool) do
	        if m:IsA("ModuleScript") and m.Name == "Viewmodel" then
	            local okr, res = pcall(require, m)
	            if okr and type(res) == "table" and type(res.padKick) == "function" then
	                Viewmodel = res
	                break
	            end
	        end
	    end
	end

	local function isAiming()
	    if Viewmodel then
	        local cur = Viewmodel.current
	        local a = type(cur) == "table" and cur[CONFIG.ViewmodelFields.aimAlpha] or nil
	        if type(a) == "number" then return a >= CONFIG.AimThreshold end
	        return false
	    end
	    return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
	end

	----------------------------------------------------------------------
	-- Перезарядка (по списку атрибутов; пуст = проверка выключена, см. CONFIG)
	----------------------------------------------------------------------
	local function isReloading()
	    local names = CONFIG.ReloadAttributes
	    if #names == 0 then return false end
	    local char = LocalPlayer.Character
	    if not char then return false end
	    local tool = char:FindFirstChildOfClass("Tool")
	    for _, n in ipairs(names) do
	        if char:GetAttribute(n) == true then return true end
	        if tool and tool:GetAttribute(n) == true then return true end
	    end
	    return false
	end

	----------------------------------------------------------------------
	-- Цели
	----------------------------------------------------------------------
	local function modelOfPart(part)
	    local m = part
	    for _ = 1, 8 do
	        if not m or m == workspace then return nil end
	        if m:IsA("Model") and (m:FindFirstChildOfClass("Humanoid") or Players:GetPlayerFromCharacter(m)) then return m end
	        m = m.Parent
	    end
	    return nil
	end

	local function teamClass(player)
	    local t = player and player.Team
	    if not t then return "Neutral" end
	    local name = string.lower(t.Name)
	    for cls, hint in pairs(CONFIG.TeamNameHints) do
	        if string.find(name, hint, 1, true) then return cls end
	    end
	    return "Neutral"
	end

	local function partAllowed(part)
	    local sel = flag("trg_parts")
	    for group, names in pairs(HITBOX_GROUPS) do
	        if names[part.Name] and inSet(sel, group) then return true end
	    end
	    return false
	end

	local function modelAllowed(model, part)
	    local hum = model:FindFirstChildOfClass("Humanoid")
	    if hum and hum.Health <= 0 then return false, "цель мертва" end
	    if flag("trg_ignoreff") == true and model:FindFirstChildOfClass("ForceField") then return false, "ForceField" end
	    if not partAllowed(part) then return false, "часть '" .. part.Name .. "' не входит в Hitbox Filter" end

	    local owner = Players:GetPlayerFromCharacter(model)
	    if not owner then
	        -- модель без игрока = бот (эвристика)
	        if flag("trg_ignorebots") == true then return false, "бот (Ignore Bots)" end
	        return true
	    end
	    if owner == LocalPlayer then return false, "это ты" end
	    if flag("trg_teamcheck") == true and owner.Team ~= nil and owner.Team == LocalPlayer.Team then return false, "Team Check: своя команда (" .. owner.Team.Name .. ")" end
	    if not inSet(flag("trg_teams"), teamClass(owner)) then return false, "Target Teams: команда '" .. teamClass(owner) .. "' не выбрана" end
	    return true
	end

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude

	local function findTarget()
	    local camera = workspace.CurrentCamera
	    if not camera then return nil, "нет камеры" end
	    local maxDist = flag("trg_distance") or 300

	    local origin, dir
	    if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter then
	        local vs = camera.ViewportSize
	        local ray = camera:ViewportPointToRay(vs.X / 2, vs.Y / 2)
	        origin, dir = ray.Origin, ray.Direction
	    else
	        local x, y = mousePos()
	        local ray = camera:ViewportPointToRay(x, y)
	        origin, dir = ray.Origin, ray.Direction
	    end
	    dir = dir.Unit * maxDist

	    local excluded = { camera }
	    if LocalPlayer.Character then excluded[#excluded + 1] = LocalPlayer.Character end
	    local wallCheck = flag("trg_vischeck") == true

	    for _ = 1, 12 do
	        rayParams.FilterDescendantsInstances = excluded
	        local hit = workspace:Raycast(origin, dir, rayParams)
	        if not hit then return nil, "луч ни во что не попал (distance=" .. maxDist .. ")" end
	        local model = modelOfPart(hit.Instance)
	        if model then
	            local ok, why = modelAllowed(model, hit.Instance)
	            if ok then return model end
	            if wallCheck then return nil, "попал в " .. hit.Instance:GetFullName() .. ": " .. why end
	            excluded[#excluded + 1] = model
	        elseif hit.Instance.Transparency >= 0.99 then
	            excluded[#excluded + 1] = hit.Instance -- невидимые части не считаются стеной
	        else
	            if wallCheck then return nil, "луч упёрся в " .. hit.Instance:GetFullName() .. " (не персонаж; Visibility Check)" end
	            excluded[#excluded + 1] = hit.Instance
	        end
	    end
	    return nil, "слишком много преград на луче"
	end

	----------------------------------------------------------------------
	-- Главный цикл
	----------------------------------------------------------------------
	local function conditionsOk()
	    if flag("trg_enabled") ~= true then return false, "Enabled выключен" end
	    if not Gui:IsActive("trg_key") then
	        local it = Gui.Items.trg_key
	        local v = it and it.Value
	        return false, "клавиша не активна (key=" .. tostring(v and v.Key) .. ", mode=" .. tostring(v and v.Mode) .. ")"
	    end
	    if flag("trg_nomenu") == true and Gui.Open then return false, "меню открыто (Disable While Menu Open)" end
	    if flag("trg_focus") == true and not state.focused then return false, "окно не в фокусе" end
	    if flag("trg_ads") == true and not isAiming() then return false, "Only While Aiming: не целишься" end
	    if flag("trg_noreload") == true and isReloading() then return false, "перезарядка" end
	    return true
	end

	local function randomDelay()
	    local a, b = flag("trg_delay_min") or 0, flag("trg_delay_max") or 0
	    if a > b then a, b = b, a end
	    return (a + math.random() * (b - a)) / 1000
	end

	local function step()
	    local now = os.clock()
	    local mode = flag("trg_mode")

	    if state.down and not state.holding and state.releaseAt and now >= state.releaseAt then
	        state.releaseAt = nil
	        press(false)
	    end

	    local ok, why = conditionsOk()
	    if not ok then dbg(why); resetState() return end
	    local target, reason = findTarget()
	    if not target then dbg(reason or "цель не найдена"); resetState() return end
	    dbg("цель: " .. target.Name .. " | режим " .. tostring(mode))

	    -- пользователь сам держит ЛКМ: не вмешиваемся
	    if not state.down and UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then return end

	    if mode == "Hold" then
	        if not state.holding then
	            if state.pendingAt == nil then state.pendingAt = now + randomDelay() end
	            if now >= state.pendingAt then
	                state.pendingAt = nil
	                if press(true) then state.holding = true end
	            end
	        end
	        return
	    end

	    local intervalMs = flag("trg_burst_int") or 80
	    local tapMs = math.min(CONFIG.TapMs, intervalMs * 0.6)

	    if state.burstLeft > 0 then
	        if now >= state.nextBurstAt then
	            tap(now, tapMs)
	            state.burstLeft -= 1
	            state.nextBurstAt = now + intervalMs / 1000
	            if state.burstLeft == 0 then
	                state.nextAllowed = now + (flag("trg_cooldown") or 0) / 1000 + intervalMs / 1000
	            end
	        end
	        return
	    end

	    if now < state.nextAllowed then return end
	    if state.pendingAt == nil then state.pendingAt = now + randomDelay() end
	    if now < state.pendingAt then return end
	    state.pendingAt = nil

	    if mode == "Burst" then
	        state.burstLeft = flag("trg_burst") or 3
	        state.nextBurstAt = now
	    else
	        tap(now, CONFIG.TapMs)
	        state.nextAllowed = now + CONFIG.TapMs / 1000 + (flag("trg_cooldown") or 0) / 1000
	    end
	end

	table.insert(connections, RunService.Heartbeat:Connect(function()
	    if not alive then return end
	    local ok, err = pcall(step)
	    if not ok then
	        warn("[Triggerbot] " .. tostring(err))
	        resetState()
	    end
	end))
	table.insert(connections, UserInputService.WindowFocused:Connect(function() state.focused = true end))
	table.insert(connections, UserInputService.WindowFocusReleased:Connect(function()
	    state.focused = false
	    resetState()
	end))

	local function unload()
	    if not alive then return end
	    alive = false
	    for _, c in ipairs(connections) do c:Disconnect() end
	    table.clear(connections)
	    resetState()
	    if env.VoxelWarTrigger_Unload == unload then env.VoxelWarTrigger_Unload = nil end
	end
	env.VoxelWarTrigger_Unload = unload
	Gui:OnUnload(unload)

	print(string.format("[Triggerbot] готов | Viewmodel=%s | mouse1click=%s | reload-проверка=%s",
	    tostring(Viewmodel ~= nil), tostring(mouse1click ~= nil),
	    #CONFIG.ReloadAttributes > 0 and "включена" or "выключена (нет атрибутов в CONFIG)"))

	return { Unload = unload }
	end,
}

------------------------------------------------------------ boot
local PLACE_ID = 78884249003161
local ENV
do
	local ok, g = pcall(function() return getgenv() end)
	ENV = (ok and type(g) == "table") and g or _G
end
local function ex(name)
	local v
	pcall(function() v = ENV[name] end)
	if v == nil then pcall(function() v = getfenv(0)[name] end) end
	return v
end

if type(ENV.REMOTIO_UI) == "table" and type(ENV.REMOTIO_UI.Unload) == "function" then
	pcall(ENV.REMOTIO_UI.Unload, ENV.REMOTIO_UI)
end

local cloneref = ex("cloneref") or function(x) return x end
local function svc(n)
	local ok, s = pcall(function() return cloneref(game:GetService(n)) end)
	if ok and s then return s end
	return game:GetService(n)
end
local Players, UIS, RunService = svc("Players"), svc("UserInputService"), svc("RunService")
local TweenService, HttpService, CoreGui, TextService = svc("TweenService"), svc("HttpService"), svc("CoreGui"), svc("TextService")

------------------------------------------------------------ Signal / Maid
local Signal = {}
Signal.__index = Signal
function Signal.new() return setmetatable({ _h = {} }, Signal) end
function Signal:Connect(fn)
	local h = { fn = fn }
	table.insert(self._h, h)
	return { Disconnect = function() local i = table.find(self._h, h); if i then table.remove(self._h, i) end end }
end
function Signal:Fire(...)
	for _, h in ipairs(table.clone(self._h)) do task.spawn(h.fn, ...) end
end
function Signal:Destroy() table.clear(self._h) end

local Maid = {}
Maid.__index = Maid
function Maid.new() return setmetatable({ _t = {} }, Maid) end
function Maid:Give(x) table.insert(self._t, x); return x end
function Maid:Clean()
	local t = self._t
	self._t = {}
	for i = #t, 1, -1 do
		local x = t[i]
		local k = typeof(x)
		pcall(function()
			if k == "RBXScriptConnection" then x:Disconnect()
			elseif k == "Instance" then x:Destroy()
			elseif k == "function" then x()
			elseif k == "table" then
				if x.Disconnect then x:Disconnect() elseif x.Destroy then x:Destroy() end
			end
		end)
	end
end

------------------------------------------------------------ Gui core object
local Gui = {
	Flags = {}, Items = {}, ItemList = {}, Tabs = {}, Version = "1.0.0",
	Open = false, AnimSpeed = 1, UserScale = 1,
	_dead = false, _maid = Maid.new(), _binds = {}, _index = {}, _pages = {},
	_openToken = 0, _pageToken = 0, _notifN = 0,
	Changed = Signal.new(), Action = Signal.new(), OpenChanged = Signal.new(), Unloading = Signal.new(),
}
local function conn(sig, fn) return Gui._maid:Give(sig:Connect(fn)) end

------------------------------------------------------------ theme / instance helpers
local Theme = {
	Bg = Color3.fromRGB(9, 8, 13), Panel = Color3.fromRGB(16, 14, 24), Panel2 = Color3.fromRGB(22, 19, 34),
	Raised = Color3.fromRGB(28, 24, 44), Stroke = Color3.fromRGB(46, 38, 72),
	Text = Color3.fromRGB(234, 228, 250), SubText = Color3.fromRGB(150, 140, 182), Dim = Color3.fromRGB(98, 90, 126),
	Accent = Color3.fromRGB(150, 80, 255), Accent2 = Color3.fromRGB(90, 42, 192),
	Danger = Color3.fromRGB(240, 80, 120), Good = Color3.fromRGB(110, 230, 170),
	Font = Enum.Font.GothamMedium, FontBold = Enum.Font.GothamBold,
}
local AX, AY = Enum.TextXAlignment, Enum.TextYAlignment
local DEFAULTS = {
	Frame = { BorderSizePixel = 0, BackgroundColor3 = Theme.Panel },
	CanvasGroup = { BorderSizePixel = 0 },
	TextLabel = { BackgroundTransparency = 1, BorderSizePixel = 0, Font = Theme.Font, TextColor3 = Theme.Text, TextSize = 13, Text = "" },
	TextButton = { AutoButtonColor = false, BorderSizePixel = 0, Font = Theme.Font, TextColor3 = Theme.Text, TextSize = 13, Text = "" },
	TextBox = { BorderSizePixel = 0, Font = Theme.Font, TextColor3 = Theme.Text, TextSize = 12, Text = "", ClearTextOnFocus = false, BackgroundColor3 = Theme.Raised, PlaceholderColor3 = Theme.Dim },
	ScrollingFrame = { BorderSizePixel = 0, BackgroundTransparency = 1 },
}
local function new(class, props, kids)
	local o = Instance.new(class)
	local d = DEFAULTS[class]
	if d then for k, v in pairs(d) do o[k] = v end end
	local parent
	for k, v in pairs(props or {}) do
		if k == "Parent" then parent = v else o[k] = v end
	end
	if kids then for _, c in ipairs(kids) do c.Parent = o end end
	o.Parent = parent
	return o
end
local function corner(r) return new("UICorner", { CornerRadius = UDim.new(0, r) }) end
local function addStroke(parent, color, th, tr)
	return new("UIStroke", { Color = color or Theme.Stroke, Thickness = th or 1, Transparency = tr or 0, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = parent })
end
local function padding(l, t, r, b)
	t = t or l; r = r or l; b = b or t
	return new("UIPadding", { PaddingLeft = UDim.new(0, l), PaddingTop = UDim.new(0, t), PaddingRight = UDim.new(0, r), PaddingBottom = UDim.new(0, b) })
end
local function vlist(p) return new("UIListLayout", { Padding = UDim.new(0, p or 0), SortOrder = Enum.SortOrder.LayoutOrder }) end

-- accent registry: всё, что зависит от акцентного цвета, перекрашивается при смене
local accentFns = {}
local function onAccent(fn) accentFns[#accentFns + 1] = fn; pcall(fn) end
local function acc(inst, prop, mode)
	onAccent(function()
		local v
		if mode == "grad" then v = ColorSequence.new(Theme.Accent, Theme.Accent2)
		elseif mode == "dark" then v = Theme.Accent2
		elseif mode == "light" then v = Theme.Accent:Lerp(Color3.new(1, 1, 1), 0.38)
		else v = Theme.Accent end
		inst[prop] = v
	end)
end
local function setAccent(c)
	Theme.Accent = c
	local h, s, v = c:ToHSV()
	Theme.Accent2 = Color3.fromHSV(h, math.min(1, s * 1.05), v * 0.6)
	for _, f in ipairs(accentFns) do pcall(f) end
end

-- tween manager: один активный твин на (instance, property), всё отменяется при выгрузке
local live = setmetatable({}, { __mode = "k" })
local function tw(inst, props, t, style, dir)
	if Gui._dead then return end
	local rec = live[inst]
	if not rec then rec = {}; live[inst] = rec end
	local info = TweenInfo.new((t or 0.18) / math.max(Gui.AnimSpeed, 0.05), style or Enum.EasingStyle.Quint, dir or Enum.EasingDirection.Out)
	for k, v in pairs(props) do
		local old = rec[k]
		if old then old:Cancel() end
		local tween = TweenService:Create(inst, info, { [k] = v })
		rec[k] = tween
		tween.Completed:Connect(function() if rec[k] == tween then rec[k] = nil end end)
		tween:Play()
	end
end
local function cancelAllTweens()
	for _, rec in pairs(live) do
		for _, tween in pairs(rec) do pcall(function() tween:Cancel() end) end
	end
end

local function deepcopy(v)
	if type(v) ~= "table" then return v end
	local t = {}
	for k, x in pairs(v) do t[k] = deepcopy(x) end
	return t
end

-- input helpers
local function isPress(i) local t = i.UserInputType; return t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch end
local function mouse(i)
	if i and i.UserInputType == Enum.UserInputType.Touch then return Vector2.new(i.Position.X, i.Position.Y) end
	return UIS:GetMouseLocation()
end
local function inside(g, p)
	local a, s = g.AbsolutePosition, g.AbsoluteSize
	return p.X >= a.X and p.X <= a.X + s.X and p.Y >= a.Y and p.Y <= a.Y + s.Y
end
local KEYMAP = {
	LeftShift = "LShift", RightShift = "RShift", LeftControl = "LCtrl", RightControl = "RCtrl", LeftAlt = "LAlt", RightAlt = "RAlt",
	MouseButton1 = "M1", MouseButton2 = "M2", MouseButton3 = "M3", Zero = "0", One = "1", Two = "2", Three = "3", Four = "4",
	Five = "5", Six = "6", Seven = "7", Eight = "8", Nine = "9", Backquote = "`", Return = "Enter", Insert = "Ins",
	Delete = "Del", PageUp = "PgUp", PageDown = "PgDn", Equals = "=", Minus = "-", CapsLock = "Caps",
}
local function keyText(k) if not k or k == "None" then return "None" end return KEYMAP[k] or k end
local function inputKey(i)
	if i.UserInputType == Enum.UserInputType.Keyboard then return i.KeyCode.Name end
	local n = i.UserInputType.Name
	if n == "MouseButton1" or n == "MouseButton2" or n == "MouseButton3" then return n end
	return nil
end

-- центральный drag (слайдеры, цвет, окно): одна пара коннектов на весь UI
local dragFn, dragEnd
function Gui:_drag(fn, startInput, onEnd)
	dragFn, dragEnd = fn, onEnd
	fn(mouse(startInput))
end
conn(UIS.InputChanged, function(i)
	if dragFn and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
		dragFn(mouse(i))
	end
end)
conn(UIS.InputEnded, function(i)
	if dragFn and isPress(i) then
		local e = dragEnd
		dragFn, dragEnd = nil, nil
		if e then pcall(e) end
	end
end)

------------------------------------------------------------ ScreenGui & layers
local W, H = 780, 540
local Screen = new("ScreenGui", {
	Name = HttpService:GenerateGUID(false), ResetOnSpawn = false, IgnoreGuiInset = true,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 10000,
})
do
	local ps = ex("protect_gui")
	if ps then pcall(ps, Screen) end
	local mounted = false
	local gh = ex("gethui")
	if gh then
		local ok, p = pcall(gh)
		if ok and typeof(p) == "Instance" then Screen.Parent = p; mounted = true end
	end
	if not mounted then
		pcall(function() Screen.Parent = CoreGui end)
		mounted = Screen.Parent == CoreGui
	end
	if not mounted then
		local lp = Players.LocalPlayer
		Screen.Parent = lp and lp:WaitForChild("PlayerGui", 10) or nil
	end
end
Gui._maid:Give(Screen)
Gui.Screen = Screen

local function layer(z) return new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = z, Parent = Screen }) end
local WindowLayer, HudLayer, PopupLayer, NotifLayer = layer(1), layer(5), layer(10), layer(20)
Gui.PopupLayer = PopupLayer

------------------------------------------------------------ window
local Root = new("Frame", {
	Name = "Window", Size = UDim2.fromOffset(W, H), Position = UDim2.fromScale(0.5, 0.5), AnchorPoint = Vector2.new(0.5, 0.5),
	BackgroundTransparency = 1, Visible = false, Parent = WindowLayer,
})
local RootScale = new("UIScale", { Scale = 0.94, Parent = Root })
local animV = Instance.new("NumberValue")
animV.Value = 0.94
Gui._maid:Give(animV)
conn(animV.Changed, function() RootScale.Scale = animV.Value * Gui.UserScale end)

local function glowFrame(off, thick, tr)
	local f = new("Frame", {
		Position = UDim2.fromOffset(-off, -off), Size = UDim2.new(1, off * 2, 1, off * 2), BackgroundTransparency = 1, Parent = Root,
	}, { corner(10 + off) })
	local s = addStroke(f, Theme.Accent, thick, 1)
	acc(s, "Color")
	return s, tr
end
local glowA, glowAT = glowFrame(3, 4, 0.8)
local glowB, glowBT = glowFrame(9, 10, 0.93)

local Body = new("CanvasGroup", {
	Size = UDim2.fromScale(1, 1), BackgroundColor3 = Theme.Bg, GroupTransparency = 1, Parent = Root,
}, { corner(10) })
-- UIGradient внутри CanvasGroup красит ВСЁ содержимое группы (вкладки, текст, контролы) в цвета градиента,
-- поэтому градиент фона живёт в обычном Frame под остальным содержимым
new("Frame", {
	Name = "BgGradient", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 1, Parent = Body,
}, { new("UIGradient", { Rotation = 125, Color = ColorSequence.new(Color3.fromRGB(13, 9, 22), Color3.fromRGB(8, 7, 12)) }) })

local Border = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 50, Parent = Root }, { corner(10) })
local BorderStroke = addStroke(Border, Color3.new(1, 1, 1), 1.5, 1)
local borderGrad = new("UIGradient", { Rotation = 0, Parent = BorderStroke })
onAccent(function()
	local l = Theme.Accent:Lerp(Color3.new(1, 1, 1), 0.3)
	borderGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Theme.Accent), ColorSequenceKeypoint.new(0.3, Theme.Accent2),
		ColorSequenceKeypoint.new(0.55, Color3.fromRGB(30, 24, 48)), ColorSequenceKeypoint.new(0.8, l), ColorSequenceKeypoint.new(1, Theme.Accent),
	})
end)

-- atmosphere (ZIndex 1, под контентом)
local Atmo = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ClipsDescendants = true, ZIndex = 1, Parent = Body })
local function radialGlow(cx, cy, r)
	local c = new("Frame", { Position = UDim2.fromOffset(cx, cy), Size = UDim2.fromOffset(0, 0), BackgroundTransparency = 1, Parent = Atmo })
	for i = 1, 7 do
		local rr = r * (1 - (i - 1) / 8)
		local f = new("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(rr * 2, rr * 2), BackgroundColor3 = Theme.Accent,
			BackgroundTransparency = 0.972, Parent = c,
		}, { corner(rr) })
		acc(f, "BackgroundColor3")
	end
	return c
end
local GlowLayer = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = Atmo })
do
	local a = radialGlow(60, 40, 330); a.Parent = GlowLayer
	local b = radialGlow(740, 520, 300); b.Parent = GlowLayer
end
local GridLayer = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = Atmo })
for x = 36, W, 36 do
	local l = new("Frame", { Position = UDim2.fromOffset(x, 0), Size = UDim2.new(0, 1, 1, 0), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.95, Parent = GridLayer })
	acc(l, "BackgroundColor3")
end
for y = 36, H, 36 do
	local l = new("Frame", { Position = UDim2.fromOffset(0, y), Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 0.95, Parent = GridLayer })
	acc(l, "BackgroundColor3")
end
local ParticleLayer = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = Atmo })
local Particles, pCount = {}, 0
for i = 1, 40 do
	local sz = math.random(2, 4)
	local f = new("Frame", { Size = UDim2.fromOffset(sz, sz), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 1, Visible = false, Parent = ParticleLayer }, { corner(4) })
	acc(f, "BackgroundColor3", "light")
	Particles[i] = { f = f, x = math.random() * W, y = math.random() * H, vy = 8 + math.random() * 18, vx = (math.random() - 0.5) * 8, ph = math.random() * 6.28 }
end
local Shimmer = new("Frame", {
	AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(110, 760), Position = UDim2.fromOffset(-160, 270), Rotation = 16,
	BackgroundColor3 = Color3.new(1, 1, 1), Visible = false, Parent = Atmo,
}, { new("UIGradient", {
	Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.94), NumberSequenceKeypoint.new(1, 1) }),
	Color = ColorSequence.new(Color3.fromRGB(190, 150, 255), Color3.fromRGB(190, 150, 255)),
}) })

-- header
local Header = new("Frame", { Size = UDim2.new(1, 0, 0, 48), BackgroundColor3 = Theme.Panel, BackgroundTransparency = 0.35, ZIndex = 3, Parent = Body })
local hline = new("Frame", {
	AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Color3.new(1, 1, 1), Parent = Header,
})
local hlineG = new("UIGradient", { Parent = hline, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.15), NumberSequenceKeypoint.new(1, 1) }) })
acc(hlineG, "Color", "grad")

local Mark = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(26, 24), Size = UDim2.fromOffset(20, 20), Rotation = 45, BackgroundColor3 = Color3.new(1, 1, 1), Parent = Header }, { corner(5) })
local markG = new("UIGradient", { Parent = Mark, Rotation = 45 })
acc(markG, "Color", "grad")
new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(10, 10), BackgroundColor3 = Theme.Bg, Parent = Mark }, { corner(3) })

local LogoRow = new("Frame", { Position = UDim2.fromOffset(46, 7), Size = UDim2.fromOffset(240, 22), BackgroundTransparency = 1, Parent = Header }, {
	new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder }),
})
new("TextLabel", { Text = "REMOTIO", Font = Theme.FontBold, TextSize = 18, AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 22), TextColor3 = Color3.new(1, 1, 1), LayoutOrder = 1, Parent = LogoRow },
	{ new("UIGradient", { Rotation = 90, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(196, 176, 255)) }) })
local prod = new("TextLabel", { Text = "PRODUCT", Font = Theme.FontBold, TextSize = 18, AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 22), TextColor3 = Color3.new(1, 1, 1), LayoutOrder = 2, Parent = LogoRow })
acc(new("UIGradient", { Rotation = 0, Parent = prod }), "Color", "grad")
new("TextLabel", { Position = UDim2.fromOffset(46, 29), Size = UDim2.fromOffset(240, 12), Text = "VOXEL WAR  •  UI SHELL", TextSize = 10, Font = Theme.FontBold, TextColor3 = Theme.Dim, TextXAlignment = AX.Left, Parent = Header })

local CloseBtn = new("TextButton", { Position = UDim2.fromOffset(W - 38, 11), Size = UDim2.fromOffset(26, 26), BackgroundColor3 = Theme.Raised, Text = "×", TextSize = 18, TextColor3 = Theme.SubText, Font = Theme.FontBold, Parent = Header }, { corner(7) })
local closeSt = addStroke(CloseBtn, Theme.Stroke, 1)
CloseBtn.MouseEnter:Connect(function() tw(closeSt, { Color = Theme.Danger }); tw(CloseBtn, { TextColor3 = Theme.Danger }) end)
CloseBtn.MouseLeave:Connect(function() tw(closeSt, { Color = Theme.Stroke }); tw(CloseBtn, { TextColor3 = Theme.SubText }) end)
CloseBtn.Activated:Connect(function() Gui:SetOpen(false) end)

local SearchBox = new("TextBox", {
	Position = UDim2.fromOffset(W - 38 - 8 - 200, 11), Size = UDim2.fromOffset(200, 26), PlaceholderText = "Search features...", TextXAlignment = AX.Left,
	TextSize = 12, BackgroundColor3 = Theme.Raised, Parent = Header,
}, { corner(7), padding(10, 0, 10, 0) })
local searchSt = addStroke(SearchBox, Theme.Stroke, 1)
SearchBox.Focused:Connect(function() tw(searchSt, { Color = Theme.Accent }) end)
SearchBox.FocusLost:Connect(function() tw(searchSt, { Color = Theme.Stroke }) end)

-- sidebar
local Sidebar = new("Frame", { Position = UDim2.fromOffset(0, 48), Size = UDim2.new(0, 156, 1, -48), BackgroundColor3 = Theme.Panel, BackgroundTransparency = 0.4, ZIndex = 2, Parent = Body })
new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0, 1, 1, 0), BackgroundColor3 = Theme.Stroke, BackgroundTransparency = 0.3, Parent = Sidebar })
local TabInd = new("Frame", { Position = UDim2.fromOffset(0, 19), Size = UDim2.fromOffset(3, 20), BackgroundColor3 = Theme.Accent, ZIndex = 3, Parent = Sidebar }, { corner(2) })
acc(TabInd, "BackgroundColor3")
local Profile = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 8, 1, -8), Size = UDim2.new(1, -16, 0, 48), BackgroundColor3 = Theme.Raised, BackgroundTransparency = 0.3, Parent = Sidebar }, { corner(8) })
addStroke(Profile, Theme.Stroke, 1)
local lpName = Players.LocalPlayer and Players.LocalPlayer.DisplayName or "Player"
local av = new("TextLabel", { Position = UDim2.fromOffset(8, 10), Size = UDim2.fromOffset(28, 28), BackgroundColor3 = Theme.Accent2, BackgroundTransparency = 0, Text = lpName:sub(1, 1):upper(), Font = Theme.FontBold, TextSize = 13, Parent = Profile }, { corner(14) })
acc(av, "BackgroundColor3", "dark")
new("TextLabel", { Position = UDim2.fromOffset(44, 8), Size = UDim2.new(1, -50, 0, 16), Text = lpName, Font = Theme.FontBold, TextSize = 12, TextXAlignment = AX.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = Profile })
new("TextLabel", { Position = UDim2.fromOffset(44, 25), Size = UDim2.new(1, -50, 0, 14), Text = "UI shell v" .. Gui.Version, TextSize = 10, TextColor3 = Theme.Dim, TextXAlignment = AX.Left, Parent = Profile })

-- content
local Content = new("Frame", { Position = UDim2.fromOffset(156, 48), Size = UDim2.new(1, -156, 1, -48), BackgroundTransparency = 1, ZIndex = 2, Parent = Body })
local PageHost = new("Frame", { Position = UDim2.fromOffset(0, 34), Size = UDim2.new(1, 0, 1, -34), BackgroundTransparency = 1, ClipsDescendants = true, Parent = Content })

------------------------------------------------------------ scale / drag helpers
function Gui:_applyScale()
	local vp = Screen.AbsoluteSize
	local auto = math.max(0.5, math.min(1, vp.X / (W + 60), vp.Y / (H + 60)))
	self.UserScale = auto * (self.Flags.menu_scale or 1)
	RootScale.Scale = animV.Value * self.UserScale
end
conn(Screen:GetPropertyChangedSignal("AbsoluteSize"), function() Gui:_closePopup(true); Gui:_applyScale() end)

local function makeDraggable(frame, handle, canStart)
	handle.InputBegan:Connect(function(i)
		if not isPress(i) then return end
		local m = mouse(i)
		if canStart and not canStart(m) then return end
		local off = frame.AbsolutePosition - m
		Gui:_closePopup(true)
		Gui:_drag(function(p)
			local vp = Screen.AbsoluteSize
			local tl = p + off
			local sz = frame.AbsoluteSize
			tl = Vector2.new(math.clamp(tl.X, 80 - sz.X, vp.X - 80), math.clamp(tl.Y, 0, vp.Y - 60))
			local c = tl + sz * frame.AnchorPoint
			frame.Position = UDim2.fromOffset(math.floor(c.X), math.floor(c.Y))
		end, i)
	end)
end
makeDraggable(Root, Header, function(m) return not inside(SearchBox, m) and not inside(CloseBtn, m) end)

------------------------------------------------------------ popups
function Gui:_closePopup(instant)
	local p = self._popup
	if not p then return end
	self._popup = nil
	if p.OnClose then pcall(p.OnClose) end
	local f = p.Frame
	if instant or self._dead then pcall(function() f:Destroy() end); return end
	tw(f, { Size = UDim2.fromOffset(p.W, 0) }, 0.12)
	tw(p.Stroke, { Transparency = 1 }, 0.12)
	task.delay(0.14, function() pcall(function() f:Destroy() end) end)
end

function Gui:_openPopup(anchor, w, h, build, align)
	self:_closePopup(true)
	local s = self.UserScale
	local ap, as = anchor.AbsolutePosition, anchor.AbsoluteSize
	local vp = Screen.AbsoluteSize
	local x = (align == "left") and ap.X or (ap.X + as.X - w * s)
	x = math.clamp(x, 6, math.max(6, vp.X - w * s - 6))
	local below = ap.Y + as.Y + 4
	local flip = below + h * s > vp.Y - 6
	local f = new("Frame", {
		Name = "Popup", BackgroundColor3 = Theme.Panel, Size = UDim2.fromOffset(w, 0), Position = UDim2.fromOffset(x, flip and (ap.Y - 4) or below),
		AnchorPoint = Vector2.new(0, flip and 1 or 0), ClipsDescendants = true, Parent = PopupLayer,
	}, { corner(7), new("UIScale", { Scale = s }) })
	local st = addStroke(f, Theme.Accent2, 1, 1)
	acc(st, "Color", "dark")
	local rec = { Frame = f, Anchor = anchor, W = w, H = h, Stroke = st }
	self._popup = rec
	build(f, rec)
	tw(f, { Size = UDim2.fromOffset(w, h) }, 0.16, Enum.EasingStyle.Quart)
	tw(st, { Transparency = 0 }, 0.16)
	return rec
end

------------------------------------------------------------ items / flags
local Item = {}
Item.__index = Item
function Item:Set(v, silent)
	local nv = self._norm and self._norm(v)
	if nv == nil then return end
	self.Value = nv
	Gui.Flags[self.Flag] = nv
	if self._visual then self._visual(nv, silent) end
	if not silent then
		self.Changed:Fire(nv)
		Gui.Changed:Fire(self.Flag, nv)
		if self.Callback then task.spawn(self.Callback, nv) end
	end
end
function Item:Get() return self.Value end
function Item:OnChanged(cb) return self.Changed:Connect(cb) end
function Item:Init(def)
	self:Set(def, true)
	self.Default = deepcopy(self.Value)
end
function Item:_ser() return self.Value end
function Item:_de(d) return d end

function Gui:_item(kind, name, o)
	local base = o.Flag or ("auto_" .. kind .. "_" .. tostring(name):lower():gsub("[^%w]+", "_"))
	local flag, n = base, 1
	while self.Items[flag] do n += 1; flag = base .. "_" .. n end
	local it = setmetatable({ Kind = kind, Name = name, Flag = flag, Changed = Signal.new(), Callback = o.Callback, NoConfig = o.NoConfig }, Item)
	self.Items[flag] = it
	table.insert(self.ItemList, it)
	return it
end
function Gui:Get(flag) return self.Flags[flag] end
function Gui:Set(flag, v, silent) local it = self.Items[flag]; if it then it:Set(v, silent) end end
function Gui:GetColor(flag) local v = self.Flags[flag]; if v then return v.Color, v.A end end
function Gui:IsActive(flag)
	local it = self.Items[flag]
	if not it or it.Kind ~= "keybind" then return false end
	return it.Value.Mode == "Always" or it.Active == true
end
function Gui:OnChanged(flag, cb, now)
	local it = self.Items[flag]
	if not it then return end
	local c = it:OnChanged(cb)
	if now then task.spawn(cb, it.Value) end
	return c
end
function Gui:OnAction(id, cb) return self.Action:Connect(function(i, ...) if i == id then cb(...) end end) end
function Gui:OnUnload(cb) return self.Unloading:Connect(cb) end
function Gui:DumpFlags()
	local lines = {}
	for _, it in ipairs(self.ItemList) do lines[#lines + 1] = ("%-28s %-9s %s"):format(it.Flag, it.Kind, it.Name) end
	return table.concat(lines, "\n")
end
function Gui:ResetAll()
	for _, it in ipairs(self.ItemList) do
		if not it.NoConfig and it.Default ~= nil then it:Set(deepcopy(it.Default)) end
	end
end

------------------------------------------------------------ notifications / HUD
local NotifList = new("Frame", { AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -16, 1, -16), Size = UDim2.fromOffset(270, 400), BackgroundTransparency = 1, Parent = NotifLayer }, {
	new("UIListLayout", { Padding = UDim.new(0, 8), VerticalAlignment = Enum.VerticalAlignment.Bottom, SortOrder = Enum.SortOrder.LayoutOrder }),
})
function Gui:Notify(title, text, dur, kind)
	if self._dead or self.Flags.menu_notifs == false then return end
	dur = dur or 3.5
	self._notifN += 1
	local holder = new("Frame", { Size = UDim2.fromOffset(260, 58), BackgroundTransparency = 1, LayoutOrder = self._notifN, Parent = NotifList })
	local card = new("Frame", { Position = UDim2.fromOffset(300, 0), Size = UDim2.fromScale(1, 1), BackgroundColor3 = Theme.Panel, ClipsDescendants = true, Parent = holder }, { corner(8) })
	addStroke(card, Theme.Stroke, 1)
	local bar = new("Frame", { Size = UDim2.new(0, 3, 1, 0), BackgroundColor3 = kind == "bad" and Theme.Danger or kind == "good" and Theme.Good or Theme.Accent, Parent = card })
	if not kind or kind == "info" then acc(bar, "BackgroundColor3") end
	new("TextLabel", { Position = UDim2.fromOffset(14, 7), Size = UDim2.new(1, -22, 0, 16), Text = title, Font = Theme.FontBold, TextSize = 13, TextXAlignment = AX.Left, Parent = card })
	new("TextLabel", { Position = UDim2.fromOffset(14, 24), Size = UDim2.new(1, -22, 0, 26), Text = text or "", TextSize = 11, TextColor3 = Theme.SubText, TextXAlignment = AX.Left, TextYAlignment = AY.Top, TextWrapped = true, Parent = card })
	local prog = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.new(1, 0, 0, 2), BackgroundColor3 = Theme.Accent, Parent = card })
	acc(prog, "BackgroundColor3")
	tw(card, { Position = UDim2.fromOffset(0, 0) }, 0.35, Enum.EasingStyle.Back)
	tw(prog, { Size = UDim2.new(0, 0, 0, 2) }, dur, Enum.EasingStyle.Linear)
	task.delay(dur, function()
		if Gui._dead then return end
		tw(card, { Position = UDim2.fromOffset(300, 0) }, 0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		task.delay(0.35, function() pcall(function() holder:Destroy() end) end)
	end)
end

local Watermark = new("Frame", { Position = UDim2.fromOffset(14, 14), AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 26), BackgroundColor3 = Theme.Panel, BackgroundTransparency = 0.1, Visible = false, Parent = HudLayer }, { corner(7), padding(12, 0, 12, 0) })
addStroke(Watermark, Theme.Stroke, 1)
local wmBar = new("Frame", { Position = UDim2.fromOffset(-12, 0), Size = UDim2.new(0, 3, 1, 0), BackgroundColor3 = Theme.Accent, Parent = Watermark })
acc(wmBar, "BackgroundColor3")
local wmText = new("TextLabel", { AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 26), Text = "REMOTIO PRODUCT", Font = Theme.FontBold, TextSize = 12, Parent = Watermark })
makeDraggable(Watermark, Watermark)

local KeyList = new("Frame", { Position = UDim2.fromOffset(14, 300), Size = UDim2.fromOffset(170, 26), AutomaticSize = Enum.AutomaticSize.Y, BackgroundColor3 = Theme.Panel, BackgroundTransparency = 0.1, Visible = false, Parent = HudLayer }, { corner(7) })
addStroke(KeyList, Theme.Stroke, 1)
local klTitle = new("TextLabel", { Size = UDim2.new(1, 0, 0, 24), Text = "KEYBINDS", Font = Theme.FontBold, TextSize = 11, TextColor3 = Theme.SubText, Parent = KeyList })
local klBody = new("Frame", { Position = UDim2.fromOffset(0, 24), Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Parent = KeyList }, { vlist(0), padding(10, 0, 10, 6) })
makeDraggable(KeyList, klTitle)
function Gui:_updateKeyList()
	for _, c in ipairs(klBody:GetChildren()) do if c:IsA("TextLabel") then c:Destroy() end end
	local n = 0
	for _, b in ipairs(self._binds) do
		local v = b.Value
		if not b.IsMenu and v and (b.Active or v.Mode == "Always") and (v.Key ~= "None" or v.Mode == "Always") then
			n += 1
			local l = new("TextLabel", { Size = UDim2.new(1, 0, 0, 16), LayoutOrder = n, Text = b.Label .. "   [" .. v.Mode .. "]", TextSize = 11, TextXAlignment = AX.Left, Parent = klBody })
			acc(l, "TextColor3", "light")
		end
	end
end

------------------------------------------------------------ open / close
function Gui:SetOpen(v)
	if self._dead then return end
	if v == nil then v = not self.Open end
	if v == self.Open then return end
	self.Open = v
	self._openToken += 1
	local my = self._openToken
	self:_closePopup()
	if v then
		Root.Visible = true
		tw(animV, { Value = 1 }, 0.34, Enum.EasingStyle.Back)
		tw(Body, { GroupTransparency = 0 }, 0.22)
		tw(BorderStroke, { Transparency = 0.1 }, 0.3)
		tw(glowA, { Transparency = glowAT }, 0.3)
		tw(glowB, { Transparency = glowBT }, 0.3)
	else
		tw(animV, { Value = 0.94 }, 0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		tw(Body, { GroupTransparency = 1 }, 0.16)
		tw(BorderStroke, { Transparency = 1 }, 0.16)
		tw(glowA, { Transparency = 1 }, 0.16)
		tw(glowB, { Transparency = 1 }, 0.16)
		task.delay(0.22, function()
			if my == Gui._openToken and not Gui.Open then Root.Visible = false end
		end)
	end
	self.OpenChanged:Fire(v)
end

------------------------------------------------------------ tabs / pages / sections
local Tab, Page, Section, RowObj = {}, {}, {}, {}
Tab.__index, Page.__index, Section.__index, RowObj.__index = Tab, Page, Section, RowObj

function Gui:AddTab(name, icon)
	local tab = setmetatable({ Name = name, Pages = {}, Index = #self.Tabs + 1 }, Tab)
	tab.Y = 12 + (tab.Index - 1) * 40
	local btn = new("TextButton", { Position = UDim2.fromOffset(8, tab.Y), Size = UDim2.new(1, -16, 0, 34), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 1, Parent = Sidebar }, { corner(8) })
	acc(btn, "BackgroundColor3", "dark")
	local ic = new("TextLabel", { Position = UDim2.new(0, 8, 0.5, -11), Size = UDim2.fromOffset(22, 22), BackgroundColor3 = Theme.Raised, BackgroundTransparency = 0, Text = icon or name:sub(1, 1), Font = Theme.FontBold, TextSize = 12, TextColor3 = Theme.SubText, Parent = btn }, { corner(6) })
	local lb = new("TextLabel", { Position = UDim2.fromOffset(38, 0), Size = UDim2.new(1, -44, 1, 0), Text = name, Font = Theme.FontBold, TextSize = 13, TextColor3 = Theme.SubText, TextXAlignment = AX.Left, Parent = btn })
	tab.Button, tab.Icon, tab.LabelObj = btn, ic, lb
	local hover = false
	function tab:_style(active)
		self._active = active
		tw(btn, { BackgroundTransparency = active and 0.55 or (hover and 0.82 or 1) }, 0.18)
		tw(lb, { TextColor3 = (active or hover) and Theme.Text or Theme.SubText }, 0.18)
		tw(ic, { TextColor3 = active and Theme.Text or Theme.SubText, BackgroundColor3 = active and Theme.Accent2 or Theme.Raised }, 0.18)
	end
	btn.MouseEnter:Connect(function() hover = true; tab:_style(tab._active) end)
	btn.MouseLeave:Connect(function() hover = false; tab:_style(tab._active) end)
	btn.Activated:Connect(function() Gui:Goto(tab) end)
	tab.Bar = new("Frame", { Size = UDim2.new(1, 0, 0, 34), BackgroundTransparency = 1, Visible = false, Parent = Content })
	tab.Underline = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, -1), Size = UDim2.fromOffset(40, 2), BackgroundColor3 = Theme.Accent, Parent = tab.Bar }, { corner(1) })
	acc(tab.Underline, "BackgroundColor3")
	table.insert(self.Tabs, tab)
	return tab
end

function Tab:AddPage(name)
	local page = setmetatable({ Name = name, Tab = self, Sections = {}, _n = 0 }, Page)
	page.Canvas = new("CanvasGroup", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, GroupTransparency = 1, Visible = false, Parent = PageHost })
	page.Scroll = new("ScrollingFrame", {
		Size = UDim2.fromScale(1, 1), ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y, ElasticBehavior = Enum.ElasticBehavior.Never, ScrollBarImageColor3 = Theme.Accent, Parent = page.Canvas,
	}, { padding(10, 6, 12, 14) })
	acc(page.Scroll, "ScrollBarImageColor3")
	local holder = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Parent = page.Scroll }, {
		new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 10), SortOrder = Enum.SortOrder.LayoutOrder, VerticalAlignment = Enum.VerticalAlignment.Top }),
	})
	local function col(order)
		return new("Frame", { Size = UDim2.new(0.5, -5, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = order, Parent = holder }, { vlist(10) })
	end
	page.Cols = { Left = col(1), Right = col(2) }
	-- pill
	local tx = TextService:GetTextSize(name, 12, Theme.FontBold, Vector2.new(400, 20)).X
	local x = 12
	for _, p in ipairs(self.Pages) do x = p.PillX + p.PillW + 4 end
	page.PillX, page.PillW = x, tx + 24
	page.Pill = new("TextButton", { Position = UDim2.fromOffset(page.PillX, 4), Size = UDim2.fromOffset(page.PillW, 26), BackgroundTransparency = 1, Text = name, Font = Theme.FontBold, TextSize = 12, TextColor3 = Theme.SubText, Parent = self.Bar })
	page.Pill.MouseEnter:Connect(function() if Gui.CurrentPage ~= page then tw(page.Pill, { TextColor3 = Theme.Text }) end end)
	page.Pill.MouseLeave:Connect(function() if Gui.CurrentPage ~= page then tw(page.Pill, { TextColor3 = Theme.SubText }) end end)
	page.Pill.Activated:Connect(function() Gui:Goto(self, page) end)
	table.insert(self.Pages, page)
	table.insert(Gui._pages, page)
	return page
end

function Gui:Goto(tab, page)
	if self._dead then return end
	page = page or tab.Current or tab.Pages[1]
	if not page then return end
	local sameTab = self.CurrentTab == tab
	tab.Current = page
	self.CurrentTab = tab
	for _, t in ipairs(self.Tabs) do
		t:_style(t == tab)
		t.Bar.Visible = t == tab
	end
	tw(TabInd, { Position = UDim2.fromOffset(0, tab.Y + 7) }, 0.28, Enum.EasingStyle.Quint)
	for _, p in ipairs(tab.Pages) do tw(p.Pill, { TextColor3 = p == page and Theme.Text or Theme.SubText }, 0.18) end
	if sameTab then
		tw(tab.Underline, { Position = UDim2.new(0, page.PillX + 8, 1, -1), Size = UDim2.fromOffset(page.PillW - 16, 2) }, 0.25)
	else
		tab.Underline.Position = UDim2.new(0, page.PillX + 8, 1, -1)
		tab.Underline.Size = UDim2.fromOffset(page.PillW - 16, 2)
	end
	if self.CurrentPage == page then return end
	self._pageToken += 1
	local my = self._pageToken
	local old = self.CurrentPage
	self.CurrentPage = page
	if old then tw(old.Canvas, { GroupTransparency = 1 }, 0.1) end
	task.delay(old and 0.1 or 0, function()
		if my ~= Gui._pageToken or Gui._dead then return end
		for _, p in ipairs(Gui._pages) do if p ~= page then p.Canvas.Visible = false end end
		page.Canvas.Position = UDim2.fromOffset(0, 10)
		page.Canvas.GroupTransparency = 1
		page.Canvas.Visible = true
		tw(page.Canvas, { GroupTransparency = 0, Position = UDim2.fromOffset(0, 0) }, 0.24)
	end)
end

function Page:AddSection(title, side)
	local col = self.Cols[side or "Left"]
	self._n += 1
	local f = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundColor3 = Theme.Panel, BackgroundTransparency = 0.12, LayoutOrder = self._n, Parent = col }, { corner(8), vlist(0) })
	local st = addStroke(f, Theme.Stroke, 1)
	f.MouseEnter:Connect(function() tw(st, { Color = Theme.Accent2 }, 0.25) end)
	f.MouseLeave:Connect(function() tw(st, { Color = Theme.Stroke }, 0.25) end)
	local hd = new("Frame", { Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1, LayoutOrder = 0, Parent = f })
	local dot = new("Frame", { Position = UDim2.fromOffset(10, 9), Size = UDim2.fromOffset(3, 12), BackgroundColor3 = Theme.Accent, Parent = hd }, { corner(2) })
	acc(dot, "BackgroundColor3")
	new("TextLabel", { Position = UDim2.fromOffset(20, 0), Size = UDim2.new(1, -26, 1, 0), Text = title:upper(), Font = Theme.FontBold, TextSize = 11, TextColor3 = Theme.SubText, TextXAlignment = AX.Left, Parent = hd })
	local c = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = 1, Parent = f }, { padding(10, 0, 10, 10), vlist(6) })
	local sec = setmetatable({ Page = self, Title = title, Frame = f, Content = c, _n = 0 }, Section)
	table.insert(self.Sections, sec)
	return sec
end

function Section:_row(h, name, noSearch)
	self._n += 1
	local r = new("Frame", { Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 1, LayoutOrder = self._n, Parent = self.Content }, { corner(5) })
	if name and not noSearch then
		table.insert(Gui._index, { Name = name, Section = self.Title, Page = self.Page, Row = r })
	end
	return r
end

function Gui:_flash(row)
	tw(row, { BackgroundTransparency = 0.72 }, 0.15)
	task.delay(0.2, function() tw(row, { BackgroundTransparency = 1 }, 0.5) end)
	task.delay(0.8, function() tw(row, { BackgroundTransparency = 0.72 }, 0.15) end)
	task.delay(1.0, function() tw(row, { BackgroundTransparency = 1 }, 0.6) end)
end

------------------------------------------------------------ row objects (label + ext для цвета/бинда)
local attachColor, attachKey
local function newRowObj(row, labelX, text)
	local R = setmetatable({ Frame = row, LabelX = labelX, ExtW = 0 }, RowObj)
	R.Label = new("TextLabel", {
		Position = UDim2.fromOffset(labelX, 0), Size = UDim2.new(1, -labelX, 1, 0), Text = text, TextSize = 13, TextColor3 = Theme.SubText,
		TextXAlignment = AX.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = row,
	})
	return R
end
local function ensureExt(R, w)
	if not R.Ext then
		R.Ext = new("Frame", {
			AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0, 0, 1, 0), AutomaticSize = Enum.AutomaticSize.X,
			BackgroundTransparency = 1, ZIndex = 3, Parent = R.Frame,
		}, { new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, HorizontalAlignment = Enum.HorizontalAlignment.Right, VerticalAlignment = Enum.VerticalAlignment.Center, Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }) })
	end
	R.ExtW += w
	R.Label.Size = UDim2.new(1, -(R.LabelX + R.ExtW + 6), 1, 0)
	return R.Ext
end
function RowObj:AddColorPicker(name, o) return attachColor(self, name, o) end
function RowObj:AddKeybind(name, o) return attachKey(self, name, o) end
function RowObj:SetText(t) self.Label.Text = t end
function Item:AddColorPicker(name, o) return attachColor(self.RowObj, name, o) end
function Item:AddKeybind(name, o) return attachKey(self.RowObj, name, o) end

function Section:AddLabel(text, o)
	local row = self:_row(20, nil)
	local R = newRowObj(row, 0, text)
	if o and o.Color then R.Label.TextColor3 = o.Color end
	return R
end

function Section:AddSeparator(text)
	local row = self:_row(14, nil)
	local line = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.fromScale(1, 0), BackgroundTransparency = 1, Parent = row })
	new("Frame", { Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Theme.Stroke, BackgroundTransparency = 0.3, Parent = line })
	if text then
		new("TextLabel", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 14), BackgroundTransparency = 0, BackgroundColor3 = Color3.fromRGB(18, 15, 28), Text = "  " .. text .. "  ", TextSize = 10, Font = Theme.FontBold, TextColor3 = Theme.Dim, Parent = row })
	end
end

------------------------------------------------------------ toggle
function Section:AddToggle(name, o)
	o = o or {}
	local row = self:_row(26, name)
	local R = newRowObj(row, 26, name)
	local hit = new("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = row })
	local box = new("Frame", { Position = UDim2.new(0, 2, 0.5, -8), Size = UDim2.fromOffset(16, 16), BackgroundColor3 = Theme.Raised, Parent = row }, { corner(4) })
	local bst = addStroke(box, Theme.Stroke, 1)
	local fill = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(0, 0), BackgroundColor3 = Color3.new(1, 1, 1), Parent = box }, { corner(3) })
	acc(new("UIGradient", { Rotation = 45, Parent = fill }), "Color", "grad")
	local it = Gui:_item("toggle", name, o)
	it.RowObj = R
	local hover = false
	local function paint()
		if it.Value == nil then return end
		local on = it.Value
		tw(fill, { Size = on and UDim2.fromOffset(10, 10) or UDim2.fromOffset(0, 0) }, 0.18, Enum.EasingStyle.Back)
		tw(bst, { Color = on and Theme.Accent or (hover and Theme.Accent2 or Theme.Stroke) }, 0.15)
		tw(R.Label, { TextColor3 = (on or hover) and Theme.Text or Theme.SubText }, 0.15)
	end
	onAccent(paint)
	it._norm = function(v) return v and true or false end
	it._visual = paint
	hit.MouseEnter:Connect(function() hover = true; paint() end)
	hit.MouseLeave:Connect(function() hover = false; paint() end)
	hit.Activated:Connect(function() it:Set(not it.Value) end)
	it:Init(o.Default or false)
	return it
end

------------------------------------------------------------ slider
function Section:AddSlider(name, o)
	o = o or {}
	local min, max, step = o.Min or 0, o.Max or 100, o.Step or 1
	local ds = tostring(step):match("%.(%d+)$")
	local dec = o.Decimals or (ds and #ds or 0)
	local suffix = o.Suffix or ""
	local row = self:_row(40, name)
	new("TextLabel", { Size = UDim2.new(1, -70, 0, 18), Text = name, TextColor3 = Theme.SubText, TextSize = 13, TextXAlignment = AX.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = row })
	local valBox = new("TextBox", {
		AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.fromOffset(66, 18), BackgroundTransparency = 1,
		TextXAlignment = AX.Right, TextSize = 12, Font = Theme.FontBold, Parent = row,
	})
	acc(valBox, "TextColor3", "light")
	local track = new("Frame", { Position = UDim2.fromOffset(0, 26), Size = UDim2.new(1, 0, 0, 6), BackgroundColor3 = Theme.Raised, Parent = row }, { corner(3) })
	local fill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = Color3.new(1, 1, 1), Parent = track }, { corner(3) })
	acc(new("UIGradient", { Parent = fill }), "Color", "grad")
	local knob = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.fromOffset(11, 11), BackgroundColor3 = Color3.fromRGB(240, 235, 255), ZIndex = 2, Parent = track }, { corner(6) })
	local kst = addStroke(knob, Theme.Accent, 2)
	acc(kst, "Color")
	local hit = new("TextButton", { Position = UDim2.fromOffset(0, 18), Size = UDim2.new(1, 0, 0, 22), BackgroundTransparency = 1, ZIndex = 3, Parent = row })
	local it = Gui:_item("slider", name, o)
	local function fmt(v) return string.format("%." .. dec .. "f", v) .. suffix end
	it._norm = function(v)
		v = tonumber(v)
		if not v or v ~= v then return nil end
		v = min + math.floor((v - min) / step + 0.5) * step
		v = math.clamp(v, min, max)
		return tonumber(string.format("%." .. dec .. "f", v))
	end
	it._visual = function(v)
		local a = (v - min) / (max - min)
		tw(fill, { Size = UDim2.fromScale(a, 1) }, 0.08, Enum.EasingStyle.Sine)
		tw(knob, { Position = UDim2.fromScale(a, 0.5) }, 0.08, Enum.EasingStyle.Sine)
		if not valBox:IsFocused() then valBox.Text = fmt(v) end
	end
	local function fromX(x)
		local a = math.clamp((x - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1), 0, 1)
		it:Set(min + (max - min) * a)
	end
	hit.InputBegan:Connect(function(i)
		if not isPress(i) then return end
		tw(knob, { Size = UDim2.fromOffset(14, 14) }, 0.12)
		Gui:_drag(function(p) fromX(p.X) end, i, function() tw(knob, { Size = UDim2.fromOffset(11, 11) }, 0.12) end)
	end)
	valBox.Focused:Connect(function() valBox.Text = tostring(it.Value) end)
	valBox.FocusLost:Connect(function()
		local n = tonumber(valBox.Text:match("[-%d%.]+"))
		if n then it:Set(n) else valBox.Text = fmt(it.Value) end
		valBox.Text = fmt(it.Value)
	end)
	it:Init(o.Default or min)
	return it
end

------------------------------------------------------------ dropdown / multi
function Section:AddMultiDropdown(name, o) o = o or {}; o.Multi = true; return self:AddDropdown(name, o) end
function Section:AddDropdown(name, o)
	o = o or {}
	local multi = o.Multi
	local row = self:_row(28, name)
	new("TextLabel", { Size = UDim2.new(1, -140, 1, 0), Text = name, TextColor3 = Theme.SubText, TextSize = 13, TextXAlignment = AX.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = row })
	local box = new("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(132, 22), BackgroundColor3 = Theme.Raised, Parent = row }, { corner(5) })
	local bst = addStroke(box, Theme.Stroke, 1)
	local txt = new("TextLabel", { Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -24, 1, 0), TextSize = 12, TextXAlignment = AX.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = box })
	new("TextLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -7, 0.5, 0), Size = UDim2.fromOffset(10, 10), Text = "▼", TextSize = 7, TextColor3 = Theme.Dim, Parent = box })
	local it = Gui:_item(multi and "multi" or "dropdown", name, o)
	it.Options = deepcopy(o.Options or {})
	local function valid(opt) return table.find(it.Options, opt) ~= nil end
	if multi then
		it._norm = function(v)
			local t = {}
			if type(v) == "table" then
				for k, val in pairs(v) do
					if type(k) == "number" then if valid(val) then t[val] = true end
					elseif val and valid(k) then t[k] = true end
				end
			end
			return t
		end
		it._visual = function(v)
			local sel = {}
			for _, opt in ipairs(it.Options) do if v[opt] then sel[#sel + 1] = opt end end
			txt.Text = #sel == 0 and "None" or table.concat(sel, ", ")
		end
		function it:_ser() local sel = {}; for _, opt in ipairs(self.Options) do if self.Value[opt] then sel[#sel + 1] = opt end end; return sel end
	else
		it._norm = function(v) if valid(v) then return v end return nil end
		it._visual = function(v) txt.Text = tostring(v) end
	end
	local function open()
		if Gui._popup and Gui._popup.Anchor == box then Gui:_closePopup(); return end
		local n, rowH = #it.Options, 24
		local h = math.min(n, 7) * rowH + 8
		local rec = Gui:_openPopup(box, 132, h, function(f)
			local sc = new("ScrollingFrame", { Size = UDim2.fromScale(1, 1), ScrollBarThickness = 2, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Parent = f }, { padding(4), vlist(0) })
			local rows = {}
			local function refresh()
				for opt, r in pairs(rows) do
					local sel = multi and it.Value[opt] or (not multi and it.Value == opt)
					tw(r.t, { TextColor3 = sel and Theme.Text or Theme.SubText }, 0.12)
					tw(r.dot, { BackgroundTransparency = sel and 0 or 1 }, 0.12)
				end
			end
			for idx, opt in ipairs(it.Options) do
				local b = new("TextButton", { Size = UDim2.new(1, 0, 0, rowH), BackgroundColor3 = Theme.Accent2, BackgroundTransparency = 1, LayoutOrder = idx, Parent = sc }, { corner(5) })
				local t = new("TextLabel", { Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -24, 1, 0), Text = opt, TextSize = 12, TextXAlignment = AX.Left, Parent = b })
				local dot = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(6, 6), BackgroundColor3 = Theme.Accent, BackgroundTransparency = 1, Parent = b }, { corner(3) })
				acc(dot, "BackgroundColor3")
				rows[opt] = { t = t, dot = dot }
				b.MouseEnter:Connect(function() tw(b, { BackgroundTransparency = 0.6 }, 0.1) end)
				b.MouseLeave:Connect(function() tw(b, { BackgroundTransparency = 1 }, 0.1) end)
				b.Activated:Connect(function()
					if multi then
						local nv = table.clone(it.Value)
						nv[opt] = not nv[opt] or nil
						it:Set(nv)
						refresh()
					else
						it:Set(opt)
						Gui:_closePopup()
					end
				end)
			end
			refresh()
		end)
		tw(bst, { Color = Theme.Accent }, 0.15)
		rec.OnClose = function() tw(bst, { Color = Theme.Stroke }, 0.15) end
	end
	box.Activated:Connect(open)
	function it:Refresh(options)
		self.Options = deepcopy(options)
		self:Set(multi and self.Value or (valid(self.Value) and self.Value or options[1]), true)
		if not multi and not valid(self.Value) then self.Value = nil; txt.Text = "—" end
	end
	if multi then it:Init(o.Default or {}) else it:Init(o.Default or it.Options[1]) end
	return it
end

------------------------------------------------------------ color picker
attachColor = function(R, name, o)
	o = o or {}
	local ext = ensureExt(R, 30)
	local sw = new("TextButton", { Size = UDim2.fromOffset(24, 14), BackgroundColor3 = Color3.fromRGB(14, 12, 20), LayoutOrder = R.ExtW, Parent = ext }, { corner(4) })
	local sst = addStroke(sw, Theme.Stroke, 1)
	local sc = new("Frame", { Size = UDim2.fromScale(1, 1), Parent = sw }, { corner(4) })
	local it = Gui:_item("color", name, o)
	it.Label = name
	local useAlpha = o.Alpha
	local ui
	it._norm = function(v)
		local cur = it.Value
		local h, s, vv, a
		if typeof(v) == "Color3" then
			h, s, vv = v:ToHSV()
			a = cur and cur.A or (o.DefaultAlpha or 1)
			if cur and (s == 0 or vv == 0) then h = cur.H end
		elseif type(v) == "table" and v.H then
			h, s, vv, a = v.H, v.S, v.V, v.A or 1
		elseif type(v) == "table" and typeof(v.Color) == "Color3" then
			h, s, vv = v.Color:ToHSV(); a = v.A or (cur and cur.A or 1)
		else
			return nil
		end
		h, s, vv, a = math.clamp(h, 0, 0.999), math.clamp(s, 0, 1), math.clamp(vv, 0, 1), math.clamp(a, 0, 1)
		if not useAlpha then a = 1 end
		return { H = h, S = s, V = vv, A = a, Color = Color3.fromHSV(h, s, vv), Transparency = 1 - a }
	end
	local function paintPopup()
		if not ui then return end
		local v = it.Value
		ui.sv.BackgroundColor3 = Color3.fromHSV(v.H, 1, 1)
		ui.svc.Position = UDim2.fromScale(v.S, 1 - v.V)
		ui.huec.Position = UDim2.fromScale(0.5, v.H)
		if ui.alpha then ui.alpha.BackgroundColor3 = v.Color; ui.alphac.Position = UDim2.fromScale(v.A, 0.5); ui.atext.Text = ("A %d%%"):format(math.floor(v.A * 100 + 0.5)) end
		if not ui.hex:IsFocused() then
			local c = v.Color
			ui.hex.Text = string.format("#%02X%02X%02X", math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5))
		end
	end
	it._visual = function(v)
		sc.BackgroundColor3 = v.Color
		sc.BackgroundTransparency = 0.6 * (1 - v.A)
		paintPopup()
	end
	function it:_ser() local v = self.Value; return { v.H, v.S, v.V, v.A } end
	function it:_de(d) if type(d) == "table" then return { H = d[1] or 0, S = d[2] or 0, V = d[3] or 1, A = d[4] or 1 } end return d end
	local function open()
		if Gui._popup and Gui._popup.Anchor == sw then Gui:_closePopup(); return end
		local h = useAlpha and 178 or 156
		local rec = Gui:_openPopup(sw, 188, h, function(f)
			ui = {}
			ui.sv = new("Frame", { Position = UDim2.fromOffset(8, 8), Size = UDim2.fromOffset(150, 110), ClipsDescendants = true, Parent = f }, { corner(4) })
			new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), Parent = ui.sv }, { new("UIGradient", { Transparency = NumberSequence.new(0, 1) }) })
			new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), Parent = ui.sv }, { new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(1, 0) }) })
			ui.svc = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(10, 10), BackgroundTransparency = 1, ZIndex = 3, Parent = ui.sv }, { corner(5) })
			addStroke(ui.svc, Color3.new(1, 1, 1), 2)
			local svHit = new("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 4, Parent = ui.sv })
			svHit.InputBegan:Connect(function(i)
				if not isPress(i) then return end
				Gui:_drag(function(p)
					local a, s = ui.sv.AbsolutePosition, ui.sv.AbsoluteSize
					it:Set({ H = it.Value.H, S = math.clamp((p.X - a.X) / s.X, 0, 1), V = 1 - math.clamp((p.Y - a.Y) / s.Y, 0, 1), A = it.Value.A })
				end, i)
			end)
			local hue = new("Frame", { Position = UDim2.fromOffset(166, 8), Size = UDim2.fromOffset(14, 110), BackgroundColor3 = Color3.new(1, 1, 1), Parent = f }, { corner(4), new("UIGradient", {
				Rotation = 90, Color = ColorSequence.new({
					ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 0, 0)), ColorSequenceKeypoint.new(0.167, Color3.fromRGB(255, 255, 0)), ColorSequenceKeypoint.new(0.333, Color3.fromRGB(0, 255, 0)),
					ColorSequenceKeypoint.new(0.5, Color3.fromRGB(0, 255, 255)), ColorSequenceKeypoint.new(0.667, Color3.fromRGB(0, 0, 255)), ColorSequenceKeypoint.new(0.833, Color3.fromRGB(255, 0, 255)), ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 0, 0)),
				}) }) })
			ui.huec = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.new(1, 4, 0, 4), BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 3, Parent = hue }, { corner(2) })
			addStroke(ui.huec, Color3.new(0, 0, 0), 1)
			local hueHit = new("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 4, Parent = hue })
			hueHit.InputBegan:Connect(function(i)
				if not isPress(i) then return end
				Gui:_drag(function(p)
					local a, s = hue.AbsolutePosition, hue.AbsoluteSize
					it:Set({ H = math.clamp((p.Y - a.Y) / s.Y, 0, 0.999), S = it.Value.S, V = it.Value.V, A = it.Value.A })
				end, i)
			end)
			local hexY = 126
			if useAlpha then
				local back = new("Frame", { Position = UDim2.fromOffset(8, 126), Size = UDim2.fromOffset(172, 12), BackgroundColor3 = Color3.fromRGB(40, 36, 52), Parent = f }, { corner(4) })
				ui.alpha = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = it.Value.Color, Parent = back }, { corner(4), new("UIGradient", { Transparency = NumberSequence.new(1, 0) }) })
				ui.alphac = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.new(0, 4, 1, 4), BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 3, Parent = back }, { corner(2) })
				addStroke(ui.alphac, Color3.new(0, 0, 0), 1)
				local aHit = new("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 4, Parent = back })
				aHit.InputBegan:Connect(function(i)
					if not isPress(i) then return end
					Gui:_drag(function(p)
						local a, s = back.AbsolutePosition, back.AbsoluteSize
						it:Set({ H = it.Value.H, S = it.Value.S, V = it.Value.V, A = math.clamp((p.X - a.X) / s.X, 0, 1) })
					end, i)
				end)
				hexY = 148
			end
			ui.hex = new("TextBox", { Position = UDim2.fromOffset(8, hexY), Size = UDim2.fromOffset(100, 22), Font = Theme.FontBold, TextSize = 12, Parent = f }, { corner(5) })
			ui.hex.FocusLost:Connect(function()
				local r, g, b = ui.hex.Text:match("^#?(%x%x)(%x%x)(%x%x)$")
				if r then it:Set(Color3.fromRGB(tonumber(r, 16), tonumber(g, 16), tonumber(b, 16))) end
				paintPopup()
			end)
			ui.atext = new("TextLabel", { Position = UDim2.fromOffset(114, hexY), Size = UDim2.fromOffset(66, 22), Text = useAlpha and "A 100%" or "", TextSize = 11, TextColor3 = Theme.SubText, TextXAlignment = AX.Right, Parent = f })
			paintPopup()
		end)
		tw(sst, { Color = Theme.Accent }, 0.15)
		rec.OnClose = function() ui = nil; tw(sst, { Color = Theme.Stroke }, 0.15) end
	end
	sw.Activated:Connect(open)
	sw.MouseEnter:Connect(function() tw(sst, { Color = Theme.Accent2 }) end)
	sw.MouseLeave:Connect(function() if not (Gui._popup and Gui._popup.Anchor == sw) then tw(sst, { Color = Theme.Stroke }) end end)
	local def = o.Default or Color3.new(1, 1, 1)
	it:Init(typeof(def) == "Color3" and { Color = def, A = o.DefaultAlpha or 1 } or def)
	return it
end

function Section:AddColorPicker(name, o)
	local row = self:_row(24, name)
	local R = newRowObj(row, 0, name)
	local it = attachColor(R, name, o)
	it.RowObj = R
	return it
end

------------------------------------------------------------ keybind
attachKey = function(R, name, o)
	o = o or {}
	local ext = ensureExt(R, 54)
	local btn = new("TextButton", {
		AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 18), BackgroundColor3 = Theme.Raised, Font = Theme.FontBold, TextSize = 11,
		TextColor3 = Theme.SubText, Text = "None", LayoutOrder = R.ExtW + 100, Parent = ext,
	}, { corner(4), padding(7, 0, 7, 0) })
	local bst = addStroke(btn, Theme.Stroke, 1)
	local it = Gui:_item("keybind", name, o)
	it.IsMenu, it.Label, it.Active, it.Listening = o.Menu, name, false, false
	table.insert(Gui._binds, it)
	it._norm = function(v)
		local cur = it.Value or { Key = "None", Mode = "Toggle" }
		if type(v) == "string" then v = { Key = v } end
		if type(v) ~= "table" then return nil end
		local mode = v.Mode or cur.Mode
		if mode ~= "Hold" and mode ~= "Toggle" and mode ~= "Always" then mode = "Toggle" end
		if it.IsMenu then mode = "Toggle" end
		return { Key = v.Key or cur.Key or "None", Mode = mode }
	end
	it._visual = function(v)
		if not it.Listening then btn.Text = keyText(v.Key) end
		it.Active = v.Mode == "Always"
		tw(btn, { TextColor3 = (v.Key ~= "None" or v.Mode == "Always") and Theme.Text or Theme.Dim }, 0.15)
		Gui:_updateKeyList()
	end
	function it:_ser() return { self.Value.Key, self.Value.Mode } end
	function it:_de(d) if type(d) == "table" then return { Key = d[1] or "None", Mode = d[2] } end return d end
	function it:_setActive(b)
		if self.Active == b then return end
		self.Active = b
		Gui:_updateKeyList()
		Gui.Changed:Fire(self.Flag .. ":active", b)
	end
	function it:_startListen()
		Gui:_closePopup()
		if Gui._listen and Gui._listen ~= self then Gui._listen:_cancelListen() end
		Gui._listen, self.Listening = self, true
		btn.Text = "..."
		tw(bst, { Color = Theme.Accent }, 0.12)
	end
	function it:_cancelListen()
		Gui._listen, self.Listening = nil, false
		btn.Text = keyText(self.Value.Key)
		tw(bst, { Color = Theme.Stroke }, 0.12)
	end
	function it:_bind(key)
		self:_cancelListen()
		self:Set({ Key = key })
	end
	btn.Activated:Connect(function()
		if it.Listening then it:_cancelListen() else it:_startListen() end
	end)
	btn.MouseButton2Click:Connect(function()
		if it.IsMenu then return end
		if Gui._popup and Gui._popup.Anchor == btn then Gui:_closePopup(); return end
		Gui:_openPopup(btn, 96, 3 * 24 + 8, function(f)
			local c = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = f }, { padding(4), vlist(0) })
			for idx, mode in ipairs({ "Hold", "Toggle", "Always" }) do
				local b = new("TextButton", { Size = UDim2.new(1, 0, 0, 24), BackgroundColor3 = Theme.Accent2, BackgroundTransparency = 1, Text = mode, TextSize = 12, TextColor3 = it.Value.Mode == mode and Theme.Text or Theme.SubText, LayoutOrder = idx, Parent = c }, { corner(5) })
				b.MouseEnter:Connect(function() tw(b, { BackgroundTransparency = 0.6 }, 0.1) end)
				b.MouseLeave:Connect(function() tw(b, { BackgroundTransparency = 1 }, 0.1) end)
				b.Activated:Connect(function() it:Set({ Mode = mode }); Gui:_closePopup() end)
			end
		end)
	end)
	it:Init(o.Default or { Key = "None", Mode = "Toggle" })
	return it
end

function Section:AddKeybind(name, o)
	local row = self:_row(24, name)
	local R = newRowObj(row, 0, name)
	local it = attachKey(R, name, o)
	it.RowObj = R
	return it
end

------------------------------------------------------------ button / textbox
function Section:AddButton(name, o)
	o = o or {}
	local row = self:_row(28, name)
	local danger = o.Danger
	local base = danger and Color3.fromRGB(46, 18, 30) or Theme.Raised
	local b = new("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = base, Text = name, Font = Theme.FontBold, TextSize = 12, TextColor3 = danger and Theme.Danger or Theme.Text, Parent = row }, { corner(6) })
	local bst = addStroke(b, danger and Color3.fromRGB(110, 36, 62) or Theme.Stroke, 1)
	local armed, armToken = false, 0
	b.MouseEnter:Connect(function() tw(bst, { Color = danger and Theme.Danger or Theme.Accent }) end)
	b.MouseLeave:Connect(function() tw(bst, { Color = danger and Color3.fromRGB(110, 36, 62) or Theme.Stroke }) end)
	b.Activated:Connect(function()
		if o.Confirm and not armed then
			armed = true
			armToken += 1
			local my = armToken
			b.Text = o.ConfirmText or "Click again to confirm"
			task.delay(2.5, function() if armToken == my then armed = false; b.Text = name end end)
			return
		end
		armed = false
		armToken += 1
		b.Text = name
		tw(b, { BackgroundColor3 = danger and Color3.fromRGB(90, 30, 52) or Theme.Accent2 }, 0.07)
		task.delay(0.09, function() tw(b, { BackgroundColor3 = base }, 0.3) end)
		if o.Callback then task.spawn(o.Callback) end
		if o.Id then Gui.Action:Fire(o.Id) end
	end)
	return { Frame = row, Button = b, SetText = function(_, t) name = t; b.Text = t end }
end

function Section:AddTextbox(name, o)
	o = o or {}
	local row = self:_row(28, name)
	new("TextLabel", { Size = UDim2.new(1, -140, 1, 0), Text = name, TextColor3 = Theme.SubText, TextSize = 13, TextXAlignment = AX.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = row })
	local box = new("TextBox", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(132, 22), PlaceholderText = o.Placeholder or "", TextXAlignment = AX.Left, Parent = row }, { corner(5), padding(8, 0, 8, 0) })
	local st = addStroke(box, Theme.Stroke, 1)
	box.Focused:Connect(function() tw(st, { Color = Theme.Accent }) end)
	local it = Gui:_item("textbox", name, o)
	it._norm = function(v) return tostring(v or "") end
	it._visual = function(v) if not box:IsFocused() then box.Text = v end end
	box.FocusLost:Connect(function() tw(st, { Color = Theme.Stroke }); it:Set(box.Text) end)
	it:Init(o.Default or "")
	return it
end

------------------------------------------------------------ previews (UI-only, читают флаги)
local function rect(parent, x, y, w, h, color, r)
	local f = new("Frame", { Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), BackgroundColor3 = color, Parent = parent })
	if r then corner(r).Parent = f end
	return f
end
local function lineTo(f, x0, y0, x1, y1, th)
	local dx, dy = x1 - x0, y1 - y0
	f.Size = UDim2.fromOffset(math.sqrt(dx * dx + dy * dy), th)
	f.Position = UDim2.fromOffset((x0 + x1) / 2, (y0 + y1) / 2)
	f.Rotation = math.deg(math.atan2(dy, dx))
end
local function lineFrame(parent)
	return new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), BackgroundColor3 = Color3.new(1, 1, 1), Parent = parent })
end

local function safeSubscribe(signalOrTable, fn)
	if type(signalOrTable) == "userdata" or (type(signalOrTable) == "table" and type(signalOrTable.Connect) == "function") then
		return conn(signalOrTable, fn)
	end
	if Gui and type(Gui.OnChanged) == "function" then
		local ok, unsub = pcall(Gui.OnChanged, Gui, "*", fn)
		if ok then
			return { Disconnect = function() if type(unsub) == "function" then pcall(unsub) end end }
		end
	end
	if type(signalOrTable) == "table" then
		table.insert(signalOrTable, fn)
		return {
			Disconnect = function()
				local idx = table.find(signalOrTable, fn)
				if idx then table.remove(signalOrTable, idx) end
			end,
		}
	end
	return { Disconnect = function() end }
end

local function watchPrefix(prefixes, fn)
	local pending = false
	local function onFlagChanged(flag)
		if type(flag) ~= "string" then
			if not pending then
				pending = true
				task.defer(function() pending = false; if not Gui._dead then pcall(fn) end end)
			end
			return
		end
		for _, p in ipairs(prefixes) do
			if flag:sub(1, #p) == p then
				if not pending then
					pending = true
					task.defer(function() pending = false; if not Gui._dead then pcall(fn) end end)
				end
				return
			end
		end
	end
	safeSubscribe(Gui.Changed, onFlagChanged)
end

function Section:AddESPPreview()
	local row = self:_row(272, "ESP Preview", true)
	local card = new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromScale(0.5, 0), Size = UDim2.fromOffset(250, 270), BackgroundColor3 = Color3.fromRGB(10, 8, 16), ClipsDescendants = true, Parent = row }, { corner(8) })
	addStroke(card, Theme.Stroke, 1)
	for i = 1, 6 do local l = rect(card, i * 36, 0, 1, 270, Theme.Accent, nil); l.BackgroundTransparency = 0.94; acc(l, "BackgroundColor3") end
	for i = 1, 7 do local l = rect(card, 0, i * 36, 250, 1, Theme.Accent, nil); l.BackgroundTransparency = 0.94; acc(l, "BackgroundColor3") end
	local stage = new("Frame", { Position = UDim2.fromOffset(70, 19), Size = UDim2.fromOffset(140, 232), BackgroundTransparency = 1, Parent = card })
	local BX, BY, BW, BH = 25, 28, 90, 176
	local box = new("Frame", { Position = UDim2.fromOffset(BX, BY), Size = UDim2.fromOffset(BW, BH), BackgroundTransparency = 1, Parent = stage })
	local figBase = Color3.fromRGB(40, 34, 60)
	local fig = {
		rect(box, 34, 11, 22, 22, figBase, 11), rect(box, 28, 36, 34, 54, figBase, 4), rect(box, 14, 38, 11, 48, figBase, 4),
		rect(box, 65, 38, 11, 48, figBase, 4), rect(box, 30, 92, 14, 70, figBase, 4), rect(box, 46, 92, 14, 70, figBase, 4),
	}
	local fillF = new("Frame", { Size = UDim2.fromScale(1, 1), Parent = box })
	local outline = new("Frame", { Position = UDim2.fromOffset(-1, -1), Size = UDim2.new(1, 2, 1, 2), BackgroundTransparency = 1, Parent = box }, { new("UICorner", { CornerRadius = UDim.new(0, 0) }) })
	local outSt = addStroke(outline, Color3.new(0, 0, 0), 3)
	local main = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = box })
	local mainCorner = new("UICorner", { CornerRadius = UDim.new(0, 0), Parent = main })
	local mainSt = addStroke(main, Color3.new(1, 1, 1), 1)
	local corners = {}
	for i = 1, 8 do corners[i] = new("Frame", { BackgroundColor3 = Color3.new(1, 1, 1), Parent = box }) end
	local bones = {}
	for i = 1, 7 do bones[i] = lineFrame(box) end
	local ring = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(45, 22), BackgroundTransparency = 1, Parent = box }, { corner(60) })
	local ringSt = addStroke(ring, Color3.new(1, 1, 1), 1)
	local dot = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(45, 22), Size = UDim2.fromOffset(5, 5), BackgroundColor3 = Color3.new(1, 1, 1), Parent = box }, { corner(3) })
	local hpTrack = new("Frame", { BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 0.35, Parent = box })
	local hpFill = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Parent = hpTrack })
	local hpText = new("TextLabel", { Size = UDim2.fromOffset(24, 10), TextSize = 9, Font = Theme.FontBold, Parent = box })
	local nameL = new("TextLabel", { Position = UDim2.fromOffset(0, BY - 17), Size = UDim2.fromOffset(140, 14), Font = Theme.FontBold, Parent = stage })
	local distL = new("TextLabel", { Size = UDim2.fromOffset(140, 12), Font = Theme.FontBold, Parent = stage })
	local wpnL = new("TextLabel", { Size = UDim2.fromOffset(140, 12), Font = Theme.FontBold, Parent = stage })
	local flagsL = new("TextLabel", { Size = UDim2.fromOffset(46, 70), TextSize = 9, Font = Theme.FontBold, TextXAlignment = AX.Left, TextYAlignment = AY.Top, Parent = box })
	acc(flagsL, "TextColor3", "light")
	local snap = lineFrame(card)
	local arrow = new("TextLabel", { Position = UDim2.fromOffset(16, 14), Size = UDim2.fromOffset(16, 16), Text = "▲", Rotation = 38, TextSize = 14, Parent = card })

	local function render()
		local function F(k, d) local v = Gui.Flags[k]; if v == nil then return d end return v end
		local function col(k, d) local v = Gui.Flags[k]; return v and v.Color or d end
		local function alp(k) local v = Gui.Flags[k]; return v and v.A or 1 end
		local master = F("esp_enabled", true)
		local function on(k) return master and F(k, false) end
		local mode = F("esp_color_mode", "Static")
		local function pc(k)
			if mode == "Team" then return col("esp_col_reds", Color3.fromRGB(255, 80, 80)) end
			if mode == "Visibility" then return col("esp_col_visible", Color3.fromRGB(120, 255, 160)) end
			return col(k, Color3.new(1, 1, 1))
		end
		-- figure / chams
		local cham = F("chm_enabled", false)
		for _, p in ipairs(fig) do
			p.BackgroundColor3 = cham and col("chm_fill", figBase) or figBase
			p.BackgroundTransparency = cham and math.clamp(1 - alp("chm_fill"), 0, 0.8) or 0
		end
		-- box
		local style, th = F("esp_box_style", "Full"), F("esp_box_thick", 1)
		local boxOn = on("esp_box")
		main.Visible = boxOn and style ~= "Corner"
		mainSt.Color, mainSt.Thickness = pc("esp_box_color"), th
		mainCorner.CornerRadius = UDim.new(0, style == "Rounded" and 8 or 0)
		outline.Visible = boxOn and F("esp_outline", false) and style ~= "Corner"
		outSt.Thickness, outSt.Color = th + 2, col("esp_outline_color", Color3.new(0, 0, 0))
		outline:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(0, style == "Rounded" and 9 or 0)
		local len = 20
		local cc = pc("esp_box_color")
		local defs = { { 0, 0, len, th }, { 0, 0, th, len }, { BW - len, 0, len, th }, { BW - th, 0, th, len }, { 0, BH - th, len, th }, { 0, BH - len, th, len }, { BW - len, BH - th, len, th }, { BW - th, BH - len, th, len } }
		for i, d in ipairs(defs) do
			local c = corners[i]
			c.Visible = boxOn and style == "Corner"
			c.Position, c.Size, c.BackgroundColor3 = UDim2.fromOffset(d[1], d[2]), UDim2.fromOffset(d[3], d[4]), cc
		end
		fillF.Visible = on("esp_fill")
		fillF.BackgroundColor3 = col("esp_fill_color", Color3.fromRGB(150, 80, 255))
		fillF.BackgroundTransparency = 1 - alp("esp_fill_color")
		-- skeleton
		local sk = on("esp_skel")
		local bt, bc = F("esp_bone_thick", 1), pc("esp_skel_color")
		local pts = { { 45, 33, 45, 92 }, { 16, 40, 74, 40 }, { 16, 40, 16, 86 }, { 74, 40, 74, 86 }, { 37, 92, 53, 92 }, { 37, 92, 37, 162 }, { 53, 92, 53, 162 } }
		for i, p in ipairs(pts) do
			bones[i].Visible = sk
			bones[i].BackgroundColor3 = bc
			lineTo(bones[i], p[1], p[2], p[3], p[4], bt)
		end
		-- head
		local hOn, hs, hstyle, hc = on("esp_head"), F("esp_head_size", 8), F("esp_head_style", "Circle"), pc("esp_head_color")
		ring.Visible = hOn and hstyle ~= "Dot"
		ring.Size = UDim2.fromOffset(hs * 2 + 4, hs * 2 + 4)
		ringSt.Color = hc
		dot.Visible = hOn and hstyle ~= "Circle"
		dot.BackgroundColor3 = hc
		-- health
		local hp = 0.76
		local hpOn, hpPos = on("esp_hp"), F("esp_hp_pos", "Left")
		hpTrack.Visible = hpOn
		hpFill.BackgroundColor3 = col("esp_hp_low", Color3.fromRGB(255, 70, 70)):Lerp(col("esp_hp_high", Color3.fromRGB(90, 255, 140)), hp)
		if hpPos == "Bottom" then
			hpTrack.Position, hpTrack.Size = UDim2.fromOffset(0, BH + 3), UDim2.fromOffset(BW, 3)
			hpFill.AnchorPoint, hpFill.Position, hpFill.Size = Vector2.new(0, 0), UDim2.fromScale(0, 0), UDim2.fromScale(hp, 1)
		else
			hpTrack.Position = UDim2.fromOffset(hpPos == "Left" and -6 or BW + 3, 0)
			hpTrack.Size = UDim2.fromOffset(3, BH)
			hpFill.AnchorPoint, hpFill.Position, hpFill.Size = Vector2.new(0, 1), UDim2.fromScale(0, 1), UDim2.fromScale(1, hp)
		end
		hpText.Visible = hpOn and on("esp_hp_text") and hpPos ~= "Bottom"
		hpText.Text = "76"
		hpText.TextXAlignment = hpPos == "Left" and AX.Right or AX.Left
		hpText.Position = UDim2.fromOffset(hpPos == "Left" and -32 or BW + 8, (1 - hp) * BH - 5)
		hpText.TextColor3 = hpFill.BackgroundColor3
		-- text
		local ts = F("esp_text_size", 12)
		local fonts = { Gotham = Enum.Font.GothamBold, Code = Enum.Font.Code, Arial = Enum.Font.ArialBold, Ubuntu = Enum.Font.Ubuntu }
		local fnt = fonts[F("esp_font", "Gotham")] or Enum.Font.GothamBold
		local bottomHP = hpOn and hpPos == "Bottom"
		for _, l in ipairs({ nameL, distL, wpnL, hpText }) do l.Font, l.TextSize = fnt, math.min(ts, 13) end
		nameL.Visible = on("esp_name")
		nameL.Text = F("esp_name_src", "Display Name") == "Display Name" and "Reds Player" or "xX_reds_Xx"
		nameL.TextColor3 = pc("esp_name_color")
		local y = BY + BH + (bottomHP and 8 or 3)
		distL.Visible = on("esp_dist")
		distL.Position = UDim2.fromOffset(0, y)
		distL.Text = F("esp_units", "Studs") == "Studs" and "[ 508 st ]" or "[ 142 m ]"
		distL.TextColor3 = pc("esp_dist_color")
		if distL.Visible then y += 12 end
		wpnL.Visible = on("esp_weapon")
		wpnL.Position = UDim2.fromOffset(0, y)
		wpnL.Text = "Rifle"
		wpnL.TextColor3 = pc("esp_weapon_color")
		local tagMap = { { "ForceField", "FF" }, { "Low Health", "LOW" }, { "Reloading", "RELOAD" }, { "Aiming", "ADS" }, { "Bot", "BOT" }, { "Team", "REDS" } }
		local sel, fl = F("esp_flags", {}), {}
		for _, t in ipairs(tagMap) do if sel[t[1]] then fl[#fl + 1] = t[2] end end
		flagsL.Visible = master and #fl > 0
		flagsL.Text = table.concat(fl, "\n")
		flagsL.Position = UDim2.fromOffset(BW + (hpOn and hpPos == "Right" and 28 or 8), 0)
		-- snapline / arrow
		local sOn, origin = on("esp_snap"), F("esp_snap_origin", "Bottom")
		snap.Visible = sOn
		snap.BackgroundColor3 = pc("esp_snap_color")
		local ox, oy, tx, ty = 125, 270, 140, 19 + BY + BH
		if origin == "Top" then oy, ty = 0, 19 + BY elseif origin == "Center" or origin == "Mouse" then oy, ty = 135, 19 + BY + BH / 2 end
		lineTo(snap, ox, oy, tx, ty, 1)
		arrow.Visible = on("esp_arrows")
		arrow.TextColor3 = pc("esp_arrow_color")
		arrow.TextSize = 8 + F("esp_arrow_size", 12) * 0.5
	end
	watchPrefix({ "esp_", "chm_" }, render)
	task.defer(render)
	return { Render = render }
end

function Section:AddCrosshairPreview()
	local row = self:_row(150, "Crosshair Preview", true)
	local card = new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromScale(0.5, 0), Size = UDim2.fromOffset(250, 140), BackgroundColor3 = Color3.fromRGB(10, 8, 16), ClipsDescendants = true, Parent = row }, { corner(8) })
	addStroke(card, Theme.Stroke, 1)
	for i = 1, 6 do local l = rect(card, i * 36, 0, 1, 140, Theme.Accent, nil); l.BackgroundTransparency = 0.94; acc(l, "BackgroundColor3") end
	for i = 1, 3 do local l = rect(card, 0, i * 35, 250, 1, Theme.Accent, nil); l.BackgroundTransparency = 0.94; acc(l, "BackgroundColor3") end
	local bars, strokes = {}, {}
	for i = 1, 4 do
		bars[i] = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), BackgroundColor3 = Color3.new(1, 1, 1), Parent = card })
		strokes[i] = addStroke(bars[i], Color3.new(0, 0, 0), 1)
	end
	local dot = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(125, 70), BackgroundColor3 = Color3.new(1, 1, 1), Parent = card }, { corner(6) })
	local dotSt = addStroke(dot, Color3.new(0, 0, 0), 1)
	local circle = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(125, 70), BackgroundTransparency = 1, Parent = card }, { corner(100) })
	local cirSt = addStroke(circle, Color3.new(1, 1, 1), 1)
	local function render()
		local function F(k, d) local v = Gui.Flags[k]; if v == nil then return d end return v end
		local en = F("xh_enabled", false)
		local style, size, gap, th = F("xh_style", "Cross"), F("xh_size", 8), F("xh_gap", 4), F("xh_thick", 2)
		local cv = Gui.Flags.xh_color
		local c = cv and cv.Color or Color3.new(1, 1, 1)
		local tr = 1 - F("xh_opacity", 100) / 100
		local outl = F("xh_outline", true)
		local cx, cy = 125, 70
		local centers = { { cx - gap - size / 2, cy, size, th }, { cx + gap + size / 2, cy, size, th }, { cx, cy - gap - size / 2, th, size }, { cx, cy + gap + size / 2, th, size } }
		for i, d in ipairs(centers) do
			bars[i].Visible = en and (style == "Cross" or style == "Cross + Dot")
			bars[i].Position, bars[i].Size = UDim2.fromOffset(d[1], d[2]), UDim2.fromOffset(d[3], d[4])
			bars[i].BackgroundColor3, bars[i].BackgroundTransparency = c, tr
			strokes[i].Enabled, strokes[i].Transparency = outl, tr
		end
		dot.Visible = en and (style == "Dot" or style == "Cross + Dot")
		dot.Size = UDim2.fromOffset(th + 2, th + 2)
		dot.BackgroundColor3, dot.BackgroundTransparency = c, tr
		dotSt.Enabled = outl
		circle.Visible = en and style == "Circle"
		circle.Size = UDim2.fromOffset((gap + size) * 2, (gap + size) * 2)
		cirSt.Color, cirSt.Thickness, cirSt.Transparency = c, th, tr
	end
	watchPrefix({ "xh_" }, render)
	task.defer(render)
	return { Render = render }
end

------------------------------------------------------------ config system
local FS = { write = ex("writefile"), read = ex("readfile"), list = ex("listfiles"), del = ex("delfile"), isfile = ex("isfile"), isfolder = ex("isfolder"), mk = ex("makefolder") }
local DIR, CDIR = "REMOTIO", "REMOTIO/VoxelWar"
local CFGDIR = CDIR .. "/configs"
local hasFS = FS.write and FS.read and FS.mk and FS.isfile and FS.isfolder and true or false
if hasFS then
	for _, d in ipairs({ DIR, CDIR, CFGDIR }) do
		pcall(function() if not FS.isfolder(d) then FS.mk(d) end end)
	end
end
Gui.HasFS, Gui._mem = hasFS, {}

local function cfgName(n) return tostring(n):gsub("[^%w_%- ]", ""):sub(1, 40) end
function Gui:ListConfigs()
	local out = {}
	if hasFS and FS.list then
		local ok, files = pcall(FS.list, CFGDIR)
		if ok and type(files) == "table" then
			for _, p in ipairs(files) do
				local n = tostring(p):match("([^/\\]+)%.json$")
				if n then out[#out + 1] = n end
			end
		end
	end
	for n in pairs(self._mem) do if not table.find(out, n) then out[#out + 1] = n end end
	table.sort(out)
	return out
end
function Gui:_serialize()
	local flags = {}
	for _, it in ipairs(self.ItemList) do
		if not it.NoConfig then
			local ok, v = pcall(it._ser, it)
			if ok then flags[it.Flag] = v end
		end
	end
	return { version = 1, place = PLACE_ID, flags = flags }
end
function Gui:_apply(data)
	local n = 0
	if type(data) ~= "table" or type(data.flags) ~= "table" then return 0 end
	for flag, d in pairs(data.flags) do
		local it = self.Items[flag]
		if it and not it.NoConfig then
			local ok = pcall(function() it:Set(it:_de(d)) end)
			if ok then n += 1 end
		end
	end
	return n
end
function Gui:SaveConfig(name)
	name = cfgName(name or "")
	if name == "" then return false, "empty name" end
	local ok, js = pcall(HttpService.JSONEncode, HttpService, self:_serialize())
	if not ok then return false, "encode failed" end
	if hasFS then
		local w, err = pcall(FS.write, CFGDIR .. "/" .. name .. ".json", js)
		if not w then return false, tostring(err) end
	else
		self._mem[name] = js
	end
	return true
end
function Gui:LoadConfig(name)
	name = cfgName(name or "")
	local js = self._mem[name]
	if hasFS and FS.isfile(CFGDIR .. "/" .. name .. ".json") then
		local ok, r = pcall(FS.read, CFGDIR .. "/" .. name .. ".json")
		if ok then js = r end
	end
	if not js then return false, "not found" end
	local ok, data = pcall(HttpService.JSONDecode, HttpService, js)
	if not ok then return false, "bad json" end
	return true, self:_apply(data)
end
function Gui:DeleteConfig(name)
	name = cfgName(name or "")
	self._mem[name] = nil
	if hasFS and FS.del then pcall(FS.del, CFGDIR .. "/" .. name .. ".json") end
	return true
end

------------------------------------------------------------ search
local function runSearch()
	local q = (SearchBox.Text:gsub("^%s+", "")):gsub("%s+$", ""):lower()
	if q == "" then Gui:_closePopup(); return end
	local res = {}
	for _, e in ipairs(Gui._index) do
		if e.Name:lower():find(q, 1, true) then res[#res + 1] = e; if #res >= 8 then break end end
	end
	local rowH = 34
	local h = math.max(1, #res) * rowH + 8
	local function fill(f)
		for _, c in ipairs(f:GetChildren()) do if c:IsA("ScrollingFrame") then c:Destroy() end end
		local sc = new("ScrollingFrame", { Size = UDim2.fromScale(1, 1), ScrollBarThickness = 0, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Parent = f }, { padding(4), vlist(0) })
		if #res == 0 then
			new("TextLabel", { Size = UDim2.new(1, 0, 0, rowH), Text = "No results", TextColor3 = Theme.Dim, TextSize = 12, Parent = sc })
		end
		for idx, e in ipairs(res) do
			local b = new("TextButton", { Size = UDim2.new(1, 0, 0, rowH), BackgroundColor3 = Theme.Accent2, BackgroundTransparency = 1, LayoutOrder = idx, Parent = sc }, { corner(5) })
			new("TextLabel", { Position = UDim2.fromOffset(8, 2), Size = UDim2.new(1, -16, 0, 16), Text = e.Name, TextSize = 12, Font = Theme.FontBold, TextXAlignment = AX.Left, Parent = b })
			new("TextLabel", { Position = UDim2.fromOffset(8, 17), Size = UDim2.new(1, -16, 0, 14), Text = e.Page.Tab.Name .. "  ›  " .. e.Page.Name .. "  ›  " .. e.Section, TextSize = 10, TextColor3 = Theme.Dim, TextXAlignment = AX.Left, Parent = b })
			b.MouseEnter:Connect(function() tw(b, { BackgroundTransparency = 0.6 }, 0.1) end)
			b.MouseLeave:Connect(function() tw(b, { BackgroundTransparency = 1 }, 0.1) end)
			b.Activated:Connect(function()
				Gui:_closePopup()
				SearchBox.Text = ""
				Gui:Goto(e.Page.Tab, e.Page)
				task.delay(0.35, function()
					if Gui._dead then return end
					local sc2 = e.Page.Scroll
					local y = (e.Row.AbsolutePosition.Y - sc2.AbsolutePosition.Y) / math.max(RootScale.Scale, 0.01) + sc2.CanvasPosition.Y - 16
					tw(sc2, { CanvasPosition = Vector2.new(0, math.max(0, y)) }, 0.3)
					Gui:_flash(e.Row)
				end)
			end)
		end
	end
	local p = Gui._popup
	if p and p.Anchor == SearchBox then
		fill(p.Frame)
		p.H = h
		tw(p.Frame, { Size = UDim2.fromOffset(p.W, h) }, 0.12)
	else
		Gui:_openPopup(SearchBox, 270, h, fill)
	end
end
SearchBox:GetPropertyChangedSignal("Text"):Connect(runSearch)

------------------------------------------------------------ global input (binds / popups / menu key)
conn(UIS.InputBegan, function(i, gp)
	if Gui._dead then return end
	local p = Gui._popup
	local t = i.UserInputType
	if p and (t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.MouseButton2 or t == Enum.UserInputType.Touch) then
		local m = mouse(i)
		if not inside(p.Frame, m) and not inside(p.Anchor, m) then Gui:_closePopup() end
	end
	local k = inputKey(i)
	if Gui._listen then
		local it = Gui._listen
		if not k then return end
		if k == "Escape" or k == "Backspace" then it:_bind("None")
		elseif k == "MouseButton1" then it:_cancelListen()
		else it:_bind(k) end
		return
	end
	if gp or not k or UIS:GetFocusedTextBox() then return end
	for _, b in ipairs(Gui._binds) do
		local v = b.Value
		if v and v.Key == k and k ~= "None" then
			if b.IsMenu then Gui:SetOpen()
			elseif v.Mode == "Hold" then b:_setActive(true)
			elseif v.Mode == "Toggle" then b:_setActive(not b.Active) end
		end
	end
end)
conn(UIS.InputEnded, function(i)
	if Gui._dead then return end
	local k = inputKey(i)
	if not k then return end
	for _, b in ipairs(Gui._binds) do
		if b.Value and b.Value.Key == k and b.Value.Mode == "Hold" then b:_setActive(false) end
	end
end)

------------------------------------------------------------ heartbeat (border / particles / fps)
local fpsAcc, fpsN, fps = 0, 0, 60
conn(RunService.Heartbeat, function(dt)
	if Gui._dead then return end
	fpsAcc += dt; fpsN += 1
	if fpsAcc >= 0.5 then
		fps = fpsN / fpsAcc
		fpsAcc, fpsN = 0, 0
		if Watermark.Visible then
			wmText.Text = ("REMOTIO PRODUCT   |   Voxel War   |   %d fps   |   %s"):format(math.floor(fps + 0.5), lpName)
		end
	end
	if Root.Visible then
		borderGrad.Rotation = (borderGrad.Rotation + dt * 28) % 360
		if pCount > 0 then
			local now = os.clock()
			for i = 1, pCount do
				local p = Particles[i]
				p.y -= p.vy * dt
				p.x += p.vx * dt
				if p.y < -6 then p.y = H + 6; p.x = math.random() * W end
				p.f.Position = UDim2.fromOffset(p.x, p.y)
				p.f.BackgroundTransparency = 0.62 + 0.3 * math.sin(now * 1.2 + p.ph)
			end
		end
	end
end)
local shimmerThread = task.spawn(function()
	while not Gui._dead do
		task.wait(5.5)
		if Gui.Open and Gui.Flags.menu_shimmer ~= false and not Gui._dead then
			Shimmer.Position = UDim2.fromOffset(-160, 270)
			Shimmer.Visible = true
			tw(Shimmer, { Position = UDim2.fromOffset(940, 270) }, 1.3, Enum.EasingStyle.Sine)
			task.delay(1.4, function() Shimmer.Visible = false end)
		end
	end
end)
Gui._maid:Give(function() pcall(task.cancel, shimmerThread) end)

------------------------------------------------------------ unload
function Gui:Unload()
	if self._dead then return end
	self._dead = true
	self.Open = false
	pcall(function() self.Unloading:Fire() end)
	dragFn, dragEnd = nil, nil
	self._listen, self._popup = nil, nil
	cancelAllTweens()
	self._maid:Clean()
	for _, it in ipairs(self.ItemList) do pcall(function() it.Changed:Destroy() end) end
	pcall(function() self.Changed:Destroy(); self.Action:Destroy(); self.OpenChanged:Destroy() end)
	if ENV.REMOTIO_UI == self then ENV.REMOTIO_UI = nil end
end
ENV.REMOTIO_UI = Gui

------------------------------------------------------------ helpers для контента
local function tg(sec, name, flag, def) return sec:AddToggle(name, { Flag = flag, Default = def }) end
local function sl(sec, name, flag, min, max, def, step, suf) return sec:AddSlider(name, { Flag = flag, Min = min, Max = max, Default = def, Step = step or 1, Suffix = suf }) end
local function dd(sec, name, flag, opts, def) return sec:AddDropdown(name, { Flag = flag, Options = opts, Default = def or opts[1] }) end
local function md(sec, name, flag, opts, def) return sec:AddMultiDropdown(name, { Flag = flag, Options = opts, Default = def or {} }) end
local function cp(row, name, flag, rgb, a)
	return row:AddColorPicker(name, { Flag = flag, Default = Color3.fromRGB(rgb[1], rgb[2], rgb[3]), DefaultAlpha = a, Alpha = a ~= nil })
end
local function kb(row, name, flag, key, mode) return row:AddKeybind(name, { Flag = flag, Default = { Key = key or "None", Mode = mode or "Toggle" } }) end
local function set(...) local t = {}; for _, v in ipairs({ ... }) do t[v] = true end return t end
local HITBOXES = { "Head", "UpperTorso", "LowerTorso", "HumanoidRootPart", "Closest Part", "Random" }
local TEAMS = { "Reds", "Blues", "Neutral" }

------------------------------------------------------------ CONTENT: Combat
local combat = Gui:AddTab("Combat", "C")

local aim = combat:AddPage("Aim")
do
	local s = aim:AddSection("Aim Assist", "Left")
	kb(tg(s, "Enabled", "aim_enabled", false), "Aim Assist", "aim_key", "MouseButton2", "Hold")
	dd(s, "Target Selection", "aim_select", { "Closest to Crosshair", "Closest Distance", "Lowest Health", "Highest Health" })
	dd(s, "Aim Mode", "aim_mode", { "Smooth", "Linear", "Ease Out", "Snap" })
	dd(s, "Hitbox", "aim_hitbox", HITBOXES)
	md(s, "Hitbox Fallback", "aim_fallback", { "Head", "UpperTorso", "LowerTorso", "HumanoidRootPart", "Arms", "Legs" }, set("UpperTorso", "HumanoidRootPart"))
	sl(s, "Smoothness", "aim_smooth", 1, 100, 35, 1, "%")
	sl(s, "Strength", "aim_strength", 1, 100, 70, 1, "%")
	sl(s, "FOV", "aim_fov", 5, 600, 120, 1, " px")
	sl(s, "Dead Zone", "aim_deadzone", 0, 50, 2, 1, " px")
	sl(s, "Max Distance", "aim_distance", 25, 2000, 500, 5, " st")
	sl(s, "Prediction", "aim_predict", 0, 300, 0, 5, " ms")
	sl(s, "Target Switch Delay", "aim_switch", 0, 1000, 150, 10, " ms")
	tg(s, "Humanize", "aim_humanize", false)
	sl(s, "Humanize Amount", "aim_humanize_amt", 0, 100, 20, 1, "%")

	local c = aim:AddSection("Target Checks", "Right")
	tg(c, "Team Check", "aim_teamcheck", true)
	tg(c, "Visibility Check", "aim_vischeck", true)
	tg(c, "Ignore ForceField", "aim_ignoreff", true)
	tg(c, "Ignore Dead", "aim_ignoredead", true)
	md(c, "Target Types", "aim_targets", { "Players", "Bots" }, set("Players", "Bots"))
	md(c, "Target Teams", "aim_teams", TEAMS, set("Reds", "Blues", "Neutral"))
	dd(c, "Visibility Method", "aim_vismethod", { "Raycast", "Raycast (Multi)", "Camera Occlusion" })
	sl(c, "Min Target Health", "aim_minhp", 0, 100, 0, 1, "%")
	tg(c, "Sticky Target", "aim_sticky", false)
	tg(c, "Release On Target Death", "aim_release_dead", true)

	local f = aim:AddSection("FOV Circle", "Right")
	cp(tg(f, "Show FOV Circle", "aim_fov_show", true), "FOV Color", "aim_fov_color", { 150, 80, 255 })
	tg(f, "Filled", "aim_fov_fill", false)
	sl(f, "Fill Opacity", "aim_fov_fill_op", 1, 80, 12, 1, "%")
	sl(f, "Thickness", "aim_fov_thick", 1, 4, 1, 1)
	sl(f, "Sides", "aim_fov_sides", 12, 96, 64, 4)
	tg(f, "Pulse On Target", "aim_fov_pulse", true)
	tg(f, "Follow Cursor", "aim_fov_follow", false)

	local t = aim:AddSection("Target Indicator", "Left")
	cp(tg(t, "Highlight Target", "aim_ind_hl", true), "Highlight Color", "aim_ind_hl_color", { 255, 90, 120 }, 0.5)
	cp(tg(t, "Target Line", "aim_ind_line", false), "Line Color", "aim_ind_line_color", { 150, 80, 255 })
	tg(t, "Target Info Panel", "aim_ind_info", false)
	dd(t, "Info Position", "aim_ind_pos", { "Top Center", "Under Crosshair", "Left Side", "Right Side" })
end

local trig = combat:AddPage("Trigger")
do
	local s = trig:AddSection("Triggerbot", "Left")
	kb(tg(s, "Enabled", "trg_enabled", false), "Triggerbot", "trg_key", "LeftAlt", "Hold")
	sl(s, "Delay Min", "trg_delay_min", 0, 500, 20, 5, " ms")
	sl(s, "Delay Max", "trg_delay_max", 0, 500, 60, 5, " ms")
	sl(s, "Max Distance", "trg_distance", 10, 2000, 300, 5, " st")
	dd(s, "Fire Mode", "trg_mode", { "Single", "Burst", "Hold" })
	sl(s, "Burst Count", "trg_burst", 2, 8, 3, 1)
	sl(s, "Burst Interval", "trg_burst_int", 20, 300, 80, 5, " ms")
	sl(s, "Cooldown", "trg_cooldown", 0, 1000, 50, 10, " ms")
	md(s, "Hitbox Filter", "trg_parts", { "Head", "Torso", "Arms", "Legs" }, set("Head", "Torso"))
	tg(s, "Only While Aiming", "trg_ads", false)
	local c = trig:AddSection("Trigger Checks", "Right")
	tg(c, "Team Check", "trg_teamcheck", true)
	tg(c, "Visibility Check", "trg_vischeck", true)
	tg(c, "Ignore ForceField", "trg_ignoreff", true)
	tg(c, "Ignore Bots", "trg_ignorebots", false)
	md(c, "Target Teams", "trg_teams", TEAMS, set("Reds", "Blues", "Neutral"))
	tg(c, "Pause While Reloading", "trg_noreload", true)
	tg(c, "Disable While Menu Open", "trg_nomenu", true)
	tg(c, "Require Window Focus", "trg_focus", true)
end

local gun = combat:AddPage("Gun")
do
	local r = gun:AddSection("Recoil", "Left")
	tg(r, "Recoil Control", "gun_recoil", false)
	dd(r, "Mode", "gun_recoil_mode", { "Reduce", "Cancel", "Pattern Learn" })
	sl(r, "Vertical", "gun_recoil_v", 0, 100, 60, 1, "%")
	sl(r, "Horizontal", "gun_recoil_h", 0, 100, 40, 1, "%")
	sl(r, "Smoothing", "gun_recoil_smooth", 1, 100, 30, 1, "%")
	tg(r, "Only While Firing", "gun_recoil_fire", true)
	local sp = gun:AddSection("Spread", "Left")
	tg(sp, "Spread Reduction", "gun_spread", false)
	dd(sp, "Mode", "gun_spread_mode", { "Reduce", "Zero" })
	sl(sp, "Reduction", "gun_spread_amt", 0, 100, 50, 1, "%")
	tg(sp, "Only While ADS", "gun_spread_ads", false)
	local fr = gun:AddSection("Fire Rate", "Right")
	tg(fr, "Fire Rate Control", "gun_rate", false)
	dd(fr, "Mode", "gun_rate_mode", { "Default", "Rapid", "Full Auto", "Burst" })
	sl(fr, "Rate Multiplier", "gun_rate_mult", 0.5, 3, 1, 0.1, "x")
	kb(tg(fr, "Auto Fire", "gun_autofire", false), "Auto Fire", "gun_autofire_key", "None", "Toggle")
	local u = gun:AddSection("Weapon Utility", "Right")
	tg(u, "Auto Reload", "gun_autoreload", false)
	sl(u, "Reload Below", "gun_reload_at", 0, 100, 15, 1, "%")
	tg(u, "Fast Equip", "gun_fastequip", false)
	tg(u, "Fast ADS", "gun_fastads", false)
	tg(u, "No Sway", "gun_nosway", false)
	tg(u, "No Camera Shake", "gun_noshake", false)
	tg(u, "Ammo Indicator", "gun_ammo_ind", false)
	tg(u, "Recoil Visualizer", "gun_recoil_vis", false)
end

local move = combat:AddPage("Movement")
do
	local m = move:AddSection("Mobility", "Left")
	kb(tg(m, "Speed Boost", "mov_speed", false), "Speed Boost", "mov_speed_key", "None", "Toggle")
	dd(m, "Speed Mode", "mov_speed_mode", { "Velocity", "CFrame", "WalkSpeed" })
	sl(m, "Speed Multiplier", "mov_speed_mult", 1, 3, 1.2, 0.05, "x")
	kb(tg(m, "Bunny Hop", "mov_bhop", false), "Bunny Hop", "mov_bhop_key", "Space", "Hold")
	sl(m, "Hop Speed Cap", "mov_bhop_cap", 16, 120, 40, 1, " st/s")
	tg(m, "Auto Sprint", "mov_autosprint", false)
	tg(m, "Air Control", "mov_aircontrol", false)
	sl(m, "Air Control Power", "mov_aircontrol_amt", 0, 100, 30, 1, "%")
	tg(m, "Jump Boost", "mov_jump", false)
	sl(m, "Jump Power", "mov_jump_power", 30, 150, 60, 1)
	sl(m, "Gravity", "mov_gravity", 20, 196, 196, 1)
	local sd = move:AddSection("Slide / Dash", "Right")
	kb(tg(sd, "Slide Boost", "mov_slide", false), "Slide Boost", "mov_slide_key", "LeftControl", "Hold")
	sl(sd, "Slide Speed", "mov_slide_speed", 10, 100, 45, 1, " st/s")
	sl(sd, "Slide Duration", "mov_slide_dur", 100, 2000, 700, 50, " ms")
	kb(tg(sd, "Dash", "mov_dash", false), "Dash", "mov_dash_key", "Q", "Toggle")
	sl(sd, "Dash Distance", "mov_dash_dist", 5, 60, 18, 1, " st")
	sl(sd, "Dash Cooldown", "mov_dash_cd", 0, 5000, 800, 50, " ms")
	tg(sd, "Dash In Move Direction", "mov_dash_dir", true)
	local sf = move:AddSection("Safety", "Right")
	tg(sf, "Disable In Menu", "mov_nomenu", true)
	tg(sf, "Disable While Typing", "mov_notype", true)
	tg(sf, "Reset On Death", "mov_reset_death", true)
end

------------------------------------------------------------ CONTENT: Visual
local visual = Gui:AddTab("Visual", "V")

local esp = visual:AddPage("ESP")
do
	local s = esp:AddSection("Player ESP", "Left")
	kb(tg(s, "Enabled", "esp_enabled", true), "ESP", "esp_key", "None", "Toggle")
	cp(tg(s, "Boxes", "esp_box", true), "Box Color", "esp_box_color", { 255, 255, 255 })
	dd(s, "Box Style", "esp_box_style", { "Full", "Corner", "Rounded" })
	sl(s, "Box Thickness", "esp_box_thick", 1, 4, 1, 1)
	cp(tg(s, "Box Fill", "esp_fill", false), "Fill Color", "esp_fill_color", { 150, 80, 255 }, 0.25)
	cp(tg(s, "Outline", "esp_outline", true), "Outline Color", "esp_outline_color", { 0, 0, 0 })
	cp(tg(s, "Skeleton", "esp_skel", false), "Skeleton Color", "esp_skel_color", { 255, 255, 255 })
	sl(s, "Bone Thickness", "esp_bone_thick", 1, 4, 1, 1)
	cp(tg(s, "Head Marker", "esp_head", false), "Head Color", "esp_head_color", { 255, 90, 120 })
	dd(s, "Head Style", "esp_head_style", { "Circle", "Dot", "Both" })
	sl(s, "Head Size", "esp_head_size", 3, 20, 8, 1, " px")
	local hp = tg(s, "Health Bar", "esp_hp", true)
	cp(hp, "Low HP Color", "esp_hp_low", { 255, 70, 70 })
	cp(hp, "High HP Color", "esp_hp_high", { 90, 255, 140 })
	dd(s, "Health Position", "esp_hp_pos", { "Left", "Right", "Bottom" })
	tg(s, "Health Number", "esp_hp_text", true)
	cp(tg(s, "Name", "esp_name", true), "Name Color", "esp_name_color", { 255, 255, 255 })
	dd(s, "Name Source", "esp_name_src", { "Display Name", "Username" })
	cp(tg(s, "Distance", "esp_dist", true), "Distance Color", "esp_dist_color", { 190, 180, 220 })
	dd(s, "Distance Units", "esp_units", { "Studs", "Meters" })
	cp(tg(s, "Weapon", "esp_weapon", false), "Weapon Color", "esp_weapon_color", { 200, 190, 240 })
	md(s, "Status Flags", "esp_flags", { "ForceField", "Low Health", "Reloading", "Aiming", "Bot", "Team" }, set("ForceField"))
	cp(tg(s, "Snaplines", "esp_snap", false), "Snapline Color", "esp_snap_color", { 150, 80, 255 })
	dd(s, "Snapline Origin", "esp_snap_origin", { "Bottom", "Center", "Top", "Mouse" })
	cp(tg(s, "Off-screen Arrows", "esp_arrows", false), "Arrow Color", "esp_arrow_color", { 255, 90, 120 })
	sl(s, "Arrow Size", "esp_arrow_size", 6, 30, 14, 1, " px")
	sl(s, "Arrow Radius", "esp_arrow_radius", 40, 400, 180, 5, " px")
	sl(s, "Text Size", "esp_text_size", 10, 18, 12, 1)
	dd(s, "Font", "esp_font", { "Gotham", "Code", "Arial", "Ubuntu" })
	tg(s, "Ignore Gear Parts In Box", "esp_ignore_gear", true)

	local pv = esp:AddSection("ESP Preview", "Right")
	pv:AddESPPreview()
	pv:AddLabel("Preview shows Reds with the current settings.", { Color = Theme.Dim })

	local f = esp:AddSection("Filters", "Right")
	md(f, "Teams", "esp_teams", TEAMS, set("Reds", "Blues", "Neutral"))
	md(f, "Target Types", "esp_targets", { "Players", "Bots" }, set("Players", "Bots"))
	tg(f, "Show Teammates", "esp_show_team", false)
	dd(f, "Visibility Filter", "esp_vis_filter", { "All", "Visible Only", "Hidden Only" })
	sl(f, "Max Distance", "esp_maxdist", 50, 3000, 1000, 10, " st")
	tg(f, "Distance Fade", "esp_fade", true)
	tg(f, "Hide Dead", "esp_hide_dead", true)
	tg(f, "Hide ForceField Targets", "esp_hide_ff", false)

	local c = esp:AddSection("Colors", "Right")
	dd(c, "Color Mode", "esp_color_mode", { "Static", "Team", "Visibility" })
	for _, d in ipairs({
		{ "Visible", "esp_col_visible", { 120, 255, 160 } }, { "Hidden", "esp_col_hidden", { 255, 90, 120 } },
		{ "Reds", "esp_col_reds", { 255, 80, 80 } }, { "Blues", "esp_col_blues", { 80, 140, 255 } },
		{ "Neutral", "esp_col_neutral", { 200, 200, 210 } }, { "Teammate", "esp_col_team", { 110, 230, 170 } },
	}) do
		cp(c:AddLabel(d[1]), d[1], d[2], d[3])
	end

	local ch = esp:AddSection("Chams", "Left")
	tg(ch, "Enabled", "chm_enabled", false)
	cp(ch:AddLabel("Fill"), "Fill Color", "chm_fill", { 150, 80, 255 }, 0.5)
	cp(ch:AddLabel("Outline"), "Outline Color", "chm_outline", { 255, 255, 255 }, 1)
	dd(ch, "Depth Mode", "chm_depth", { "Always On Top", "Occluded" })
	tg(ch, "Use Visibility Colors", "chm_vis_colors", false)
	tg(ch, "Include Gear Parts", "chm_gear", true)
end

local world = visual:AddPage("World")
do
	local l = world:AddSection("Lighting", "Left")
	cp(tg(l, "Custom Ambient", "world_ambient", false), "Ambient Color", "world_ambient_color", { 120, 90, 180 })
	cp(l:AddLabel("Outdoor Ambient"), "Outdoor Ambient", "world_outdoor_color", { 140, 120, 200 })
	tg(l, "Fullbright", "world_fullbright", false)
	tg(l, "Custom Brightness", "world_bright_on", false)
	sl(l, "Brightness", "world_brightness", 0, 5, 2, 0.1)
	tg(l, "Custom Exposure", "world_exp_on", false)
	sl(l, "Exposure", "world_exposure", -3, 3, 0, 0.1)
	tg(l, "Custom Clock Time", "world_clock", false)
	sl(l, "Clock Time", "world_clock_time", 0, 24, 14, 0.25, " h")
	tg(l, "Global Shadows", "world_shadows", true)

	local a = world:AddSection("Sky / Fog", "Left")
	cp(tg(a, "Custom Sky Color", "world_sky", false), "Sky Color", "world_sky_color", { 40, 20, 90 })
	cp(tg(a, "Custom Fog", "world_fog", false), "Fog Color", "world_fog_color", { 60, 40, 110 })
	sl(a, "Fog Start", "world_fog_start", 0, 2000, 100, 10, " st")
	sl(a, "Fog End", "world_fog_end", 50, 5000, 1500, 10, " st")
	tg(a, "Custom Atmosphere", "world_atmo", false)
	sl(a, "Atmosphere Density", "world_atmo_density", 0, 1, 0.3, 0.01)
	sl(a, "Atmosphere Haze", "world_atmo_haze", 0, 10, 1, 0.1)
	sl(a, "Atmosphere Glare", "world_atmo_glare", 0, 10, 0, 0.1)

	local p = world:AddSection("Post Effects", "Right")
	tg(p, "Color Correction", "world_cc", false)
	sl(p, "Saturation", "world_cc_sat", -1, 2, 0.2, 0.05)
	sl(p, "Contrast", "world_cc_con", -1, 1, 0.1, 0.05)
	cp(p:AddLabel("Tint"), "Tint Color", "world_cc_tint", { 255, 255, 255 })
	tg(p, "Bloom", "world_bloom", false)
	sl(p, "Bloom Intensity", "world_bloom_int", 0, 3, 0.6, 0.05)
	sl(p, "Bloom Size", "world_bloom_size", 0, 56, 24, 1)
	tg(p, "Sun Rays", "world_sunrays", false)
	sl(p, "Sun Rays Intensity", "world_sunrays_int", 0, 1, 0.25, 0.01)
	tg(p, "Remove Blur / Flash Effects", "world_noblur", false)

	local c = world:AddSection("Camera", "Right")
	tg(c, "Custom FOV", "cam_fov_on", false)
	sl(c, "Field Of View", "cam_fov", 30, 120, 90, 1, "°")
	kb(tg(c, "Zoom", "cam_zoom", false), "Zoom", "cam_zoom_key", "C", "Hold")
	sl(c, "Zoom FOV", "cam_zoom_fov", 5, 60, 25, 1, "°")
	sl(c, "Zoom Smoothing", "cam_zoom_smooth", 1, 100, 40, 1, "%")
	kb(tg(c, "Third Person", "cam_tp", false), "Third Person", "cam_tp_key", "None", "Toggle")
	sl(c, "Camera Distance", "cam_tp_dist", 3, 40, 10, 1, " st")
	tg(c, "No Camera Shake", "cam_noshake", false)

	local e = world:AddSection("Effects", "Left")
	cp(tg(e, "Hit Marker", "fx_hit", false), "Hit Color", "fx_hit_color", { 255, 255, 255 })
	dd(e, "Hit Sound", "fx_hit_sound", { "None", "Pop", "Bell", "Click", "Bonk" })
	sl(e, "Hit Volume", "fx_hit_vol", 0, 100, 50, 1, "%")
	cp(tg(e, "Damage Numbers", "fx_dmg", false), "Damage Color", "fx_dmg_color", { 255, 200, 90 })
	dd(e, "Kill Effect", "fx_kill", { "None", "Lightning", "Confetti", "Neon Burst" })
	cp(tg(e, "Bullet Tracers", "fx_tracer", false), "Tracer Color", "fx_tracer_color", { 150, 80, 255 })
	sl(e, "Tracer Lifetime", "fx_tracer_life", 0.1, 5, 1, 0.1, " s")
	sl(e, "Tracer Width", "fx_tracer_width", 1, 10, 2, 1)

	local sp = world:AddSection("Spawns", "Right")
	cp(tg(sp, "Highlight Reds Spawn", "world_spawn_reds", false), "Reds Spawn", "world_spawn_reds_c", { 255, 80, 80 }, 0.4)
	cp(tg(sp, "Highlight Blues Spawn", "world_spawn_blues", false), "Blues Spawn", "world_spawn_blues_c", { 80, 140, 255 }, 0.4)
	sl(sp, "World Transparency", "world_transp", 0, 100, 0, 1, "%")
end

local hud = visual:AddPage("Crosshair / HUD")
do
	local c = hud:AddSection("Custom Crosshair", "Left")
	cp(tg(c, "Enabled", "xh_enabled", false), "Crosshair Color", "xh_color", { 255, 255, 255 })
	dd(c, "Style", "xh_style", { "Cross", "Dot", "Circle", "Cross + Dot" })
	sl(c, "Size", "xh_size", 2, 30, 8, 1, " px")
	sl(c, "Gap", "xh_gap", 0, 20, 4, 1, " px")
	sl(c, "Thickness", "xh_thick", 1, 6, 2, 1, " px")
	sl(c, "Opacity", "xh_opacity", 10, 100, 100, 1, "%")
	cp(tg(c, "Outline", "xh_outline", true), "Outline Color", "xh_outline_color", { 0, 0, 0 })
	tg(c, "Dynamic Gap (Spread)", "xh_dynamic", false)
	sl(c, "Rotate Speed", "xh_rotate", 0, 360, 0, 5, "°/s")
	tg(c, "Hide Default Crosshair", "xh_hide_default", false)

	local pv = hud:AddSection("Crosshair Preview", "Right")
	pv:AddCrosshairPreview()

	local r = hud:AddSection("Radar", "Right")
	tg(r, "Enabled", "radar_enabled", false)
	sl(r, "Size", "radar_size", 80, 300, 150, 5, " px")
	sl(r, "Range", "radar_range", 50, 1000, 250, 10, " st")
	tg(r, "Rotate With Camera", "radar_rotate", true)
	tg(r, "Show Teammates", "radar_team", true)
	cp(r:AddLabel("Enemy Dot"), "Enemy Dot", "radar_enemy_c", { 255, 90, 120 })
	cp(r:AddLabel("Team Dot"), "Team Dot", "radar_team_c", { 110, 230, 170 })
	dd(r, "Position", "radar_pos", { "Top Left", "Top Right", "Bottom Left", "Bottom Right" })

	local i = hud:AddSection("Indicators", "Left")
	cp(tg(i, "Damage Direction", "hud_dmgdir", false), "Direction Color", "hud_dmgdir_c", { 255, 80, 80 })
	tg(i, "Team Tally (Reds / Blues)", "hud_tally", false)
	tg(i, "Spectator Warning", "hud_spec", false)
	tg(i, "Low Health Vignette", "hud_lowhp", false)
	sl(i, "Low Health Threshold", "hud_lowhp_at", 5, 60, 30, 1, "%")
end

------------------------------------------------------------ CONTENT: Config / Menu
local cfgTab = Gui:AddTab("Config", "⚙")

local cfgPage = cfgTab:AddPage("Config")
local cfgList, cfgName_, cfgAuto
do
	local s = cfgPage:AddSection("Configs", "Left")
	cfgList = s:AddDropdown("Config List", { Flag = "cfg_selected", Options = { "—" }, Default = "—", NoConfig = true })
	cfgName_ = s:AddTextbox("Config Name", { Flag = "cfg_name", Placeholder = "name...", NoConfig = true })
	local function refresh(keep)
		local list = Gui:ListConfigs()
		if #list == 0 then list = { "—" } end
		cfgList:Refresh(list)
		if keep and table.find(list, keep) then cfgList:Set(keep, true) end
		if not table.find(list, cfgList.Value) then cfgList:Set(list[1], true) end
	end
	local function selected() local v = cfgList.Value; if v and v ~= "—" then return v end end
	s:AddButton("Create / Save As", { Id = "cfg_create", Callback = function()
		local n = cfgName(cfgName_.Value)
		if n == "" then Gui:Notify("Config", "Enter a config name first.", 3, "bad"); return end
		local ok, err = Gui:SaveConfig(n)
		if ok then refresh(n); Gui:Notify("Config saved", n .. (hasFS and "" or "  (memory only: no file API)"), 3, "good")
		else Gui:Notify("Save failed", tostring(err), 4, "bad") end
	end })
	s:AddButton("Save (Overwrite Selected)", { Id = "cfg_save", Callback = function()
		local n = selected()
		if not n then Gui:Notify("Config", "Select a config first.", 3, "bad"); return end
		local ok, err = Gui:SaveConfig(n)
		if ok then Gui:Notify("Config saved", n, 3, "good") else Gui:Notify("Save failed", tostring(err), 4, "bad") end
	end })
	s:AddButton("Load Selected", { Id = "cfg_load", Callback = function()
		local n = selected()
		if not n then Gui:Notify("Config", "Select a config first.", 3, "bad"); return end
		local ok, r = Gui:LoadConfig(n)
		if ok then Gui:Notify("Config loaded", n .. "  (" .. r .. " values)", 3, "good") else Gui:Notify("Load failed", tostring(r), 4, "bad") end
	end })
	s:AddButton("Delete Selected", { Id = "cfg_delete", Danger = true, Confirm = true, ConfirmText = "Click again to delete", Callback = function()
		local n = selected()
		if not n then return end
		Gui:DeleteConfig(n)
		refresh()
		Gui:Notify("Config deleted", n, 3, "info")
	end })
	s:AddButton("Refresh List", { Id = "cfg_refresh", Callback = function() refresh(); Gui:Notify("Config", "List refreshed.", 2) end })
	cfgAuto = tg(s, "Autoload Selected On Start", "cfg_autoload", false)
	cfgAuto.NoConfig = true
	cfgAuto:OnChanged(function(v)
		if not hasFS then return end
		local n = selected()
		pcall(function()
			if v and n then FS.write(CDIR .. "/autoload.txt", n)
			elseif FS.del and FS.isfile(CDIR .. "/autoload.txt") then FS.del(CDIR .. "/autoload.txt") end
		end)
	end)
	task.defer(function() refresh() end)

	local t = cfgPage:AddSection("Transfer / Reset", "Right")
	t:AddButton("Export To Clipboard", { Id = "cfg_export", Callback = function()
		local ok, js = pcall(HttpService.JSONEncode, HttpService, Gui:_serialize())
		local setc = ex("setclipboard") or ex("toclipboard")
		if ok and setc then pcall(setc, js); Gui:Notify("Export", "Config copied to clipboard.", 3, "good")
		else Gui:Notify("Export failed", "setclipboard unavailable.", 4, "bad") end
	end })
	local imp = t:AddTextbox("Import JSON", { Flag = "cfg_import", Placeholder = "paste config json", NoConfig = true })
	t:AddButton("Import From Box", { Id = "cfg_import_btn", Callback = function()
		local ok, data = pcall(HttpService.JSONDecode, HttpService, imp.Value)
		if ok and type(data) == "table" and data.flags then
			Gui:Notify("Import", Gui:_apply(data) .. " values applied.", 3, "good")
		else Gui:Notify("Import failed", "Invalid JSON.", 4, "bad") end
	end })
	t:AddButton("Copy Flag List", { Id = "cfg_flags", Callback = function()
		local setc = ex("setclipboard") or ex("toclipboard")
		local txt = Gui:DumpFlags()
		if setc then pcall(setc, txt); Gui:Notify("Flags", #Gui.ItemList .. " flags copied.", 3, "good")
		else print(txt); Gui:Notify("Flags", "Printed to output (no clipboard).", 3) end
	end })
	t:AddButton("Reset All Settings", { Id = "cfg_reset", Danger = true, Confirm = true, ConfirmText = "Click again to reset all", Callback = function()
		Gui:ResetAll()
		Gui:Notify("Reset", "All settings restored to defaults.", 3, "info")
	end })
	t:AddSeparator("hint")
	t:AddLabel("Right-click a keybind to change its mode.", { Color = Theme.Dim })
	t:AddLabel(hasFS and "Config files: workspace/" .. CFGDIR or "No file API: configs live in memory only.", { Color = Theme.Dim })
end

local menuPage = cfgTab:AddPage("Menu")
do
	local s = menuPage:AddSection("Interface", "Left")
	local mk = s:AddKeybind("Menu Key", { Flag = "menu_key", Default = { Key = "RightShift", Mode = "Toggle" }, Menu = true })
	cp(s:AddLabel("Accent Color"), "Accent Color", "menu_accent", { 150, 80, 255 })
	sl(s, "Menu Scale", "menu_scale", 0.7, 1.4, 1, 0.05, "x")
	sl(s, "Animation Speed", "menu_anim", 0.5, 2, 1, 0.1, "x")
	tg(s, "Particles", "menu_particles", true)
	sl(s, "Particle Density", "menu_density", 0, 40, 18, 1)
	tg(s, "Grid", "menu_grid", true)
	tg(s, "Ambient Glow", "menu_glow", true)
	tg(s, "Shimmer", "menu_shimmer", true)
	tg(s, "Notifications", "menu_notifs", true)
	tg(s, "Watermark", "menu_watermark", true)
	tg(s, "Keybind List", "menu_keylist", true)

	local i = menuPage:AddSection("Session", "Right")
	i:AddLabel("Game: Voxel War")
	local pl = i:AddLabel("PlaceId: " .. tostring(game.PlaceId) .. (game.PlaceId == PLACE_ID and "  (match)" or "  (expected " .. PLACE_ID .. ")"))
	if game.PlaceId ~= PLACE_ID then pl.Label.TextColor3 = Theme.Danger end
	i:AddLabel("Mode: UI + modules (ESP, World, NoRecoil/NoSpread, Crosshair)")
	i:AddLabel("Flags registered: " .. #Gui.ItemList)
	i:AddLabel("File API: " .. (hasFS and "available" or "unavailable"))
	i:AddSeparator()
	i:AddButton("Unload UI", { Id = "menu_unload", Danger = true, Confirm = true, ConfirmText = "Click again to unload", Callback = function() Gui:Unload() end })
end

------------------------------------------------------------ wiring menu-level flags (чисто UI)
local function wire(flag, cb) local it = Gui.Items[flag]; if it then it:OnChanged(cb); cb(it.Value) end end
local function applyParticles()
	local on = Gui.Flags.menu_particles ~= false
	pCount = on and (Gui.Flags.menu_density or 0) or 0
	for i, p in ipairs(Particles) do p.f.Visible = i <= pCount end
end
wire("menu_accent", function(v) setAccent(v.Color) end)
wire("menu_scale", function() Gui:_closePopup(true); Gui:_applyScale() end)
wire("menu_anim", function(v) Gui.AnimSpeed = v end)
wire("menu_particles", applyParticles)
wire("menu_density", applyParticles)
wire("menu_grid", function(v) GridLayer.Visible = v end)
wire("menu_glow", function(v) GlowLayer.Visible = v end)
wire("menu_watermark", function(v) Watermark.Visible = v end)
wire("menu_keylist", function(v) KeyList.Visible = v; Gui:_updateKeyList() end)

------------------------------------------------------------ start
Gui:_applyScale()
Gui:Goto(combat)
Gui:_updateKeyList()
Gui:SetOpen(true)

task.defer(function()
	if Gui._dead then return end
	local mkey = keyText(Gui.Flags.menu_key and Gui.Flags.menu_key.Key)
	Gui:Notify("REMOTIO PRODUCT", "UI loaded. Press " .. mkey .. " to toggle.", 4)
	if game.PlaceId ~= PLACE_ID then Gui:Notify("PlaceId mismatch", "Menu is built for Voxel War (" .. PLACE_ID .. ").", 5, "bad") end
	-- лог загрузки модулей: консоль + <CDIR>/modules.log, статусы в Gui.ModuleStatus
	local logLines = {}
	local function mlog(level, text)
		logLines[#logLines + 1] = "[" .. level .. "] " .. text
		if level == "ERROR" then warn("[REMOTIO] " .. text) else print("[REMOTIO] " .. text) end
		if hasFS then pcall(FS.write, CDIR .. "/modules.log", table.concat(logLines, "\n") .. "\n") end
	end
	Gui.ModuleStatus = {}
	-- Gun (NoRecoil / NoSpread): флаги меню -> ENV.NoRecoilEnabled / ENV.NoSpreadEnabled.
	-- Выставляются ДО загрузки модуля, чтобы его дефолт "true" не включил чит сам.
	ENV.NoRecoilEnabled = Gui:Get("gun_recoil") == true
	ENV.NoSpreadEnabled = Gui:Get("gun_spread") == true
	Gui:OnChanged("gun_recoil", function(v) ENV.NoRecoilEnabled = v == true end)
	Gui:OnChanged("gun_spread", function(v) ENV.NoSpreadEnabled = v == true end)
	Gui:OnUnload(function()
		ENV.NoRecoilEnabled, ENV.NoSpreadEnabled = false, false
		local unloadGun = ENV.VoxelWarAim_Unload
		if type(unloadGun) == "function" then pcall(unloadGun) end
	end)
	for _, name in ipairs({ "ESP", "World", "Aim", "VoxelWar_NoRecoil_NoSpread", "Crosshair", "Triggerbot" }) do
		local ok, err = (function()
			local fn = BUNDLED_MODULES[name]
			if type(fn) ~= "function" then return false, name .. " отсутствует в бандле" end
			mlog("INFO", name .. " | встроенный модуль | PlaceId=" .. tostring(game.PlaceId))
			local okp, res = xpcall(fn, function(e) return tostring(e) .. "\n" .. debug.traceback() end, Gui)
			if not okp then return false, "ошибка запуска: " .. tostring(res) end
			if res == nil and name == "ESP" then
				return false, "ESP вернул nil (самоотключился: PlaceId / Drawing API / REMOTIO_UI), причина в его уведомлении; Drawing=" .. type(ex("Drawing"))
			end
			return true
		end)()
		if ok then
			Gui.ModuleStatus[name] = "OK"
			mlog("INFO", name .. " | загружен")
			if name == "ESP" then mlog("INFO", "ESP | esp_enabled = " .. tostring(Gui:Get("esp_enabled")) .. " | ENV.REMOTIO_ESP = " .. type(ENV.REMOTIO_ESP)) end
		else
			Gui.ModuleStatus[name] = "FAILED"
			mlog("ERROR", name .. " | " .. tostring(err))
			Gui:Notify(name, "Module not loaded: " .. tostring(err), 6, "bad")
		end
	end
	if hasFS then
		local ok, name = pcall(function() return FS.isfile(CDIR .. "/autoload.txt") and FS.read(CDIR .. "/autoload.txt") or nil end)
		if ok and name and name ~= "" then
			name = cfgName(name)
			local ok2, r = Gui:LoadConfig(name)
			if ok2 then
				cfgList:Set(name, true)
				cfgAuto:Set(true, true)
				Gui:Notify("Autoload", name .. "  (" .. r .. " values)", 3, "good")
			end
		end
	end
end)

return Gui