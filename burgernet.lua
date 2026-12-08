-- burgernet.lua v3: отдельная сеть BurgerOC для каждого игрока.
--
-- К каждому rednet-протоколу добавляется метка из "ключа сети" (пароля).
-- Устройства с ОДНИМ ключом слышат друг друга, сообщения с другим ключом отбрасываются.
-- Это разделение друзей друг от друга, а не криптография.
--
-- Подключение: первой строкой программы (до любого rednet):   require("burgernet")
-- Для компьютера без экрана ОС (ресивер, склад):  require("burgernet").ensure()
--   ensure() при первом запуске спросит ключ, а при каждом следующем даст 3 секунды нажать K, чтобы сменить его.
-- Команды:  burgernet <ключ> | burgernet clear | burgernet test | burgernet
-- Сменить ключ сразу на всех своих устройствах можно в ОС: Config -> System -> Account.
-- При смене ключа устройства перезагружаются (ресивер перестаёт играть, ОС начинает с чистого состояния).
--
-- Общие протоколы без метки (их слышат все): tab_req / tab_res (список игроков BetterTab общий).

if _G.__burgernet then return _G.__burgernet end

local FILE = "burger_net.dat"
local M = {}
local state = { key = "", set = false }
local suffix = ""
local shared = { tab_req = true, tab_res = true }
local CTL = "burgernet_ctl" -- служебный протокол: смена ключа с другого устройства
M.stats = { dropped = 0, last = nil } -- чужие сообщения, которые мы проигнорировали (видно в Config -> Logs)

local function norm(k) -- пробелы по краям и регистр не должны ломать связь
	k = tostring(k or ""):gsub("^%s+", ""):gsub("%s+$", "")
	return k:lower()
end

local function hash(s) -- 32-битный хэш (djb2) -> 8 hex-символов
	local h = 5381
	for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
	return string.format("%08x", h)
end

local function recompute() suffix = state.key ~= "" and ("#" .. hash("burger|" .. state.key)) or "" end

local function load()
	if fs.exists(FILE) then
		local f = fs.open(FILE, "r")
		if f then
			local t = textutils.unserialise(f.readAll() or "")
			f.close()
			if type(t) == "table" then state.key, state.set = norm(t.key), t.set == true end
		end
	end
	recompute()
end

function M.setKey(k) -- пустая строка = открытая сеть
	state.key, state.set = norm(k), true
	local f = fs.open(FILE, "w")
	if f then f.write(textutils.serialise({ key = state.key, set = true })); f.close() end
	recompute()
end

function M.key() return state.key end
function M.isSet() return state.set end
function M.tag() return suffix end
function M.share(...) for _, name in ipairs({ ... }) do shared[name] = true end end

-- === Метки протоколов ===
local function outgoing(protocol)
	if type(protocol) ~= "string" or shared[protocol] or suffix == "" then return protocol end
	if protocol:sub(-#suffix) == suffix then return protocol end
	return protocol .. suffix
end

local function incoming(protocol) -- -> protocol без метки, true | nil, false (чужое)
	if type(protocol) ~= "string" or shared[protocol] then return protocol, true end
	if suffix ~= "" then
		if #protocol > #suffix and protocol:sub(-#suffix) == suffix then return protocol:sub(1, #protocol - #suffix), true end
	elseif not protocol:find("#", 1, true) then
		return protocol, true
	end
	M.stats.dropped, M.stats.last = M.stats.dropped + 1, protocol
	return nil, false
end

load()

-- === Подмена: rednet.send / broadcast ===
local origSend, origBroadcast = rednet.send, rednet.broadcast
rednet.send = function(id, message, protocol) return origSend(id, message, outgoing(protocol)) end
rednet.broadcast = function(message, protocol) return origBroadcast(message, outgoing(protocol)) end

-- === Подмена: rednet.receive. Поверх ОРИГИНАЛЬНОГО rednet.receive, os.* мы не трогаем ===
-- (раньше метка снималась в os.pullEventRaw, но им пользуется и сам parallel: метка снималась дважды и всё отбрасывалось)
local origReceive = rednet.receive

local function control(m) -- служебное сообщение: другое наше устройство меняет ключ
	if suffix ~= "" and type(m) == "table" and m.cmd == "setkey" and type(m.key) == "string" and norm(m.key) ~= state.key then
		M.setKey(m.key)
		sleep(0.3)
		os.reboot() -- перезагрузка: иначе устройство продолжит со старым состоянием (например, ресивер доиграет музыку)
	end
end

rednet.receive = function(protocolFilter, timeout)
	if type(protocolFilter) == "number" and timeout == nil then protocolFilter, timeout = nil, protocolFilter end
	local deadline = timeout and (os.clock() + timeout)
	while true do
		local remain = deadline and math.max(0, deadline - os.clock()) or nil
		if protocolFilter ~= nil and not shared[protocolFilter] then
			-- ждём ровно тот протокол, но с нашей меткой
			local id, msg = origReceive(protocolFilter .. suffix, remain)
			if id == nil then return nil end
			return id, msg, protocolFilter
		end
		local id, msg, proto = origReceive(protocolFilter, remain)
		if id == nil then return nil end
		local p, ok = incoming(proto)
		if ok and p == CTL then control(msg)
		elseif ok then return id, msg, p end
		if deadline and os.clock() >= deadline then return nil end
	end
end

-- Для программ, которые читают os.pullEvent("rednet_message") напрямую:
--   local _, _, message, protocol = os.pullEvent("rednet_message")
--   protocol = net.fix(protocol, message); if protocol then ... end   -- nil = сообщение чужое
function M.fix(protocol, message)
	local p, ok = incoming(protocol)
	if not ok then return nil end
	if p == CTL then control(message); return nil end
	return p
end

-- === Смена ключа сразу на всех своих устройствах ===
function M.changeKey(newKey)
	if norm(newKey) == state.key then return false end -- ключ не изменился
	if suffix ~= "" then -- есть текущая сеть: сообщаем остальным её устройствам
		for _ = 1, 2 do
			pcall(rednet.broadcast, { cmd = "setkey", key = norm(newKey) }, CTL)
			sleep(0.3)
		end
	end
	M.setKey(newKey)
	sleep(0.5)
	os.reboot() -- и это устройство тоже: все начинают с чистого состояния
end

-- === Самопроверка (без ожидания событий без таймаута: зависнуть не может) ===
function M.selftest()
	local report = {}
	rednet.send(os.getComputerID(), { ping = true }, "bn_selftest") -- сообщение самому себе
	local _, msg, proto = rednet.receive("bn_selftest", 2)
	report[#report + 1] = (msg and msg.ping and proto == "bn_selftest") and "loopback OK" or "loopback FAIL"
	local back = M.fix(outgoing("bn_selftest"))
	report[#report + 1] = back == "bn_selftest" and "tag OK" or "tag FAIL"
	local ok = not table.concat(report, ","):find("FAIL")
	return ok, table.concat(report, ", ") .. " | tag " .. (suffix ~= "" and suffix or "open")
end

-- === Для компьютеров без интерфейса ОС ===
function M.ensure()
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
		if k == nil then
			print("\nNo input: open network for now, will ask again on next start.")
			sleep(1)
			return
		end
		M.setKey(k)
		print("Saved. Network: " .. (suffix ~= "" and ("key " .. suffix) or "open"))
		sleep(1)
		return
	end
	term.setTextColor(colors.lightGray)
	print("Network: " .. (suffix ~= "" and ("key " .. suffix) or "open") .. "   (press K within 3 s to change)")
	term.setTextColor(colors.white)
	local timer = os.startTimer(3)
	while true do
		local ev, p1 = os.pullEvent()
		if ev == "timer" and p1 == timer then return end
		if ev == "key" and p1 == keys.k then
			local k = ask(60)
			if k ~= nil then M.setKey(k); print("Saved. Network: " .. (suffix ~= "" and ("key " .. suffix) or "open")); sleep(1) end
			return
		end
	end
end

_G.__burgernet = M

-- Запуск как программы: burgernet <ключ> | clear | test | (пусто)
local prog = (shell and shell.getRunningProgram and shell.getRunningProgram()) or ""
if prog:match("burgernet") then
	local a = { ... }
	if a[1] == "clear" then M.setKey(""); print("Network: open (no key). Rebooting..."); sleep(1); os.reboot()
	elseif a[1] == "test" then local ok, text = M.selftest(); print((ok and "PASS: " or "FAIL: ") .. text)
	elseif a[1] then M.setKey(a[1]); print("Network key set (tag " .. suffix .. "). Use the SAME key on all your devices. Rebooting..."); sleep(1); os.reboot()
	else print("Network: " .. (state.set and (state.key ~= "" and ("key set, tag " .. suffix) or "open (no key)") or "not configured")) end
end

return M