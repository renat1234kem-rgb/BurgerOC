-- ALOT server: ставится на компьютер рядом с ME Bridge (AE2) или RS Bridge (Refined Storage)
-- из мода Advanced Peripherals. Отвечает приложению Alot (телефон / главный ПК) по rednet:
-- запросы приходят на протокол "alot_req", ответы уходят на "alot_res".
-- Положи как startup.lua на этот компьютер. Нужен модем (для телефона — беспроводной или проводной в сети).

-- Сеть игрока: тот же ключ, что на телефоне и главном ПК (спросит один раз при первом запуске)
local net_ok, net = pcall(require, "burgernet") -- если файла нет, работаем в открытой сети, а не падаем
if net_ok then net.ensure() else print("burgernet.lua not found: open network mode"); sleep(2) end

local EXPORT_DIR = "up" -- сторона МОСТА (не компьютера!), где стоит сундук/бочка для кнопки Get: up, down, north, south, east, west
-- Если бочка подключена к сети проводных модемов вместе с мостом, можно указать её имя в сети, например "minecraft:barrel_0".
-- Тогда сторона не нужна. Имя видно на проводном модеме после нажатия на него правой кнопкой.
local EXPORT_PERIPHERAL = nil

-- Как КОМПЬЮТЕР видит бочку (для вкладки Chest, кнопки Put all и команд ИИ): сторона самого компьютера ("left", "top"...)
-- или имя в проводной сети ("minecraft:barrel_0"). Если nil: берётся EXPORT_PERIPHERAL; если и его нет, то единственный
-- подключённый к компьютеру инвентарь. Если бочку компьютер не видит, работает запасной вариант: журнал "что мы вынули".
local EXPORT_VIEW = nil

-- Необязательный словарь русских названий: файл alot_names.lua на этом компьютере, в нём
--   return { ["minecraft:diamond"] = "Алмаз", ["minecraft:iron_ingot"] = "Железный слиток" }
-- Эти названия показываются вместо английских, и по ним работает поиск.
local NAMES_FILE = "alot_names.lua"
local LEDGER_FILE = "alot_ledger.dat" -- сколько предметов вынули в бочку и ещё не вернули (запасной вариант Put all)

local modems = 0
peripheral.find("modem", function(name) rednet.open(name); modems = modems + 1 end)
if modems == 0 then error("No modem attached to the Alot server computer.", 0) end

-- Названия типов у разных версий Advanced Peripherals бывают разными, поэтому пробуем оба
local bridges = {
	ae2 = peripheral.find("me_bridge") or peripheral.find("meBridge"),
	rs = peripheral.find("rs_bridge") or peripheral.find("rsBridge"),
}

local function log(text) print(os.date("%H:%M:%S") .. " " .. text) end
term.clear(); term.setCursorPos(1, 1)
print("ALOT server")
print("ME Bridge (AE2): " .. (bridges.ae2 and "found" or "not found"))
print("RS Bridge (RS):  " .. (bridges.rs and "found" or "not found"))
print("Export side: " .. EXPORT_DIR)
print("")

-- Длина строки в байтах: в этой сборке (мод Unicode) оператор # на строке с русскими буквами может считать символы
local function blen(s)
	local n = #s
	while s:byte(n + 1) do n = n + 1 end
	return n
end

-- Нижний регистр с русскими буквами (string.lower их не понимает): поиск "алмаз" находит "Алмаз"
local function ulower(s)
	local out, i, n = {}, 1, blen(s)
	while i <= n do
		local b = s:byte(i)
		if b < 128 then
			local j = i
			while j < n and s:byte(j + 1) < 128 do j = j + 1 end
			out[#out + 1] = s:sub(i, j):lower()
			i = j + 1
		elseif b == 208 and i < n then
			local c = s:byte(i + 1)
			if c >= 144 and c <= 159 then out[#out + 1] = string.char(208, c + 32)     -- А-П -> а-п
			elseif c >= 160 and c <= 175 then out[#out + 1] = string.char(209, c - 32) -- Р-Я -> р-я
			elseif c == 129 then out[#out + 1] = string.char(209, 145)                  -- Ё -> ё
			else out[#out + 1] = s:sub(i, i + 1) end
			i = i + 2
		else
			local l = b >= 240 and 4 or (b >= 224 and 3 or (b >= 192 and 2 or 1))
			out[#out + 1] = s:sub(i, i + l - 1)
			i = i + l
		end
	end
	return table.concat(out)
end

local names = {} -- словарь русских названий (необязательный)
if fs.exists(NAMES_FILE) then
	local f = loadfile(NAMES_FILE)
	local ok, t = false, nil
	if f then ok, t = pcall(f) end
	if ok and type(t) == "table" then names = t else print("alot_names.lua: could not be read, ignoring") end
end

-- То же в простом текстовом виде: alot_names.txt, строки "id<TAB>название" (его собирает make_alot_names.py из языковых файлов сборки)
local NAMES_TSV = "alot_names.txt"
if fs.exists(NAMES_TSV) then
	local f = fs.open(NAMES_TSV, "r")
	if f then
		local count = 0
		while true do
			local line = f.readLine()
			if not line then break end
			local id, nm = line:match("^([^\t]+)\t(.+)$")
			if id then names[id] = nm; count = count + 1 end
		end
		f.close()
		print("alot_names.txt: " .. count .. " item names")
	end
end

local ledger = {} -- { ["minecraft:iron_ingot"] = 64 }: вынули через сервер и ещё не вернули
if fs.exists(LEDGER_FILE) then
	local f = fs.open(LEDGER_FILE, "r")
	if f then
		local t = textutils.unserialise(f.readAll()); f.close()
		if type(t) == "table" then ledger = t end
	end
end
local function ledgerAdd(name, n)
	name = tostring(name or "")
	if name == "" then return end
	local v = math.max(0, (ledger[name] or 0) + n)
	ledger[name] = v > 0 and v or nil
	local f = fs.open(LEDGER_FILE, "w")
	if f then f.write(textutils.serialise(ledger)); f.close() end
end

-- Вызвать первый существующий метод из списка (у разных версий мода имена различаются)
local function call(b, names, ...)
	for _, n in ipairs(names) do
		if b[n] then return pcall(b[n], ...) end
	end
	return false, "method not supported by this bridge version"
end

-- Русские (и любые не-латинские) названия предметов доходят до компьютера как "?????".
-- В таком случае берём системное имя: "mekanism:ingot_steel" -> "Ingot Steel"
local function englishName(it) -- название из моста (английское) или из системного имени
	local d = tostring(it.displayName or "")
	d = d:gsub("^%[(.*)%]$", "%1") -- у AE2 названия приходят в скобках: [Dimensional Shard]
	if d == "" or d:find("%?") then
		local base = tostring(it.name or "?"):match(":(.+)$") or tostring(it.name or "?")
		d = base:gsub("[_/]", " "):gsub("(%a)([%w']*)", function(f, r) return f:upper() .. r end)
	end
	return d
end

local function prettyName(it) -- русское название из словаря, иначе английское
	if names[it.name] then return tostring(names[it.name]) end
	return englishName(it)
end

-- Бочка/сундук глазами компьютера (или nil)
local function chestInv()
	local want = EXPORT_VIEW or EXPORT_PERIPHERAL
	if want then
		local p = peripheral.wrap(want)
		if p and p.list then return p, want end
		return nil
	end
	local found
	for _, name in ipairs(peripheral.getNames()) do
		if peripheral.hasType(name, "inventory") then
			if found then return nil end -- инвентарей несколько: не гадаем
			found = name
		end
	end
	if found then return peripheral.wrap(found), found end
end

local function byCount(a, b2)
	if a.c ~= b2.c then return a.c > b2.c end
	return a.d < b2.d
end

-- Что сейчас в бочке: { { n = id, d = название, c = количество }, ... } и откуда это известно ("chest" / "ledger")
local function chestItems()
	local out = {}
	local inv = chestInv()
	if inv then
		local ok, list = pcall(inv.list)
		if ok and type(list) == "table" then
			local sum = {}
			for _, it in pairs(list) do sum[it.name] = (sum[it.name] or 0) + (it.count or 0) end
			for n, c in pairs(sum) do out[#out + 1] = { n = n, d = prettyName({ name = n }), c = c } end
			table.sort(out, byCount)
			return out, "chest"
		end
	end
	for n, c in pairs(ledger) do out[#out + 1] = { n = n, d = prettyName({ name = n }), c = c } end
	table.sort(out, byCount)
	return out, "ledger"
end

-- Перенос между складом и бочкой: возвращает число предметов или nil и текст ошибки
local function bridgeMove(b, kind, name, count)
	local item = { name = name, count = count }
	local ok, r1, r2
	if kind == "export" then
		if EXPORT_PERIPHERAL then ok, r1, r2 = pcall(b.exportItemToPeripheral, item, EXPORT_PERIPHERAL)
		else ok, r1, r2 = pcall(b.exportItem, item, EXPORT_DIR) end
	else
		if EXPORT_PERIPHERAL then ok, r1, r2 = pcall(b.importItemFromPeripheral, item, EXPORT_PERIPHERAL)
		else ok, r1, r2 = pcall(b.importItem, item, EXPORT_DIR) end
	end
	if ok and tonumber(r1) and r1 > 0 then return r1 end
	local e = tostring(ok and (r2 or (kind == "export" and "nothing exported" or "nothing imported (is the item in the chest?)")) or r1)
	if e:find("NO_INVENTORY") then e = "No chest next to the BRIDGE (side '" .. (EXPORT_PERIPHERAL or EXPORT_DIR) .. "')" end
	return nil, e
end

local function itemsOf(b, craftable)
	local ok, v = call(b, craftable and { "getCraftableItems", "listCraftableItems" } or { "getItems", "listItems" })
	if ok and type(v) == "table" then return v end
	if craftable then -- запасной вариант: предметы со склада с пометкой "можно скрафтить"
		local ok2, all = call(b, { "getItems", "listItems" })
		if ok2 and type(all) == "table" then
			local out = {}
			for _, it in ipairs(all) do if it.isCraftable then out[#out + 1] = it end end
			return out
		end
	end
	return nil, tostring(v)
end

-- Самопроверка при запуске: видна ли бочка и доходят ли названия предметов (русские) без искажений
do
	local _, iname = chestInv()
	print("Chest view: " .. (iname or "not visible (Put all uses the log of exported items)"))
	local b = bridges.ae2 or bridges.rs
	if b then
		local items = itemsOf(b, false)
		if items then
			local bad = 0
			for _, it in ipairs(items) do if tostring(it.displayName or ""):find("%?") then bad = bad + 1 end end
			print("Item names: " .. #items .. " types, " .. bad .. " arrive as '?' (shown by id instead)")
		end
	end
	print("")
end

-- Список id всех предметов системы (и тех, что можно скрафтить): с ним make_alot_names.py делает компактный словарь
do
	local b = bridges.ae2 or bridges.rs
	if b then
		local ids, seen = {}, {}
		for _, craftable in ipairs({ false, true }) do
			for _, it in ipairs(itemsOf(b, craftable) or {}) do
				local n = tostring(it.name or "")
				if n ~= "" and not seen[n] then seen[n] = true; ids[#ids + 1] = n end
			end
		end
		table.sort(ids)
		if #ids > 0 then
			local f = fs.open("alot_ids.txt", "w")
			if f then f.write(table.concat(ids, "\n")); f.close(); print("alot_ids.txt: " .. #ids .. " item ids (for make_alot_names.py --ids)") end
		end
	end
end

-- Поиск, сортировка и страница: по сети уходят только нужные строки, а не весь склад
local function listPage(b, craftable, m)
	local items, err = itemsOf(b, craftable)
	if not items then return nil, err end
	local q = ulower(tostring(m.q or ""))
	local words = {}
	for w in q:gmatch("%S+") do words[#words + 1] = w end
	local out = {}
	for _, it in ipairs(items) do
		local d, n = prettyName(it), tostring(it.name or "")
		local dl = ulower(d) -- считаем один раз: сортировка вызывает сравнение тысячи раз
		-- ищем по русскому названию, английскому и id: "iron ingot", "железный слиток" и "minecraft:iron" находят одно и то же
		local hay = dl .. " " .. ulower(englishName(it)) .. " " .. n:lower() .. " " .. (n:lower():gsub("[_:/]", " "))
		local ok = true
		for _, w in ipairs(words) do if not hay:find(w, 1, true) then ok = false; break end end
		if ok then
			out[#out + 1] = { n = n, d = d, dl = dl, c = it.amount or it.count or 0 }
		end
	end
	local by_name = m.sort == "name"
	table.sort(out, function(a, b2)
		if by_name then return a.dl < b2.dl end
		if a.c ~= b2.c then return a.c > b2.c end
		return a.dl < b2.dl
	end)
	local page, offset, limit = {}, tonumber(m.offset) or 0, math.min(tonumber(m.limit) or 12, 40)
	for i = offset + 1, math.min(#out, offset + limit) do page[#page + 1] = { n = out[i].n, d = out[i].d, c = out[i].c } end
	return page, #out
end

local function info(b)
	local r = { connected = true }
	local ok, v = call(b, { "isConnected" })
	if ok and v ~= nil then r.connected = v and true or false end
	local items = itemsOf(b, false)
	if items then
		r.types, r.total = #items, 0
		for _, it in ipairs(items) do r.total = r.total + (it.amount or it.count or 0) end
	end
	ok, v = call(b, { "getTotalItemStorage" }); if ok and type(v) == "number" then r.max = v end
	ok, v = call(b, { "getUsedItemStorage" }); if ok and type(v) == "number" then r.used = v end
	ok, v = call(b, { "getEnergyUsage" }); if ok and type(v) == "number" then r.usage = v end
	ok, v = call(b, { "getCraftingTasks" }); if ok and type(v) == "table" then r.tasks = #v end
	return r
end

local function handle(m)
	local res = { rid = m.rid, cmd = m.cmd, sys = m.sys, ok = true }
	local b = bridges[m.sys == "rs" and "rs" or "ae2"]
	if not b then
		res.ok, res.err = false, "No " .. (m.sys == "rs" and "RS" or "ME") .. " Bridge on the server"
		return res
	end
	if m.cmd == "items" or m.cmd == "craftables" then
		local page, total = listPage(b, m.cmd == "craftables", m)
		if page then res.items, res.total = page, total else res.ok, res.err = false, tostring(total) end
	elseif m.cmd == "info" then
		for k, v in pairs(info(b)) do res[k] = v end
	elseif m.cmd == "craft" then
		local ok, r1, r2 = pcall(b.craftItem, { name = m.name, count = tonumber(m.count) or 1 })
		if ok and r1 then res.msg = "Crafting started: " .. (tonumber(m.count) or 1)
		else res.ok, res.err = false, "Craft failed: " .. tostring(ok and (r2 or "no pattern / no CPU") or r1) end
	elseif m.cmd == "import" then -- вернуть предметы из бочки обратно в склад
		local n, e = bridgeMove(b, "import", m.name, tonumber(m.count) or 1)
		if n then ledgerAdd(m.name, -n); res.msg = "Put back: " .. n
		else res.ok, res.err = false, "Put back failed: " .. e end
	elseif m.cmd == "export" then
		local n, e = bridgeMove(b, "export", m.name, tonumber(m.count) or 1)
		if n then ledgerAdd(m.name, n); res.msg = "Exported: " .. n
		else res.ok, res.err = false, "Export failed: " .. e end
	elseif m.cmd == "chest" then -- что лежит в бочке
		local list, src = chestItems()
		local page = {}
		for i = 1, math.min(#list, 60) do page[i] = list[i] end
		res.items, res.total, res.source = page, #list, src
	elseif m.cmd == "putall" then -- вернуть в склад всё, что лежит в бочке
		local list, src = chestItems()
		local moved, types, failed, last_err = 0, 0, 0, nil
		for _, it in ipairs(list) do
			local n, e = bridgeMove(b, "import", it.n, it.c)
			if n then moved, types = moved + n, types + 1; ledgerAdd(it.n, -n)
			else
				failed, last_err = failed + 1, e
				if src == "ledger" then ledgerAdd(it.n, -it.c) end -- в бочке этого уже нет: забываем запись
			end
		end
		if moved > 0 then
			res.msg = "Put back all: " .. moved .. " items, " .. types .. " types"
				.. (failed > 0 and (", " .. failed .. " not moved") or "")
				.. (src == "ledger" and " (from the log: items placed by hand may remain)" or "")
		else
			res.ok, res.err = false, #list == 0 and "The chest is empty"
				or ("Nothing was put back: " .. tostring(last_err))
		end
	else
		res.ok, res.err = false, "Unknown command"
	end
	return res
end

-- Сигнал "я жив" раз в 10 секунд и отчёт об аварии: их показывает журнал в Config -> Logs
local who = os.getComputerLabel() or ("alot #" .. os.getComputerID())
local function beatLoop()
	while true do
		pcall(rednet.broadcast, { who = who, role = "alot" }, "burger_beat")
		sleep(10)
	end
end

local function serverLoop()
	while true do
		local sender, m = rednet.receive("alot_req")
		if type(m) == "table" then
			local ok, res = pcall(handle, m)
			if not ok then res = { rid = m.rid, cmd = m.cmd, ok = false, err = tostring(res) } end
			log(tostring(m.cmd) .. " (" .. tostring(m.sys) .. ") -> " .. (res.ok and "ok" or tostring(res.err)))
			rednet.send(sender, res, "alot_res")
		end
	end
end

-- Кнопки Reboot / Shutdown на телефоне: команда приходит от main_pc вместе с состоянием музыки
local function powerLoop()
	while true do
		local _, message = rednet.receive("music_sync")
		if type(message) == "table" then
			if message.command == "reboot" then os.reboot() elseif message.command == "shutdown" then os.shutdown() end
		end
	end
end

local ok, err = pcall(parallel.waitForAny, serverLoop, beatLoop, powerLoop)
if not ok then
	if err == "Terminated" then error(err, 0) end
	term.setTextColor(colors.red)
	print("FATAL: " .. tostring(err))
	while true do
		pcall(rednet.broadcast, { who = who, role = "alot", level = "fatal", msg = tostring(err):sub(1, 120) }, "burger_log")
		sleep(30)
	end
end