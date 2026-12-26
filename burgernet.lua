-- burgernet.lua v4: общая библиотека BurgerOC. Нужна на КАЖДОМ компьютере системы.
--   1) отдельная сеть для каждого игрока: к rednet-протоколам добавляется метка из "ключа сети".
--      Устройства с ОДНИМ ключом слышат друг друга. Это разделение друзей, а не криптография.
--   2) общий код: файлы, русский текст, музыка, "сигнал жизни" серверов.
--
-- Подключение: первой строкой программы (до любого rednet):   local net = require("burgernet")
-- Компьютеры без интерфейса ОС (ресивер, склад):              net.ensure()  -- спросит ключ / 3 с на клавишу K
-- Команды:  burgernet <ключ> | burgernet clear | burgernet test | burgernet
-- Сменить ключ сразу на всех своих устройствах: Config -> System -> Account.
-- Общие протоколы без метки (их слышат все): tab_req / tab_res (список игроков BetterTab общий).

local function build()
local FILE = "burger_net.dat"
local M = { stats = {} } -- stats.last: протокол последнего чужого сообщения (видно в Config -> Logs)
local state = { key = "", set = false }
local suffix = ""
local shared = { tab_req = true, tab_res = true }
local CTL = "burgernet_ctl" -- служебный протокол: смена ключа с другого устройства

-- === Файлы ===
function M.load(file) -- таблица из файла или nil; если запись оборвалась, берётся .tmp
	if not fs.exists(file) then file = file .. ".tmp" end
	local f = fs.exists(file) and io.open(file, "r")
	if not f then return nil end
	local s = f:read("*a"); f:close()
	return textutils.unserialise(s or "")
end

function M.save(file, data) -- сначала во временный файл: выключение посреди записи не портит настройки
	local text = textutils.serialise(data, { allow_repetitions = true })
	local tmp = file .. ".tmp"
	local f = io.open(tmp, "w")
	if not f then return false end
	local ok = pcall(f.write, f, text)
	f:close()
	if not ok then fs.delete(tmp); return false end -- кончилось место: старый файл остаётся
	fs.delete(file); fs.move(tmp, file)
	return true
end

-- === Русский текст ===
-- Длина в БАЙТАХ: с модом Unicode оператор # на строке с русскими буквами может считать символы
function M.blen(s)
	local n = #s
	while s:byte(n + 1) do n = n + 1 end
	return n
end

function M.charLen(b) return b >= 240 and 4 or (b >= 224 and 3 or (b >= 192 and 2 or 1)) end -- по первому байту UTF-8

function M.lower(s) -- нижний регистр с русскими буквами (string.lower их не понимает)
	local out, i, n = {}, 1, M.blen(s)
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
			local l = M.charLen(b)
			out[#out + 1] = s:sub(i, i + l - 1)
			i = i + l
		end
	end
	return table.concat(out)
end

-- === Музыка (общая для main_pc и receiver) ===
M.API = "https://ipod-2to6magyna-uc.a.run.app/?v=2.1"
function M.trackUrl(id) return M.API .. "&id=" .. textutils.urlEncode(tostring(id)) end

function M.cleanArtist(a) -- "2:05 · Автор" -> "Автор"
	return (tostring(a or ""):gsub("^%d+:%d%d[%s\183\194]*", ""):gsub("^\226\128\162%s*", ""))
end

function M.yield() os.queueEvent("bn_yield"); os.pullEvent("bn_yield") end -- против "Too long without yielding"

function M.decode(decoder, chunk) -- DFPWM кусками по 4 КБ с паузами между ними
	local buffer, n = {}, 0
	for i = 1, #chunk, 4096 do
		local part = decoder(chunk:sub(i, i + 4095))
		for j = 1, #part do n = n + 1; buffer[n] = part[j] end
		M.yield()
	end
	return buffer
end

-- Отдать кусок всем колонкам. stop() -> true, если ждать больше не нужно. false = ошибка колонки.
function M.play(speakers, buffer, volume, stop)
	local fn = {}
	for i, sp in ipairs(speakers) do
		fn[i] = function()
			while not stop() and not sp.playAudio(buffer, volume) do -- stop() до первой отдачи: пауза во время декодирования
				os.pullEvent()
			end
		end
	end
	local ok, err = pcall(parallel.waitForAll, table.unpack(fn))
	if not ok and err == "Terminated" then error(err, 0) end
	return ok
end

-- Почему сервер не отдал трек: "too_long" (повторять бессмысленно), "busy" или "failed", плюс текст для плеера
function M.classify(err, resp)
	local code, body = nil, ""
	if type(resp) == "table" then
		if resp.getResponseCode then local ok, c = pcall(resp.getResponseCode); if ok then code = c end end
		if resp.readAll then local ok, b = pcall(resp.readAll); if ok and type(b) == "string" then body = b:sub(1, 200) end end
		if resp.close then pcall(resp.close) end
	end
	local text = (tostring(err or "") .. " " .. body):lower()
	local function has(...)
		for _, w in ipairs({ ... }) do if text:find(w, 1, true) then return true end end
	end
	local kind = "failed"
	if code == 429 or has("rate limit", "too many", "quota") then kind = "busy"
	elseif code == 413 or has("too long", "too large", "too big", "duration", "longer than", "max length", "maximum length") then kind = "too_long" end
	local shown = body:gsub("%c", " "):gsub("%s+", " ")
	return kind, (code and ("HTTP " .. code .. (shown ~= "" and ": " or "")) or "") .. shown:sub(1, 60)
end

function M.chime(speakers) -- сигнал таймера; без аргумента - все подключённые колонки
	for _, sp in ipairs(speakers or { peripheral.find("speaker") }) do
		for _, p in ipairs({ 12, 16, 19 }) do pcall(sp.playNote, "bell", 3, p) end
	end
end

-- === Серверы: задачи + "я жив" раз в 10 с; при аварии - отчёт и одна попытка перезапуска ===
function M.serve(role, ...)
	local who = os.getComputerLabel() or (role .. " #" .. os.getComputerID())
	local function beat()
		while true do pcall(rednet.broadcast, { who = who, role = role }, "burger_beat"); sleep(10) end
	end
	local ok, err = pcall(parallel.waitForAny, beat, ...)
	if ok then return end
	if err == "Terminated" then error(err, 0) end
	term.setBackgroundColor(colors.black); term.setTextColor(colors.red); term.clear(); term.setCursorPos(1, 1)
	print("FATAL: " .. tostring(err))
	local last = M.load("burger_crash.dat")
	local retry = type(last) ~= "number" or os.epoch("utc") - last > 600000 -- не чаще раза в 10 минут
	if retry then M.save("burger_crash.dat", os.epoch("utc")); print("Restart in 30 s...") end
	while true do
		pcall(rednet.broadcast, { who = who, role = role, level = "fatal", msg = tostring(err):sub(1, 120) }, "burger_log")
		sleep(30)
		if retry then os.reboot() end
	end
end

-- === Ключ сети ===
local function norm(k) -- пробелы по краям и регистр не должны ломать связь
	return (tostring(k or ""):gsub("^%s+", ""):gsub("%s+$", "")):lower()
end

local function hash(s) -- 32-битный хэш (djb2) -> 8 hex-символов
	local h = 5381
	for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
	return string.format("%08x", h)
end

local function recompute()
	suffix = state.key ~= "" and ("#" .. hash("burger|" .. state.key)) or ""
	M.stats.last = nil -- чужие сообщения, услышанные со старым ключом, не считаются
end

function M.setKey(k) -- пустая строка = открытая сеть
	state.key, state.set = norm(k), true
	M.save(FILE, state)
	recompute()
end

function M.key() return state.key end
function M.isSet() return state.set end
function M.tag() return suffix end
local function netName() return suffix ~= "" and ("key " .. suffix) or "open" end

local function outgoing(protocol)
	if type(protocol) ~= "string" or shared[protocol] or suffix == "" or protocol:sub(-#suffix) == suffix then return protocol end
	return protocol .. suffix
end

local function incoming(protocol) -- -> протокол без метки, true | nil, false (чужое)
	if type(protocol) ~= "string" or shared[protocol] then return protocol, true end
	if suffix ~= "" then
		if #protocol > #suffix and protocol:sub(-#suffix) == suffix then return protocol:sub(1, #protocol - #suffix), true end
	elseif not protocol:find("#", 1, true) then
		return protocol, true
	end
	M.stats.last = protocol
	return nil, false
end

local saved = M.load(FILE)
if type(saved) == "table" then state.key, state.set = norm(saved.key), saved.set == true end
recompute()

local origSend, origBroadcast, origReceive = rednet.send, rednet.broadcast, rednet.receive
rednet.send = function(id, message, protocol) return origSend(id, message, outgoing(protocol)) end
rednet.broadcast = function(message, protocol) return origBroadcast(message, outgoing(protocol)) end

local function control(m) -- другое наше устройство меняет ключ
	if suffix ~= "" and type(m) == "table" and m.cmd == "setkey" and type(m.key) == "string" and norm(m.key) ~= state.key then
		M.setKey(m.key)
		sleep(0.3)
		os.reboot() -- иначе устройство продолжит со старым состоянием (ресивер доиграет музыку)
	end
end

-- Фильтр по протоколу применяем сами: так смену ключа замечает ЛЮБОЙ ожидающий цикл (склад и BetterTab тоже)
rednet.receive = function(filter, timeout)
	if type(filter) == "number" and timeout == nil then filter, timeout = nil, filter end
	local deadline = timeout and (os.clock() + timeout)
	while true do
		local id, msg, proto = origReceive(nil, deadline and math.max(0, deadline - os.clock()))
		if id == nil then return nil end
		local p, ok = incoming(proto)
		if ok and p == CTL then control(msg)
		elseif ok and (filter == nil or p == filter) then return id, msg, p end
		if deadline and os.clock() >= deadline then return nil end
	end
end

-- Для программ, читающих os.pullEvent("rednet_message"): protocol = net.fix(protocol, message), nil = чужое
function M.fix(protocol, message)
	local p, ok = incoming(protocol)
	if not ok then return nil end
	if p == CTL then control(message); return nil end
	return p
end

function M.changeKey(newKey) -- сразу на всех своих устройствах
	if norm(newKey) == state.key then return false end
	if suffix ~= "" then
		for _ = 1, 2 do
			pcall(rednet.broadcast, { cmd = "setkey", key = norm(newKey) }, CTL)
			sleep(0.3)
		end
	end
	M.setKey(newKey)
	sleep(0.5)
	os.reboot()
end

function M.selftest() -- сообщение самому себе, с таймаутом: зависнуть не может
	rednet.send(os.getComputerID(), { ping = true }, "bn_selftest")
	local _, msg, proto = rednet.receive("bn_selftest", 2)
	local loop = msg and msg.ping and proto == "bn_selftest"
	local tag = M.fix(outgoing("bn_selftest")) == "bn_selftest"
	return loop and tag, "loopback " .. (loop and "OK" or "FAIL") .. ", tag " .. (tag and "OK" or "FAIL") .. " | " .. netName()
end

function M.ensure() -- для компьютеров без интерфейса ОС
	local function ask(timeout)
		local result
		parallel.waitForAny(function() write("Key: "); result = read() end, function() sleep(timeout) end)
		return result
	end
	if not state.set then
		term.setTextColor(colors.yellow)
		print("BurgerOC network key")
		print("Type the SAME key as on your phone and base PC.")
		print("Empty = open network (shared with everyone).")
		term.setTextColor(colors.white)
		local k = ask(40)
		if k then M.setKey(k); print("Saved. Network: " .. netName())
		else print("\nNo input: open network for now, will ask again on next start.") end
		sleep(1)
		return
	end
	term.setTextColor(colors.lightGray)
	print("Network: " .. netName() .. "   (press K within 3 s to change)")
	term.setTextColor(colors.white)
	local timer = os.startTimer(3)
	while true do
		local ev, p1 = os.pullEvent()
		if ev == "timer" and p1 == timer then return end
		if ev == "key" and p1 == keys.k then
			local k = ask(60)
			if k then M.setKey(k); print("Saved. Network: " .. netName()); sleep(1) end
			return
		end
	end
end

return M
end

local M = _G.__burgernet or build()
_G.__burgernet = M

-- Запуск как программы (работает и тогда, когда библиотека уже загружена ранее)
local prog = (shell and shell.getRunningProgram and shell.getRunningProgram()) or ""
if fs.getName(prog):match("^burgernet") then
	local a = { ... }
	if a[1] == "test" then local ok, text = M.selftest(); print((ok and "PASS: " or "FAIL: ") .. text)
	elseif a[1] then
		M.setKey(a[1] == "clear" and "" or a[1])
		print("Network: " .. (M.tag() ~= "" and ("key " .. M.tag()) or "open") .. ". Use the SAME key on all your devices. Rebooting...")
		sleep(1); os.reboot()
	else print("Network: " .. (M.isSet() and (M.tag() ~= "" and ("key set, tag " .. M.tag()) or "open (no key)") or "not configured")) end
end

return M
