-- BetterTab server (на компьютере сохрани как startup.lua).
-- Отвечает приложению BetterTab в BurgerOC: список игроков, их координаты и данные панели здоровья Doomed.
--
-- Два источника данных (выбираются сами):
--   1) COMMAND COMPUTER (лучший вариант): координаты + полные данные Doomed через /data get entity.
--   2) обычный компьютер с Player Detector (Advanced Peripherals): только координаты и ванильное здоровье.
--
-- Протоколы rednet: "tab_req" (запрос от телефона / главного ПК) и "tab_res" (ответ),
-- "burger_beat" / "burger_log" (пульс и аварии для Config -> Logs).

-- BetterTab общий для всех игроков и не использует ключ сети: tab_req / tab_res открыты (список игроков и аватары видят все).
-- Reboot/Sleep из ОС и запись в журнал работают только если на этом компьютере вручную задан ключ: burgernet <ключ>
-- (необязательно; без ключа сервер просто отвечает на запросы и ничего не рассылает в сети игрока).
local net_ok, net = pcall(require, "burgernet")
local KEYED = net_ok and net.isSet() and net.key() ~= ""

local VERSION = "1.1"
if not os.getComputerLabel() then pcall(os.setComputerLabel, "BetterTab") end -- имя в журнале (Config -> Logs)
local who = os.getComputerLabel() or ("tab #" .. os.getComputerID())

-- === Модемы ===
local opened = false
for _, name in ipairs(peripheral.getNames()) do
	if peripheral.getType(name) == "modem" and peripheral.call(name, "isWireless") then
		rednet.open(name); opened = true
	end
end
if not opened then error("Attach a wireless modem to this computer!", 0) end

-- === Источник данных ===
local HAS_CMD = type(commands) == "table" and type(commands.exec) == "function"
local detector = (not HAS_CMD) and peripheral.find("playerDetector") or nil
if not HAS_CMD and not detector then
	error("Need a Command Computer (best) or a Player Detector (Advanced Peripherals) next to this computer", 0)
end

-- === Аватары игроков (общие для всех: каждый рисует свой в Config -> My avatar) ===
local AV_FILE = "tab_avatars.dat"
local avatars = {}
do
	if fs.exists(AV_FILE) then
		local f = fs.open(AV_FILE, "r")
		local t = f and textutils.unserialise(f.readAll() or "")
		if f then f.close() end
		if type(t) == "table" then avatars = t end
	end
end
local function saveAvatars()
	local f = fs.open(AV_FILE, "w")
	if f then f.write(textutils.serialise(avatars)); f.close() end
end

-- === Разбор SNBT (текст, который печатает /data get) ===
local SUFFIX = { b = true, B = true, s = true, S = true, l = true, L = true, f = true, F = true, d = true, D = true }

local function parseSNBT(s)
	local pos, n, steps = 1, #s, 0
	local value

	local function skip() pos = s:find("%S", pos) or (n + 1) end

	local function quoted()
		local q = s:sub(pos, pos)
		local stop = (q == '"') and '[\\"]' or "[\\']"
		pos = pos + 1
		local out = {}
		while pos <= n do
			local e = s:find(stop, pos)
			if not e then error("unterminated string") end
			out[#out + 1] = s:sub(pos, e - 1)
			if s:sub(e, e) == "\\" then out[#out + 1] = s:sub(e + 1, e + 1); pos = e + 2
			else pos = e + 1; return table.concat(out) end
		end
		error("unterminated string")
	end

	local function key()
		skip()
		local c = s:sub(pos, pos)
		if c == '"' or c == "'" then return quoted() end
		local k = s:match("^[%w_%.%+%-]+", pos)
		if not k then error("bad key at " .. pos) end
		pos = pos + #k
		return k
	end

	local function scalar()
		local tok = s:match("^[^,%]%}%s]+", pos)
		if not tok then error("bad value at " .. pos) end
		pos = pos + #tok
		if tok == "true" then return true elseif tok == "false" then return false end
		local v = tonumber(tok)
		if v then return v end
		if SUFFIX[tok:sub(-1)] then
			v = tonumber(tok:sub(1, -2))
			if v then return v end
		end
		return tok -- строка без кавычек
	end

	function value()
		steps = steps + 1
		if steps % 2500 == 0 then sleep(0) end -- длинный текст: не даём компьютеру "зависнуть"
		skip()
		local c = s:sub(pos, pos)
		if c == "{" then
			pos = pos + 1
			local t = {}
			skip()
			if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
			while true do
				local k = key()
				skip()
				if s:sub(pos, pos) ~= ":" then error("expected ':' at " .. pos) end
				pos = pos + 1
				t[k] = value()
				skip()
				local d = s:sub(pos, pos)
				pos = pos + 1
				if d == "}" then return t elseif d ~= "," then error("expected ',' at " .. pos) end
			end
		elseif c == "[" then
			pos = pos + 1
			skip()
			if s:match("^[BIL];", pos) then pos = pos + 2 end -- типизированные массивы [I; 1, 2]
			local t = {}
			skip()
			if s:sub(pos, pos) == "]" then pos = pos + 1; return t end
			while true do
				t[#t + 1] = value()
				skip()
				local d = s:sub(pos, pos)
				pos = pos + 1
				if d == "]" then return t elseif d ~= "," then error("expected ',' at " .. pos) end
			end
		elseif c == '"' or c == "'" then return quoted()
		else return scalar() end
	end

	local ok, res = pcall(value)
	if not ok then return nil, tostring(res) end
	return res
end

-- === Команды (Command Computer) ===
local function run(cmd)
	local ok, out = commands.exec(cmd)
	if not ok then return nil, (out and out[1]) or "command failed" end
	return out and out[1] or ""
end

-- "Burger has the following entity data: <значение>" -> <значение> (не зависит от языка сервера)
local function afterColon(text) return text and text:match("^[^:]*:%s*(.*)$") end

local function entityData(name, path)
	local text, err = run("data get entity " .. name .. " " .. path)
	if not text then return nil, err end
	local body = afterColon(text)
	if not body or body == "" then return nil, "empty reply" end
	return parseSNBT(body)
end

local function onlineNames()
	if HAS_CMD then
		local text = run("list")
		local body = afterColon(text or "") or ""
		local out = {}
		for nm in body:gmatch("[%w_]+") do out[#out + 1] = nm end -- ники Minecraft: буквы, цифры, "_"
		return out
	end
	local ok, list = pcall(detector.getOnlinePlayers)
	return ok and type(list) == "table" and list or {}
end

local function r1(v) return type(v) == "number" and math.floor(v * 10 + 0.5) / 10 or v end
local function r2(v) return type(v) == "number" and math.floor(v * 100 + 0.5) / 100 or v end

local function basicInfo(name)
	local p = { n = name }
	if HAS_CMD then
		local pos = entityData(name, "Pos")
		if type(pos) == "table" and #pos >= 3 then p.x, p.y, p.z = r2(pos[1]), r2(pos[2]), r2(pos[3]) end
		local dim = entityData(name, "Dimension")
		if type(dim) == "string" then p.d = dim end
		local hp = entityData(name, "Health")
		if type(hp) == "number" then p.hp = r1(hp) end
	else
		local fn = detector.getPlayer or detector.getPlayerPos
		local ok, info = pcall(fn, name)
		if ok and type(info) == "table" then
			p.x, p.y, p.z = r2(info.x), r2(info.y), r2(info.z)
			p.d = info.dimension
			p.hp = r1(info.health)
			p.maxhp = r1(info.maxHealth)
		end
	end
	return p
end

-- === Данные панели здоровья Doomed ===
-- Ключи взяты из DoomedData.serializeNBT (doomedmatu 0.4.7.3): данные лежат в ForgeCaps."doomedmatu:doomed_data".
local SCALARS = {
	"heartRate", "systolicBP", "diastolicBP", "spo2", "respiration", "bodyTemp",
	"bloodVolume", "redCellFraction", "bloodViscosity",
	"consciousness", "brain", "pain", "painShock", "stamina", "hunger", "thirst", "energy", "mood", "immunity",
	"sepsis", "toxaemia", "jaundice", "potassium", "sicknessAmount", "radiationSickness",
	"venomCurrent", "bloodAlcohol", "opiateLevel", "nsaidLevel", "adrenaline", "sedation",
	"trauma", "hearingLoss", "lungTar", "hemothorax", "strokeAmount", "fibrillation", "dirtiness", "wetness",
	"strength", "intelligence", "unconsciousTicks", "aliveTicks",
	"transfusionReaction", "transfusionDebt", "brainGrowSickness", "abxResistance", "cystSporeExposure",
}
local FLAGS = { "inCardiacArrest", "hasPulmonaryEmbolism", "eyeGone", "bothEyesGone", "disfigured", "corebound" }
local LIMB_KEYS = { "skin", "muscle", "bone", "bleed", "pain", "internalBleed", "infection", "infected", "dismembered",
	"tourniquet", "splinted", "burn", "frostbite", "deepWound", "stitched", "shrapnel", "arrows" }
local ORGAN_KEYS = { "cond", "scar", "rup", "rem", "rej" }

local function truthy(v) return v == true or (type(v) == "number" and v ~= 0) end

local function pick(src, keys, round)
	local out = {}
	for _, k in ipairs(keys) do
		local v = src[k]
		if type(v) == "number" then out[k] = round(v) elseif type(v) == "boolean" then out[k] = v end
	end
	return out
end

-- Кровотечение считается по формулам самого Doomed (DoomedData.getBleedRate / getEffectiveBleedRate):
--   л/мин = единицы_кровотечения * 0.015 * перфузия, перфузия = min(1, кровь / 0.75 л).
--   Жгут (tourniquet) на конечности или выше по руке/ноге останавливает кровотечение ниже себя.
--   Внутреннее: сумма по конечностям, выше 0.9 суммируется с мягким потолком (BloodHandler).
--   Кровь из культи (потерянная конечность) оценена приблизительно: 60 единиц, если рана на культе кровит.
local PROX = { FOREARM_LEFT = "UPPER_ARM_LEFT", HAND_LEFT = "FOREARM_LEFT", FOREARM_RIGHT = "UPPER_ARM_RIGHT", HAND_RIGHT = "FOREARM_RIGHT",
	CALF_LEFT = "THIGH_LEFT", FOOT_LEFT = "CALF_LEFT", CALF_RIGHT = "THIGH_RIGHT", FOOT_RIGHT = "CALF_RIGHT" }

local function r3(v) return type(v) == "number" and math.floor(v * 1000 + 0.5) / 1000 or v end

local function tourniquetBlocks(limbs, key)
	while key do
		local l = limbs[key]
		if l and truthy(l.tourniquet) then return true end
		key = PROX[key]
	end
	return false
end

local function bleedMath(d)
	local limbs = type(d.limbs) == "table" and d.limbs or {}
	local blood = type(d.bloodVolume) == "number" and d.bloodVolume or 5
	local perf = math.max(0, math.min(1, blood / 0.75))
	local units, int_raw = {}, 0
	for k, l in pairs(limbs) do
		if type(l) == "table" and k ~= "version" and not truthy(l.dismembered) then
			if not tourniquetBlocks(limbs, k) then units[k] = (units[k] or 0) + (tonumber(l.bleed) or 0) end
			int_raw = int_raw + (tonumber(l.internalBleed) or 0)
		end
	end
	for k, l in pairs(limbs) do -- культи потерянных конечностей
		if type(l) == "table" and truthy(l.dismembered) and not tourniquetBlocks(limbs, k) then
			local sk = PROX[k] or k
			local sl = limbs[sk]
			if type(sl) == "table" and (tonumber(sl.bleed) or 0) > 0.5 and (sk == k or not truthy(sl.dismembered)) then
				units[sk] = (units[sk] or 0) + 60
			end
		end
	end
	local per, total = {}, 0
	for k, u in pairs(units) do
		per[k] = u * 0.015 * perf
		total = total + per[k]
	end
	local int_eff = int_raw <= 0.9 and int_raw or (0.9 + 2.1 * (1 - math.exp(-(int_raw - 0.9) / 2.1)))
	return per, total, int_eff
end

-- Болезни Doomed (PathogenType): порядок как в игре. Нагрузка 0-100, симптомы начинаются, когда таймер дойдёт до инкубации (в тиках).
local PATHOGENS = { { "MARROW_FEVER", 2400 }, { "ROT_LUNG", 3600 }, { "KURU", 0 }, { "MARROW_WORM", 6000 } }

local function popcount(n)
	n = math.floor(tonumber(n) or 0)
	local c = 0
	while n > 0 do c = c + n % 2; n = math.floor(n / 2) end
	return c
end

local function diseasePayload(d, out)
	local loads, timers = d.pathogenLoad, d.pathogenTimer
	local imm, car = tonumber(d.pathogenImmunity) or 0, tonumber(d.pathogenCarrier) or 0
	local pa = {}
	for i, p in ipairs(PATHOGENS) do
		local load = type(loads) == "table" and tonumber(loads[i]) or 0
		local timer = type(timers) == "table" and tonumber(timers[i]) or 0
		local bit = math.floor(2 ^ (i - 1))
		local immune, carrier = math.floor(imm / bit) % 2 == 1, math.floor(car / bit) % 2 == 1
		if p[1] ~= "KURU" and (load > 0 or immune or carrier) then
			pa[#pa + 1] = { id = p[1], load = r1(load), sym = (load > 0 and timer >= p[2]) or nil,
				prog = p[2] > 0 and r2(math.min(1, timer / p[2])) or 1, imm = immune or nil, car = carrier or nil }
		end
	end
	if #pa > 0 then out.path = pa end
	local prion = tonumber(d.prionLoad) or 0 -- куру (прионная болезнь) хранится отдельно
	if prion > 0 or (tonumber(d.kuruStage) or 0) > 0 then out.kuru = { load = r1(prion), stage = tonumber(d.kuruStage) or 0 } end
	local rot = { thr = tonumber(d.rotLungThresholdsCrossed) or 0, pend = truthy(d.rotLungConsolidationPending) or nil, cons = r1(tonumber(d.consolidations) or 0) }
	if rot.thr > 0 or rot.pend or rot.cons > 0 then out.rot = rot end
	local o = d.Oripathy -- оripathy: кристаллы от "Liquid Raw Originium"
	if type(o) == "table" then
		local st = o.Stage or o.stage
		if type(st) == "number" then st = ({ [0] = "NONE", "FIRST", "SECOND", "ACUTE" })[st] end
		st = st and tostring(st):upper() or "NONE"
		if st ~= "NONE" then out.ori = { stage = st, crystals = popcount(o.Crystals or o.crystals), origin = tostring(o.Origin or o.origin or "") } end
	end
	local tx = {} -- курсы лекарств: секунд осталось
	for _, e in ipairs({ { "abx", "antibioticTicks" }, { "av", "antiviralTicks" }, { "ap", "antiparasiticTicks" }, { "is", "immunosuppressantTicks" } }) do
		local t = tonumber(d[e[2]]) or 0
		if t > 0 then tx[e[1]] = math.floor(t / 20) end
	end
	if next(tx) then out.tx = tx end
end

local function doomedPayload(d)
	local out = { v = pick(d, SCALARS, r2), flags = {}, limbs = {}, organs = {} }
	for _, k in ipairs(FLAGS) do if truthy(d[k]) then out.flags[#out.flags + 1] = k end end
	if type(d.bloodType) == "number" then out.v.bloodType = d.bloodType end
	diseasePayload(d, out)
	if type(d.limbs) == "table" then
		local per, total, int_eff = bleedMath(d)
		out.v.bleedExt, out.v.bleedInt = r3(total), r3(int_eff)
		for k, l in pairs(d.limbs) do
			if type(l) == "table" and k ~= "version" then
				local o = pick(l, LIMB_KEYS, r1)
				o.internalBleed = r3(tonumber(l.internalBleed) or 0)
				o.ext = r3(per[k] or 0)
				o.blk = tourniquetBlocks(d.limbs, k) or nil
				out.limbs[k] = o
			end
		end
	end
	if type(d.organs) == "table" then
		for k, o in pairs(d.organs) do
			if type(o) == "table" then out.organs[k] = pick(o, ORGAN_KEYS, r1) end
		end
	end
	return out
end

-- === Обработка запросов ===
local cache = { at = -10, list = nil }
local sleeping = false -- Sleep из BurgerOC: сервер не опрашивает игроков и отвечает "sleeping"

local function handle(m)
	local res = { rid = m.rid, cmd = m.cmd, ok = true, provider = HAS_CMD and "cmd" or "ap", doomed_ok = HAS_CMD, ver = VERSION }
	if sleeping then res.ok, res.err = false, "BetterTab computer is asleep"; return res end
	if m.cmd == "players" then
		local now = os.clock()
		if not cache.list or now - cache.at > 1.5 then -- несколько телефонов подряд не гоняют команды повторно
			local list = {}
			for _, name in ipairs(onlineNames()) do list[#list + 1] = basicInfo(name) end
			table.sort(list, function(a, b) return a.n:lower() < b.n:lower() end)
			cache.list, cache.at = list, now
		end
		res.players = cache.list
		for _, p in ipairs(res.players) do p.av = avatars[p.n:lower()] end -- рисунок аватара игрока (если он его нарисовал)
	elseif m.cmd == "detail" then
		local name = tostring(m.name or ""):match("^[%w_]+$")
		if not name then res.ok, res.err = false, "bad player name"; return res end
		res.name = name
		res.p = basicInfo(name)
		res.p.av = avatars[name:lower()]
		if m.doomed and HAS_CMD then
			local d, err = entityData(name, 'ForgeCaps."doomedmatu:doomed_data"')
			if type(d) == "table" then res.doomed = doomedPayload(d)
			else res.doomed_err = tostring(err or "no Doomed data (is the mod installed?)"):sub(1, 80) end
		end
	elseif m.cmd == "avatar" then
		local name = tostring(m.name or ""):match("^[%w_]+$")
		if not name or #name > 16 then res.ok, res.err = false, "bad player name"; return res end
		local av = tostring(m.av or "")
		if av == "" then avatars[name:lower()] = nil
		elseif #av == 81 and not av:find("%X") then avatars[name:lower()] = av:lower()
		else res.ok, res.err = false, "bad avatar"; return res end
		saveAvatars()
		cache.list = nil
	elseif m.cmd ~= "ping" then
		res.ok, res.err = false, "unknown command"
	end
	return res
end

-- === Главный цикл ===
local function serve()
	while true do
		local _, m = rednet.receive("tab_req")
		if type(m) == "table" then
			local ok, res = pcall(handle, m)
			if not ok then res = { rid = m.rid, cmd = m.cmd, ok = false, err = tostring(res):sub(1, 80) } end
			pcall(rednet.broadcast, res, "tab_res") -- как у остальных серверов: ответ слышат и телефон, и main_pc
		end
	end
end

local function beat()
	while true do
		pcall(rednet.broadcast, { who = who, role = "tab", sleeping = sleeping }, "burger_beat")
		sleep(10)
	end
end

local function status()
	term.setBackgroundColor(colors.black); term.setTextColor(colors.white)
	term.clear(); term.setCursorPos(1, 1)
	print("BetterTab server " .. VERSION)
	print("Source: " .. (HAS_CMD and "Command Computer (coords + Doomed)" or "Player Detector (coords only)"))
	if sleeping then term.setTextColor(colors.yellow); print(); print("SLEEPING (wake up from BurgerOC)") end
end

-- Команды из BurgerOC (Config -> System): main_pc рассылает их в протоколе music_sync
local function control()
	while true do
		local _, m = rednet.receive("music_sync")
		if type(m) == "table" then
			if m.command == "reboot" then sleep(0.2); os.reboot()
			elseif m.command == "shutdown" then sleep(0.2); os.shutdown() end
			if m.sleeping ~= nil and (m.sleeping and true or false) ~= sleeping then
				sleeping = m.sleeping and true or false
				cache.list = nil
				status()
			end
		end
	end
end

status()

local ok, err = pcall(function()
	if KEYED then parallel.waitForAny(serve, beat, control) else serve() end
end)
if not ok then
	if err == "Terminated" then error(err, 0) end
	term.setTextColor(colors.red); print("FATAL: " .. tostring(err))
	while true do
		if KEYED then pcall(rednet.broadcast, { who = who, role = "tab", level = "fatal", msg = tostring(err):sub(1, 120) }, "burger_log") end
		sleep(30)
	end
end