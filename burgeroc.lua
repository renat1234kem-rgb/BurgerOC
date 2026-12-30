-- BurgerOC: общая оболочка для телефона (remote.lua) и главного ПК (main_pc.lua).
-- opts.username        имя на экране приветствия
-- opts.dispatch(m)     как отправить команду музыкальной системе (по умолчанию rednet "music_control")
-- opts.cache_playlist  кэшировать плейлист в phone_playlist.dat (false на главном ПК)
-- opts.mouse_offset    {x=, y=} если ОС нарисована в окне внутри большого терминала
return function(opts)
opts = opts or {}
local net = require("burgernet") -- общая библиотека: файлы, русский текст, музыка, сеть
local username = opts.username or "Player"
local ui = {}

local width, height = term.getSize()
local L, R = 2, width - 1       -- рабочая область: по одной пустой колонке слева и справа
local wide = width >= 40        -- большой экран (компьютер): крупные плитки и элементы
local WHEEL_STEP = 1            -- сколько % громкости даёт один щелчок колёсика
local os_state = "welcome"
local cur_bg = colors.black     -- фон текущего приложения (выставляется в redraw)
local uni_detected = false      -- понимает ли терминал UTF-8 (мод CC: Tweaked Unicode Support)
local cur_bar = nil             -- цвет верхней строки (для закраски лишней колонки справа на большом терминале)

-- === Приложения и их цвета ===
local APPS = { "desktop", "burgerfy", "meatshow", "bai", "alot", "bettertab", "config" }
local APP_NAMES = { desktop = "Desktop", burgerfy = "Burgerfy", meatshow = "MeatShow", bai = "B.AI", alot = "Alot", bettertab = "BetterTab", config = "Config" }
local config = {
	btn_color = colors.orange,   -- цвет шапки рабочего стола
	scroll_text = true,
	storage = "ae2",             -- какой склад у Alot: "ae2" (ME Bridge) или "rs" (RS Bridge)
	alot_mod = false,            -- показывать в Alot мод предмета ("mekanism: Ingot Steel")
	ai_apps = true,              -- может ли B.AI пользоваться приложениями (склад, музыка, картинки)
	nick = "",                   -- ник игрока в Minecraft (аккаунт: приветствие, аватар, обращение B.AI)
	avatar = nil,                -- свой аватар 3x3: 9 hex-символов палитры (рисуется в Config -> My avatar)
	profile_ts = 0,              -- когда профиль менялся в последний раз (для синхронизации телефон <-> ПК)
	health_alarm = true,         -- предупреждать на рабочем столе о своём кровотечении / остановке сердца (данные BetterTab)
	tab_doomed = true,           -- BetterTab: показывать данные панели здоровья Doomed (off = только координаты)
	debug_text = false,          -- B.AI показывает байты ответа (для поиска проблем с русским текстом)
	unicode = "auto",            -- текст: "auto" (определить), "on" (UTF-8, мод Unicode Support), "driver" (русские буквы через драйвер cyrillic.lua и ресурспак) или "off" (только латиница)
	clock_mode = "clock",        -- что показывает шапка: "clock" или "timer"
	timer_secs = 300,
	bg = { desktop = colors.black, burgerfy = colors.black, meatshow = colors.black, bai = colors.black, alot = colors.black, bettertab = colors.black, config = colors.black },
	tile = { burgerfy = colors.red, meatshow = colors.blue, bai = colors.purple, alot = colors.green, bettertab = colors.cyan, config = colors.gray },
}

-- === Хелперы ===
local loadData, saveData = net.load, net.save

local light = { [colors.white] = true, [colors.lightGray] = true, [colors.yellow] = true, [colors.lime] = true, [colors.pink] = true, [colors.lightBlue] = true }
local function contrast(c) return light[c] and colors.black or colors.white end -- читаемый цвет текста на фоне c

-- На светлом фоне приложения светлые цвета текста заменяются на тёмные (иначе буквы сливаются с фоном)
local LIGHT_MAP = { [colors.white] = colors.black, [colors.lightGray] = colors.gray, [colors.yellow] = colors.brown, [colors.cyan] = colors.blue, [colors.lime] = colors.green, [colors.pink] = colors.red, [colors.lightBlue] = colors.blue, [colors.orange] = colors.brown }

local function put(x, y, text, fg, bg)
	if fg then
		local under = bg or term.getBackgroundColor()
		if under == cur_bg then -- текст прямо на фоне приложения
			if light[cur_bg] then fg = LIGHT_MAP[fg] or fg
			elseif fg == cur_bg then fg = contrast(cur_bg) end
		end
	end
	if bg then term.setBackgroundColor(bg) end
	if fg then term.setTextColor(fg) end
	if config.unicode == "driver" and type(text) == "string" then text = ui.toScreen(text) end -- режим Driver: русские буквы -> коды шрифта пака
	term.setCursorPos(x, y); term.write(text)
end

-- === UTF-8 (если установлен мод Unicode Support) ===
-- Включён ли режим Unicode: вручную (Config -> System) или по автоопределению при запуске
local function uni_on()
	if config.unicode == "on" or config.unicode == "driver" then return true elseif config.unicode == "off" then return false end
	return uni_detected
end

local function detectUnicode() -- пишем русскую букву: если терминал считает её одной клеткой, он понимает UTF-8
	local ok, r = pcall(function()
		local t = term.current()
		local ox, oy = t.getCursorPos()
		t.setCursorPos(1, 1); t.write("\208\175")
		local x = t.getCursorPos()
		t.setCursorPos(ox, oy)
		return x == 2
	end)
	return ok and r or false
end

-- Длина в БАЙТАХ и длина UTF-8 символа: см. burgernet.lua (оператор # с модом Unicode может считать символы)
local blen, charLen = net.blen, net.charLen

local function hasHigh(s) -- есть ли байты 128+ (без шаблонов: диапазоны для байтов 128+ работают ненадёжно)
	for i = 1, blen(s) do if s:byte(i) > 127 then return true end end
	return false
end

local function uchars(s) -- список символов строки (в режиме Unicode символ = 1-4 байта)
	local t = {}
	if uni_on() and hasHigh(s) then
		local i, n = 1, blen(s)
		while i <= n do
			local l = charLen(s:byte(i))
			t[#t + 1] = s:sub(i, i + l - 1)
			i = i + l
		end
	else
		for i = 1, blen(s) do t[i] = s:sub(i, i) end
	end
	return t
end

local function ulen(s) -- длина в символах
	if not (uni_on() and hasHigh(s)) then return blen(s) end
	return #uchars(s)
end

local function usub(s, i, j) -- как s:sub(i, j), но по символам, а не по байтам
	if not (uni_on() and hasHigh(s)) then return s:sub(i, j) end
	local t = uchars(s)
	local n = #t
	i = i < 0 and math.max(1, n + i + 1) or math.max(1, i)
	j = j == nil and n or (j < 0 and n + j + 1 or math.min(j, n))
	if i > j then return "" end
	return table.concat(t, "", i, j)
end

-- Текст строго по центру коробки. Для точного центра высота коробки должна быть нечётной,
-- а длина текста — одной чётности с шириной коробки.
local function drawCenteredText(x1, y1, x2, y2, text, textColor, bgColor)
	local w = x2 - x1 + 1
	if ulen(text) > w then text = usub(text, 1, w) end -- длинный текст не вылезает за коробку
	put(x1 + math.floor((w - ulen(text)) / 2), y1 + math.floor((y2 - y1) / 2), text, textColor, bgColor)
end

local function ctext(y, text, fg, bg) drawCenteredText(1, y, width, y, text, fg, bg) end -- по центру экрана

local function btn(x1, y1, x2, y2, text, bg, fg) -- залитая кнопка с текстом по центру
	paintutils.drawFilledBox(x1, y1, x2, y2, bg)
	drawCenteredText(x1, y1, x2, y2, text, fg or contrast(bg), bg)
end

local function send(action, extra) -- команда на main_pc
	local m = extra or {}
	m.action = action
	if opts.dispatch then opts.dispatch(m) else rednet.broadcast(m, "music_control") end
end

local function meatSend(m) pcall(rednet.broadcast, m, "meatshow_channel") end

local offset = opts.mouse_offset
local function pull() -- os.pullEvent, но с поправкой координат мыши, если ОС живёт в окне
	local ev, a, b, c = os.pullEvent()
	if offset and ev:sub(1, 6) == "mouse_" then
		b, c = b - offset.x, c - offset.y
		if ev ~= "mouse_up" and (b < 1 or c < 1 or b > width or c > height) then return "ignored" end
	end
	return ev, a, b, c
end

local function marquee(text, maxLen, offset) -- бегущая строка (offset зациклен, не уходит в пустоту)
	if config.scroll_text and ulen(text) > maxLen then
		local s = text .. "     "
		local shift = offset % ulen(s)
		return usub(s .. s, shift + 1, shift + maxLen)
	end
	return usub(text, 1, maxLen)
end

local cleanArtist = net.cleanArtist -- "2:05 · Автор" -> "Автор"

-- Экран CC показывает только Latin-1. Весь входящий текст (ответы ИИ, поиск, склад) чистим:
-- кириллицу транслитерируем, эмодзи превращаем в смайлы, буквы с диакритикой упрощаем до латиницы
local translit = { "a", "b", "v", "g", "d", "e", "zh", "z", "i", "y", "k", "l", "m", "n", "o", "p", "r", "s", "t", "u", "f", "kh", "ts", "ch", "sh", "shch", "", "y", "", "e", "yu", "ya" }
local punct = { [0x2018] = "'", [0x2019] = "'", [0x201C] = '"', [0x201D] = '"', [0xAB] = '"', [0xBB] = '"', [0x2013] = "-", [0x2014] = "-", [0x2026] = "...", [0x2022] = "*", [0xB7] = "*", [0xA0] = " ",
	[0x200B] = "", [0x200D] = "", [0xFE0F] = "",
	[0x2002] = " ", [0x2003] = " ", [0x2005] = " ", [0x2007] = " ", [0x2009] = " ", [0x200A] = " ", [0x202F] = " ", [0x2010] = "-", [0x2011] = "-" } -- невидимые символы и "селектор эмодзи"
local emoji = {
	[0x2764] = "<3", [0x2665] = "<3", [0x1F495] = "<3", [0x1F496] = "<3", [0x1F497] = "<3", [0x1F498] = "<3", [0x1F49C] = "<3", [0x1F60D] = "<3", [0x1F970] = "<3", [0x1F494] = "</3",
	[0x1F600] = ":)", [0x1F601] = ":)", [0x1F603] = ":)", [0x1F604] = ":)", [0x1F60A] = ":)", [0x263A] = ":)", [0x1F642] = ":)", [0x1F607] = "O:)",
	[0x1F602] = "XD", [0x1F606] = "XD", [0x1F923] = "XD", [0x1F605] = "^^'", [0x1F609] = ";)", [0x1F60B] = ":P", [0x1F61B] = ":P", [0x1F61C] = ";P",
	[0x1F60E] = "B)", [0x1F618] = ":*", [0x1F617] = ":*", [0x1F610] = ":|", [0x1F611] = "-_-", [0x1F612] = "-_-", [0x1F614] = ":(", [0x1F61E] = ":(",
	[0x1F641] = ":(", [0x2639] = ":(", [0x1F622] = ":'(", [0x1F62D] = "T_T", [0x1F620] = ">:(", [0x1F621] = ">:(", [0x1F62E] = ":O", [0x1F632] = ":O",
	[0x1F631] = ":O", [0x1F914] = ":?", [0x1F44D] = "(y)", [0x1F44E] = "(n)", [0x1F44B] = "o/", [0x1F525] = "(fire)", [0x2B50] = "*", [0x1F31F] = "*",
	[0x2705] = "[x]", [0x274C] = "[x]", [0x2714] = "[v]", [0x1F389] = "\\o/", [0x1F64F] = "_/\\_",
}
local latin = {} -- Latin-1: é -> e, ü -> u, ß -> ss ...
do
	local up = { "A", "A", "A", "A", "A", "A", "AE", "C", "E", "E", "E", "E", "I", "I", "I", "I", "D", "N", "O", "O", "O", "O", "O", "x", "O", "U", "U", "U", "U", "Y", "Th", "ss" }
	local lo = { "a", "a", "a", "a", "a", "a", "ae", "c", "e", "e", "e", "e", "i", "i", "i", "i", "d", "n", "o", "o", "o", "o", "o", "/", "o", "u", "u", "u", "u", "y", "th", "y" }
	for i = 1, 32 do latin[0xBF + i] = up[i]; latin[0xDF + i] = lo[i] end
end

local function convertSeq(seq, uni) -- один символ UTF-8 -> строка для экрана
	local b1, b2, b3, b4 = seq:byte(1, 4)
	local need = charLen(b1)
	if need == 1 or blen(seq) ~= need then return latin[b1] or "?" end -- одиночный байт: символ Latin-1 в кодировке CC (или оборванная последовательность)
	local cp
	if need == 2 then cp = (b1 - 192) * 64 + (b2 - 128)
	elseif need == 3 then cp = (b1 - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128)
	else cp = (b1 - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128) end
	if punct[cp] then return punct[cp] end
	if emoji[cp] then return emoji[cp] end
	if cp >= 0x1F000 or (cp >= 0x2600 and cp <= 0x27BF) then return "" end -- остальные эмодзи и значки убираем
	if uni and cp < 0x2000 then return seq end -- режим Unicode: русские и прочие буквы остаются как есть
	if cp == 0x401 then return "Yo" elseif cp == 0x451 then return "yo" end
	if cp >= 0x410 and cp <= 0x42F then local t = translit[cp - 0x410 + 1]; return t:sub(1, 1):upper() .. t:sub(2) end
	if cp >= 0x430 and cp <= 0x44F then return translit[cp - 0x430 + 1] end
	if latin[cp] then return latin[cp] end
	return "?"
end

local function asciiClean(s)
	s = tostring(s or "")
	if s:find("[\r\t]") then s = s:gsub("\r", ""):gsub("\t", "  ") end
	if not hasHigh(s) then return s end
	if s:find("\194\160", 1, true) then -- неразрывный пробел U+00A0 -> обычный (иначе слова не переносятся и строка уезжает за край экрана)
		local parts, pos = {}, 1
		while true do
			local a = s:find("\194\160", pos, true)
			if not a then parts[#parts + 1] = s:sub(pos); break end
			parts[#parts + 1] = s:sub(pos, a - 1) .. " "
			pos = a + 2
		end
		s = table.concat(parts)
	end
	local uni, out, i, n = uni_on(), {}, 1, blen(s)
	if uni then -- режим Unicode: если нет эмодзи и редких знаков (первый байт 0xE0+), русский текст не трогаем
		local rare = false
		for k = 1, n do if s:byte(k) >= 224 then rare = true; break end end
		if not rare then return s end
	end
	while i <= n do
		local b = s:byte(i)
		if b < 128 then
			local j = i
			while j < n and s:byte(j + 1) < 128 do j = j + 1 end
			out[#out + 1] = s:sub(i, j)
			i = j + 1
		else
			local l = charLen(b)
			out[#out + 1] = convertSeq(s:sub(i, i + l - 1), uni)
			i = i + l
		end
	end
	return table.concat(out)
end

-- === Свой JSON: полный контроль над байтами (встроенный разбор CC портит русские буквы) ===
local J = {} -- JSON и исправление текста

-- === Режим Driver: русские буквы через драйвер cyrillic.lua и ресурспак "CC-Tweaked Russian language (fixed)" ===
-- Внутри ОС весь текст остаётся в UTF-8 (как с модом Unicode Support), а перекодировка идёт только на границах:
--   на экран (put / поле ввода): русская буква -> один байт, код символа в шрифте пака;
--   с клавиатуры: драйвер присылает байт, мы превращаем его обратно в UTF-8 (так текст верно уходит ИИ и в поиск).
-- Коды шрифта пака: А=0xBF .. Я=0xDF (Ё=0xC5), а=0xE0 .. ю=0xFF (ё=0xE6). Строчной "я" в оригинальном паке нет:
-- в пропатченном она лежит в 0xA0 (в оригинальном пишем заглавную: поставь ui.DRV_YA = 0xDF).
-- Всё лежит в таблице ui: в этой функции почти исчерпан лимит в 200 локальных переменных.
ui.DRV_YA = 0xA0

function ui.drvByte(cp) -- код Unicode русской буквы -> код в шрифте пака (или nil)
	if cp == 0x401 then return 0xC5 elseif cp == 0x451 then return 0xE6 end
	if cp >= 0x410 and cp <= 0x415 then return 0xBF + cp - 0x410 end -- А-Е
	if cp >= 0x416 and cp <= 0x42F then return 0xC6 + cp - 0x416 end -- Ж-Я (Ё стоит между Е и Ж)
	if cp >= 0x430 and cp <= 0x435 then return 0xE0 + cp - 0x430 end -- а-е
	if cp >= 0x436 and cp <= 0x44E then return 0xE7 + cp - 0x436 end -- ж-ю (ё стоит между е и ж)
	if cp == 0x44F then return ui.DRV_YA end -- я
end

function ui.drvCp(b) -- код шрифта пака -> код Unicode (или nil): обратное к drvByte
	if b == ui.DRV_YA and b ~= 0xDF then return 0x44F end
	if b >= 0xBF and b <= 0xC4 then return 0x410 + b - 0xBF
	elseif b == 0xC5 then return 0x401
	elseif b >= 0xC6 and b <= 0xDF then return 0x416 + b - 0xC6
	elseif b >= 0xE0 and b <= 0xE5 then return 0x430 + b - 0xE0
	elseif b == 0xE6 then return 0x451
	elseif b >= 0xE7 and b <= 0xFF then return 0x436 + b - 0xE7 end
end

ui.drvOther = { [0x456] = "i", [0x406] = "I", [0x457] = "i", [0x407] = "I", [0x454] = "e", [0x404] = "E", [0x491] = "g", [0x490] = "G", [0x45E] = "u", [0x40E] = "U" } -- украинские и белорусские буквы: в шрифте пака их нет

function ui.toScreen(s) -- строка UTF-8 -> строка для экрана в режиме Driver
	if not hasHigh(s) then return s end
	local out, i, n = {}, 1, blen(s)
	while i <= n do
		local b = s:byte(i)
		if b < 128 then
			local j = i
			while j < n and s:byte(j + 1) < 128 do j = j + 1 end
			out[#out + 1] = s:sub(i, j)
			i = j + 1
		else
			local l = charLen(b)
			local seq = s:sub(i, i + l - 1)
			local piece
			if l == 2 and blen(seq) == 2 then
				local cp = (b - 192) * 64 + (seq:byte(2) - 128)
				local code = ui.drvByte(cp)
				piece = code and string.char(code) or ui.drvOther[cp]
			end
			out[#out + 1] = piece or convertSeq(seq, false) -- остальное: кавычки, тире, латиница с чёрточками -> простые знаки
			i = i + l
		end
	end
	return table.concat(out)
end

-- Клавиатура: раскладка ЙЦУКЕН по физическим клавишам (те же клавиши, что в cyrillic.lua, но теперь она встроена в ОС).
-- Работает при русской раскладке в самой системе: тогда CC присылает нажатие клавиши (key), но не символ (char).
ui.drvLayout = {
	q = { "й", "Й" }, w = { "ц", "Ц" }, e = { "у", "У" }, r = { "к", "К" }, t = { "е", "Е" }, y = { "н", "Н" }, u = { "г", "Г" },
	i = { "ш", "Ш" }, o = { "щ", "Щ" }, p = { "з", "З" }, leftBracket = { "х", "Х" }, rightBracket = { "ъ", "Ъ" },
	a = { "ф", "Ф" }, s = { "ы", "Ы" }, d = { "в", "В" }, f = { "а", "А" }, g = { "п", "П" }, h = { "р", "Р" }, j = { "о", "О" },
	k = { "л", "Л" }, l = { "д", "Д" }, semicolon = { "ж", "Ж" }, apostrophe = { "э", "Э" },
	z = { "я", "Я" }, x = { "ч", "Ч" }, c = { "с", "С" }, v = { "м", "М" }, b = { "и", "И" }, n = { "т", "Т" }, m = { "ь", "Ь" },
	comma = { "б", "Б" }, period = { "ю", "Ю" }, grave = { "ё", "Ё" },
}
ui.drvKey = {} -- код клавиши -> { строчная, заглавная }
for name, pair in pairs(ui.drvLayout) do
	local code = keys[name] or (name == "semicolon" and keys.semiColon) or nil
	if code then ui.drvKey[code] = pair end
end

function ui.drvIn(s) -- символ с клавиатуры -> UTF-8 (в режиме Driver русская буква приходит одним байтом)
	if config.unicode == "driver" and type(s) == "string" and #s == 1 then
		local cp = ui.drvCp(s:byte(1))
		if cp then return J.utf8char(cp) end
	end
	return s
end

function J.utf8char(cp)
	if cp < 0x80 then return string.char(cp)
	elseif cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
	elseif cp < 0x10000 then return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
	end
	return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64, 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

function J.decode(src)
	local pos = 1
	local value
	local function skip() pos = src:find("[^ \t\r\n]", pos) or blen(src) + 1 end
	local function str()
		pos = pos + 1
		local out = {}
		while true do
			local a = src:find('["\\]', pos)
			if not a then error("json: unterminated string") end
			out[#out + 1] = src:sub(pos, a - 1)
			if src:sub(a, a) == '"' then pos = a + 1; break end
			local esc = src:sub(a + 1, a + 1)
			if esc == "u" then
				local cp = tonumber(src:sub(a + 2, a + 5), 16) or 63
				pos = a + 6
				if cp >= 0xD800 and cp <= 0xDBFF and src:sub(pos, pos + 1) == "\\u" then -- пара суррогатов (эмодзи)
					local lo = tonumber(src:sub(pos + 2, pos + 5), 16)
					if lo and lo >= 0xDC00 and lo <= 0xDFFF then cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00); pos = pos + 6 end
				end
				out[#out + 1] = J.utf8char(cp)
			else
				out[#out + 1] = ({ n = "\n", t = "\t", r = "\r", b = "\b", f = "\f" })[esc] or esc
				pos = a + 2
			end
		end
		return table.concat(out)
	end
	function value()
		skip()
		local c = src:sub(pos, pos)
		if c == "{" then
			local obj = {}
			pos = pos + 1; skip()
			if src:sub(pos, pos) == "}" then pos = pos + 1; return obj end
			while true do
				skip()
				local k = str()
				skip(); pos = pos + 1 -- ":"
				obj[k] = value()
				skip()
				local d = src:sub(pos, pos); pos = pos + 1
				if d == "}" then return obj elseif d ~= "," then error("json: bad object") end
			end
		elseif c == "[" then
			local arr = {}
			pos = pos + 1; skip()
			if src:sub(pos, pos) == "]" then pos = pos + 1; return arr end
			while true do
				arr[#arr + 1] = value()
				skip()
				local d = src:sub(pos, pos); pos = pos + 1
				if d == "]" then return arr elseif d ~= "," then error("json: bad array") end
			end
		elseif c == '"' then return str()
		elseif src:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
		elseif src:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
		elseif src:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
		end
		local num = src:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
		if not num or num == "" then error("json: bad value at " .. pos) end
		pos = pos + #num
		return tonumber(num)
	end
	return value()
end

function J.encode(v)
	local t = type(v)
	if t == "string" then
		local esc = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
		-- байты 128+ (UTF-8) остаются как есть; экранируем только управляющие символы
		return '"' .. v:gsub('[\1-\31"\\]', function(c) return esc[c] or string.format("\\u%04x", c:byte()) end) .. '"'
	elseif t == "number" or t == "boolean" then return tostring(v)
	elseif t == "table" then
		local parts = {}
		if #v > 0 or next(v) == nil then
			for i = 1, #v do parts[i] = J.encode(v[i]) end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		for k, x in pairs(v) do parts[#parts + 1] = J.encode(tostring(k)) .. ":" .. J.encode(x) end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return "null"
end

function J.trim(s) -- убрать пробелы и переводы строк в конце (без шаблонов)
	local e = blen(s)
	while e > 0 do
		local b = s:byte(e)
		if b == 32 or b == 10 or b == 13 or b == 9 then e = e - 1 else break end
	end
	return s:sub(1, e)
end

-- Убирает битые и оборванные байты UTF-8: если ответ обрезало посреди русской буквы, от неё остаётся один байт,
-- и экран рисует на его месте мусорный символ
function J.clean(s)
	if not hasHigh(s) then return s end
	local out, i, n = {}, 1, blen(s)
	while i <= n do
		local b = s:byte(i)
		if b < 128 then
			local j = i
			while j < n and s:byte(j + 1) < 128 do j = j + 1 end
			out[#out + 1] = s:sub(i, j)
			i = j + 1
		else
			local l = (b >= 240 and b < 248 and 4) or (b >= 224 and b < 240 and 3) or (b >= 194 and b < 224 and 2) or 0
			local ok = l > 0 and i + l - 1 <= n
			if ok then
				for k = i + 1, i + l - 1 do
					local c = s:byte(k)
					if c < 128 or c > 191 then ok = false; break end
				end
			end
			if ok then out[#out + 1] = s:sub(i, i + l - 1); i = i + l else i = i + 1 end
		end
	end
	return table.concat(out)
end

J.lower = net.lower -- нижний регистр с русскими буквами

-- ИИ иногда отвечает "сейчас достану...", но команды [[...]] не пишет, и диалог на этом заканчивается.
-- Короткий ответ с обещанием действия и без команды ловим по корням слов.
J.stems = { "достаю", "достану", "достанем", "выдаю", "выдам", "кладу", "положу", "верну", "возвращаю", "ищу", "найду", "поищу",
	"проверю", "проверяю", "сделаю", "делаю", "включаю", "включу", "запускаю", "запущу", "ставлю", "поставлю", "скину",
	"скидываю", "сброшу", "отправляю", "покажу", "показываю", "переключаю", "поменяю", "меняю", "принесу", "секунду", "минутку",
	"i'll", "let me", "one moment", "on it", "getting", "fetching", "doing it" }
function J.promise(text)
	if blen(text) > 260 then return false end
	local t = J.lower(text)
	for _, st in ipairs(J.stems) do if t:find(st, 1, true) then return true end end
	return false
end

-- === Конфиг ===
-- Настройки из файла или с другого устройства: берутся только правильные значения
function ui.apply(d)
	local allowed = { storage = { rs = 1, ae2 = 1 }, clock_mode = { clock = 1, timer = 1 }, unicode = { auto = 1, on = 1, off = 1, driver = 1 } }
	for k, v in pairs(d) do
		if k == "bg" or k == "tile" then
			if type(v) == "table" then
				for app, c in pairs(v) do if config[k][app] ~= nil and type(c) == "number" then config[k][app] = c end end
			end
		elseif k == "nick" then
			if type(v) == "string" and (v == "" or v:match("^[%w_]+$")) then config.nick = v end
		elseif k == "avatar" then
			if type(v) == "string" then config.avatar = (#v == 81 and not v:find("%X")) and v:lower() or nil end
		elseif allowed[k] then
			if allowed[k][v] then config[k] = v end
		elseif config[k] ~= nil and type(config[k]) == type(v) then
			config[k] = v
		end
	end
end
do
	local saved = loadData("burgeroc_config.dat")
	if type(saved) == "table" then
		if saved.ai_apps == nil then saved.ai_apps = saved.ai_alot end -- старые названия настроек
		if saved.bg_color then config.bg.desktop = saved.bg_color end
		ui.apply(saved)
	end
end
local function saveConfig()
	if ui.profileTouch then ui.profileTouch() end -- профиль изменился: отметить время и разослать на остальные устройства игрока
	saveData("burgeroc_config.dat", config)
end
uni_detected = detectUnicode()

-- === Burgerfy: состояние ===
local tab = 1
local scrolls = { [3] = 0, [4] = 0 }
local scroll_offset, playlist_scroll_offset, tick_counter = 0, 0, 0
local visible_slots = math.floor((height - 7) / 2)

local current_state = {
	playing = false, now_playing = nil, queue = {}, looping = 0,
	volume = 1.5, sleeping = false, default_playlist = {}
}

local cache_playlist = opts.cache_playlist ~= false
local function saveLocalPlaylist() if cache_playlist then saveData("phone_playlist.dat", current_state.default_playlist) end end

local t = cache_playlist and loadData("phone_playlist.dat")
if type(t) == "table" and #t > 0 then current_state.default_playlist = t end

local history = {}
local function saveHistory()
	while #history > 20 do table.remove(history) end
	saveData("phone_history.dat", history)
end

t = loadData("phone_history.dat")
if type(t) == "table" then
	for _, v in ipairs(t) do
		if type(v) == "string" then table.insert(history, { query = v, name = v })
		elseif type(v) == "table" and v.query then
			table.insert(history, { query = tostring(v.query), name = tostring(v.name or v.query) })
		end
	end
end
saveHistory()

local function addQueryToHistory(query, displayName)
	if not query or query == "" then return end
	query = tostring(query)
	for i, q in ipairs(history) do
		if q.query == query then table.remove(history, i); break end
	end
	table.insert(history, 1, { query = query, name = tostring(displayName or query) })
	saveHistory()
end

local last_search, search_results = nil, nil
local search_error, is_searching = false, false
local in_search_result, clicked_result = false, nil
local selected = nil -- { i = номер, it = трек }: открыт диалог в списке Playlist / Queue

-- === MeatShow: состояние (приходит с receiver'а) ===
local show_mode, meat_image, meat_count, meat_scale = 1, nil, 0, nil
local meat_tab, meat_screens, meat_sel, meat_pick, meat_scroll, meat_note = 1, {}, nil, false, 0, nil -- вкладка Single: экраны по номерам

-- === Config: состояние ===
local X = {}            -- служебные функции (ввод текста, список настроек Config -> System)
X.scroll = 0            -- на сколько пунктов прокручена вкладка System
local config_tab, config_app = 1, 1
local shutdown_armed = 0 -- до какого os.clock() кнопка Shutdown ждёт подтверждения
local palette = {
	colors.black, colors.blue, colors.green, colors.cyan,
	colors.red, colors.purple, colors.orange, colors.lightGray,
	colors.gray, colors.lightBlue, colors.lime, colors.pink, colors.yellow, colors.white
}

-- === Громкость: состояние ввода ===
local hold, hold_timer, dragging_vol = nil, nil, false
local VOL_BAR = { x1 = L + 6, x2 = R - 6 } -- ползунок между кнопками "-" и "+"
-- Вкладка Play: строки (одинаково для телефона и компьютера, снизу остаётся пустая строка перед Home)
local RR = { box1 = 3, box2 = 5, prog = 6, seek = 7, play1 = 9, play2 = 11, pair1 = 13, pair2 = 15, vol = 17 }

local function pctNow() return math.floor(100 * (current_state.volume / 3) + 0.5) end

-- === Раскладка (всё считается от размера экрана, чтобы было симметрично) ===
-- Две одинаковые кнопки зеркально от центра. odd=true — нечётная ширина (для подписей нечётной длины)
local function pairBoxes(y1, y2, odd)
	local n = R - L + 1
	local w = math.floor((n - (odd and 2 or 4)) / 2)
	if (w % 2 == 1) ~= (odd == true) then w = w - 1 end
	return { L, y1, L + w - 1, y2 }, { R - w + 1, y1, R, y2 }
end

local function pairSide(x, y, y1, y2, odd) -- 1 = левая кнопка пары, 2 = правая, nil = мимо
	if y < y1 or y > y2 then return nil end
	local a, b = pairBoxes(y1, y2, odd)
	if x >= a[1] and x <= a[3] then return 1 elseif x >= b[1] and x <= b[3] then return 2 end
end

-- === Внешние приложения: файл app_*.lua рядом с ОС добавляет плитку (без файла ничего не меняется) ===
;(function()
	ui.ext = {}
	for _, f in ipairs(fs.list("")) do
		if f:match("^app_.+%.lua$") then
			local ok, app = pcall(function() return dofile(f)() end)
			if ok and type(app) == "table" and app.state then ui.ext[app.state] = app; config.tile[app.state] = app.color end
		end
	end
end)()

local home_items = (function() -- плитки рабочего стола; последний неполный ряд по центру
	local list = { { "burgerfy", "Burgerfy" }, { "meatshow", "MeatShow" }, { "bai", "B.AI" }, { "alot", "Alot" }, { "bettertab", "Better Tab" }, { "config", "Config" } }
	for state, app in pairs(ui.ext) do list[#list + 1] = { state, app.name } end
	local cols = wide and 3 or 2
	local rows = math.ceil(#list / cols)
	local avail = width - 4
	local bw = math.floor((avail - (cols - 1) * 2) / cols)
	if bw % 2 == 1 then bw = bw - 1 end
	local gap = math.floor((avail - cols * bw) / (cols - 1))
	local H = height - 1 -- строки 2..height
	local bh, gapY = 5, 1
	if not wide and rows > 3 then bh = 3 end
	if wide then
		bh = math.floor((H - (rows - 1) - 1) / rows)
		if bh % 2 == 0 then bh = bh - 1 end
		gapY = ((H - rows * bh - (rows - 1)) % 2 == 0) and 1 or 2
	end
	local y0 = 2 + math.floor((H - rows * bh - (rows - 1) * gapY) / 2)
	local out = {}
	for i, a in ipairs(list) do
		local row, col = math.floor((i - 1) / cols), (i - 1) % cols
		local in_row = math.min(cols, #list - row * cols)
		local total = in_row * bw + (in_row - 1) * gap
		local x1 = math.floor((width - total) / 2) + 1 + col * (bw + gap)
		local y1 = y0 + row * (bh + gapY)
		out[#out + 1] = { state = a[1], label = a[2], x1 = x1, y1 = y1, x2 = x1 + bw - 1, y2 = y1 + bh - 1 }
	end
	return out
end)()

-- === Часы и таймер ===
local clock = { running = false, left = nil, endAt = 0, done = false }
local logs = { entries = {}, unread = 0, devs = {}, scroll = 0, lost = false, checked = 0 } -- журнал аварий (Config -> Logs)

local function fmtMS(s)
	s = math.max(0, math.ceil(s))
	return string.format("%02d:%02d", math.floor(s / 60), s % 60)
end

local function timerLeft()
	if clock.running then return math.max(0, (clock.endAt - os.epoch("utc")) / 1000) end
	return clock.left or config.timer_secs
end

local function beep(local_only) -- сигнал: свои колонки, а если их нет (телефон) — колонки базы (кроме local_only)
	if peripheral.find("speaker") then net.chime()
	elseif not local_only then pcall(rednet.broadcast, { cmd = "beep" }, "burger_alert") end
end

local function timerToggle()
	if clock.running then
		clock.left = timerLeft(); clock.running = false
	else
		if clock.done then clock.left, clock.done = nil, false end
		clock.endAt = os.epoch("utc") + (clock.left or config.timer_secs) * 1000
		clock.running = true
	end
end

local function timerReset() clock.running, clock.left, clock.done = false, nil, false end

local function timerAdjust(d)
	if clock.running then return end
	if clock.done then clock.left, clock.done = nil, false end
	if clock.left then clock.left = math.max(1, math.min(5999, clock.left + d))
	else config.timer_secs = math.max(10, math.min(5999, config.timer_secs + d)); saveConfig() end
end

local function headerTime() -- текст в левом верхнем углу рабочего стола
	if config.clock_mode == "timer" then
		if clock.done then return "TIME UP!" end
		return (clock.running and "> " or "T ") .. fmtMS(timerLeft())
	end
	return os.date("%H:%M")
end

-- Крупные цифры 3x5 (на компьютере растянуты вдвое по ширине)
local DIGITS = {
	["0"] = { "111", "101", "101", "101", "111" }, ["1"] = { "010", "110", "010", "010", "111" },
	["2"] = { "111", "001", "111", "100", "111" }, ["3"] = { "111", "001", "111", "001", "111" },
	["4"] = { "101", "101", "111", "001", "001" }, ["5"] = { "111", "100", "111", "001", "111" },
	["6"] = { "111", "100", "111", "101", "111" }, ["7"] = { "111", "001", "001", "001", "001" },
	["8"] = { "111", "101", "111", "101", "111" }, ["9"] = { "111", "101", "111", "001", "111" },
}

local function drawBig(str, y, color)
	local sx = wide and 2 or 1
	local total = 0
	for i = 1, #str do total = total + (str:sub(i, i) == ":" and 2 or 3) * sx + (i < #str and sx or 0) end
	local x = math.floor((width - total) / 2) + 1
	for i = 1, #str do
		local ch = str:sub(i, i)
		if ch == ":" then
			paintutils.drawFilledBox(x, y + 1, x + 2 * sx - 1, y + 1, color)
			paintutils.drawFilledBox(x, y + 3, x + 2 * sx - 1, y + 3, color)
			x = x + 2 * sx + sx
		else
			local pat = DIGITS[ch]
			for r = 1, 5 do
				for c = 1, 3 do
					if pat and pat[r]:sub(c, c) == "1" then
						paintutils.drawFilledBox(x + (c - 1) * sx, y + r - 1, x + c * sx - 1, y + r - 1, color)
					end
				end
			end
			x = x + 3 * sx + sx
		end
	end
end

local function drawMeter(x1, x2, y, frac, text, fill) -- полоска с текстом по центру
	local w = x2 - x1 + 1
	local filled = math.floor(w * math.min(1, math.max(0, frac)) + 0.5)
	paintutils.drawFilledBox(x1, y, x2, y, colors.gray)
	if filled > 0 then paintutils.drawFilledBox(x1, y, x1 + filled - 1, y, fill) end
	local chars = uchars(usub(text, 1, w))
	local sx = x1 + math.floor((w - #chars) / 2)
	for i, ch in ipairs(chars) do
		put(sx + i - 1, y, ch, colors.white, (sx + i - 1 - x1) < filled and fill or colors.gray)
	end
end

-- === Отрисовка ===
local function sc(n) return math.floor(n * width / 26 + 0.5) end -- масштаб от ширины телефона

local function barRow(y, halfWidth, color) -- строка бургера, симметрично от центра экрана
	local mid = math.floor(width / 2)
	paintutils.drawFilledBox(mid - halfWidth + 1, y, mid + halfWidth, y, color)
end

local function drawWelcome()
	term.setBackgroundColor(colors.black); term.clear()
	local fx = wide and 3 or 1 -- толщина рамки по бокам (на большом экране шире)
	paintutils.drawFilledBox(2, 2, width - 1, height - 1, colors.orange)
	paintutils.drawFilledBox(2 + fx, 3, width - 1 - fx, height - 2, colors.black)

	local function bs(n) return wide and math.floor(n * 1.35 + 0.5) or n end -- размер бургера
	local g = (height >= 20) and 1 or 0
	local y0 = 3 + math.floor((height - 4 - (13 + g)) / 2)
	local mid = math.floor(width / 2)
	barRow(y0, bs(5), colors.orange); barRow(y0 + 1, bs(7), colors.orange)  -- верхняя булка
	paintutils.drawPixel(mid - bs(2), y0, colors.yellow); paintutils.drawPixel(mid + 1 + bs(2), y0, colors.yellow) -- кунжут
	barRow(y0 + 2, bs(7), colors.lime)                                       -- салат
	barRow(y0 + 3, bs(7), colors.brown)                                      -- котлета
	barRow(y0 + 4, bs(7), colors.orange); barRow(y0 + 5, bs(5), colors.orange) -- нижняя булка

	local title = y0 + 7
	ctext(title, "BurgerOC", colors.orange, colors.black)
	ctext(title + 1 + g, "Welcome, " .. ((config.nick or "") ~= "" and config.nick or username) .. "!", colors.white, colors.black)
	local bwid = sc(16)
	if bwid % 2 == 1 then bwid = bwid + 1 end
	btn(mid - bwid / 2 + 1, title + 3 + g, mid + bwid / 2, title + 5 + g, "TAP TO START", colors.gray)
end

function X.mini() -- показывать ли мини-плеер: есть трек, связь с главным ПК и место под плитками
	local c = current_state
	return c.now_playing ~= nil and not c.sleeping and os.clock() - (c.link_at or -99) <= 20
		and home_items[#home_items].y2 < height
end

local function drawHome()
	term.setBackgroundColor(cur_bg); term.clear()
	local bar = config.btn_color
	if clock.done and math.floor(os.clock() * 2) % 2 == 0 then bar = colors.red end -- таймер сработал: шапка мигает
	local alarm = X.bt.alarm
	if alarm and math.floor(os.clock() * 2) % 2 == 0 then bar = colors.red end
	cur_bar = bar
	term.setCursorPos(1, 1); term.setBackgroundColor(bar); term.clearLine()
	put(L, 1, headerTime(), contrast(bar), bar)
	ctext(1, alarm or "BurgerOC", contrast(bar), bar)
	if logs.unread > 0 then -- есть непрочитанные аварии: нажми, чтобы открыть журнал
		local t = " ! " .. logs.unread .. " "
		put(width - #t, 1, t, colors.white, colors.red)
	end
	for _, it in ipairs(home_items) do btn(it.x1, it.y1, it.x2, it.y2, it.label, config.tile[it.state]) end
	if X.mini() then -- мини-плеер в нижней строке: пауза, название, следующий
		local c = current_state
		btn(L, height, L + 3, height, c.playing and "||" or ">", colors.gray)
		btn(R - 3, height, R, height, ">>", colors.gray)
		put(L + 5, height, marquee(asciiClean(tostring(c.now_playing.name or "")), R - L - 9, scroll_offset), c.playing and colors.lime or colors.lightGray, cur_bg)
	end
end

-- Вкладки: ячейки одинаковой ширины, симметрично; активная подсвечена целиком
local function tabCells(n)
	local cw = math.floor((width - 2) / n)
	return cw, 2 + math.floor(((width - 2) - cw * n) / 2)
end

local function drawTabs(tabs, active, barColor)
	local bar = barColor or colors.gray
	cur_bar = bar
	term.setCursorPos(1, 1); term.setBackgroundColor(bar); term.clearLine()
	local cw, x0 = tabCells(#tabs)
	for i, label in ipairs(tabs) do
		local x, on = x0 + (i - 1) * cw, active == i
		local bg = on and colors.black or bar -- активная вкладка тёмная, текст всегда белый (чёрный на белом плохо читается)
		paintutils.drawFilledBox(x, 1, x + cw - 1, 1, bg)
		drawCenteredText(x, 1, x + cw - 1, 1, label, colors.white, bg)
	end
end

local function tabAt(x, n)
	local cw, x0 = tabCells(n)
	return math.max(1, math.min(n, math.floor((x - x0) / cw) + 1))
end

local burgerfy_tabs = { "Play", "Find", "List", "Next" }
local function drawBurgerfyHeader()
	term.setBackgroundColor(cur_bg); term.clear()
	drawTabs(burgerfy_tabs, tab)
end

local HOME_X1 = math.floor((width - 8) / 2) + 1 -- кнопка Home по центру внизу
local function drawHomeButton() btn(HOME_X1, height, HOME_X1 + 7, height, "Home", colors.gray) end

local function drawVolBar(pct)
	local x1, x2, y = VOL_BAR.x1, VOL_BAR.x2, RR.vol
	local w = x2 - x1 + 1
	local filled = math.floor(w * pct / 100 + 0.5)
	paintutils.drawFilledBox(x1, y, x2, y, colors.gray)
	if filled > 0 then paintutils.drawFilledBox(x1, y, x1 + filled - 1, y, colors.white) end
	local label = string.format("%3d%%", pct)
	local sx = x1 + math.floor((w - #label) / 2)
	for i = 1, #label do
		local on = (sx + i - 1 - x1) < filled
		put(sx + i - 1, y, label:sub(i, i), on and colors.black or colors.white, on and colors.white or colors.gray)
	end
end

local function trackPos() -- позиция трека в секундах (по t0 от main_pc: часы у всех устройств общие)
	local c = current_state
	if c.paused then return c.pause_pos or 0 end
	if c.playing and c.t0 then return math.max(0, (os.epoch("utc") - c.t0) / 1000) end
	return 0
end

local function seekBoxes() -- 4 кнопки перемотки: две слева, две справа (зеркально)
	local sb = wide and 9 or 5
	return {
		{ L, L + sb - 1, "-10", -10 }, { L + sb + 1, L + 2 * sb, "-05", -5 },
		{ R - 2 * sb, R - sb - 1, "+05", 5 }, { R - sb + 1, R, "+10", 10 },
	}
end

local function drawRemote()
	drawBurgerfyHeader(); drawHomeButton()

	if current_state.sleeping then
		ctext(6, "SYSTEM IS IN STANDBY", colors.red, cur_bg)
		btn(L, 9, R, 11, "Wake up", colors.green)
		return
	end

	local c = current_state
	paintutils.drawFilledBox(L, RR.box1, R, RR.box2, colors.lightGray)
	local np, maxLen = c.now_playing, width - 4
	if np then
		drawCenteredText(L, 3, R, 3, marquee(asciiClean(tostring(np.name or "Unknown")), maxLen, scroll_offset), colors.black, colors.lightGray)
		if c.err and c.err_kind == "too_long" then
			drawCenteredText(L, 4, R, 4, usub("Video too long: not supported", 1, maxLen), colors.red, colors.lightGray)
		elseif c.err and c.err_text and c.err_text ~= "" then
			drawCenteredText(L, 4, R, 4, usub(asciiClean(c.err_text), 1, maxLen), colors.red, colors.lightGray)
		else
			drawCenteredText(L, 4, R, 4, usub(asciiClean(tostring(np.artist or "")), 1, maxLen), colors.gray, colors.lightGray)
		end
	else
		drawCenteredText(L, 3, R, 3, "Not playing", colors.gray, colors.lightGray)
	end
	local loop_texts = { "Loop: Off", "Loop: Queue", "Loop: Song", "Loop: List" }
	local state_text = c.err and (c.err_kind == "too_long" and "TOO LONG" or (c.err_kind == "busy" and "BUSY" or "ERROR")) or (c.loading and "LOADING" or (c.paused and "PAUSED" or (c.playing and "PLAYING" or "STOPPED")))
	drawCenteredText(L, 5, R, 5, state_text .. " | " .. loop_texts[(c.looping or 0) + 1], colors.gray, colors.lightGray)

	-- телефон не слышит главный ПК: без этого кнопки молча не работают, поэтому пишем прямо и подсказываем причину
	if not opts.dispatch and os.clock() - (c.link_at or -99) > 15 and os.clock() - (ui.started or 0) > 6 then
		paintutils.drawFilledBox(L, RR.box1, R, RR.box2, colors.lightGray)
		drawCenteredText(L, 3, R, 3, "No link with main PC", colors.red, colors.lightGray)
		drawCenteredText(L, 4, R, 4, net.stats.last and "Other net key heard!" or "Check modem and range", colors.black, colors.lightGray)
		drawCenteredText(L, 5, R, 5, "My key: " .. (net.tag() ~= "" and net.tag() or "none"), colors.gray, colors.lightGray)
	end

	-- время трека: прошло / длина / осталось
	local pos, dur = trackPos(), c.dur
	if dur and pos > dur then pos = dur end
	local txt = fmtMS(pos) .. " / " .. (dur and fmtMS(dur) or "--:--")
	if dur then txt = txt .. "  -" .. fmtMS(math.max(0, dur - pos)) end
	drawMeter(L, R, RR.prog, (dur and dur > 0) and pos / dur or 0, txt, colors.cyan)
	for _, b in ipairs(seekBoxes()) do btn(b[1], RR.seek, b[2], RR.seek, b[3], colors.gray) end

	local a, b = pairBoxes(RR.play1, RR.play2)
	btn(a[1], a[2], a[3], a[4], c.playing and "Stop" or "Play", c.playing and colors.red or colors.blue)
	btn(b[1], b[2], b[3], b[4], c.paused and "> Resume" or "|| Pause", c.paused and colors.lime or (c.playing and colors.yellow or colors.gray))
	a, b = pairBoxes(RR.pair1, RR.pair2)
	btn(a[1], a[2], a[3], a[4], "Skip", colors.orange)
	btn(b[1], b[2], b[3], b[4], "Loop", colors.purple)

	btn(L, RR.vol, L + 4, RR.vol, "-", colors.gray)
	btn(R - 4, RR.vol, R, RR.vol, "+", colors.gray)
	drawVolBar(pctNow())
end

-- Диалог с кнопками: если кнопок много и они не влезают, идут вплотную (шаг 1), иначе через строку
local function dialogStep(n) return (7 + 2 * n > height - 2) and 1 or 2 end

local function drawDialog(title, name, opts_)
	local n, step = #opts_, dialogStep(#opts_)
	paintutils.drawFilledBox(L, 4, R, 8 + n * step, colors.gray)
	put(L + 1, 5, title, colors.white, colors.gray)
	put(L + 1, 6, usub(name, 1, width - 4), colors.yellow)
	for i, o in ipairs(opts_) do btn(L + 1, 7 + i * step, R - 1, 7 + i * step, o[1], o[2], o[3]) end
end

local function dialogIndex(y, n) -- какая кнопка диалога под строкой y
	local step = dialogStep(n)
	if (y - 7) % step ~= 0 then return nil end
	local i = (y - 7) / step
	if i >= 1 and i <= n then return i end
end

local cancel_opt = { "Cancel", colors.lightGray, colors.black }
local max_results = math.floor((height - 10) / 2) -- сколько результатов влезает (по 2 строки, с 9-й)
local hist_rows = height - 11                       -- сколько записей истории влезает (по 1 строке, с 10-й)
local find_scroll = 0                               -- прокрутка списка результатов / истории

local function drawSearch()
	drawBurgerfyHeader(); drawHomeButton()

	paintutils.drawFilledBox(L, 3, R, 5, colors.gray)
	put(L + 1, 4, usub(last_search or "Search...", 1, R - L - 1), last_search and colors.white or colors.lightGray, colors.gray)
	btn(L, 7, R, 7, "Show History", colors.gray)

	term.setBackgroundColor(cur_bg)
	if is_searching then
		ctext(9, "Searching online...", colors.yellow, cur_bg)
	elseif search_results then
		if #search_results == 0 then ctext(9, "No results.", colors.lightGray, cur_bg) end
		find_scroll = math.min(find_scroll, math.max(0, #search_results - max_results))
		for i = 1, math.min(#search_results - find_scroll, max_results) do
			local r = search_results[i + find_scroll]
			put(L, 9 + (i - 1) * 2, usub(tostring(r.name or "Unknown"), 1, R - L + 1), colors.white, cur_bg)
			put(L, 10 + (i - 1) * 2, "Author: " .. usub(tostring(r.artist or "Unknown"), 1, width - 10), colors.lightGray)
		end
		if find_scroll > 0 then put(R, 9, "^", colors.white, cur_bg) end
		if find_scroll + max_results < #search_results then put(R, 8 + 2 * max_results, "v", colors.white, cur_bg) end
	else
		if search_error then ctext(8, "Network error", colors.red, cur_bg) end
		ctext(9, "-- Recent History --", colors.cyan, cur_bg)
		if #history > 0 then
			find_scroll = math.min(find_scroll, math.max(0, #history - hist_rows))
			for i = 1, math.min(#history - find_scroll, hist_rows) do
				local h = history[i + find_scroll]
				put(L, 9 + i, string.format("%2d", i + find_scroll) .. " ", colors.yellow, cur_bg)
				put(L + 3, 9 + i, usub(asciiClean(tostring(h.name or h.query)), 1, width - 5), colors.white)
			end
			if find_scroll > 0 then put(R, 10, "^", colors.white, cur_bg) end
			if find_scroll + hist_rows < #history then put(R, 9 + hist_rows, "v", colors.white, cur_bg) end
		else
			ctext(11, "History is empty.", colors.lightGray, cur_bg)
		end
	end

	if in_search_result and search_results and search_results[clicked_result] then
		drawDialog("Options:", tostring(search_results[clicked_result].name or ""), {
			{ "Play now", colors.blue }, { "Play it next", colors.blue }, { "Add to queue", colors.blue },
			{ "Save to playlist", colors.blue }, cancel_opt })
	end
end

local function getList() return tab == 3 and current_state.default_playlist or current_state.queue end

-- Общий список для вкладок List (3) и Next (4)
local function drawList(title, emptyText)
	local list = getList()
	put(L, 3, title, colors.cyan, cur_bg)
	if #list == 0 then ctext(5, emptyText, colors.lightGray, cur_bg); return end

	local max_scroll = math.max(0, #list - visible_slots)
	local scroll = math.min(scrolls[tab], max_scroll)
	scrolls[tab] = scroll -- список мог укоротиться: нажатия должны считать от того же места, что и рисунок
	for i = 1, visible_slots do
		local idx, it = i + scroll, list[i + scroll]
		if it then
			put(L, 5 + (i - 1) * 2, idx .. ". " .. marquee(tostring(it.name or "Unknown"), width - 6, math.floor(playlist_scroll_offset / 2)), colors.white, cur_bg)
			put(L + 2, 6 + (i - 1) * 2, usub(tostring(it.artist or ""), 1, width - 5), colors.lightGray)
		end
	end
	if max_scroll > 0 then ctext(height - 1, string.format("[%d/%d] Scroll", scroll + 1, max_scroll + 1), colors.lightGray, cur_bg) end
end

local function drawPlaylist()
	drawBurgerfyHeader(); drawHomeButton()
	drawList("Playlist:", "Playlist is empty.")
	if not selected then btn(R - 6, 3, R, 3, "Shuffle", colors.gray) end
	local it = selected and selected.it
	if it then
		drawDialog("Playlist Track:", tostring(it.name or ""), {
			{ "Play now", colors.blue }, { "Play from here", colors.blue },
			{ "Add to queue", colors.blue }, { "Play it next", colors.blue },
			{ "Remove from playlist", colors.red }, cancel_opt })
	end
end

local function drawQueue()
	drawBurgerfyHeader(); drawHomeButton()
	drawList("Up next (" .. #current_state.queue .. "):", "Queue is empty.")
	put(R - 4, 3, "Clear", colors.white, colors.red)
	local it = selected and selected.it
	if it then
		drawDialog("Queue Track:", tostring(it.name or ""), {
			{ "Play now", colors.blue }, { "Remove track", colors.red }, cancel_opt })
	end
end

local mode_names = { "Static (Paused)", "Change every 1 min", "Change every 5 sec" }
-- Строки экрана MeatShow: на низком экране (компьютер) всё чуть выше, чтобы Home не касался кнопки Scale
local MR = (height >= 20) and { mode = 5, image = 6, cyc1 = 8, cyc2 = 10, pair1 = 12, pair2 = 14, sc1 = 16, sc2 = 18 }
	or { mode = 4, image = 5, cyc1 = 7, cyc2 = 9, pair1 = 11, pair2 = 13, sc1 = 15, sc2 = 17 }
local function scaleText()
	if not meat_scale then return "Scale: ?" end
	return "Scale: " .. (meat_scale == math.floor(meat_scale) and string.format("%d", meat_scale) or string.format("%.1f", meat_scale))
end

local MS = { short = { "Static", "1 min", "5 sec" } } -- вспомогательное для вкладки Single

function MS.list() -- экраны (receiver'ы с картинками) по порядку номеров
	local list = {}
	for id, sc in pairs(meat_screens) do list[#list + 1] = { id = id, s = sc } end
	table.sort(list, function(x, y) return x.id < y.id end)
	return list
end

MS.opts = { { "Pick image", colors.blue }, { "Next image", colors.green }, { "Prev image", colors.green }, { "Cycle mode", colors.gray }, cancel_opt }

function MS.draw() -- вкладка Single: у каждого экрана своя картинка
	local sc = meat_sel and meat_screens[meat_sel]
	if meat_pick and sc then
		put(L, 3, usub("Pick a picture: " .. tostring(sc.who), 1, R - L + 1), colors.cyan, cur_bg)
		local imgs = sc.images or {}
		local rows = height - 7
		meat_scroll = math.min(meat_scroll, math.max(0, #imgs - rows))
		for i = 1, math.min(rows, #imgs - meat_scroll) do
			local nm = imgs[i + meat_scroll]
			put(L, 4 + i, usub(nm, 1, R - L + 1), nm == sc.image and colors.lime or colors.white, cur_bg)
		end
		if #imgs == 0 then ctext(6, "No pictures on this screen", colors.lightGray, cur_bg) end
		btn(HOME_X1, height - 2, HOME_X1 + 7, height - 2, "Back", colors.gray)
		return
	end
	local list = MS.list()
	if #list == 0 then
		ctext(5, "No screens found yet.", colors.lightGray, cur_bg)
		ctext(6, "Tap Single again soon.", colors.lightGray, cur_bg)
		return
	end
	for i, e in ipairs(list) do
		local y = 3 + (i - 1) * 3
		if y + 1 > height - 4 then break end
		put(L, y, usub(tostring(e.s.who) .. " [" .. e.id .. "]" .. (e.s.gpu and " GPU" or ""), 1, R - L + 1), colors.white, cur_bg)
		put(L, y + 1, usub((MS.short[e.s.mode] or "?") .. " | " .. tostring(e.s.image or "-"), 1, R - L + 1), colors.lightGray, cur_bg)
	end
	if sc then drawDialog("Screen:", tostring(sc.who), MS.opts) end
end

local function drawMeatShow()
	term.setBackgroundColor(cur_bg); term.clear()
	drawHomeButton()
	drawTabs({ "Global", "Single" }, meat_tab, colors.blue)
	if meat_note and os.clock() - meat_note.t < 6 then ctext(height - 3, usub(meat_note.text, 1, width - 2), colors.red, cur_bg) end
	if meat_tab == 2 then MS.draw(); return end

	ctext(3, "All Screens:", colors.yellow, cur_bg)
	ctext(MR.mode, "Mode: " .. mode_names[show_mode], colors.white, cur_bg)
	ctext(MR.image, (("Image: " .. (meat_image or "-") .. " (" .. meat_count .. ")")):sub(1, width - 2), colors.lightGray, cur_bg)
	btn(L, MR.cyc1, R, MR.cyc2, "Cycle Mode", colors.gray)
	local a, b = pairBoxes(MR.pair1, MR.pair2)
	btn(a[1], a[2], a[3], a[4], "Prev", colors.green)
	btn(b[1], b[2], b[3], b[4], "Next", colors.green)
	btn(L, MR.sc1, L + 4, MR.sc2, "-", colors.gray)
	btn(R - 4, MR.sc1, R, MR.sc2, "+", colors.gray)
	btn(L + 6, MR.sc1, R - 6, MR.sc2, scaleText(), colors.cyan)
end

-- === B.AI: чат с ИИ ===
local BAI = colors.purple -- фирменный цвет приложения (чтобы не путать с остальными)
local DEFAULT_PROMPT = "You are B.AI, the assistant inside the player's pocket or base computer (CC: Tweaked, BurgerOC) in the Minecraft modpack DeceasedCraft 1.20.1 (Forge): zombie apocalypse survival with the DOOMED medical mod (limbs, bleeding, fractures, infections), Create, Immersive Engineering, CC: Tweaked, Advanced Peripherals. Do not assume mods from other packs exist; if unsure about a recipe, number or id, say so, never invent. STYLE: terse and businesslike, like a colleague on duty. No greetings, no small talk, no jokes unless asked, do not repeat the question, do not announce what you are about to do. Default reply: one short sentence, at most 25 words. Lists and steps only when asked. Use the player's nick only when it helps. When the player asks for an action, do it with a command and then confirm the result in a few words. If a request is unclear, ask ONE short question. The screen is tiny: plain text, no markdown, no emoji. The player's Minecraft nick is in the live device info."

local alot -- таблица приложения Alot (заполняется ниже)
local ai = { tab = 1, msgs = {}, scroll = 0, load_start = 0, cfg = { key = "", model = "", prompt = nil, ctx = 0, kind = "auto", url = "", headers = "", timeout = 0, tokparam = "", preset = "", saved = {} } }

local saved_ai = loadData("bai_config.dat") -- подключение (ключ, URL, модель), промпт и окно контекста хранятся в файле, как плейлист
if type(saved_ai) == "table" then
	local c = ai.cfg
	c.key, c.model, c.prompt = tostring(saved_ai.key or ""), tostring(saved_ai.model or ""), saved_ai.prompt
	c.ctx = tonumber(saved_ai.ctx) or 0
	c.kind, c.url, c.headers = tostring(saved_ai.kind or "auto"), tostring(saved_ai.url or ""), tostring(saved_ai.headers or "")
	c.timeout, c.tokparam, c.preset = tonumber(saved_ai.timeout) or 0, tostring(saved_ai.tokparam or ""), tostring(saved_ai.preset or "")
	if type(saved_ai.saved) == "table" then c.saved = saved_ai.saved end
	-- gemini-2.0-flash отключён Google: сохранённый выбор заменяется моделью по умолчанию
	if c.model == "gemini-2.0-flash" then c.model = "" end
	for _, s in pairs(c.saved) do if s.model == "gemini-2.0-flash" then s.model = "" end end
end
local saved_chat = loadData("bai_chat.dat")
if type(saved_chat) == "table" then
	for _, m in ipairs(saved_chat) do
		if type(m) == "table" and m.text then table.insert(ai.msgs, { role = m.role, text = tostring(m.text), hidden = m.hidden, action = m.action }) end
	end
end

-- Провайдер: по префиксу ключа (kind = "auto") или выбранный вручную (openai / anthropic / gemini); свой URL заменяет адрес по умолчанию
local UA = "Mozilla/5.0 (compatible; BurgerOC; CC-Tweaked)"

local function openaiLike(name, match, url, model, extra)
	return {
		name = name, match = match, model = model, kind = "openai",
		url = function() return url end,
		headers = function(key)
			local h = { ["Content-Type"] = "application/json", ["User-Agent"] = UA }
			if key ~= "" then h.Authorization = "Bearer " .. key end -- локальным серверам (Ollama, Player2) ключ не нужен
			for k, v in pairs(extra or {}) do h[k] = v end
			return h
		end,
		body = function(m, system, hist)
			local msgs = { { role = "system", content = system } }
			for _, x in ipairs(hist) do msgs[#msgs + 1] = { role = x.role, content = x.text } end
			return { model = m, messages = msgs, [ai.cfg.tokparam == "completion" and "max_completion_tokens" or "max_tokens"] = 1200 }
		end,
		parse = function(j)
			local c = j.choices[1]
			local t = c.message and c.message.content
			if type(t) == "table" then -- часть серверов отдаёт список кусков
				local o = {}
				for _, x in ipairs(t) do o[#o + 1] = type(x) == "table" and tostring(x.text or "") or tostring(x) end
				t = table.concat(o)
			end
			if type(t) == "string" then t = t:gsub("<think>.-</think>%s*", "") end -- локальные "думающие" модели
			return t, c.finish_reason
		end,
	}
end

local providers = {
	{
		name = "Anthropic", match = "^sk%-ant%-", model = "claude-haiku-5-5", kind = "anthropic",
		url = function() return "https://api.anthropic.com/v1/messages" end,
		headers = function(key) return { ["x-api-key"] = key, ["anthropic-version"] = "2023-06-01", ["content-type"] = "application/json", ["User-Agent"] = UA } end,
		body = function(m, system, hist)
			local msgs = {}
			for _, x in ipairs(hist) do msgs[#msgs + 1] = { role = x.role, content = x.text } end
			return { model = m, max_tokens = 1200, system = system, messages = msgs }
		end,
		parse = function(j)
			local out = {}
			for _, c in ipairs(j.content) do if c.type == "text" then out[#out + 1] = c.text end end
			return table.concat(out), j.stop_reason
		end,
	},
	openaiLike("OrcaRouter", "^sk%-orca%-", "https://api.orcarouter.ai/v1/chat/completions", "orcarouter/auto"),
	openaiLike("OpenRouter", "^sk%-or%-", "https://openrouter.ai/api/v1/chat/completions", "openai/gpt-4o-mini",
		{ ["HTTP-Referer"] = "https://openrouter.ai/", ["X-Title"] = "B.AI" }),
	{
		name = "Gemini", match = "^AIza", model = "gemini-3.5-flash-lite", kind = "gemini",
		url = function(m, key) return "https://generativelanguage.googleapis.com/v1beta/models/" .. m .. ":generateContent?key=" .. key end,
		headers = function() return { ["Content-Type"] = "application/json", ["User-Agent"] = UA } end,
		body = function(_, system, hist)
			local contents = {}
			for _, x in ipairs(hist) do
				contents[#contents + 1] = { role = x.role == "assistant" and "model" or "user", parts = { { text = x.text } } }
			end
			return { contents = contents, systemInstruction = { parts = { { text = system } } }, generationConfig = { maxOutputTokens = 2048 } } -- у "думающих" моделей рассуждения входят в лимит
		end,
		parse = function(j)
			local out, c = {}, j.candidates[1]
			for _, part in ipairs(c.content.parts) do if type(part.text) == "string" and not part.thought then out[#out + 1] = part.text end end
			return table.concat(out), c.finishReason
		end,
	},
	openaiLike("OpenAI", "^sk%-", "https://api.openai.com/v1/chat/completions", "gpt-4o-mini"), -- запасной вариант и общий "OpenAI-совместимый"
}

function ai.provider()
	local k = ai.cfg.kind
	if k ~= "auto" then -- формат выбран вручную: Anthropic / Gemini как есть, любой другой = OpenAI-совместимый
		for _, p in ipairs(providers) do if p.kind == k and (k ~= "openai" or p.name == "OpenAI") then return p end end
	end
	for _, p in ipairs(providers) do if ai.cfg.key:match(p.match) then return p end end
	return providers[#providers]
end
function ai.model() return ai.cfg.model ~= "" and ai.cfg.model or (ai.cfg.url == "" and ai.provider().model or "") end -- со своим URL модель нужно выбрать самому
function ai.ready() return ai.cfg.key ~= "" or ai.cfg.url ~= "" end -- для локальных серверов ключ не нужен, хватает адреса

-- Адрес запроса. Свой URL можно вписать полностью или только до /v1 (или вообще только хост:порт)
function ai.endpoint(p, m, key)
	local u = ai.cfg.url
	if u == "" then return p.url(m, key) end
	u = u:gsub("%s", "")
	u = u:gsub("/+$", "")
	if not u:match("^https?://") then u = "http://" .. u end
	local bare = u:match("^https?://[^/]+$") ~= nil -- только хост:порт
	if p.kind == "openai" then
		if not u:find("/chat/completions", 1, true) then u = u .. (bare and "/v1" or "") .. "/chat/completions" end
	elseif p.kind == "anthropic" then
		if not u:match("/messages$") then u = u .. (bare and "/v1" or "") .. "/messages" end
	else -- gemini
		if not u:find(":generateContent", 1, true) then u = u .. (bare and "/v1beta" or "") .. "/models/" .. m .. ":generateContent" end
		if key ~= "" and not u:find("key=", 1, true) then u = u .. (u:find("?", 1, true) and "&" or "?") .. "key=" .. key end
	end
	return u
end

-- Заголовки провайдера + свои из настройки "Name: value; Name2: value2"
function ai.headers(p)
	local h = p.headers(ai.cfg.key)
	for part in (ai.cfg.headers .. ";"):gmatch("([^;]*);") do
		local k, v = part:match("^%s*([%w%-_]+)%s*:%s*(.-)%s*$")
		if k and v ~= "" then h[k] = v end
	end
	return h
end

function ai.isLocal() local u = ai.cfg.url; return (u:find("//127.", 1, true) or u:find("//localhost", 1, true) or u:find("//192.168.", 1, true) or u:find("//10.", 1, true)) ~= nil end
function ai.timeout() if ai.cfg.timeout > 0 then return ai.cfg.timeout end return ai.isLocal() and 120 or 45 end -- локальным моделям нужно больше времени

-- Готовые настройки подключения (kind: openai / anthropic / gemini; url "" = адрес по умолчанию; key: нужен ли ключ)
ai.PRESETS = {
	{ name = "Anthropic", kind = "anthropic", key = true },
	{ name = "OpenAI", kind = "openai", url = "https://api.openai.com/v1", model = "gpt-4o-mini", key = true },
	{ name = "OpenRouter", kind = "openai", url = "https://openrouter.ai/api/v1", model = "openai/gpt-4o-mini", key = true, headers = "HTTP-Referer: https://openrouter.ai/; X-Title: B.AI" },
	{ name = "OrcaRouter", kind = "openai", url = "https://api.orcarouter.ai/v1", model = "orcarouter/auto", key = true },
	{ name = "Gemini", kind = "gemini", key = true },
	{ name = "Player2 (app)", kind = "openai", url = "http://127.0.0.1:4315/v1", pickmodel = true, headers = "player2-game-key: BurgerOC" },
	{ name = "Player2 (cloud)", kind = "openai", url = "https://api.player2.game/v1", key = true, pickmodel = true },
	{ name = "Ollama", kind = "openai", url = "http://127.0.0.1:11434/v1", pickmodel = true },
	{ name = "LM Studio", kind = "openai", url = "http://127.0.0.1:1234/v1", pickmodel = true },
	{ name = "Custom URL...", custom = true },
}

-- Старые настройки (только ключ): подставляем имя провайдера, чтобы к нему можно было вернуться из списка
if ai.cfg.preset == "" and ai.cfg.key ~= "" and ai.cfg.kind == "auto" and ai.cfg.url == "" then ai.cfg.preset = ai.provider().name end

local APPS_PROMPT = "COMMANDS: write each on its own line, anywhere in the reply, max 6 per reply. The system runs them and sends results back; then confirm in a few words. Never say an action is done before its result arrives; never promise an action without the command in the same reply. STORAGE: [[ALOT get <item> <count>]] storage to output chest, [[ALOT put <item> <count>]] chest to storage, [[ALOT putall]], [[ALOT chest]] contents of the chest, [[ALOT search <text>]], [[ALOT crafts <text>]], [[ALOT craft <item> <count>]] only if the player says craft or make. <item> is a name (Russian or English) or an id like minecraft:iron_ingot; if the result lists several matches, repeat with the exact id; count defaults to 1, max 256; if a Russian name finds nothing, retry with the English name. MUSIC: [[MUSIC play <song artist>]], [[MUSIC queue <text>]], [[MUSIC pause]], [[MUSIC resume]], [[MUSIC skip]], [[MUSIC stop]], [[MUSIC volume <0-100>]], [[MUSIC playlist]], [[MUSIC status]], [[MUSIC search <text>]] then [[MUSIC play_id <id>]]; if a result looks like an ad search again with more exact words. PICTURES: [[IMAGE <screen id or all> file <name>]] shows a picture already on the screen (names are in the device info), [[IMAGE <screen id or all> web <english search words>]] finds a new one. PLAYERS: [[PLAYERS]] online players with coordinates, dimension, HP; [[HEALTH <nick|me|all>]] DOOMED state (blood, bleeding, vitals, injured limbs). SETTINGS: [[CONFIG list]] or [[CONFIG <key> <value>]]; keys: text (auto|utf8|driver|latin), doomed (on|off), storage (ae2|rs), scroll (on|off), clock (clock|timer), timer (seconds or mm:ss), nick, tile or bg <app> <color>, button <color>. TIMER: [[TIMER start <5:00 or seconds>]], [[TIMER pause]], [[TIMER resume]], [[TIMER stop]], [[TIMER status]]. AVATAR 9x9: [[AVATAR set <81 hex digits, row by row>]], colors 0 white 1 orange 2 magenta 3 lightBlue 4 yellow 5 lime 6 pink 7 gray 8 lightGray 9 cyan a purple b blue c brown d green e red f black; [[AVATAR reset]]. [[INFO]] full device report. Do exactly what was asked, nothing more. If they ask for the ingredients of an item, fetch the ingredients, never craft the item itself. If a command fails, say why in one short sentence and stop."

function ai.langRule()
	if uni_on() then return "Reply in the language the player writes in. Russian is fine: write normal Cyrillic letters, the screen supports Unicode." end
	return "Reply in English; if the player writes Russian, answer in Russian written with Latin letters (transliteration)."
end
function ai.basePrompt() return ai.cfg.prompt or (DEFAULT_PROMPT .. " " .. ai.langRule()) end
function ai.promptNow() -- промпт + (если разрешено) команды приложений + живая информация об устройстве
	local p = ai.basePrompt()
	if config.ai_apps then p = p .. " " .. APPS_PROMPT end
	return p .. "\nLive device info: " .. ai.sysInfo()
end
function ai.saveCfg()
	local c = ai.cfg
	saveData("bai_config.dat", { key = c.key, model = c.model, prompt = c.prompt, ctx = c.ctx, kind = c.kind, url = c.url, headers = c.headers, timeout = c.timeout, tokparam = c.tokparam, preset = c.preset, saved = c.saved })
end

-- Окно контекста: своё значение или оценка по названию модели (это приблизительно)
function ai.window()
	if ai.cfg.ctx and ai.cfg.ctx > 0 then return ai.cfg.ctx end
	local m = ai.model():lower()
	if m:find("gemini", 1, true) then return 1000000 end
	if m:find("claude", 1, true) then return 200000 end
	return 128000
end

function ai.saveChat()
	local out = {}
	for _, m in ipairs(ai.msgs) do if m.role ~= "err" then out[#out + 1] = m end end
	while #out > 30 do table.remove(out, 1) end
	saveData("bai_chat.dat", out)
end

function ai.add(role, text)
	table.insert(ai.msgs, { role = role, text = asciiClean(text) })
	while #ai.msgs > 60 do table.remove(ai.msgs, 1) end
	ai.lines, ai.scroll = nil, 0
end

function ai.history() -- то, что уходит в запрос: последние 20 сообщений (без ошибок), начиная с пользовательского
	local hist = {}
	for _, m in ipairs(ai.msgs) do if m.role ~= "err" and m.role ~= "alot" then hist[#hist + 1] = m end end
	while #hist > 20 do table.remove(hist, 1) end
	while hist[1] and hist[1].role ~= "user" do table.remove(hist, 1) end
	return hist
end

function ai.ctxUsed() -- примерная оценка в токенах (символов / 4); пересчёт не чаще раза в 2 с
	if ai.lines and ai.ctx_of == ai.lines and os.clock() - ai.ctx_at < 2 then return ai.ctx_val end
	local chars = #ai.promptNow()
	for _, m in ipairs(ai.history()) do chars = chars + #m.text + 16 end
	ai.ctx_of, ai.ctx_at, ai.ctx_val = ai.lines, os.clock(), math.ceil(chars / 4)
	return ai.ctx_val
end

function ai.fail(msg) -- ошибка: сообщение пользователя возвращаем в поле ввода, чтобы не печатать заново
	local last = ai.msgs[#ai.msgs]
	if last and last.role == "user" and not last.hidden then ai.last_input = last.text; table.remove(ai.msgs) end
	ai.pending = nil
	ai.add("err", msg)
end

function ai.request() -- отправить текущую историю
	local p, model = ai.provider(), ai.model()
	local url = ai.endpoint(p, model, ai.cfg.key)
	local ok = pcall(http.request, {
		url = url, method = "POST", binary = true, timeout = ai.timeout(),
		body = J.encode(p.body(model, ai.promptNow(), ai.history())), -- свой JSON: русские буквы идут как есть (UTF-8)
		headers = ai.headers(p),
	})
	ai.lines, ai.scroll = nil, 0
	if ok then ai.pending, ai.pending_since, ai.used = url, os.clock(), p
	else ai.fail("Could not send the request") end
end

function ai.decode(body) -- ответ сервера -> таблица (или nil)
	if type(body) ~= "string" then return nil end
	local okj, v = pcall(J.decode, body)
	if okj and type(v) == "table" then return v end
	local v2 = textutils.unserialiseJSON(body)
	return type(v2) == "table" and v2 or nil
end

function ai.errText(j, body, err) -- понятный текст ошибки (с подсказкой, если дело в настройках CC)
	local e = type(j) == "table" and j.error
	local msg = (type(e) == "table" and e.message) or (type(e) == "string" and e)
		or (type(body) == "string" and not j and (body:gsub("%s+", " ")):sub(1, 80)) or err or "empty reply"
	msg = tostring(msg)
	local low = msg:lower()
	if low:find("not permitted", 1, true) or low:find("blocked", 1, true) then
		msg = "Address blocked by CC http rules. Allow it in the server config."
	elseif low:find("could not connect", 1, true) or low:find("refused", 1, true) then
		msg = msg .. ". Is the server running?"
	end
	return msg
end

function ai.send(text)
	ai.depth, ai.nudged = 0, false
	table.insert(ai.msgs, { role = "user", text = text })
	if config.ai_apps then ai.refreshPlayers() end
	ai.request()
end

function ai.regen() -- "Redo": заново ответить на последнее сообщение (или повторить после ошибки)
	if ai.pending or ai.cq then return end
	local last = ai.msgs[#ai.msgs]
	if not last then return end
	if last.role == "err" and ai.last_input then table.remove(ai.msgs); ai.send(ai.last_input); return end
	local idx
	for i = #ai.msgs, 1, -1 do
		local m = ai.msgs[i]
		if m.role == "user" and not m.hidden then idx = i; break end
		if m.role == "alot" and m.action then ai.add("err", "Redo is off: Alot actions already ran"); return end -- чтобы не скрафтить дважды
	end
	if not idx then return end
	for i = #ai.msgs, idx + 1, -1 do table.remove(ai.msgs, i) end
	ai.depth, ai.nudged = 0, false
	ai.request()
end

-- === B.AI + приложения: ИИ управляет складом (Alot), музыкой и картинками MeatShow ===
-- ИИ пишет команды вида [[ALOT craft minecraft:stick 16]], [[MUSIC play queen]], [[IMAGE 12 red panda]];
-- мы выполняем их и возвращаем результат ИИ отдельным (скрытым) сообщением.
ai.APPS = { ALOT = true, MUSIC = true, IMAGE = true, PLAYERS = true, HEALTH = true, CONFIG = true, TIMER = true, AVATAR = true, INFO = true }
local function parseCmds(text) -- команды [[APP глагол аргументы]]: в любом месте ответа, регистр не важен, до 6 штук
	local cmds = {}
	if not text:find("[[", 1, true) then return J.trim(text), cmds end -- команд нет: текст не трогаем
	local clean = text:gsub("%[%[%s*(%a+)%s*(.-)%s*%]%]", function(app, body)
		local A = app:upper()
		if not ai.APPS[A] then return nil end -- не команда: оставляем текст как есть
		local verb, rest = body:match("^(%S+)%s*(.-)%s*$")
		cmds[#cmds + 1] = { app = A, verb = (verb or ""):lower(), rest = rest or "", raw = body }
		return ""
	end)
	clean = clean:gsub("```%w*%s*```", "") -- пустые блоки кода, из которых вынули команды
	return J.trim((clean:gsub("\n\n\n+", "\n\n"))), cmds
end
-- Ответ "Готово"/"Включил" без команды тоже значит, что ничего не сделано: ловим и просим дописать команду (см. onResponse).
for _, st in ipairs({ "готово", "включил", "достал", "выдал", "поставил", "запустил", "положил", "вернул", "сделано", "сделал", "переключил",
	"изменил", "поменял", "done", "got it", "started", "turned", "set to", "playing " }) do J.stems[#J.stems + 1] = st end

local function findInPlaylist(text)
	local t = J.lower(text)
	for _, it in ipairs(current_state.default_playlist) do
		if J.lower(tostring(it.name or "")):find(t, 1, true) or J.lower(tostring(it.artist or "")):find(t, 1, true) then return it end
	end
end

function ai.musicList(query) -- результаты поиска в интернете (до 8 штук, без плейлистов)
	local resp = http.get({ url = net.API .. "&search=" .. textutils.urlEncode(query), binary = true })
	if not resp then return nil, "search failed" end
	local body = resp.readAll(); resp.close()
	local ok, list = pcall(J.decode, body)
	if not ok or type(list) ~= "table" then return nil, "bad search answer" end
	local out = {}
	for _, r in ipairs(list) do
		if r.type ~= "playlist" and r.id then
			r.name, r.artist = asciiClean(r.name), asciiClean(cleanArtist(r.artist))
			out[#out + 1] = r
			if #out >= 8 then break end
		end
	end
	if #out == 0 then return nil, "nothing found" end
	return out
end

function ai.isJunk(r) -- реклама и "поддержи на Patreon"
	local t = J.lower(tostring(r.name) .. " " .. tostring(r.artist or ""))
	for _, w in ipairs({ "patreon", "patron", "donate", "subscribe", "support me", "my channel" }) do
		if t:find(w, 1, true) then return true end
	end
	return false
end

function ai.bestResult(list, query) -- больше всего слов запроса в названии; рекламу пропускаем
	local words = {}
	for w in J.lower(query):gmatch("%S+") do if #w > 2 then words[#words + 1] = w end end
	local best, bs
	for _, r in ipairs(list) do
		if not ai.isJunk(r) then
			local t = J.lower(tostring(r.name) .. " " .. tostring(r.artist or ""))
			local sc = 0
			for _, w in ipairs(words) do if t:find(w, 1, true) then sc = sc + 1 end end
			if not bs or sc > bs then best, bs = r, sc end
		end
	end
	return best or list[1]
end

local function imageSearch(query) -- картинки с Wikimedia Commons (без ключа); берём JPEG-миниатюру
	local url = "https://commons.wikimedia.org/w/api.php?action=query&generator=search&gsrnamespace=6&gsrlimit=15&prop=imageinfo&iiprop=url%7Cmime&iiurlwidth=640&format=json&gsrsearch="
		.. textutils.urlEncode(query .. " filetype:bitmap")
	local resp = http.get({ url = url, binary = true, headers = { ["User-Agent"] = "BurgerOC/1.0 (Minecraft ComputerCraft)" } })
	if not resp then return nil, "picture search failed" end
	local body = resp.readAll(); resp.close()
	local ok, j = pcall(J.decode, body)
	local pages = ok and type(j) == "table" and type(j.query) == "table" and j.query.pages
	if type(pages) ~= "table" then return nil, "no pictures found" end
	local best, bi
	for _, p in pairs(pages) do
		local info = type(p.imageinfo) == "table" and p.imageinfo[1]
		if info and info.mime == "image/jpeg" and info.thumburl and (not bi or (p.index or 99) < bi) then best, bi = info.thumburl, p.index or 99 end
	end
	if not best then return nil, "no JPEG picture found" end
	return best
end

-- === Что ИИ знает об устройстве ===
ai.COLOR_NAMES = { "white", "orange", "magenta", "lightBlue", "yellow", "lime", "pink", "gray", "lightGray", "cyan", "purple", "blue", "brown", "green", "red", "black" }
function ai.colorName(v) for _, n in ipairs(ai.COLOR_NAMES) do if colors[n] == v then return n end end return "?" end
function ai.colorByName(name)
	name = (name or ""):lower():gsub("[_%s%-]", "")
	for _, n in ipairs(ai.COLOR_NAMES) do if n:lower() == name then return colors[n], n end end
end
function ai.linkOk() return os.clock() - (current_state.link_at or -1e9) <= 20 end -- состояние музыки приходит от главного ПК
function ai.linkNote()
	if ai.linkOk() then return "" end
	local at = current_state.link_at
	return " (warning: no update from the base computer for " .. (at and (math.floor(os.clock() - at) .. "s") or "a long time") .. ", the command may not arrive)"
end
function ai.settingsText()
	local tag = X.acc and X.acc.net.tag() or ""
	return table.concat({
		"text=" .. (({ auto = "auto", on = "utf8", driver = "driver", off = "latin" })[config.unicode] or "auto"),
		"doomed=" .. (config.tab_doomed and "on" or "off"), "storage=" .. (config.storage == "rs" and "rs" or "ae2"),
		"scroll=" .. (config.scroll_text and "on" or "off"), "clock=" .. tostring(config.clock_mode or "clock"),
		"timer_preset=" .. fmtMS(config.timer_secs), "nick=" .. ((config.nick or "") ~= "" and config.nick or "?"),
		"avatar=" .. (config.avatar and "custom" or "default"), "button=" .. ai.colorName(config.btn_color),
		"network=" .. (tag ~= "" and ("key " .. tag) or "open") }, ", ")
end
function ai.playersText(full)
	local b = X.bt
	local list = b and b.players
	if not list then return "players: no data (BetterTab server is not answering)" end
	if #list == 0 then return "players online: nobody" end
	local parts = {}
	for i, p in ipairs(list) do
		if i > (full and 20 or 6) then parts[#parts + 1] = "+" .. (#list - i + 1) .. " more"; break end
		parts[#parts + 1] = p.n .. (p.x and string.format(" %d,%d,%d", math.floor(p.x), math.floor(p.y), math.floor(p.z)) or "")
			.. (p.d and (" " .. b.dim(p.d)) or "") .. (p.hp and (" HP " .. b.num(p.hp)) or "")
	end
	return "players online (" .. #list .. ", data " .. math.floor(os.clock() - (b.players_at or os.clock())) .. "s old): " .. table.concat(parts, "; ")
end
function ai.devicesText()
	local up, down = {}, {}
	for who, d in pairs(logs.devs) do
		if d.down or os.clock() - d.seen > 45 then down[#down + 1] = who else up[#up + 1] = who end
	end
	table.sort(up); table.sort(down)
	return "devices up: " .. (#up > 0 and table.concat(up, ", ") or "none heard") .. (#down > 0 and ("; not responding: " .. table.concat(down, ", ")) or "")
end

function ai.sysInfo() -- живая информация об устройстве (идёт в каждый запрос, поэтому коротко)
	local c = current_state
	local parts = { "player nick: " .. ((config.nick or "") ~= "" and config.nick or "unknown"), "time " .. os.date("%H:%M") .. ", date " .. os.date("%d.%m.%Y") }
	parts[#parts + 1] = (pocket and "device: pocket phone " or "device: base computer ") .. width .. "x" .. height
	if clock.done then parts[#parts + 1] = "timer: finished"
	elseif clock.running then parts[#parts + 1] = "timer: running, " .. fmtMS(timerLeft()) .. " left"
	elseif clock.left then parts[#parts + 1] = "timer: paused at " .. fmtMS(clock.left)
	else parts[#parts + 1] = "timer: not running (preset " .. fmtMS(config.timer_secs) .. ")" end
	local np = c.now_playing
	parts[#parts + 1] = "music: " .. (np and ((c.paused and "paused" or (c.playing and "playing" or "stopped")) .. " '" .. tostring(np.name) .. "' by " .. tostring(np.artist or "?")) or "nothing playing")
		.. ", volume " .. pctNow() .. "%, queue " .. #c.queue .. ", playlist " .. #c.default_playlist .. " tracks"
		.. (c.err and (" [PLAYBACK ERROR: " .. (c.err_kind == "too_long" and "the video is too long, the server does not play it" or ("failed to load" .. ((c.err_text or "") ~= "" and (" - " .. c.err_text) or ""))) .. "]") or "")
		.. (ai.linkOk() and "" or " [NO SIGNAL from the base computer: music state may be stale]")
	parts[#parts + 1] = ai.playersText(false)
	parts[#parts + 1] = "settings: " .. ai.settingsText()
	parts[#parts + 1] = ai.devicesText()
	parts[#parts + 1] = "storage system: " .. (config.storage == "rs" and "Refined Storage" or "Applied Energistics 2")
	local scr = {}
	for id, sc in pairs(meat_screens) do
		local imgs = {}
		for i, nm in ipairs(sc.images or {}) do if i <= 8 then imgs[#imgs + 1] = nm end end
		scr[#scr + 1] = tostring(id) .. " (" .. tostring(sc.who) .. (sc.gpu and ", DirectGPU" or ", no DirectGPU") .. ", showing " .. tostring(sc.image or "nothing")
			.. ", pictures: " .. (#imgs > 0 and table.concat(imgs, ", ") or "none") .. ")"
	end
	table.sort(scr)
	parts[#parts + 1] = "MeatShow screens: " .. (#scr > 0 and table.concat(scr, ", ") or "none known")
	return table.concat(parts, "; ")
end

function ai.sysInfoFull() -- по команде [[INFO]]: то же подробнее
	local c = current_state
	local out = { ai.sysInfo() }
	local q = {}
	for i, it in ipairs(c.queue or {}) do if i <= 5 then q[#q + 1] = tostring(it.name) .. " - " .. tostring(it.artist or "") end end
	out[#out + 1] = "music queue: " .. (#q > 0 and table.concat(q, "; ") or "empty") .. "; looping " .. tostring(c.looping or 0)
	out[#out + 1] = ai.playersText(true)
	local tiles = {}
	for _, app in ipairs({ "burgerfy", "meatshow", "bai", "alot", "bettertab", "config" }) do tiles[#tiles + 1] = app .. "=" .. ai.colorName(config.tile[app]) end
	out[#out + 1] = "tile colors: " .. table.concat(tiles, ", ")
	out[#out + 1] = "AI apps enabled: " .. tostring(config.ai_apps) .. "; AI model: " .. tostring(ai.model())
	return table.concat(out, "\n")
end

function ai.craftAllowed() -- крафт только если игрок сам об этом попросил
	for i = #ai.msgs, 1, -1 do
		local m = ai.msgs[i]
		if m.role == "user" and not m.hidden then
			local t = J.lower(m.text)
			for _, w in ipairs({ "craft", "make ", "крафт", "сделай", "создай" }) do
				if t:find(w, 1, true) then return true end
			end
			return false
		end
	end
	return false
end

function ai.runCmds(cmds)
	ai.cq = { list = {}, i = 0, results = {}, shown = {}, acted = false }
	for i = 1, math.min(#cmds, 6) do ai.cq.list[i] = cmds[i] end
	ai.cmdNext()
end

function ai.record(line, short, acted) -- записать результат команды и перейти к следующей
	local q = ai.cq
	q.results[#q.results + 1] = line
	q.shown[#q.shown + 1] = short or line
	if acted then q.acted = true end
	return ai.cmdNext()
end

function ai.doMusic(c)
	local v, rest = c.verb, c.rest
	local queue_mode = (v == "queue" or v == "queue_id")
	local function start(item, src, query)
		if query then addQueryToHistory(query, item.name) end -- запрос сохраняется в историю, чтобы потом добавить трек в плейлист
		send(queue_mode and "add_queue" or "play_now", { item = item })
		local line = (queue_mode and "queued " or "playing ") .. tostring(item.name) .. " - " .. tostring(item.artist or "") .. " (" .. src .. ")" .. ai.linkNote()
		return line, line, true
	end
	if v == "search" then
		if rest == "" then return "music search -> missing text" end
		local list, err = ai.musicList(rest)
		if not list then return "music search " .. rest .. " -> ERROR: " .. err, "search: " .. err end
		ai.last_music, ai.last_query = list, rest
		local parts = {}
		for _, r in ipairs(list) do
			parts[#parts + 1] = string.format("[%s] %s - %s%s", tostring(r.id), tostring(r.name), tostring(r.artist or ""), ai.isJunk(r) and " (looks like an ad)" or "")
		end
		return "music search " .. rest .. " -> " .. table.concat(parts, "; "), "search " .. rest .. ": " .. #list .. " results"
	elseif v == "play_id" or v == "queue_id" then
		for _, r in ipairs(ai.last_music or {}) do
			if tostring(r.id) == rest then return start(r, "from search", ai.last_query) end
		end
		return "music " .. v .. " " .. rest .. " -> id not found, run a search first", v .. ": id not found"
	elseif v == "play" or v == "queue" then
		if rest == "" then return "music " .. v .. " -> missing song name" end
		local item = findInPlaylist(rest)
		if item then return start(item, "playlist") end
		local list, err = ai.musicList(rest)
		if not list then return "music " .. v .. " " .. rest .. " -> ERROR: " .. err, v .. ": " .. err end
		return start(ai.bestResult(list, rest), "internet", rest)
	elseif v == "pause" then
		if ai.linkOk() and current_state.paused then return "music pause -> already paused", "pause: already paused" end
		if ai.linkOk() and not current_state.playing then return "music pause -> nothing is playing", "pause: nothing playing" end
		send("pause")
		local l = "music paused" .. ai.linkNote()
		return l, l, true
	elseif v == "resume" then
		if ai.linkOk() and not current_state.paused then return "music resume -> " .. (current_state.playing and "already playing" or "nothing to resume"), "resume: nothing to do" end
		send("pause") -- кнопка паузы работает и как "продолжить"
		local l = "music resumed" .. ai.linkNote()
		return l, l, true
	elseif v == "skip" then
		if ai.linkOk() and not current_state.playing and not current_state.paused then return "music skip -> nothing is playing", "skip: nothing playing" end
		send("skip")
		local l = "skipped" .. ai.linkNote()
		return l, l, true
	elseif v == "stop" then
		if ai.linkOk() and not current_state.playing and not current_state.paused then return "music stop -> nothing is playing", "stop: nothing playing" end
		if current_state.playing or not ai.linkOk() then send("toggle") end
		local l = "music stopped" .. ai.linkNote()
		return l, l, true
	elseif v == "volume" then
		local n = tonumber(rest)
		if not n then return "music volume -> need a number 0-100" end
		send("vol_set", { pct = math.max(0, math.min(100, math.floor(n))) })
		local l = "volume set to " .. math.floor(math.max(0, math.min(100, n))) .. "%" .. ai.linkNote()
		return l, l, true
	elseif v == "playlist" then
		local names = {}
		for i, it in ipairs(current_state.default_playlist) do
			if i > 15 then break end
			names[#names + 1] = tostring(it.name) .. " - " .. tostring(it.artist or "")
		end
		return "playlist (" .. #current_state.default_playlist .. " tracks): " .. table.concat(names, "; "), "playlist: " .. #current_state.default_playlist .. " tracks"
	elseif v == "status" then
		return ai.sysInfo(), "status"
	end
	return "music " .. v .. " -> unknown command"
end

function ai.doImage(c)
	local id = tonumber(c.verb)
	local scr = id and meat_screens[id]
	if c.verb ~= "all" and not scr then return "image -> unknown screen '" .. c.verb .. "' (use an id from the device info or 'all')", "image: unknown screen" end
	local mode, arg = c.rest:match("^(%a+)%s+(.+)$")
	if mode ~= "file" and mode ~= "web" then mode, arg = "web", c.rest end
	if arg == "" then return "image -> missing name or search words" end

	if mode == "file" then -- картинка, которая уже лежит на экране (список файлов приходит от экрана)
		local want, shown = arg:lower(), {}
		for sid, sc in pairs(meat_screens) do
			if not id or sid == id then
				local found
				for _, nm in ipairs(sc.images or {}) do
					if nm:lower() == want then found = nm; break end
				end
				if not found then
					for _, nm in ipairs(sc.images or {}) do
						if nm:lower():find(want, 1, true) then found = nm; break end
					end
				end
				if found then
					meatSend({ command = "set_mode", mode = 1, target = sid }) -- выбранная картинка показывается статично
					meatSend({ command = "show_image", image = found, target = sid })
					shown[#shown + 1] = "screen " .. sid .. ": " .. found
				end
			end
		end
		if #shown == 0 then return "image file " .. arg .. " -> no such picture on " .. (id and ("screen " .. id) or "any screen"), "image: file not found" end
		local line = "showing " .. table.concat(shown, ", ")
		return line, line, true
	end

	if scr and not scr.gpu then return "image -> screen " .. id .. " has no DirectGPU, new pictures are not supported there", "image: screen has no DirectGPU" end
	local url, err = imageSearch(arg)
	if not url then return "image " .. arg .. " -> ERROR: " .. err, "image: " .. err end
	local name = "ai_" .. ((arg:lower():gsub("[^%w]+", "_")):sub(1, 24)) .. ".jpg" -- новая картинка сохраняется на экране в папку Things
	meatSend({ command = "set_mode", mode = 1, target = id })
	meatSend({ command = "fetch_image", url = url, name = name, show = true, target = id })
	local line = "showing new picture '" .. arg .. "' on " .. (id and ("screen " .. id) or "all screens") .. " (saved as " .. name .. ")"
	return line, line, true
end

-- === Команды ИИ: настройки, таймер, аватар, игроки и здоровье ===
function ai.parseSecs(s) -- "5:00", "300", "5m", "30s", "5m30s", "1h" -> секунды
	s = (s or ""):lower():gsub("%s", "")
	local m, sec = s:match("^(%d+):(%d+)$")
	if m then return tonumber(m) * 60 + tonumber(sec) end
	local h = tonumber(s:match("^(%d+)h$"))
	if h then return h * 3600 end
	local mm, ss = tonumber(s:match("^(%d+)m")), tonumber(s:match("(%d+)s$"))
	if mm or ss then return (mm or 0) * 60 + (ss or 0) end
	return tonumber(s)
end

function ai.bool(v)
	v = (v or ""):lower()
	if v == "on" or v == "yes" or v == "true" or v == "1" or v == "вкл" then return true end
	if v == "off" or v == "no" or v == "false" or v == "0" or v == "выкл" then return false end
end

function ai.doConfig(c) -- [[CONFIG <ключ> <значение>]]: только безопасные настройки (ключи сети, ИИ и отладка недоступны)
	local key, val = c.verb, c.rest
	local function bad(what) local l = "config " .. key .. " -> " .. what; return l, "config " .. key .. ": bad value" end
	local function done(l) saveConfig(); os.queueEvent("redraw_os"); return l, l, true end
	if key == "" or key == "list" then return "settings: " .. ai.settingsText(), "settings" end
	if key == "text" then
		local mode = ({ auto = "auto", utf8 = "on", unicode = "on", on = "on", driver = "driver", latin = "off", off = "off" })[val:lower()]
		if not mode then return bad("use auto, utf8, driver or latin") end
		config.unicode = mode
		return done("text mode = " .. val:lower())
	elseif key == "doomed" then
		local b = ai.bool(val)
		if b == nil then return bad("use on or off") end
		config.tab_doomed = b
		if X.bt then X.bt.detail = nil end
		return done("BetterTab Doomed data = " .. (b and "on" or "off"))
	elseif key == "storage" then
		if val:lower() ~= "ae2" and val:lower() ~= "rs" then return bad("use ae2 or rs") end
		config.storage = val:lower()
		return done("storage system = " .. val:lower())
	elseif key == "scroll" then
		local b = ai.bool(val)
		if b == nil then return bad("use on or off") end
		config.scroll_text = b
		return done("scrolling text = " .. (b and "on" or "off"))
	elseif key == "clock" then
		if val:lower() ~= "clock" and val:lower() ~= "timer" then return bad("use clock or timer") end
		config.clock_mode = val:lower()
		return done("header shows " .. val:lower())
	elseif key == "timer" then
		local s = ai.parseSecs(val)
		if not s or s < 10 or s > 5999 then return bad("need 10-5999 seconds or mm:ss") end
		config.timer_secs = math.floor(s)
		return done("timer preset = " .. fmtMS(config.timer_secs))
	elseif key == "nick" then
		if not X.acc.valid(val) then return bad("nick must be 3-16 letters, digits or _") end
		config.nick = val
		done("nick = " .. val)
		X.bt.pushAvatar()
		return "nick = " .. val, "nick = " .. val, true
	elseif key == "button" then
		local col, nm = ai.colorByName(val)
		if not col then return bad("unknown color") end
		config.btn_color = col
		return done("button color = " .. nm)
	elseif key == "tile" or key == "bg" then
		local app, colname = val:match("^(%S+)%s+(%S+)$")
		local col, nm = ai.colorByName(colname)
		app = app and app:lower()
		if not app or not col or config[key][app] == nil then return bad("use <app> <color>; apps: burgerfy, meatshow, bai, alot, bettertab, config" .. (key == "bg" and ", desktop" or "")) end
		config[key][app] = col
		return done(key .. " color of " .. app .. " = " .. nm)
	end
	return "config " .. key .. " -> unknown key. keys: text, doomed, storage, scroll, clock, timer, nick, button, tile, bg", "config: unknown key"
end

function ai.doTimer(c)
	local v = c.verb
	local function st()
		if clock.done then return "finished" end
		if clock.running then return "running, " .. fmtMS(timerLeft()) .. " left" end
		if clock.left then return "paused at " .. fmtMS(clock.left) end
		return "not running (preset " .. fmtMS(config.timer_secs) .. ")"
	end
	if v == "start" then
		local s = ai.parseSecs(c.rest)
		if not s or s < 1 or s > 5999 then return "timer start -> need 1-5999 seconds or mm:ss", "timer: bad time" end
		s = math.floor(s)
		clock.left, clock.done = nil, false
		clock.endAt, clock.running = os.epoch("utc") + s * 1000, true
		config.clock_mode = "timer"; saveConfig()
		os.queueEvent("redraw_os")
		local l = "timer started: " .. fmtMS(s)
		return l, l, true
	elseif v == "pause" then
		if not clock.running then return "timer pause -> not running (" .. st() .. ")", "timer: not running" end
		timerToggle(); local l = "timer paused at " .. fmtMS(clock.left or 0)
		return l, l, true
	elseif v == "resume" then
		if clock.running then return "timer resume -> already running", "timer: already running" end
		if not clock.left then return "timer resume -> nothing to resume (" .. st() .. ")", "timer: nothing to resume" end
		timerToggle(); local l = "timer resumed, " .. fmtMS(timerLeft()) .. " left"
		return l, l, true
	elseif v == "stop" or v == "reset" then
		timerReset(); return "timer stopped", "timer stopped", true
	elseif v == "status" or v == "" then
		return "timer: " .. st(), "timer: " .. st()
	end
	return "timer " .. v .. " -> unknown command (start, pause, resume, stop, status)", "timer: unknown"
end

function ai.doAvatar(c)
	if c.verb == "reset" then X.bt.setAvatar(nil); return "avatar reset to default", "avatar reset", true end
	if c.verb == "set" then
		local hex = c.rest:gsub("[^%x]", "") -- пробелы и переводы строк между строками рисунка не мешают
		if #hex ~= 81 then return "avatar set -> need exactly 81 hex digits (9 rows of 9), got " .. #hex, "avatar: bad size" end
		X.bt.setAvatar(hex:lower())
		return "avatar updated (every 2x3 block keeps 2 colors)", "avatar updated", true
	end
	return "avatar -> use 'set <81 hex digits>' or 'reset'", "avatar: bad command"
end

-- === Обращения к складу и к серверу BetterTab (ответ приходит позже: ui.alot / ui.tab -> ai.cmdResult) ===
function ai.sendAlot(req)
	alot.rid = alot.rid + 1
	req.rid, req.sys = alot.rid, alot.sys()
	ai.cmd_rid, ai.cmd_at, ai.cmd_what = req.rid, os.clock(), "storage computer"
	pcall(rednet.broadcast, req, "alot_req")
end

function ai.tabAsk(extra)
	ai.tab_n = (ai.tab_n or 0) + 1
	extra.rid = "ai" .. os.getComputerID() .. ":" .. ai.tab_n
	extra.doomed = config.tab_doomed
	ai.cmd_rid, ai.cmd_at, ai.cmd_what = extra.rid, os.clock(), "BetterTab server"
	pcall(rednet.broadcast, extra, "tab_req")
end

function ai.refreshPlayers() -- перед каждым сообщением тихо обновляем список игроков (для живой информации)
	local b = X.bt
	if b and os.clock() - (b.players_at or -99) > 25 then
		ai.tab_n = (ai.tab_n or 0) + 1
		pcall(rednet.broadcast, { cmd = "players", rid = "aiR" .. os.getComputerID() .. ":" .. ai.tab_n, doomed = false }, "tab_req")
	end
end

function ai.startHealth(c)
	if c.nick then return ai.tabAsk({ cmd = "detail", name = c.nick }) end
	local want = J.trim(c.raw or "")
	if want == "" or want:lower() == "me" then want = config.nick or "" end
	if want == "" then return ai.record("health -> whose? give a nick", "health: no nick") end
	if want:lower() == "all" then c.stage = "all"; return ai.tabAsk({ cmd = "players" }) end
	local lw = want:lower()
	for _, p in ipairs((X.bt and X.bt.players) or {}) do
		if p.n:lower() == lw then c.nick = p.n; break end
	end
	if c.nick then return ai.tabAsk({ cmd = "detail", name = c.nick }) end
	c.stage, c.want = "resolve", want -- в кэше такого нет: сначала свежий список игроков
	return ai.tabAsk({ cmd = "players" })
end

function ai.tabResult(c, m)
	local q = ai.cq
	local app = c.app:lower()
	if m.ok == false then
		local e = asciiClean(tostring(m.err or "failed"))
		return ai.record(app .. " -> ERROR: " .. e, app .. ": " .. e)
	end
	if m.cmd == "players" then
		local list = m.players or {}
		if X.bt then X.bt.players, X.bt.players_at = list, os.clock() end
		if c.app == "PLAYERS" then return ai.record(ai.playersText(true), "players: " .. #list) end
		if c.stage == "all" then
			for i = 1, math.min(#list, 4) do table.insert(q.list, q.i + i, { app = "HEALTH", verb = "", rest = "", raw = list[i].n, nick = list[i].n }) end
			return ai.record(ai.playersText(true) .. (#list > 4 and " (details for the first 4 only)" or ""), "health all: " .. #list .. " online")
		end
		local lw, names = c.want:lower(), {}
		for _, p in ipairs(list) do
			names[#names + 1] = p.n
			if p.n:lower() == lw or p.n:lower():sub(1, #lw) == lw then c.nick, c.stage = p.n, nil; return ai.tabAsk({ cmd = "detail", name = p.n }) end
		end
		return ai.record("health " .. c.want .. " -> not online. online: " .. (#names > 0 and table.concat(names, ", ") or "nobody"), "health: not online")
	end
	if m.cmd == "detail" then return ai.record(X.bt.summary(m), "health " .. tostring(m.name or "")) end
	return ai.record(app .. " -> unexpected reply", app .. ": unexpected reply")
end

-- === Склад: названия вместо id ===
function ai.splitItem(rest) -- "iron ingot 64" -> "iron ingot", 64; без числа -> имя, nil
	rest = J.trim(rest or "")
	local name, n = rest:match("^(.-)%s+[xX]?(%d+)$")
	if not name then name = rest end
	return J.trim(name), n and tonumber(n) or nil
end

function ai.itemList(items, maxn)
	local parts = {}
	for i, it in ipairs(items) do
		if i > maxn then break end
		parts[#parts + 1] = string.format("%s [%s] x%s", asciiClean(it.d or "?"), tostring(it.n or "?"), tostring(it.c or 0))
	end
	return table.concat(parts, "; ")
end

function ai.pickItem(list, name) -- точное совпадение имени/id или единственный результат; иначе nil и список кандидатов
	local q = J.lower(name)
	local qid = q:gsub("%s+", "_")
	local exact = {}
	for _, it in ipairs(list) do
		local d, id = J.lower(it.d or ""), J.lower(tostring(it.n or ""))
		local path = id:match(":(.+)$") or id
		if d == q or id == q or path == qid then exact[#exact + 1] = it end
	end
	if #exact == 1 then return exact[1] end
	if #exact == 0 and #list == 1 then return list[1] end
	return nil, (#exact > 1) and exact or list
end

function ai.cmdNext()
	local q = ai.cq
	q.i = q.i + 1
	local c = q.list[q.i]
	if not c then return ai.cmdDone() end
	local A = c.app
	if A == "MUSIC" then return ai.record(ai.doMusic(c)) end
	if A == "IMAGE" then return ai.record(ai.doImage(c)) end
	if A == "CONFIG" then return ai.record(ai.doConfig(c)) end
	if A == "TIMER" then return ai.record(ai.doTimer(c)) end
	if A == "AVATAR" then return ai.record(ai.doAvatar(c)) end
	if A == "INFO" then return ai.record(ai.sysInfoFull(), "info") end
	if A == "PLAYERS" then return ai.tabAsk({ cmd = "players" }) end
	if A == "HEALTH" then return ai.startHealth(c) end
	local req -- ALOT: асинхронно через сервер склада
	if c.verb == "search" or c.verb == "crafts" then
		req = { cmd = c.verb == "search" and "items" or "craftables", q = c.rest, sort = "amount", offset = 0, limit = 8 }
	elseif c.verb == "chest" then
		req = { cmd = "chest" }
	elseif c.verb == "putall" then
		req = { cmd = "putall" }
		q.acted = true
	elseif c.verb == "craft" or c.verb == "get" or c.verb == "put" then
		if c.verb == "craft" and not ai.craftAllowed() then
			return ai.record("alot craft " .. c.rest .. " -> BLOCKED: the player did not ask to craft anything", "craft blocked (not asked)")
		end
		local name, n = ai.splitItem(c.rest)
		if name == "" then return ai.record("alot " .. c.verb .. " -> missing item name", "alot " .. c.verb .. ": missing item") end
		c.item, c.n = name, math.max(1, math.min(n or 1, 256)) -- не больше 256 за команду, без числа - 1
		if name:match("^[%w_%.%-]+:[%w_%.%-/]+$") then -- это id
			req = { cmd = ({ craft = "craft", get = "export", put = "import" })[c.verb], name = name, count = c.n }
			q.acted = true
		else -- название: сначала находим предмет сами (точное совпадение или единственный результат), иначе возвращаем ИИ список
			c.stage = "resolve"
			req = c.verb == "put" and { cmd = "chest" }
				or { cmd = c.verb == "craft" and "craftables" or "items", q = name, sort = "amount", offset = 0, limit = 8 }
		end
	end
	if not req then return ai.record("alot " .. c.verb .. " " .. c.rest .. " -> invalid command", "alot " .. c.verb .. ": invalid") end
	ai.sendAlot(req)
end

function ai.cmdResult(m) -- ответ склада или сервера BetterTab на команду ИИ
	local q = ai.cq
	ai.cmd_rid = nil
	if not q then return end
	local c = q.list[q.i]
	if not c then return end
	if c.app == "PLAYERS" or c.app == "HEALTH" then return ai.tabResult(c, m) end
	local what = "alot " .. c.verb .. " " .. (c.item or c.rest)
	local line, short
	if m.ok == false then
		line = what .. " -> ERROR: " .. asciiClean(m.err or "failed")
		short = "alot " .. c.verb .. ": " .. asciiClean(m.err or "failed")
	elseif c.stage == "resolve" and (m.cmd == "items" or m.cmd == "craftables" or m.cmd == "chest") then
		local list = m.items or {}
		if m.cmd == "chest" then -- put: ищем среди того, что лежит в выходном сундуке
			local ql = J.lower(c.item)
			local qid = ql:gsub("%s+", "_")
			local filtered = {}
			for _, it in ipairs(list) do
				if J.lower(it.d or ""):find(ql, 1, true) or J.lower(tostring(it.n or "")):find(qid, 1, true) then filtered[#filtered + 1] = it end
			end
			list = filtered
		end
		local pick, cands = ai.pickItem(list, c.item)
		if pick then
			c.stage, c.picked = nil, pick
			q.acted = true
			return ai.sendAlot({ cmd = ({ craft = "craft", get = "export", put = "import" })[c.verb], name = pick.n, count = c.n })
		end
		if cands and #cands > 0 then
			line = what .. " -> " .. #cands .. " matches, none exact: " .. ai.itemList(cands, 8) .. ". Repeat the command with the exact id."
			short = what .. ": pick one of " .. #cands
		else
			line = what .. " -> nothing found." .. (hasHigh(c.item) and " Item names may be in English: retry with the English name or the id." or "")
			short = what .. ": nothing found"
		end
	elseif m.cmd == "chest" then
		line = "alot chest -> " .. (m.total or 0) .. " item types in the output chest" .. (m.source == "ledger" and " (approximate, from the log of exported items)" or "")
			.. ((m.items and #m.items > 0) and (": " .. ai.itemList(m.items, 40)) or "")
		short = "alot chest: " .. (m.total or 0) .. " types"
	elseif m.cmd == "items" or m.cmd == "craftables" then
		line = "alot " .. c.verb .. " " .. c.rest .. " -> " .. (m.total or 0) .. " found" .. ((m.items and #m.items > 0) and (": " .. ai.itemList(m.items, 8)) or "")
		short = "alot " .. c.verb .. " " .. c.rest .. ": " .. (m.total or 0) .. " found"
	else
		local label = c.picked and (asciiClean(c.picked.d or "?") .. " [" .. tostring(c.picked.n) .. "]") or tostring(c.item or c.rest)
		local msg = asciiClean(m.msg or "ok")
		line = "alot " .. c.verb .. " " .. label .. (c.n and (" x" .. c.n) or "") .. " -> " .. msg
		short = "alot " .. c.verb .. " " .. label .. ": " .. msg
	end
	return ai.record(line, short)
end

function ai.cmdDone()
	local q = ai.cq
	ai.cq, ai.cmd_rid = nil, nil
	ai.add("alot", table.concat(q.shown, "\n"))
	ai.msgs[#ai.msgs].action = q.acted
	table.insert(ai.msgs, { role = "user", hidden = true, text = "App results:\n" .. table.concat(q.results, "\n") })
	ai.depth = (ai.depth or 0) + 1
	if ai.depth <= 4 then ai.request() else ai.add("err", "Too many app steps in a row") end
	ai.saveChat()
end

function ai.onResponse(ok, err, handle) -- пришёл http_success / http_failure
	local p = ai.used or ai.provider()
	ai.pending = nil
	local body, code
	if handle then
		body = handle.readAll()
		if handle.getResponseCode then code = handle.getResponseCode() end
		handle.close()
	end
	local j
	if body then
		local okj, v = pcall(J.decode, body)
		j = okj and v or textutils.unserialiseJSON(body)
	end
	local text, stop
	if ok and type(j) == "table" then
		local okp, t, why = pcall(p.parse, j)
		if okp then text, stop = t, why end
	end
	if type(text) == "string" and text:match("%S") then
		ai.last_input = nil
		local raw = text
		text = J.clean(text) -- оборванные байты UTF-8 (ответ мог обрезаться посреди буквы) убираем
		local clean, cmds = parseCmds(text)
		ai.add("assistant", clean ~= "" and clean or "(working with the apps...)")
		local shown = ai.msgs[#ai.msgs].text
		ai.saveChat()
		if stop == "length" or stop == "max_tokens" or stop == "MAX_TOKENS" then
			ai.add("err", "Reply cut off by the token limit")
		end
		if config.debug_text then -- отладка: длина в байтах, первые и последние байты на каждой стадии, причина остановки
			local function dbg(str)
				local c, n, a, b = #str, blen(str), {}, {}
				for i = 1, math.min(n, 6) do a[#a + 1] = string.format("%02X", str:byte(i)) end
				for i = math.max(7, n - 5), n do b[#b + 1] = string.format("%02X", str:byte(i)) end
				return c .. "c/" .. n .. "b " .. table.concat(a, " ") .. (#b > 0 and (" .. " .. table.concat(b, " ")) or "")
			end
			local mine = ""
			for _, m in ipairs(ai.history()) do if m.role == "user" and not m.hidden then mine = m.text end end
			ai.add("err", "in " .. dbg(mine) .. " | raw " .. dbg(raw) .. " | clean " .. dbg(text) .. " | kept " .. dbg(shown) .. " | stop " .. tostring(stop))
		end
		if config.ai_apps and #cmds > 0 then ai.runCmds(cmds)
		elseif config.ai_apps and (ai.depth or 0) == 0 and not ai.nudged and J.promise(clean) then
			-- пообещал действие, а команды нет: один раз просим дописать команду (скрытым сообщением)
			ai.nudged = true
			table.insert(ai.msgs, { role = "user", hidden = true, text = "System note: your last reply has no command line, so nothing was done. If an action was requested, reply now with the exact command line(s) only (one per line); otherwise answer in one short sentence why it cannot be done." })
			ai.request()
		end
	else
		local msg = ai.errText(j, body, err)
		if msg:find("max_completion_tokens", 1, true) and ai.cfg.tokparam ~= "completion" then -- новые модели OpenAI: другое имя параметра
			ai.cfg.tokparam = "completion"; ai.saveCfg()
			ai.request()
			return
		end
		ai.fail("Error" .. (code and (" " .. code) or "") .. ": " .. msg)
	end
end

-- Поле ввода в нижней части экрана (строки height-3 .. height-1)
-- Свой ввод строки вместо read(): стандартный read() считает позицию курсора в байтах, а русская буква — это 2 байта,
-- поэтому набранные буквы перемешивались ("Привет" превращалось в "ПÑ"). Здесь строка хранится списком символов.
-- x, y — где начинается поле, w — его ширина в клетках; mask = "*" для ключей
function X.readLine(x, y, w, mask, default, stop) -- nil = ввод отменён (нажали мимо поля или stop() стал true)
	local chars = {}
	for _, ch in ipairs(uchars(tostring(default or ""))) do chars[#chars + 1] = ch end
	local pos, scroll = #chars, 0
	local function insert(str)
		for _, ch in ipairs(uchars((tostring(str):gsub("[\r\n\t]", " ")))) do
			pos = pos + 1
			table.insert(chars, pos, ch)
		end
	end
	local function draw()
		if pos < scroll then scroll = pos end
		if pos - scroll > w - 1 then scroll = pos - w + 1 end
		local vis = {}
		for i = scroll + 1, math.min(#chars, scroll + w) do vis[#vis + 1] = mask and "*" or chars[i] end
		term.setBackgroundColor(colors.black); term.setTextColor(colors.white) -- тёмное поле, белый текст
		local shown = table.concat(vis)
		if config.unicode == "driver" then shown = ui.toScreen(shown) end
		term.setCursorPos(x, y); term.write(shown .. string.rep(" ", w - #vis))
		term.setCursorPos(x + pos - scroll, y)
		term.setCursorBlink(true)
	end
	-- Встроенный русский драйвер (режим Driver). Нажатие клавиши даёт событие key; если система сразу присылает и char
	-- (английская раскладка), это обычная буква и русская не нужна. Если char нет (русская раскладка, CC такие символы
	-- отбрасывает) - после "drv_flush" вставляем русскую букву этой клавиши. Очередь нужна, чтобы быстрые нажатия не терялись.
	local shift, ctrl, pend, last = false, false, {}, nil
	while true do
		draw()
		local ev, p, _, my = pull()
		if (ev == "mouse_click" and math.abs(my - y) > 1) or (stop and stop()) then
			term.setCursorBlink(false)
			return nil
		end
		if ev == "char" or ev == "paste" then
			if last then last.cancel = true; last = nil end -- символ пришёл от системы: русская буква не нужна
			for _, e in ipairs(pend) do -- русские буквы, нажатые раньше этого символа, должны встать раньше него
				if not e.cancel and not e.done then e.done = true; insert(e.s) end
			end
			insert(ui.drvIn(p))
		elseif ev == "drv_flush" then
			local e = table.remove(pend, 1)
			if e and not e.cancel and not e.done then insert(e.s) end
		elseif ev == "key_up" then
			if p == keys.leftShift or p == keys.rightShift then shift = false
			elseif p == keys.leftCtrl or p == keys.rightCtrl then ctrl = false end
		elseif ev == "key" then
			last = nil
			if p == keys.leftShift or p == keys.rightShift then shift = true
			elseif p == keys.leftCtrl or p == keys.rightCtrl then ctrl = true end
			local pair = config.unicode == "driver" and not ctrl and ui.drvKey[p]
			if pair then
				last = { s = pair[shift and 2 or 1] }
				pend[#pend + 1] = last
				os.queueEvent("drv_flush")
			elseif p == keys.enter or p == keys.numPadEnter then break
			elseif p == keys.backspace then if pos > 0 then table.remove(chars, pos); pos = pos - 1 end
			elseif p == keys.delete then if pos < #chars then table.remove(chars, pos + 1) end
			elseif p == keys.left then pos = math.max(0, pos - 1)
			elseif p == keys.right then pos = math.min(#chars, pos + 1)
			elseif p == keys.home then pos = 0
			elseif p == keys["end"] then pos = #chars end
		end
	end
	term.setCursorBlink(false)
	return table.concat(chars)
end

local function askInput(label, mask, default, stop)
	paintutils.drawFilledBox(1, height - 3, width, height - 1, BAI)
	put(2, height - 3, label, colors.white, BAI)
	paintutils.drawFilledBox(2, height - 2, width - 1, height - 2, colors.black)
	return X.readLine(3, height - 2, width - 4, mask, default, stop)
end

function ai.ask()
	if not ai.ready() then ai.tab = 2; return end -- сначала нужно подключение
	local text = askInput("Message:", nil, ai.last_input)
	if text and text:match("%S") then ai.send(text) end
end

local function wrap(text, w) -- перенос строк по пробелам и \n (без шаблонов: тексту с байтами 128+ они вредят)
	local out = {}
	text = J.trim(text)
	local pos, n = 1, blen(text)
	while pos <= n + 1 do
		local nl = text:find("\n", pos, true) or (n + 1)
		local para = text:sub(pos, nl - 1)
		local line, wpos, pn = "", 1, blen(para)
		while wpos <= pn do
			local sp = para:find(" ", wpos, true) or (pn + 1)
			local word = para:sub(wpos, sp - 1)
			wpos = sp + 1
			if word ~= "" then
				while ulen(word) > w do
					if line ~= "" then out[#out + 1] = line; line = "" end
					out[#out + 1] = usub(word, 1, w); word = usub(word, w + 1)
				end
				if line == "" then line = word
				elseif ulen(line) + 1 + ulen(word) <= w then line = line .. " " .. word
				else out[#out + 1] = line; line = word end
			end
		end
		out[#out + 1] = line
		pos = nl + 1
	end
	return out
end

function ai.buildLines()
	ai.lines = {}
	for _, m in ipairs(ai.msgs) do
		if not m.hidden then
			local head, col = "> You", colors.cyan
			if m.role == "assistant" then head, col = "> B.AI", BAI
			elseif m.role == "alot" then head, col = "> Apps", colors.green
			elseif m.role == "err" then head, col = "> Error", colors.red end
			ai.lines[#ai.lines + 1] = { head, col }
			for _, l in ipairs(wrap(m.text, R - L + 1)) do
				ai.lines[#ai.lines + 1] = { l, m.role == "err" and colors.red or (m.role == "alot" and colors.lightGray or colors.white) }
			end
		end
	end
end

local function fmtK(n)
	if n >= 1000000 then return string.format("%.1fM", n / 1000000) end
	if n >= 10000 then return string.format("%dk", math.floor(n / 1000 + 0.5)) end
	if n >= 1000 then return string.format("%.1fk", n / 1000) end
	return tostring(n)
end

-- Раскладка чата снизу вверх: Home, пустая строка, ввод, полоса контекста, пустая строка, сообщения
function ai.drawChat()
	local vp1, vp2 = 3, height - 5
	local rows = vp2 - vp1 + 1
	if not ai.lines then ai.buildLines() end
	local all = ai.lines
	local total = #all + (ai.pending and 1 or 0)
	local max_scroll = math.max(0, total - rows)
	ai.scroll = math.min(ai.scroll, max_scroll)
	local first = total - rows - ai.scroll + 1
	for i = 1, rows do
		local idx = first + i - 1
		if idx >= 1 then
			if idx <= #all then put(L, vp1 + i - 1, all[idx][1], all[idx][2], cur_bg)
			else put(L, vp1 + i - 1, "B.AI is thinking" .. string.rep(".", math.floor(os.clock() * 2) % 4), BAI, cur_bg) end
		end
	end
	if total == 0 then
		ctext(vp1 + 3, not ai.ready() and "Not connected yet." or "Say hi to B.AI!", not ai.ready() and colors.red or BAI, cur_bg)
		if not ai.ready() then ctext(vp1 + 5, "Open Setup to connect.", colors.lightGray, cur_bg) end
	end
	if ai.scroll < max_scroll then put(R, vp1, "^", colors.white, cur_bg) end
	if ai.scroll > 0 then put(R, vp2, "v", colors.white, cur_bg) end

	local window, used = ai.window(), ai.ctxUsed()
	drawMeter(L, R, height - 3, used / window, "Ctx " .. fmtK(math.max(0, window - used)) .. " left / " .. fmtK(window), BAI)
	btn(L, height - 2, R - 8, height - 2, ai.pending and "Waiting..." or "Tap to write", BAI)
	btn(R - 7, height - 2, R, height - 2, "Redo", colors.gray)
end

local function maskKey(k)
	if #k <= 12 then return string.rep("*", #k) end
	return k:sub(1, 7) .. "..." .. k:sub(-4)
end

function X.fit(s, n) -- обрезать строку до n клеток с ".."
	s = tostring(s)
	if n < 1 then return "" end
	if ulen(s) > n then return n > 2 and (usub(s, 1, n - 2) .. "..") or usub(s, 1, n) end
	return s
end

-- Список на весь экран с прокруткой колёсиком; возвращает номер выбранного или nil (Back)
function X.pick(title, items, cur)
	local rows = math.max(1, height - 4)
	local scroll = cur and math.max(0, math.min(#items - rows, cur - math.floor(rows / 2))) or 0
	while true do
		term.setBackgroundColor(cur_bg); term.clear()
		paintutils.drawFilledBox(1, 1, width, 1, BAI); ctext(1, title, colors.white, BAI)
		for i = 1, rows do
			local k = scroll + i
			if items[k] then
				local on = k == cur
				paintutils.drawFilledBox(L, 2 + i, R, 2 + i, on and BAI or cur_bg)
				put(L + 1, 2 + i, X.fit(items[k], R - L - 2), colors.white, on and BAI or cur_bg)
			end
		end
		if scroll > 0 then put(R, 3, "^", colors.white, cur_bg) end
		if scroll + rows < #items then put(R, 2 + rows, "v", colors.white, cur_bg) end
		btn(HOME_X1, height, HOME_X1 + 7, height, "Back", colors.gray)
		local ev, a, b, c = pull()
		if ev == "mouse_scroll" then scroll = math.max(0, math.min(math.max(0, #items - rows), scroll + a))
		elseif ev == "mouse_click" and a == 1 then
			if c == height then return nil end
			local k = scroll + c - 2
			if c >= 3 and c <= 2 + rows and items[k] then return k end
		elseif ev == "key" and (a == keys.backspace) then return nil end
	end
end

function ai.stash() -- запомнить текущие настройки под именем провайдера: к ним можно вернуться одним выбором в списке
	local c = ai.cfg
	if c.preset ~= "" then c.saved[c.preset] = { kind = c.kind, url = c.url, headers = c.headers, key = c.key, model = c.model, tokparam = c.tokparam } end
end

function ai.modelsUrl(p)
	local u = ai.endpoint(p, ai.model(), ai.cfg.key)
	if p.kind == "gemini" then return (u:match("^(.-/v1beta)") or u) .. "/models?key=" .. ai.cfg.key end
	if p.kind == "anthropic" then return (u:gsub("/messages.*$", "/models")) .. "?limit=100" end
	return (u:gsub("/chat/completions.*$", "/models"))
end

function ai.fetchModels() -- список моделей с сервера (блокирующий запрос); nil, текст ошибки - если не вышло
	local p = ai.provider()
	local h, err, bad = http.get({ url = ai.modelsUrl(p), headers = ai.headers(p), timeout = 20 })
	if not h then
		local body = bad and bad.readAll()
		if bad then bad.close() end
		return nil, ai.errText(ai.decode(body), body, err)
	end
	local body = h.readAll(); h.close()
	local j, list = ai.decode(body), {}
	if type(j) == "table" then
		for _, m in ipairs(j.data or j.models or {}) do
			local id = type(m) == "table" and (m.id or m.name) or m
			if type(id) == "string" then list[#list + 1] = (id:gsub("^models/", "")) end
		end
	end
	table.sort(list)
	return list
end

function ai.test() -- короткий запрос: проверка адреса, ключа и модели; возвращает true/false и текст
	local p, model = ai.provider(), ai.model()
	local url = ai.endpoint(p, model, ai.cfg.key)
	local t0 = os.clock()
	local ok = pcall(http.request, {
		url = url, method = "POST", binary = true, timeout = ai.timeout(),
		body = J.encode(p.body(model, "Reply with the single word: ok", { { role = "user", text = "ping" } })),
		headers = ai.headers(p),
	})
	if not ok then return false, "Could not send the request" end
	local timer = os.startTimer(ai.timeout())
	while true do
		local ev, a, b, c = os.pullEvent()
		if ev == "timer" and a == timer then return false, "Timeout: no reply" end
		if (ev == "http_success" or ev == "http_failure") and a == url then
			os.cancelTimer(timer)
			local handle = ev == "http_success" and b or c
			local body, code
			if handle then
				body = handle.readAll()
				if handle.getResponseCode then code = handle.getResponseCode() end
				handle.close()
			end
			local j = ai.decode(body)
			if ev == "http_success" and j then
				local okp, text = pcall(p.parse, j)
				if okp and type(text) == "string" then return true, string.format("OK, %.1fs. Reply: %s", os.clock() - t0, usub(J.clean(text), 1, 30)) end
			end
			return false, "Error" .. (code and (" " .. code) or "") .. ": " .. ai.errText(j, body, ev == "http_failure" and b or nil)
		end
	end
end

function X.busy(text) -- экран на время блокирующего запроса
	term.setBackgroundColor(cur_bg); term.clear()
	ctext(math.floor(height / 2), text, BAI, cur_bg)
end

function ai.runTest()
	if not ai.ready() then ai.test_res = { ok = false, msg = "Set a key or an URL first" }; return end
	if ai.pending then ai.test_res = { ok = false, msg = "Wait for the chat reply first" }; return end
	if ai.model() == "" and ai.provider().kind ~= "openai" then ai.test_res = { ok = false, msg = "Pick a model first" }; return end
	X.busy("Testing...")
	local ok, msg = ai.test()
	ai.test_res = { ok = ok, msg = msg }
end

function ai.pickModel()
	X.busy("Loading models...")
	local list, err = ai.fetchModels()
	local manual = "[ type a name ]"
	local pick
	if list and #list > 0 then
		table.insert(list, 1, manual)
		local cur
		for i, m in ipairs(list) do if m == ai.model() then cur = i end end
		local i = X.pick("Model (" .. (#list - 1) .. ")", list, cur)
		if not i then return end
		pick = list[i]
	else
		ai.test_res = { ok = false, msg = err or "No model list from this server" }
		pick = manual
	end
	if pick == manual then
		local v = askInput("Model name:", nil, ai.cfg.model)
		if v and v:match("%S") then ai.cfg.model = (v:gsub("%s", "")) end
	else
		ai.cfg.model = pick
	end
	ai.saveCfg()
end

function ai.pickPreset()
	local names = {}
	for i, p in ipairs(ai.PRESETS) do names[i] = p.name end
	local i = X.pick("Provider", names)
	local p = i and ai.PRESETS[i]
	if not p then return end
	local c = ai.cfg
	if p.custom then
		local u = askInput("API URL:", nil, c.url)
		if not (u and u:match("%S")) then return end
		local k = X.pick("API format", { "OpenAI-compatible", "Anthropic", "Gemini" })
		if not k then return end
		ai.stash()
		c.preset, c.kind, c.url, c.headers = "Custom", ({ "openai", "anthropic", "gemini" })[k], (u:gsub("%s", "")), ""
		local s = c.saved.Custom
		c.key, c.model = s and s.key or "", s and s.model or ""
	else
		ai.stash()
		local s = c.saved[p.name]
		if s then c.kind, c.url, c.headers, c.key, c.model, c.tokparam = s.kind or "openai", s.url or "", s.headers or "", s.key or "", s.model or "", s.tokparam or ""
		else c.kind, c.url, c.headers, c.key, c.model, c.tokparam = p.kind, p.url or "", p.headers or "", "", p.model or "", "" end
		c.preset = p.name
	end
	ai.test_res = nil
	ai.saveCfg()
	if p.key and c.key == "" then
		local v = askInput("API key:", "*")
		if v and v:match("%S") then c.key = (v:gsub("%s", "")); ai.saveCfg() end
	end
	if p.pickmodel and c.model == "" then ai.pickModel() end
end

function ai.advanced()
	local c = ai.cfg
	local i = X.pick("Advanced", {
		"Headers: " .. (c.headers ~= "" and c.headers or "-"),
		"Timeout: " .. (c.timeout > 0 and (c.timeout .. "s") or "auto"),
		"Token param: " .. (c.tokparam == "completion" and "max_completion_tokens" or "max_tokens"),
	})
	if i == 1 then c.headers = askInput("Headers (Name: value; ...):", nil, c.headers) or c.headers
	elseif i == 2 then
		local v = tonumber(askInput("Timeout, seconds (0 = auto):", nil, tostring(c.timeout)) or "")
		if v and v >= 0 then c.timeout = math.floor(v) end
	elseif i == 3 then c.tokparam = c.tokparam == "completion" and "" or "completion" end
	ai.saveCfg()
end

-- Вкладка Setup: строки с шагом 2 (одни и те же числа для рисования и для нажатий)
function ai.setupRows()
	local c = ai.cfg
	local rows = {
		{ id = "prov", label = "Provider", val = c.preset ~= "" and c.preset or (c.url ~= "" and "Custom" or (c.key ~= "" and ai.provider().name or "-")) },
		{ id = "url", label = "URL", val = c.url ~= "" and c.url or "default", clear = c.url ~= "" },
		{ id = "key", label = "Key", val = c.key ~= "" and maskKey(c.key) or "none", clear = c.key ~= "" },
		{ id = "model", label = "Model", val = ai.model() ~= "" and ai.model() or "not set", clear = c.model ~= "" },
		{ id = "ctx", label = "Context", val = ai.window() .. (c.ctx > 0 and "" or " (auto)"), clear = c.ctx > 0 },
		{ id = "adv", label = "Advanced", val = "..." },
	}
	local step = height >= 18 and 2 or 1 -- на низком экране строки идут вплотную
	for i, r in ipairs(rows) do r.y = 3 + (i - 1) * step end
	rows.test_y = 3 + #rows * step + (step == 1 and 1 or 0)
	return rows
end

function ai.drawKeys()
	local rows = ai.setupRows()
	for _, r in ipairs(rows) do
		local x2 = r.clear and R - 4 or R
		paintutils.drawFilledBox(L, r.y, x2, r.y, colors.gray)
		put(L + 1, r.y, r.label, colors.lightGray, colors.gray)
		local v = X.fit(r.val, (x2 - L + 1) - ulen(r.label) - 3)
		put(x2 - ulen(v), r.y, v, colors.white, colors.gray)
		if r.clear then btn(R - 2, r.y, R, r.y, "x", colors.red) end
	end
	btn(L, rows.test_y, R, rows.test_y, "Test connection", BAI)
	local t = ai.test_res
	if t then
		local lines = wrap(t.msg, R - L + 1)
		for i = 1, math.min(#lines, height - 1 - (rows.test_y + 1)) do
			put(L, rows.test_y + i, lines[i], t.ok and colors.lime or colors.red, cur_bg)
		end
	end
end

function ai.clickSetup(x, y)
	local rows, c = ai.setupRows(), ai.cfg
	if y == rows.test_y then ai.runTest(); return end
	for _, r in ipairs(rows) do
		if y == r.y then
			if r.clear and x >= R - 2 then -- "x": вернуть значение по умолчанию
				if r.id == "url" then c.url = "" elseif r.id == "key" then c.key = "" elseif r.id == "model" then c.model = "" else c.ctx = 0 end
				ai.saveCfg()
			elseif r.id == "prov" then ai.pickPreset()
			elseif r.id == "url" then
				local v = askInput("API URL:", nil, c.url)
				if v and v:match("%S") then
					c.url = (v:gsub("%s", ""))
					if c.kind == "auto" then c.kind = "openai" end
					if c.preset == "" then c.preset = "Custom" end
					ai.saveCfg()
				end
			elseif r.id == "key" then
				local v = askInput("API key:", "*")
				if v and v:match("%S") then c.key = (v:gsub("%s", "")); ai.saveCfg() end
			elseif r.id == "model" then ai.pickModel()
			elseif r.id == "ctx" then
				local v = tonumber(askInput("Context size (tokens):", nil, tostring(ai.window())) or "")
				if v and v >= 1000 then c.ctx = math.floor(v); ai.saveCfg() end
			else ai.advanced() end
			return
		end
	end
end

function ai.drawPrompt()
	ctext(3, "System Prompt", BAI, cur_bg)
	local lines = wrap(ai.basePrompt(), R - L + 1)
	for i = 1, math.min(#lines, 7) do
		put(L, 3 + i, (i == 7 and #lines > 7) and (usub(lines[i], 1, R - L - 2) .. "...") or lines[i], colors.lightGray, cur_bg)
	end
	local a, b = pairBoxes(12, 12)
	btn(a[1], 12, a[3], 12, "Edit", colors.gray); btn(b[1], 12, b[3], 12, "Revert", colors.gray)
	btn(L, 14, R, 14, "Clear Chat", colors.red)
end

function ai.click(x, y)
	if y == 1 then ai.tab = tabAt(x, 3); return end
	if ai.tab == 1 then
		if y == height - 2 then
			if x >= R - 7 then ai.regen() elseif not ai.pending and not ai.cq then ai.ask() end
		end
	elseif ai.tab == 2 then ai.clickSetup(x, y)
	else
		local k = pairSide(x, y, 12, 12)
		if k == 1 then
			local v = askInput("System prompt:", nil, ai.cfg.prompt)
			if v and v:match("%S") then ai.cfg.prompt = v; ai.saveCfg() end
		elseif k == 2 then ai.cfg.prompt = nil; ai.saveCfg()
		elseif y == 14 then -- вместе с чатом отменяются ожидаемый ответ и команды
			ai.msgs, ai.lines, ai.scroll, ai.last_input, ai.pending, ai.cq, ai.cmd_rid = {}, nil, 0, nil, nil, nil, nil
			ai.saveChat()
		end
	end
end

local function drawBAI()
	term.setBackgroundColor(cur_bg); term.clear()
	drawTabs({ "Chat", "Setup", "Prompt" }, ai.tab, BAI)
	drawHomeButton()
	if ai.tab == 1 then ai.drawChat() elseif ai.tab == 2 then ai.drawKeys() else ai.drawPrompt() end
end

local function drawBAILoad() -- экран загрузки приложения
	term.setBackgroundColor(cur_bg); term.clear()
	paintutils.drawBox(2, 2, width - 1, height - 1, BAI)
	local mid, cy = math.floor(width / 2), math.floor(height / 2)
	ctext(cy - 2, "B.AI", BAI, cur_bg)
	ctext(cy, "Loading...", colors.lightGray, cur_bg)
	paintutils.drawFilledBox(mid - 7, cy + 2, mid + 8, cy + 2, colors.gray)
	local n = math.floor(16 * math.min(1, (os.clock() - ai.load_start) / 1.2))
	if n > 0 then paintutils.drawFilledBox(mid - 7, cy + 2, mid - 8 + n, cy + 2, BAI) end
end

-- === Alot: управление складом (AE2 через ME Bridge / Refined Storage через RS Bridge) ===
-- Данные даёт компьютер со скриптом alot_server.lua, стоящий рядом с мостом (протоколы rednet "alot_req" / "alot_res").
local ALOT = colors.green
alot = { tab = 1, q = "", sort = "amount", scroll = 0, rid = 0, req_at = 0, total = 0, loading = false }

function alot.sys() return config.storage == "rs" and "rs" or "ae2" end
function alot.vis() return math.max(1, height - 8) end -- строк списка (с 5-й)

function alot.req(cmd, extra)
	alot.rid = alot.rid + 1
	local m = extra or {}
	m.cmd, m.rid, m.sys = cmd, alot.rid, alot.sys()
	alot.pending, alot.req_at, alot.loading = alot.rid, os.clock(), true
	pcall(rednet.broadcast, m, "alot_req")
end

function alot.refresh()
	if alot.tab == 3 then alot.req("info")
	elseif alot.tab == 4 then alot.req("chest")
	else alot.req(alot.tab == 1 and "items" or "craftables", { q = alot.q, sort = alot.sort, offset = alot.scroll, limit = alot.vis() }) end
end

function alot.open() -- при входе в приложение
	alot.tab, alot.scroll, alot.list, alot.err, alot.sel, alot.msg = 1, 0, nil, nil, nil, nil
	alot.refresh()
end

function ui.alot(m) -- ответ сервера склада ("alot_res")
	if ai.cmd_rid and m.rid == ai.cmd_rid then -- это ответ на команду ИИ
		ai.cmdResult(m)
		if os_state == "bai" then os.queueEvent("redraw_os") end
		return
	end
	if m.rid ~= alot.pending then return end -- устаревший ответ
	alot.loading = false
	if not m.ok then
		alot.err = tostring(m.err or "error")
	else
		alot.err = nil
		if m.cmd == "items" or m.cmd == "craftables" then alot.list, alot.total = m.items or {}, m.total or 0
		elseif m.cmd == "info" then alot.info = m
		elseif m.cmd == "chest" then alot.chest, alot.chest_src = m.items or {}, m.source
		else
			alot.msg, alot.msg_ok, alot.msg_t = tostring(m.msg or "Done"), true, os.clock()
			alot.refresh()
		end
	end
	if m.ok == false and (m.cmd == "craft" or m.cmd == "export" or m.cmd == "import" or m.cmd == "putall") then
		alot.msg, alot.msg_ok, alot.msg_t, alot.err = tostring(m.err or "Failed"), false, os.clock(), nil
	end
	if os_state == "alot" then os.queueEvent("redraw_os") end
end

function alot.options()
	if alot.tab == 1 then
		return { { "Get 16", colors.blue }, { "Get 64", colors.blue }, { "Get custom", colors.blue }, { "Put custom", colors.cyan }, { "Craft custom", colors.green }, cancel_opt }
	end
	return { { "Craft 16", colors.green }, { "Craft 64", colors.green }, { "Craft custom", colors.green }, cancel_opt }
end

function alot.drawList()
	local crafts = alot.tab == 2
	paintutils.drawFilledBox(L, 3, R - 10, 3, colors.gray)
	put(L + 1, 3, usub(alot.q ~= "" and alot.q or "Search...", 1, R - L - 12), alot.q ~= "" and colors.white or colors.lightGray, colors.gray)
	btn(R - 9, 3, R, 3, alot.sort == "name" and "Sort A-Z" or "Sort Qty", colors.gray)

	term.setBackgroundColor(cur_bg)
	local status = alot.err or (alot.loading and "Loading..." or (alot.total .. (crafts and " craftable" or " item types")))
	ctext(4, usub(status, 1, width - 2), alot.err and colors.red or colors.lightGray, cur_bg)

	local vis = alot.vis()
	for i, it in ipairs(alot.list or {}) do
		if i > vis then break end
		local label = asciiClean(tostring(it.d))
		if config.alot_mod then label = ((it.n or ""):match("^([^:]+):") or "?") .. ": " .. label end
		put(L, 4 + i, marquee(label, R - L - 6, math.floor(playlist_scroll_offset / 2)), colors.white, cur_bg)
		if not crafts or (it.c or 0) > 0 then put(R - 5, 4 + i, string.format("%6s", fmtK(it.c or 0)), colors.yellow) end
	end
	if alot.msg and os.clock() - alot.msg_t < 5 then
		ctext(height - 3, usub(alot.msg, 1, width - 2), alot.msg_ok and colors.lime or colors.red, cur_bg)
	end
	btn(L, height - 2, L + 4, height - 2, "<", colors.gray)
	btn(R - 4, height - 2, R, height - 2, ">", colors.gray)
	btn(L + 6, height - 2, R - 6, height - 2, "Page " .. (math.floor(alot.scroll / vis) + 1) .. "/" .. math.max(1, math.ceil(alot.total / vis)), colors.gray)

	if alot.sel then drawDialog(crafts and "Craft:" or "Item:", asciiClean(tostring(alot.sel.d)), alot.options()) end
end

function alot.drawInfo()
	local i = alot.info
	ctext(3, "Storage System", ALOT, cur_bg)
	ctext(4, config.storage == "rs" and "RS (RS Bridge)" or "AE-2 (ME Bridge)", colors.white, cur_bg)
	if alot.err then ctext(6, usub(alot.err, 1, width - 2), colors.red, cur_bg)
	elseif not i then ctext(6, alot.loading and "Loading..." or "No data yet", colors.lightGray, cur_bg)
	else
		ctext(6, i.connected == false and "OFFLINE" or "ONLINE", i.connected == false and colors.red or colors.lime, cur_bg)
		ctext(8, "Item types: " .. fmtK(i.types or 0), colors.white, cur_bg)
		ctext(9, "Items stored: " .. fmtK(i.total or 0), colors.white, cur_bg)
		if i.max and i.max > 0 and i.used then drawMeter(L, R, 11, i.used / i.max, "Storage " .. fmtK(i.used) .. " / " .. fmtK(i.max), ALOT)
		else ctext(11, "Storage size: n/a", colors.gray, cur_bg) end
		if i.usage then ctext(13, "Energy use: " .. string.format("%.1f", i.usage) .. " /t", colors.lightGray, cur_bg) end
		if i.tasks then ctext(14, "Crafting tasks: " .. i.tasks, colors.lightGray, cur_bg) end
	end
	btn(L, height - 2, R, height - 2, "Reload", colors.gray)
end

-- Вкладка Chest: что сейчас лежит в выходной бочке; Put all возвращает всё обратно в склад
function alot.drawChest()
	ctext(3, "Output chest", ALOT, cur_bg)
	local n = #(alot.chest or {})
	local status = alot.err or (alot.loading and "Loading..." or (alot.chest_src == "ledger" and (n .. " types (from the log)") or (n .. " item types")))
	ctext(4, usub(status, 1, width - 2), alot.err and colors.red or colors.lightGray, cur_bg)
	alot.chest_top = math.max(0, math.min(alot.chest_top or 0, n - alot.vis()))
	for i = 1, math.min(n - alot.chest_top, alot.vis()) do
		local it = alot.chest[i + alot.chest_top]
		put(L, 4 + i, marquee(asciiClean(tostring(it.d)), R - L - 6, math.floor(playlist_scroll_offset / 2)), colors.white, cur_bg)
		put(R - 5, 4 + i, string.format("%6s", fmtK(it.c or 0)), colors.yellow)
	end
	if alot.msg and os.clock() - alot.msg_t < 5 then
		ctext(height - 3, usub(alot.msg, 1, width - 2), alot.msg_ok and colors.lime or colors.red, cur_bg)
	end
	local a, b = pairBoxes(height - 2, height - 2)
	btn(a[1], height - 2, a[3], height - 2, "Put all", colors.blue)
	btn(b[1], height - 2, b[3], height - 2, "Reload", colors.gray)
end

local function drawAlot()
	term.setBackgroundColor(cur_bg); term.clear()
	drawTabs({ "Stored", "Crafts", "Info", "Chest" }, alot.tab, ALOT)
	drawHomeButton()
	if alot.tab == 3 then alot.drawInfo() elseif alot.tab == 4 then alot.drawChest() else alot.drawList() end
end

local function alotAmount(label)
	local v = tonumber(askInput(label, nil, "1") or "")
	return v and v >= 1 and math.floor(v) or nil
end

function alot.click(x, y)
	if y == 1 then
		alot.tab, alot.scroll, alot.list, alot.err, alot.sel = tabAt(x, 4), 0, nil, nil, nil
		alot.refresh()
		return
	end
	if alot.tab == 3 then
		if y == height - 2 then alot.refresh() end
		return
	end
	if alot.tab == 4 then
		if y == height - 2 then
			local k = pairSide(x, y, height - 2, height - 2)
			if k == 1 then alot.req("putall") elseif k == 2 then alot.refresh() end
		end
		return
	end
	local vis = alot.vis()
	if alot.sel then
		local opts_ = alot.options()
		local idx = dialogIndex(y, #opts_)
		if not idx then return end
		local it, n = alot.sel, nil
		if alot.tab == 1 then
			if idx == 1 then alot.req("export", { name = it.n, count = 16 })
			elseif idx == 2 then alot.req("export", { name = it.n, count = 64 })
			elseif idx == 3 then n = alotAmount("Amount to get:"); if n then alot.req("export", { name = it.n, count = n }) end
			elseif idx == 4 then n = alotAmount("Amount to put back:"); if n then alot.req("import", { name = it.n, count = n }) end
			elseif idx == 5 then n = alotAmount("Amount to craft:"); if n then alot.req("craft", { name = it.n, count = n }) end end
		else
			if idx == 1 then alot.req("craft", { name = it.n, count = 16 })
			elseif idx == 2 then alot.req("craft", { name = it.n, count = 64 })
			elseif idx == 3 then n = alotAmount("Amount to craft:"); if n then alot.req("craft", { name = it.n, count = n }) end end
		end
		alot.sel = nil
	elseif y == 3 then
		if x >= R - 9 then
			alot.sort, alot.scroll = (alot.sort == "name") and "amount" or "name", 0
			alot.refresh()
		else
			local v = askInput("Search items:", nil, alot.q)
			if v then alot.q, alot.scroll = v, 0; alot.refresh() end
		end
	elseif y == height - 2 then
		if x <= L + 4 then alot.scroll = math.max(0, alot.scroll - vis); alot.refresh()
		elseif x >= R - 4 then alot.scroll = math.min(math.max(0, alot.total - 1), alot.scroll + vis); alot.refresh() end
	else
		for i = 1, vis do
			if y == 4 + i and alot.list and alot.list[i] then alot.sel = alot.list[i]; break end
		end
	end
end

-- === Аккаунт игрока: ник, ключ сети и синхронизация профиля между его устройствами ===
-- Ключ сети (burgernet.lua) отделяет устройства разных игроков друг от друга.
-- Профиль (ник, аватар, цвета, настройки) один на игрока: любое изменение на телефоне или главном ПК
-- рассылается по "profile_sync" и принимается устройствами с тем же ключом, если оно новее.
do
local acc = { net = require("burgernet"), last = nil }
X.acc = acc

function acc.valid(nick) return type(nick) == "string" and #nick >= 3 and #nick <= 16 and nick:match("^[%w_]+$") ~= nil end

function acc.snapshot() -- что синхронизируется (язык текста, отладка и таймер остаются у каждого устройства свои)
	local d = { avatar = config.avatar or "" }
	for _, k in ipairs({ "nick", "btn_color", "scroll_text", "storage", "alot_mod", "ai_apps", "tab_doomed", "health_alarm", "clock_mode" }) do d[k] = config[k] end
	d.bg, d.tile = config.bg, config.tile
	return d
end

function ui.pushProfile()
	if (config.nick or "") == "" then return end
	pcall(rednet.broadcast, { ts = config.profile_ts, from = os.getComputerID(), data = acc.snapshot() }, "profile_sync")
end

function ui.profileTouch() -- вызывается из saveConfig: профиль правда изменился?
	local now = textutils.serialise(acc.snapshot())
	if now == acc.last then return end
	acc.last = now
	config.profile_ts = os.epoch("utc")
	ui.pushProfile()
end

function ui.profile(m) -- профиль с другого устройства этого игрока
	if type(m) ~= "table" or m.from == os.getComputerID() or type(m.data) ~= "table" then return end
	local ts = tonumber(m.ts) or 0
	if ts <= (config.profile_ts or 0) then return end -- у нас такой же или новее
	ui.apply(m.data)
	config.profile_ts = ts
	acc.last = textutils.serialise(acc.snapshot())
	saveData("burgeroc_config.dat", config) -- сохраняем без повторной рассылки, иначе устройства будут пересылать друг другу бесконечно
	os.queueEvent("redraw_os")
end

function ui.profileReq(m) -- другое устройство спрашивает профиль
	if type(m) == "table" and m.from ~= os.getComputerID() then ui.pushProfile() end
end

function X.setup() -- первый запуск: ключ сети, затем профиль (ник)
	local function page(title, text)
		term.setBackgroundColor(colors.black); term.setTextColor(colors.white); term.clear()
		ctext(2, title, colors.yellow, colors.black)
		local y = 4
		for _, l in ipairs(wrap(text, width - 4)) do ctext(y, l, colors.lightGray, colors.black); y = y + 1 end
	end
	acc.last = textutils.serialise(acc.snapshot())
	if not acc.net.isSet() then
		page("Your network", "Pick a network key. Use the SAME key on your phone, base PC and other computers. Friends with another key stay separate from you. Empty = open network.")
		local k
		repeat k = askInput("Network key:", nil, "") until k -- случайное нажатие мимо не должно выбрать открытую сеть
		acc.net.setKey(k)
	end
	pcall(rednet.broadcast, { from = os.getComputerID() }, "profile_req") -- вдруг другое наше устройство уже знает ник
	if (config.nick or "") == "" then
		local t = os.startTimer(2)
		while (config.nick or "") == "" do
			local ev, p1 = os.pullEvent()
			if ev == "timer" and p1 == t then break end
		end
	end
	while (config.nick or "") == "" do
		page("Who are you?", "Type your Minecraft nick exactly (3-16 letters, digits or _). It is used for your greeting, your avatar and how B.AI addresses you.")
		-- ник мог прийти с другого устройства, пока открыт этот экран: тогда он закрывается сам
		local v = askInput("Nick:", nil, "", function() return (config.nick or "") ~= "" end)
		if acc.valid(v) then config.nick = v; saveConfig() end
	end
	ui.pushProfile()
end
end

-- === BetterTab: игроки, их координаты и панель здоровья Doomed ===
-- Данные даёт компьютер со скриптом tab_pc.lua (протоколы rednet "tab_req" / "tab_res").
-- Всё лежит в таблице X.bt внутри do ... end: в этой функции уже почти исчерпан лимит в 200 локальных переменных.
do
local bt = { view = "list", scroll = 0, dscroll = 0, dmax = 0, rid = 0, req_at = 0, loading = false }
X.bt = bt

bt.AVATARS = { colors.red, colors.orange, colors.yellow, colors.lime, colors.green, colors.cyan, colors.lightBlue, colors.blue, colors.purple, colors.magenta, colors.pink, colors.brown }
bt.PALETTE = { colors.white, colors.orange, colors.magenta, colors.lightBlue, colors.yellow, colors.lime, colors.pink, colors.gray, colors.lightGray, colors.cyan, colors.purple, colors.blue, colors.brown, colors.green, colors.red, colors.black } -- порядок как у blit: символ 0..f
bt.PATH_NAMES = { MARROW_FEVER = "Marrow Fever", ROT_LUNG = "Rot Lung", MARROW_WORM = "Marrow Worm", KURU = "Kuru" }
bt.KURU_STAGES = { [0] = "Latent", "Prodrome", "Ambulatory", "Sedentary", "Terminal" }
bt.openLimbs = {} -- какие конечности развёрнуты (нажатием)
bt.showLegend = false -- пояснение букв F/D/W/I... открывается кнопкой
bt.DIMS = { overworld = "Overworld", the_nether = "Nether", the_end = "End" }
bt.BLOOD = { [0] = "?", "O-", "O+", "A-", "A+", "B-", "B+", "AB-", "AB+" } -- порядок BloodType в Doomed
bt.LIMB_ORDER = { "HEAD", "NECK", "EYE_LEFT", "EYE_RIGHT", "THORAX", "ABDOMEN", "UPPER_ARM_LEFT", "UPPER_ARM_RIGHT", "FOREARM_LEFT", "FOREARM_RIGHT", "HAND_LEFT", "HAND_RIGHT", "THIGH_LEFT", "THIGH_RIGHT", "CALF_LEFT", "CALF_RIGHT", "FOOT_LEFT", "FOOT_RIGHT" }
bt.LIMB_NAMES = { HEAD = "Head", NECK = "Neck", EYE_LEFT = "Eye L", EYE_RIGHT = "Eye R", THORAX = "Thorax", ABDOMEN = "Abdomen", UPPER_ARM_LEFT = "Up arm L", UPPER_ARM_RIGHT = "Up arm R", FOREARM_LEFT = "Forearm L", FOREARM_RIGHT = "Forearm R", HAND_LEFT = "Hand L", HAND_RIGHT = "Hand R", THIGH_LEFT = "Thigh L", THIGH_RIGHT = "Thigh R", CALF_LEFT = "Calf L", CALF_RIGHT = "Calf R", FOOT_LEFT = "Foot L", FOOT_RIGHT = "Foot R" }
bt.ORGAN_ORDER = { "HEART", "LUNG_LEFT", "LUNG_RIGHT", "LIVER", "KIDNEY_LEFT", "KIDNEY_RIGHT", "STOMACH", "PANCREAS", "SPLEEN", "INTESTINES", "BLADDER" }
bt.ORGAN_NAMES = { HEART = "Heart", LUNG_LEFT = "Lung L", LUNG_RIGHT = "Lung R", LIVER = "Liver", KIDNEY_LEFT = "Kidney L", KIDNEY_RIGHT = "Kidney R", STOMACH = "Stomach", PANCREAS = "Pancreas", SPLEEN = "Spleen", INTESTINES = "Intestines", BLADDER = "Bladder" }
bt.FLAGS = { inCardiacArrest = { "CARDIAC ARREST", colors.red }, hasPulmonaryEmbolism = { "Pulmonary embolism", colors.red }, eyeGone = { "Eye lost", colors.yellow }, bothEyesGone = { "Both eyes lost", colors.red }, disfigured = { "Disfigured", colors.yellow }, corebound = { "Corebound", colors.yellow } }
bt.MISC = { { "transfusionReaction", "Transf. reaction" }, { "transfusionDebt", "Transf. debt" }, { "brainGrowSickness", "Brain growth" }, { "abxResistance", "Abx resistance" }, { "cystSporeExposure", "Cyst spores" }, { "painShock", "Pain shock" }, { "sepsis", "Sepsis" }, { "toxaemia", "Toxaemia" }, { "jaundice", "Jaundice" }, { "radiationSickness", "Radiation" }, { "sicknessAmount", "Sickness" }, { "venomCurrent", "Venom" }, { "bloodAlcohol", "Alcohol" }, { "opiateLevel", "Opiates" }, { "sedation", "Sedation" }, { "adrenaline", "Adrenaline" }, { "trauma", "Trauma" }, { "hemothorax", "Hemothorax" }, { "strokeAmount", "Stroke" }, { "lungTar", "Lung tar" }, { "hearingLoss", "Hearing loss" } }

function bt.avatarColor(name) -- у каждого ника свой постоянный цвет аватара
	local h = 7
	for i = 1, #name do h = (h * 31 + name:byte(i)) % 100003 end
	return bt.AVATARS[h % #bt.AVATARS + 1]
end

function bt.dim(d)
	local s = tostring(d or "?"):match("([^:]+)$") or "?"
	if bt.DIMS[s] then return bt.DIMS[s] end
	s = s:gsub("_", " ")
	return s:sub(1, 1):upper() .. s:sub(2)
end

function bt.num(v) -- 17.5 -> "17.5", 20.0 -> "20"
	if type(v) ~= "number" then return "?" end
	if v == math.floor(v) then return tostring(math.floor(v)) end
	return string.format("%.1f", v)
end

function bt.mmss(sec) sec = math.floor(sec or 0); return string.format("%d:%02d", math.floor(sec / 60), sec % 60) end
function bt.num2(v) return type(v) == "number" and string.format("%.2f", v) or "?" end
function bt.truthy(v) return v == true or (type(v) == "number" and v ~= 0) end
function bt.fill(frac) return frac >= 0.6 and colors.green or (frac >= 0.3 and colors.orange or colors.red) end -- цвет полоски
function bt.hpColor(p) local f = (p.hp or 0) / ((p.maxhp and p.maxhp > 0) and p.maxhp or 20); return f > 0.6 and colors.lime or (f > 0.3 and colors.yellow or colors.red) end

-- === Аватары 9x9: каждый рисует только свой (Config -> System -> Account -> My avatar). ===
-- Рисунок (81 hex-символ, цвет палитры на пиксель) хранится в профиле игрока (синхронизируется между его
-- устройствами) и на сервере BetterTab, поэтому его видят все друзья, а после перезапуска он не пропадает.
-- В списке аватар рисуется "точками" 2x3 внутри символа (знаки 128-159): так 9x9 пикселей занимают всего 5x3 клетки.
-- У символа только два цвета, поэтому в каждом блоке 2x3 пикселя держатся два самых частых цвета (редактор показывает это сразу).
bt.RGB = { 0xF0F0F0, 0xF2B233, 0xE57FD8, 0x99B2F2, 0xDEDE6C, 0x7FCC19, 0xF2B2CC, 0x4C4C4C, 0x999999, 0x4C99B2, 0xB266E5, 0x3366CC, 0x7F664C, 0x57A64E, 0xCC4C4C, 0x111111 } -- цвета CC по умолчанию
bt.rcache = {}

function bt.validAv(a) return type(a) == "string" and #a == 81 and not a:find("%X") end

function bt.rgbDist(i, j) -- насколько цвета палитры i и j отличаются на глаз
	local a, b = bt.RGB[i + 1], bt.RGB[j + 1]
	local dr = math.floor(a / 65536) - math.floor(b / 65536)
	local dg = math.floor(a / 256) % 256 - math.floor(b / 256) % 256
	local db = a % 256 - b % 256
	return dr * dr + dg * dg + db * db
end

-- рисунок -> q[r][c] (цвета после ограничения "2 цвета на блок") и cells[ряд][клетка] = { символ, цвет точек, цвет фона }
function bt.render(av)
	if bt.rcache[av] then return bt.rcache[av][1], bt.rcache[av][2] end
	local px, q, cells = {}, {}, {}
	for r = 1, 9 do
		px[r], q[r] = {}, {}
		for c = 1, 9 do px[r][c] = tonumber(av:sub((r - 1) * 9 + c, (r - 1) * 9 + c), 16) end
	end
	for br = 1, 3 do
		cells[br] = {}
		for bc = 1, 5 do
			local sp = {} -- 6 точек клетки: левая-верх, правая-верх, лев-середина, прав-середина, лев-низ, прав-низ
			for k = 1, 6 do
				local r, c = (br - 1) * 3 + 1 + math.floor((k - 1) / 2), (bc - 1) * 2 + 1 + (k - 1) % 2
				sp[k] = px[r][math.min(c, 9)] -- 9 пикселей не делятся на 2: последний столбец дублируется, лишнего цвета нет
			end
			local cnt = {}
			for _, v in ipairs(sp) do cnt[v] = (cnt[v] or 0) + 1 end
			local c1, n1, c2, n2 = nil, 0, nil, 0
			for v = 0, 15 do
				local n = cnt[v]
				if n and n > n1 then c2, n2, c1, n1 = c1, n1, v, n
				elseif n and n > n2 then c2, n2 = v, n end
			end
			c2 = c2 or c1
			local mapped = {}
			for k = 1, 6 do
				local v = sp[k]
				if v == c1 or v == c2 then mapped[k] = v
				else mapped[k] = (bt.rgbDist(v, c1) <= bt.rgbDist(v, c2)) and c1 or c2 end
			end
			local bg = mapped[6] -- цвет правой нижней точки у знака всегда фон
			local fg = (bg == c1) and c2 or c1
			local bits = 0
			for k = 1, 5 do if mapped[k] ~= bg then bits = bits + math.floor(2 ^ (k - 1)) end end
			cells[br][bc] = { string.char(128 + bits), string.format("%x", fg), string.format("%x", bg) }
			for k = 1, 6 do
				local r, c = (br - 1) * 3 + 1 + math.floor((k - 1) / 2), (bc - 1) * 2 + 1 + (k - 1) % 2
				if c <= 9 then q[r][c] = mapped[k] end
			end
		end
	end
	bt.rcache = { [av] = { q, cells } } -- помним только последний (рисунков в списке мало, а редактор меняет один)
	return q, cells
end

function bt.drawAvatar(x, y, name, av) -- av: рисунок игрока (81 hex-символ с сервера) или nil = цветной квадрат с буквой, 5x3 клеток
	if bt.validAv(av) then
		local _, cells = bt.render(av)
		for br = 1, 3 do
			local t, f, b = {}, {}, {}
			for bc = 1, 5 do t[bc], f[bc], b[bc] = cells[br][bc][1], cells[br][bc][2], cells[br][bc][3] end
			term.setCursorPos(x, y + br - 1)
			term.blit(table.concat(t), table.concat(f), table.concat(b))
		end
	else
		local col = bt.avatarColor(name)
		paintutils.drawFilledBox(x, y, x + 4, y + 2, col)
		put(x + 2, y + 1, name:sub(1, 1):upper(), contrast(col), col)
	end
end

function bt.defaultAvatar(name) -- 81 пиксель цвета по умолчанию (как у квадрата с буквой)
	local base, idx = bt.avatarColor(name), 15
	for i, c in ipairs(bt.PALETTE) do if c == base then idx = i - 1 end end
	return string.rep(string.format("%x", idx), 81)
end

function bt.pushAvatar() -- отправить свой аватар на сервер BetterTab (общий для всех игроков)
	if (config.nick or "") == "" then return end
	bt.av_push_at = os.clock()
	bt.av_sent = os.clock()
	pcall(rednet.broadcast, { cmd = "avatar", name = config.nick, av = config.avatar or "", rid = "avatar" }, "tab_req")
end

function bt.openAvatar() -- редактор открывается только из Config
	bt.av = { sel = 15 }
	bt.view, os_state = "avatar", "bettertab"
end

function bt.avGeom() -- где лежат холст, палитра и кнопки (одни и те же числа для рисования и нажатий)
	local x0 = math.floor((width - 18) / 2) + 1 -- холст 9x9, пиксель = 2 символа в ширину и 1 в высоту
	local sw = math.floor((R - L + 1) / 8) -- ширина образца цвета
	local px = L + math.floor(((R - L + 1) - 8 * sw) / 2)
	local bw = math.floor((R - L + 1) / 3)
	return { x0 = x0, y0 = 3, sw = sw, px = px, py = 13, bw = bw, by = height - 2 }
end

function bt.drawAvatarEditor()
	local bar = config.tile.bettertab
	cur_bar = bar
	term.setCursorPos(1, 1); term.setBackgroundColor(bar); term.clearLine()
	ctext(1, "My avatar", contrast(bar), bar)
	local av, g = bt.av, bt.avGeom()
	local nick = config.nick or "?"
	ctext(2, usub(nick, 1, width - 2), colors.white, cur_bg)
	local q = bt.render(config.avatar or bt.defaultAvatar(nick)) -- показываем то, что реально увидят в списке
	for r = 1, 9 do
		for c = 1, 9 do
			local cx, cy = g.x0 + (c - 1) * 2, g.y0 + r - 1
			paintutils.drawFilledBox(cx, cy, cx + 1, cy, bt.PALETTE[q[r][c] + 1])
		end
	end
	for i = 1, 16 do
		local x, y = g.px + ((i - 1) % 8) * g.sw, g.py + math.floor((i - 1) / 8)
		local col = bt.PALETTE[i]
		paintutils.drawFilledBox(x, y, x + g.sw - 1, y, col)
		if i == av.sel then put(x + math.floor((g.sw - 1) / 2), y, "+", contrast(col), col) end
	end
	ctext(15, "2 colors per 2x3 block", colors.gray, cur_bg)
	local r, sent = bt.av_res, bt.av_sent
	local st, col = "Tap a pixel to paint it", colors.gray
	if sent and os.clock() - sent < 30 then -- что ответил сервер BetterTab на сохранение
		if r and r.at >= sent then st, col = r.ok and "Saved on BetterTab server" or ("Server: " .. tostring(r.err)), r.ok and colors.lime or colors.red
		elseif os.clock() - sent > 4 then st, col = "No answer from BetterTab server", colors.red
		else st = "Sending..." end
	end
	ctext(16, usub(st, 1, width - 2), col, cur_bg)
	btn(L, g.by, L + g.bw - 1, g.by, "Fill", colors.blue)
	btn(L + g.bw, g.by, L + 2 * g.bw - 1, g.by, "Reset", colors.red)
	btn(L + 2 * g.bw, g.by, R, g.by, "Back", colors.gray)
	drawHomeButton()
end

function bt.setAvatar(a) -- сохранить: в профиль (синхронизация между устройствами) и на сервер
	config.avatar = a
	saveConfig()
	bt.pushAvatar()
end

function bt.clickAvatar(x, y)
	local av, g = bt.av, bt.avGeom()
	if y == g.by then
		if x < L + g.bw then bt.setAvatar(string.rep(string.format("%x", av.sel - 1), 81)) -- Fill
		elseif x < L + 2 * g.bw then bt.setAvatar(nil) -- Reset: снова цветной квадрат с буквой
		else bt.av, bt.view, os_state = nil, "list", "config" end -- Back в Config
	elseif y >= g.py and y <= g.py + 1 and x >= g.px and x < g.px + 8 * g.sw then
		av.sel = (y - g.py) * 8 + math.floor((x - g.px) / g.sw) + 1
	elseif y >= g.y0 and y < g.y0 + 9 and x >= g.x0 and x < g.x0 + 18 then
		local c, r = math.floor((x - g.x0) / 2) + 1, y - g.y0 + 1
		local a = config.avatar or bt.defaultAvatar(config.nick or "?")
		local i = (r - 1) * 9 + c
		bt.setAvatar(a:sub(1, i - 1) .. string.format("%x", av.sel - 1) .. a:sub(i + 1))
	end
end

-- === Запросы ===
function bt.req(cmd, extra)
	bt.rid = bt.rid + 1
	local m = extra or {}
	m.cmd, m.rid, m.doomed = cmd, os.getComputerID() .. ":" .. bt.rid, config.tab_doomed -- rid с номером компьютера: телефон и главный ПК не путают ответы
	bt.pending, bt.req_at, bt.loading = m.rid, os.clock(), true
	pcall(rednet.broadcast, m, "tab_req")
end

function bt.refresh()
	if bt.view == "detail" and bt.sel then
		bt.req("detail", { name = bt.sel })
		pcall(rednet.broadcast, { cmd = "players", rid = "aiR" .. os.getComputerID() .. ":0", doomed = false }, "tab_req")
	else bt.req("players") end
end

function bt.open() -- при входе в приложение
	bt.view, bt.scroll, bt.sel, bt.detail, bt.err, bt.players = "list", 0, nil, nil, nil, nil
	bt.openLimbs = {}
	bt.pushAvatar() -- сервер запоминает аватар, но так он точно актуален
	bt.refresh()
end

function ui.tab(m) -- ответ сервера (\"tab_res\")
	if type(m.rid) == "string" and m.rid:sub(1, 2) == "ai" then -- запросы ИИ: свои номера, на экран приложения не влияют
		if m.rid:sub(1, 3) == "aiR" then
			if m.cmd == "players" and m.ok then bt.players, bt.players_at = m.players or {}, os.clock() end
		elseif ai.cmd_rid and m.rid == ai.cmd_rid then ai.cmdResult(m) end
		return
	end
	if type(m.rid) == "string" and m.rid:sub(1, 5) == "watch" then
		if m.rid == bt.watch_rid and m.ok and type(m.doomed) == "table" then
			bt.watch_seen = os.clock()
			bt.onHealth(bt.danger(m.doomed))
		end
		return
	end
	if m.rid == "avatar" then -- ответ сервера на сохранение аватара
		bt.av_res = { ok = m.ok, err = m.err, at = os.clock() }
		if os_state == "bettertab" then os.queueEvent("redraw_os") end
		return
	end
	if m.rid ~= bt.pending then return end -- чужой или устаревший ответ
	bt.pending, bt.loading = nil, false
	if not m.ok then
		bt.err = tostring(m.err or "error")
	else
		bt.err = nil
		bt.provider, bt.doomed_ok = m.provider, m.doomed_ok
		if m.cmd == "players" then
			bt.players, bt.players_at = m.players or {}, os.clock()
			local me = (config.nick or ""):lower()
			if me ~= "" and os.clock() - (bt.av_push_at or -99) > 20 then -- мой аватар на сервере отличается от моего конфига: отправить заново
				for _, p in ipairs(bt.players) do
					if p.n:lower() == me and (p.av or "") ~= (config.avatar or "") then bt.pushAvatar() end
				end
			end
		elseif m.cmd == "detail" and m.name == bt.sel then bt.detail = m end
	end
	if os_state == "bettertab" then os.queueEvent("redraw_os") end
end

function bt.tick() -- вызывается 4 раза в секунду, пока приложение открыто: таймаут и автообновление
	if bt.view == "avatar" then
		if bt.av_sent and os.clock() - bt.av_sent < 6 then os.queueEvent("redraw_os") end -- обновлять строку статуса
		return
	end
	local now = os.clock()
	if bt.loading then
		if now - bt.req_at > 6 then bt.loading, bt.pending, bt.err = false, nil, "No answer from the BetterTab computer" end
	elseif now - bt.req_at > (bt.view == "detail" and 3 or 5) then
		bt.refresh()
	end
end

function bt.openSelf() -- сразу панель своего игрока
	bt.view, bt.sel, bt.detail, bt.dscroll, bt.openLimbs = "detail", config.nick, nil, 0, {}
	bt.refresh()
end

function bt.watch() -- раз в 10 с спрашиваем у сервера BetterTab своё состояние
	if not (config.health_alarm and config.tab_doomed and config.nick ~= "") then bt.alarm = nil; return end
	if os.clock() - (bt.watch_at or -99) < 10 then return end
	if bt.watch_at and os.clock() - (bt.watch_seen or -99) > 35 then bt.alarm = nil end -- сервер молчит: не держать старую тревогу
	bt.watch_at = os.clock()
	bt.watch_rid = "watch" .. os.getComputerID() .. ":" .. math.floor(bt.watch_at * 20)
	pcall(rednet.broadcast, { cmd = "detail", name = config.nick, doomed = true, rid = bt.watch_rid }, "tab_req")
end

function bt.danger(d) -- что опасно прямо сейчас (или nil)
	local v = d.v or {}
	for _, f in ipairs(d.flags or {}) do if f == "inCardiacArrest" then return "CARDIAC ARREST" end end
	if (v.bleedExt or 0) + (v.bleedInt or 0) > 0.05 then return "BLEEDING" end
	if (v.bloodVolume or 5) < 3 then return "LOW BLOOD" end
	if (v.consciousness or 100) < 30 then return "FAINTING" end
end

function bt.away(p) -- "150m NE": расстояние и сторона света от тебя (только в одном измерении)
	local me = (config.nick or ""):lower()
	if not p or not p.x or p.n and p.n:lower() == me then return nil end
	for _, m in ipairs(bt.players or {}) do
		if m.n:lower() == me and m.x and m.d == p.d then
			local dx, dz = p.x - m.x, p.z - m.z
			local angle = math.deg((math.atan2 or math.atan)(dx, -dz)) % 360 -- 0 = север (-Z), 90 = восток (+X)
			local dirs = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }
			return math.floor(math.sqrt(dx * dx + dz * dz) + 0.5) .. "m " .. dirs[math.floor((angle + 22.5) / 45) % 8 + 1]
		end
	end
end

-- === Список игроков ===
function bt.rows() return math.max(1, math.floor((height - 4) / 4)) end -- на игрока 3 строки и пустая

function bt.drawList()
	local bar = config.tile.bettertab
	cur_bar = bar
	term.setCursorPos(1, 1); term.setBackgroundColor(bar); term.clearLine()
	ctext(1, "Better Tab", contrast(bar), bar)
	local list = bt.players or {}
	local status, scol
	if bt.err then status, scol = bt.err, colors.red
	elseif not bt.players then status, scol = "Loading...", colors.lightGray
	elseif #list == 0 then status, scol = "Nobody online", colors.lightGray
	else status, scol = #list .. " online - " .. ((config.tab_doomed and bt.doomed_ok) and "Doomed" or "coords only"), colors.lightGray end
	ctext(2, usub(status, 1, width - 2), scol, cur_bg)

	local rows = bt.rows()
	bt.scroll = math.max(0, math.min(bt.scroll, math.max(0, #list - rows)))
	for i = 1, rows do
		local p = list[bt.scroll + i]
		if not p then break end
		local y = 3 + (i - 1) * 4
		bt.drawAvatar(L, y, p.n, p.av)
		local tx = L + 6 -- аватар 5 клеток + пробел
		local tw = R - tx + 1
		put(tx, y, usub(p.n, 1, tw), colors.white, cur_bg)
		if p.x then put(tx, y + 1, usub(string.format("%d, %d, %d", math.floor(p.x), math.floor(p.y), math.floor(p.z)), 1, tw), colors.yellow, cur_bg)
		else put(tx, y + 1, "position unknown", colors.gray, cur_bg) end
		local hp = p.hp and ("HP " .. bt.num(p.hp)) or ""
		local away = bt.away(p)
		put(tx, y + 2, usub(away or bt.dim(p.d), 1, tw - #hp - 1), away and colors.cyan or colors.lightGray, cur_bg)
		if hp ~= "" then put(R - #hp + 1, y + 2, hp, bt.hpColor(p), cur_bg) end
	end

	local first, last = bt.scroll + 1, math.min(#list, bt.scroll + rows)
	btn(L, height - 2, L + 4, height - 2, "<", colors.gray)
	btn(R - 4, height - 2, R, height - 2, ">", colors.gray)
	btn(L + 6, height - 2, R - 6, height - 2, #list > 0 and (first .. "-" .. last .. " / " .. #list) or "-", colors.gray)
	drawHomeButton()
end

-- === Панель игрока: собираем строки, потом рисуем с прокруткой ===
function bt.lines()
	local out = {}
	local function add(t) out[#out + 1] = t end
	local function head(t, c) add({ k = "head", t = t, c = c or colors.yellow }) end
	local function kv(label, val, c) add({ k = "kv", l = label, t = val, c = c or colors.white }) end
	local function meter(label, val, max, c, suffix) add({ k = "meter", f = val / max, t = label .. " " .. bt.num(val) .. (suffix or ""), c = c or bt.fill(val / max) }) end
	local function note(t, c) add({ k = "note", t = t, c = c or colors.lightGray }) end

	local d = bt.detail
	if not d then note(bt.err or "Loading...", bt.err and colors.red or colors.lightGray); return out end
	if not config.tab_doomed then note("Doomed data: off", colors.gray); note("(Config > System)", colors.gray); return out end
	if not d.doomed_ok then note("Doomed data needs a", colors.orange); note("Command Computer", colors.orange); return out end
	if d.doomed_err then note(d.doomed_err, colors.red); return out end
	local dd = d.doomed
	if not dd then note("Loading...", colors.lightGray); return out end
	local v = dd.v or {}

	-- Тревоги: самое важное сверху
	local alerts = {}
	for _, k in ipairs(dd.flags or {}) do
		local f = bt.FLAGS[k]
		alerts[#alerts + 1] = f and { f[1], f[2] } or { k, colors.yellow }
	end
	if (v.fibrillation or 0) > 0.05 then alerts[#alerts + 1] = { "Fibrillation", colors.red } end
	if (v.bleedExt or 0) >= 0.3 then alerts[#alerts + 1] = { "Heavy bleeding", colors.red }
	elseif (v.bleedExt or 0) > 0.005 then alerts[#alerts + 1] = { "Bleeding", colors.yellow } end
	if (v.bleedInt or 0) > 0.05 then alerts[#alerts + 1] = { "Internal bleeding", colors.orange } end
	if v.bloodVolume and v.bloodVolume <= 1.5 then alerts[#alerts + 1] = { "CRITICAL BLOOD LOSS", colors.red }
	elseif v.bloodVolume and v.bloodVolume < 3 then alerts[#alerts + 1] = { "Heavy blood loss", colors.yellow } end
	if v.spo2 and v.spo2 < 90 then alerts[#alerts + 1] = { "Low oxygen", colors.red } end
	for _, p in ipairs(dd.path or {}) do -- болезни с симптомами
		if p.sym then alerts[#alerts + 1] = { (bt.PATH_NAMES[p.id] or p.id):upper(), (p.load or 0) >= 45 and colors.red or colors.yellow } end
	end
	if dd.kuru and (dd.kuru.stage or 0) >= 2 then alerts[#alerts + 1] = { "KURU " .. (bt.KURU_STAGES[dd.kuru.stage] or "?"):upper(), colors.red } end
	if dd.ori then alerts[#alerts + 1] = { "ORIPATHY " .. dd.ori.stage, dd.ori.stage == "ACUTE" and colors.red or colors.orange } end
	if #alerts > 0 then
		head("Alerts", colors.red)
		for _, a in ipairs(alerts) do add({ k = "alert", t = a[1], c = a[2] }) end
	end

	head("Vitals")
	if v.heartRate then local h = v.heartRate; kv("Heart rate", bt.num(h) .. " bpm", (h < 45 or h > 130) and colors.red or ((h < 55 or h > 100) and colors.yellow or colors.lime)) end
	if v.systolicBP then local s = v.systolicBP; kv("Blood pressure", bt.num(s) .. "/" .. bt.num(v.diastolicBP), (s < 90 or s > 160) and colors.red or ((s < 100 or s > 140) and colors.yellow or colors.lime)) end
	if v.spo2 then kv("SpO2", bt.num(v.spo2) .. "%", v.spo2 < 90 and colors.red or (v.spo2 < 95 and colors.yellow or colors.lime)) end
	if v.respiration then kv("Respiration", bt.num(v.respiration)) end
	if v.bodyTemp then local t = v.bodyTemp; kv("Temperature", bt.num(t) .. " C", (t < 35 or t > 39) and colors.red or ((t < 36 or t > 38) and colors.yellow or colors.lime)) end

	head("Blood")
	if v.bloodVolume then meter("Blood", v.bloodVolume, 5, nil, " / 5 L") end
	if v.bleedExt then kv("Bleeding", bt.num2(v.bleedExt) .. " L/min", v.bleedExt > 0.005 and colors.red or colors.lime) end
	if v.bleedInt then kv("Int. bleed", bt.num2(v.bleedInt) .. " L/min", v.bleedInt > 0.005 and colors.orange or colors.lime) end
	if v.bloodType then kv("Blood type", bt.BLOOD[v.bloodType] or "?") end
	if v.redCellFraction then kv("Red cells", math.floor(v.redCellFraction * 100 + 0.5) .. "%") end

	head("Condition")
	if v.consciousness then meter("Consciousness", v.consciousness, 100, nil, "%") end
	if v.brain then meter("Brain", v.brain, 100, nil, "%") end
	if v.stamina then meter("Stamina", v.stamina, 300) end
	if v.energy then meter("Energy", v.energy, 100, nil, "%") end
	if v.hunger then meter("Hunger", v.hunger, 100, nil, "%") end
	if v.thirst then meter("Thirst", v.thirst, 100, nil, "%") end
	if v.immunity then meter("Immunity", v.immunity, 100, nil, "%") end
	if v.pain then kv("Pain", bt.num(v.pain), v.pain < 20 and colors.lime or (v.pain < 50 and colors.yellow or colors.red)) end
	if v.mood then kv("Mood", bt.num(v.mood)) end
	for _, m in ipairs(bt.MISC) do
		local val = v[m[1]]
		if type(val) == "number" and val > 0.05 then kv(m[2], bt.num(val), colors.yellow) end
	end

	if (dd.path and #dd.path > 0) or dd.kuru or dd.rot or dd.ori or dd.tx then
		head("Diseases")
		for _, p in ipairs(dd.path or {}) do
			local name = bt.PATH_NAMES[p.id] or p.id
			if (p.load or 0) > 0 then
				if p.sym then kv(name, "ILL " .. bt.num(p.load) .. "%", p.load >= 45 and colors.red or (p.load >= 25 and colors.orange or colors.yellow))
				else kv(name, "incub. " .. math.floor((p.prog or 0) * 100) .. "%", colors.yellow) end
			end
			if p.imm then kv(name, "immune", colors.lime) end
			if p.car then kv(name, "carrier", colors.orange) end
		end
		if dd.kuru then kv("Kuru", (bt.KURU_STAGES[dd.kuru.stage] or "?") .. " " .. bt.num(dd.kuru.load) .. "%", (dd.kuru.stage or 0) >= 2 and colors.red or colors.orange) end
		if dd.rot then
			if (dd.rot.thr or 0) > 0 then kv("Lung consolid.", "x" .. dd.rot.thr, colors.orange) end
			if dd.rot.pend then kv("Lung consolid.", "pending", colors.red) end
		end
		if dd.ori then kv("Oripathy", dd.ori.stage .. " " .. (dd.ori.crystals or 0) .. "cr", dd.ori.stage == "ACUTE" and colors.red or colors.orange) end
		local tx = dd.tx or {}
		if tx.abx then kv("Antibiotics", bt.mmss(tx.abx), colors.cyan) end
		if tx.av then kv("Antiviral", bt.mmss(tx.av), colors.cyan) end
		if tx.ap then kv("Antiparasitic", bt.mmss(tx.ap), colors.cyan) end
		if tx.is then kv("Immunosuppr.", bt.mmss(tx.is), colors.cyan) end
	end

	head("Limbs")
	add({ k = "btn", t = bt.showLegend and "Hide legend" or "Legend (F D W I...)", toggle = "legend" }) -- кнопка открывает/закрывает пояснение букв
	if bt.showLegend then
		for _, t in ipairs({ "F fracture  D dislocated", "W deep wound  I infected", "T tourniquet  S splint", "X embedded  i internal", "a number = bleed, L/min", "tap a limb for details" }) do
			add({ k = "alert", t = t, c = colors.gray })
		end
	end
	local function limbTokens(l, name, short) -- короткая запись справа: что с конечностью, по важности; что не влезло - не показываем
		if bt.truthy(l.dismembered) then return { { "LOST", colors.red } } end
		local ext, int = l.ext or 0, l.internalBleed or 0
		local all = {}
		local function rate(v) return short and bt.num2(v):gsub("^0", "") or (bt.num2(v) .. "/m") end -- 0.27/m, а если тесно - .27
		if ext > 0.004 then all[#all + 1] = { rate(ext), colors.red } end
		if int > 0.004 then all[#all + 1] = { "i" .. bt.num2(int):gsub("^0", ""), colors.orange } end
		if l.bone == 1 then all[#all + 1] = { "F", colors.red } elseif l.bone == 2 then all[#all + 1] = { "D", colors.yellow } end
		if bt.truthy(l.deepWound) then all[#all + 1] = { "W", colors.red } end
		if bt.truthy(l.infected) then all[#all + 1] = { "I", colors.red } elseif (l.infection or 0) > 0.5 then all[#all + 1] = { "I", colors.yellow } end
		if (l.arrows or 0) > 0 or (l.shrapnel or 0) > 0 then all[#all + 1] = { "X", colors.yellow } end
		if bt.truthy(l.tourniquet) then all[#all + 1] = { "T", colors.cyan } end
		if bt.truthy(l.splinted) then all[#all + 1] = { "S", colors.cyan } end
		local s, m = math.floor((l.skin or 100) + 0.5), math.floor((l.muscle or 100) + 0.5)
		if s < 100 or m < 100 then all[#all + 1] = { s .. "/" .. m, colors.yellow } end
		if #all == 0 then return { { "ok", colors.gray } } end
		local room, out, used = (R - L + 1) - ulen(name) - 1, {}, 0
		for _, t in ipairs(all) do
			local w = ulen(t[1]) + (#out > 0 and 1 or 0)
			if used + w > room then break end
			out[#out + 1] = t; used = used + w
		end
		if #out == 0 then out = { all[1] } end
		return out, #out == #all
	end
	local shown, first = {}, true
	local function limbLine(key, l)
		local name = bt.LIMB_NAMES[key] or key
		if not first then add({ k = "sep" }) end -- белая линия между конечностями
		first = false
		local toks, all_fit = limbTokens(l, name, false)
		if not all_fit then toks = limbTokens(l, name, true) end -- не всё влезло: короче запись скорости (.27 вместо 0.27/m)
		add({ k = "limb", limb = key, l = name, toks = toks })
		if not bt.openLimbs[key] then return end
		local function sub(label, val, col) add({ k = "kv", limb = key, l = "  " .. label, t = val, c = col }) end
		if bt.truthy(l.dismembered) then sub("Status", "lost", colors.red); return end
		local ext, int = l.ext or 0, l.internalBleed or 0
		if ext > 0.004 then sub("Bleeding", bt.num2(ext) .. " L/min", colors.red)
		elseif l.blk and (l.bleed or 0) > 0.05 then sub("Bleeding", "stopped (TQ)", colors.lime) end
		if int > 0.004 then sub("Internal", bt.num2(int) .. " L/min", colors.orange) end
		if bt.truthy(l.deepWound) then sub("Deep wound", "yes", colors.red) end
		if l.bone == 2 then sub("Dislocated", "yes", colors.yellow) elseif l.bone == 1 then sub("Fracture", "yes", colors.red) end
		if bt.truthy(l.infected) then sub("Infected", math.floor((l.infection or 0) + 0.5) .. "%", colors.red)
		elseif (l.infection or 0) > 0.5 then sub("Infection", math.floor(l.infection + 0.5) .. "%", colors.yellow) end
		if bt.truthy(l.tourniquet) then sub("Tourniquet", "on", colors.cyan) end
		if bt.truthy(l.splinted) then sub("Splint", "on", colors.cyan) end
		if (l.arrows or 0) > 0 then sub("Arrows", bt.num(l.arrows), colors.yellow) end
		if (l.shrapnel or 0) > 0 then sub("Shrapnel", bt.num(l.shrapnel), colors.yellow) end
		if (l.burn or 0) > 0.5 then sub("Burn", bt.num(l.burn), colors.orange) end
		if (l.frostbite or 0) > 0.5 then sub("Frostbite", bt.num(l.frostbite), colors.lightBlue) end
		local s, m = math.floor((l.skin or 100) + 0.5), math.floor((l.muscle or 100) + 0.5)
		sub("Skin", s .. "%", s < 100 and colors.yellow or colors.lime)
		sub("Muscle", m .. "%", m < 100 and colors.yellow or colors.lime)
	end
	for _, key in ipairs(bt.LIMB_ORDER) do
		if dd.limbs and dd.limbs[key] then limbLine(key, dd.limbs[key]); shown[key] = true end
	end
	local extra = {}
	for key in pairs(dd.limbs or {}) do if not shown[key] then extra[#extra + 1] = key end end
	table.sort(extra)
	for _, key in ipairs(extra) do limbLine(key, dd.limbs[key]) end

	head("Organs")
	shown = {}
	local function organLine(key, o)
		local c, right = nil, nil
		if bt.truthy(o.rem) then right, c = "REMOVED", colors.red
		elseif bt.truthy(o.rup) then right, c = "RUPTURED", colors.red
		else
			local cond = o.cond or 100
			right = math.floor(cond + 0.5) .. "%"
			c = cond >= 90 and colors.lime or (cond >= 50 and colors.yellow or colors.red)
		end
		add({ k = "kv", l = bt.ORGAN_NAMES[key] or key, t = right, c = c })
	end
	for _, key in ipairs(bt.ORGAN_ORDER) do
		if dd.organs and dd.organs[key] then organLine(key, dd.organs[key]); shown[key] = true end
	end
	extra = {}
	for key in pairs(dd.organs or {}) do if not shown[key] then extra[#extra + 1] = key end end
	table.sort(extra)
	for _, key in ipairs(extra) do organLine(key, dd.organs[key]) end
	return out
end

function bt.drawDetail()
	local bar = config.tile.bettertab
	cur_bar = bar
	term.setCursorPos(1, 1); term.setBackgroundColor(bar); term.clearLine()
	ctext(1, bt.sel or "?", contrast(bar), bar)
	local p = bt.detail and bt.detail.p
	if p and p.x then
		ctext(2, usub(string.format("%.1f, %.1f, %.1f", p.x, p.y, p.z), 1, width - 2), colors.yellow, cur_bg)
		local p2 = { n = bt.sel, x = p.x, z = p.z, d = p.d }
		local t = (bt.away(p2) or bt.dim(p.d)) .. (p.hp and (" - HP " .. bt.num(p.hp)) or "")
		ctext(3, usub(t, 1, width - 2), colors.lightGray, cur_bg)
	elseif bt.detail then
		ctext(2, "Player offline?", colors.red, cur_bg)
	end

	local lines = bt.lines()
	bt.rowmap = {}
	local y1, y2 = 5, height - 3
	local vis = y2 - y1 + 1
	bt.dmax = math.max(0, #lines - vis)
	bt.dscroll = math.max(0, math.min(bt.dscroll, bt.dmax))
	for i = 1, vis do
		local ln = lines[bt.dscroll + i]
		if not ln then break end
		local y = y1 + i - 1
		bt.rowmap[y] = ln
		if ln.k == "head" then ctext(y, ln.t, ln.c, cur_bg)
		elseif ln.k == "sep" then put(L, y, string.rep("-", R - L + 1), colors.white, cur_bg) -- белая линия между конечностями
		elseif ln.k == "btn" then btn(L, y, R, y, ln.t, colors.gray)
		elseif ln.k == "limb" then
			put(L, y, usub(ln.l, 1, R - L), bt.openLimbs[ln.limb] and colors.yellow or colors.white, cur_bg)
			local total = -1
			for _, t in ipairs(ln.toks) do total = total + ulen(t[1]) + 1 end
			local x = R - total + 1
			for _, t in ipairs(ln.toks) do put(x, y, t[1], t[2], cur_bg); x = x + ulen(t[1]) + 1 end
		elseif ln.k == "alert" then ctext(y, usub(ln.t, 1, R - L + 1), ln.c, cur_bg)
		elseif ln.k == "kv" then
			put(L, y, usub(ln.l, 1, R - L - ulen(ln.t)), colors.white, cur_bg)
			put(R - ulen(ln.t) + 1, y, ln.t, ln.c, cur_bg)
		elseif ln.k == "meter" then drawMeter(L, R, y, ln.f, ln.t, ln.c)
		else put(L, y, usub(ln.t, 1, R - L + 1), ln.c, cur_bg) end
	end
	if bt.dscroll > 0 then put(width, y1, "^", colors.white, cur_bg) end
	if bt.dscroll < bt.dmax then put(width, y2, "v", colors.white, cur_bg) end
	btn(L, height - 2, R, height - 2, "Back", colors.gray)
	drawHomeButton()
end

function bt.summary(m) -- компактный текст про игрока для ИИ (то же, что на панели BetterTab)
	local p, dd = m.p or {}, m.doomed
	local out = {}
	local head = tostring(m.name or "?")
	if p.x then head = head .. string.format(" at %d,%d,%d %s", math.floor(p.x), math.floor(p.y), math.floor(p.z), bt.dim(p.d))
	else head = head .. " (not online?)" end
	if p.hp then head = head .. ", HP " .. bt.num(p.hp) end
	out[1] = head
	if not config.tab_doomed then out[2] = "Doomed data is switched off in the settings (config doomed on)"; return table.concat(out, "\n") end
	if not m.doomed_ok then out[2] = "Doomed data unavailable (the BetterTab server has no command computer)"; return table.concat(out, "\n") end
	if m.doomed_err then out[2] = "Doomed data error: " .. tostring(m.doomed_err); return table.concat(out, "\n") end
	if not dd then out[2] = "no Doomed data"; return table.concat(out, "\n") end
	local v = dd.v or {}
	local vit = {}
	local function add(k, label, unit) if v[k] then vit[#vit + 1] = label .. " " .. bt.num(v[k]) .. (unit or "") end end
	add("bloodVolume", "blood", "/5 L")
	if v.bleedExt then vit[#vit + 1] = "bleeding " .. bt.num2(v.bleedExt) .. " L/min" end
	if v.bleedInt then vit[#vit + 1] = "internal bleed " .. bt.num2(v.bleedInt) .. " L/min" end
	add("heartRate", "HR", " bpm"); if v.systolicBP then vit[#vit + 1] = "BP " .. bt.num(v.systolicBP) .. "/" .. bt.num(v.diastolicBP) end
	add("spo2", "SpO2", "%"); add("respiration", "resp"); add("bodyTemp", "temp", " C")
	add("consciousness", "consciousness", "%"); add("brain", "brain", "%"); add("pain", "pain")
	add("hunger", "hunger", "%"); add("thirst", "thirst", "%"); add("energy", "energy", "%"); add("stamina", "stamina", "/300"); add("immunity", "immunity", "%")
	for _, mm in ipairs(bt.MISC) do if type(v[mm[1]]) == "number" and v[mm[1]] > 0.05 then vit[#vit + 1] = mm[2]:lower() .. " " .. bt.num(v[mm[1]]) end end
	out[#out + 1] = "vitals: " .. table.concat(vit, ", ")
	local al = {}
	for _, k in ipairs(dd.flags or {}) do al[#al + 1] = bt.FLAGS[k] and bt.FLAGS[k][1] or k end
	if (v.fibrillation or 0) > 0.05 then al[#al + 1] = "fibrillation" end
	if #al > 0 then out[#out + 1] = "ALERTS: " .. table.concat(al, ", ") end
	local dis = {}
	for _, p in ipairs(dd.path or {}) do
		local name = bt.PATH_NAMES[p.id] or p.id
		if (p.load or 0) > 0 then dis[#dis + 1] = name .. (p.sym and (" ILL " .. bt.num(p.load) .. "%") or (" incubating " .. math.floor((p.prog or 0) * 100) .. "%")) end
		if p.imm then dis[#dis + 1] = name .. " (immune)" end
		if p.car then dis[#dis + 1] = name .. " (carrier)" end
	end
	if dd.kuru then dis[#dis + 1] = "Kuru " .. (bt.KURU_STAGES[dd.kuru.stage] or "?") .. " " .. bt.num(dd.kuru.load) .. "%" end
	if dd.rot and ((dd.rot.thr or 0) > 0 or dd.rot.pend) then dis[#dis + 1] = "lung consolidation x" .. (dd.rot.thr or 0) .. (dd.rot.pend and " (more pending)" or "") end
	if dd.ori then dis[#dis + 1] = "Oripathy " .. dd.ori.stage .. ", " .. (dd.ori.crystals or 0) .. " crystals" end
	out[#out + 1] = "diseases: " .. (#dis > 0 and table.concat(dis, "; ") or "none")
	local txs = {}
	for _, e in ipairs({ { "abx", "antibiotics" }, { "av", "antiviral" }, { "ap", "antiparasitic" }, { "is", "immunosuppressants" } }) do
		if dd.tx and dd.tx[e[1]] then txs[#txs + 1] = e[2] .. " " .. bt.mmss(dd.tx[e[1]]) .. " left" end
	end
	if #txs > 0 then out[#out + 1] = "treatment: " .. table.concat(txs, ", ") end
	local inj = {}
	local keys = {}
	for _, k in ipairs(bt.LIMB_ORDER) do if dd.limbs and dd.limbs[k] then keys[#keys + 1] = k end end
	for k in pairs(dd.limbs or {}) do local seen = false for _, x in ipairs(keys) do if x == k then seen = true end end if not seen then keys[#keys + 1] = k end end
	for _, k in ipairs(keys) do
		local l, t = dd.limbs[k], {}
		if bt.truthy(l.dismembered) then t[1] = "LOST"
		else
			if l.bone == 1 then t[#t + 1] = "fracture" elseif l.bone == 2 then t[#t + 1] = "dislocated" end
			if (l.ext or 0) > 0.004 then t[#t + 1] = "bleeding " .. bt.num2(l.ext) .. " L/min" end
			if (l.internalBleed or 0) > 0.004 then t[#t + 1] = "internal bleed " .. bt.num2(l.internalBleed) .. " L/min" end
			if bt.truthy(l.deepWound) then t[#t + 1] = "deep wound" end
			if bt.truthy(l.infected) then t[#t + 1] = "infected " .. bt.num(l.infection or 0) .. "%" elseif (l.infection or 0) > 0.5 then t[#t + 1] = "infection risk " .. bt.num(l.infection) .. "%" end
			if bt.truthy(l.tourniquet) then t[#t + 1] = "tourniquet" end
			if bt.truthy(l.splinted) then t[#t + 1] = "splint" end
			if (l.arrows or 0) > 0 then t[#t + 1] = "arrows " .. bt.num(l.arrows) end
			if (l.shrapnel or 0) > 0 then t[#t + 1] = "shrapnel " .. bt.num(l.shrapnel) end
			if (l.burn or 0) > 0.5 then t[#t + 1] = "burn " .. bt.num(l.burn) end
			local s2, m2 = math.floor((l.skin or 100) + 0.5), math.floor((l.muscle or 100) + 0.5)
			if s2 < 100 or m2 < 100 then t[#t + 1] = "skin " .. s2 .. "/muscle " .. m2 end
		end
		if #t > 0 then inj[#inj + 1] = (bt.LIMB_NAMES[k] or k) .. ": " .. table.concat(t, ", ") end
	end
	out[#out + 1] = "limbs: " .. (#inj > 0 and table.concat(inj, "; ") or "no injuries")
	local org = {}
	for k, o in pairs(dd.organs or {}) do
		if bt.truthy(o.rem) then org[#org + 1] = (bt.ORGAN_NAMES[k] or k) .. " removed"
		elseif bt.truthy(o.rup) then org[#org + 1] = (bt.ORGAN_NAMES[k] or k) .. " ruptured"
		elseif (o.cond or 100) < 90 then org[#org + 1] = (bt.ORGAN_NAMES[k] or k) .. " " .. math.floor((o.cond or 0) + 0.5) .. "%" end
	end
	table.sort(org)
	if #org > 0 then out[#out + 1] = "organs: " .. table.concat(org, ", ") end
	return table.concat(out, "\n")
end

function bt.draw()
	term.setBackgroundColor(cur_bg); term.clear()
	if bt.view == "avatar" then bt.drawAvatarEditor()
	elseif bt.view == "detail" then bt.drawDetail() else bt.drawList() end
end

function bt.wheel(d)
	if bt.view == "avatar" then return end
	if bt.view == "detail" then bt.dscroll = math.max(0, math.min(bt.dmax, bt.dscroll + d))
	else bt.scroll = math.max(0, math.min(math.max(0, #(bt.players or {}) - bt.rows()), bt.scroll + d)) end
end

function bt.click(x, y)
	if bt.view == "avatar" then bt.clickAvatar(x, y); return end
	if bt.view == "detail" then
		if y == height - 2 then
			bt.view, bt.sel, bt.detail = "list", nil, nil
			bt.refresh()
		elseif x == width then -- стрелки прокрутки для касания
			if y <= 6 then bt.dscroll = math.max(0, bt.dscroll - 3)
			elseif y >= height - 4 then bt.dscroll = math.min(bt.dmax, bt.dscroll + 3) end
		else -- нажатие на конечность: развернуть / свернуть подробности
			local ln = bt.rowmap and bt.rowmap[y]
			if ln and ln.toggle == "legend" then bt.showLegend = not bt.showLegend
			elseif ln and ln.limb then bt.openLimbs[ln.limb] = (not bt.openLimbs[ln.limb]) or nil end
		end
		return
	end
	local list, rows = bt.players or {}, bt.rows()
	if y == height - 2 then
		if x <= L + 4 then bt.scroll = math.max(0, bt.scroll - rows)
		elseif x >= R - 4 then bt.scroll = math.min(math.max(0, #list - rows), bt.scroll + rows) end
	elseif y >= 3 and y <= height - 3 and (y - 3) % 4 < 3 then
		local p = list[bt.scroll + math.floor((y - 3) / 4) + 1]
		if p and math.floor((y - 3) / 4) + 1 <= rows then -- нажали на игрока: открываем его панель
			bt.view, bt.sel, bt.detail, bt.dscroll, bt.openLimbs = "detail", p.n, nil, 0, {}
			bt.req("detail", { name = p.n })
		end
	end
end
end

-- === Журнал: аварии и пропавшие устройства ===
-- receiver, main_pc и сервер склада раз в 10 секунд шлют "я жив" (burger_beat) и при фатальной ошибке сообщают о ней (burger_log).
local saved_log = loadData("burger_log.dat")
if type(saved_log) == "table" then
	for _, e in ipairs(saved_log) do if type(e) == "table" and e.msg then table.insert(logs.entries, e) end end
end

local function addLog(kind, who, msg)
	table.insert(logs.entries, 1, { ts = os.date("%H:%M:%S"), kind = kind, who = who, msg = asciiClean(msg) })
	while #logs.entries > 40 do table.remove(logs.entries) end
	if kind ~= "ok" then logs.unread = logs.unread + 1 end
	saveData("burger_log.dat", logs.entries)
	if kind == "fatal" or kind == "down" then beep(true) end
end

function X.bt.onHealth(alarm) -- новая опасность: запись в журнал и сигнал
	if alarm and alarm ~= X.bt.alarm then addLog("warn", "health", alarm); beep() end
	X.bt.alarm = alarm
end

function X.acc.watch() -- в журнал: мы игнорируем сообщения устройств без нашего ключа (частая причина "ничего не работает")
	local st = X.acc.net.stats
	if st.last and (X.acc.warned == nil or os.clock() - X.acc.warned > 600) then
		X.acc.warned = os.clock()
		addLog("warn", "network", "Ignoring devices with another key or none (last: " .. tostring(st.last) .. ")")
	end
end

function ui.log(m, protocol) -- сообщение от другого компьютера
	if type(m) ~= "table" then return end
	local who = tostring(m.who or "?")
	local d = logs.devs[who]
	if not d then
		d = { seen = os.clock() }; logs.devs[who] = d
		if protocol == "burger_beat" then addLog("ok", who, "Connected") end -- чтобы каждое устройство хоть раз появилось в журнале
	end
	if protocol == "burger_beat" then
		logs.lost = false
		if d.down then addLog("ok", who, "Back online") end
		d.seen, d.down, d.msg = os.clock(), false, nil
	elseif m.level == "fatal" then
		local msg = tostring(m.msg or "fatal error")
		if not d.down or d.msg ~= msg then addLog("fatal", who, msg) end -- повторы одной и той же аварии не пишем
		d.down, d.msg = true, msg
	end
	if os_state == "home" or (os_state == "config" and config_tab == 3) then os.queueEvent("redraw_os") end
end

local function checkLogs() -- вызывается из тика: кто перестал подавать сигнал
	local now = os.clock()
	if now - logs.checked < 5 then return end
	logs.checked = now
	local live, silent = 0, {}
	for who, d in pairs(logs.devs) do
		if not d.down then
			if now - d.seen <= 45 then live = live + 1 else silent[#silent + 1] = who end
		end
	end
	if live == 0 and #silent > 0 then
		-- молчат все сразу: скорее всего мы вне зоны связи, а не авария всех компьютеров
		if not logs.lost then logs.lost = true; addLog("down", "*", "No signal from any device (out of range?)") end
		return
	end
	for _, who in ipairs(silent) do
		logs.devs[who].down = true
		addLog("down", who, "Stopped responding")
	end
end

local function drawLogs()
	logs.unread = 0 -- открыли журнал: всё прочитано
	local last = height - 4
	if #logs.entries == 0 then ctext(5, "No alerts. All good!", colors.lightGray, cur_bg) end
	logs.scroll = math.min(logs.scroll, math.max(0, #logs.entries - 1))
	local y, i = 3, 1 + logs.scroll
	while i <= #logs.entries and y <= last do
		local e = logs.entries[i]
		local col = e.kind == "fatal" and colors.red or ((e.kind == "down" or e.kind == "warn") and colors.yellow or colors.lime)
		put(L, y, usub(e.ts .. " " .. e.who, 1, R - L + 1), col, cur_bg)
		y = y + 1
		for n, l in ipairs(wrap(e.msg, R - L)) do
			if n > 2 or y > last then break end
			put(L + 1, y, l, colors.lightGray, cur_bg)
			y = y + 1
		end
		i = i + 1
	end
	btn(L, height - 2, R, height - 2, "Clear logs", colors.red)
end

-- === Экран часов / таймера (открывается нажатием на время в шапке рабочего стола) ===
local function drawClock()
	term.setBackgroundColor(cur_bg); term.clear()
	drawTabs({ "Clock", "Timer" }, config.clock_mode == "timer" and 2 or 1)
	drawHomeButton()
	if config.clock_mode ~= "timer" then
		drawBig(os.date("%H:%M"), 3, colors.white)
		ctext(9, os.date("%H:%M:%S"), colors.lightGray, cur_bg)
		ctext(10, os.date("%A, %d %B"), colors.lightGray, cur_bg)
		ctext(13, "Desktop shows the clock.", colors.gray, cur_bg)
		ctext(14, "Tap Timer to show a timer.", colors.gray, cur_bg)
		return
	end
	local left = timerLeft()
	local col = clock.done and colors.red or (clock.running and colors.lime or (clock.left and colors.yellow or colors.white))
	drawBig(fmtMS(left), 3, col)
	ctext(9, clock.done and "TIME UP!" or (clock.running and "RUNNING" or (clock.left and "PAUSED" or "READY")), col, cur_bg)
	local a, b = pairBoxes(11, 11)
	local adj = clock.running and colors.gray or colors.blue
	btn(a[1], 11, a[3], 11, "-10s", adj); btn(b[1], 11, b[3], 11, "+10s", adj)
	a, b = pairBoxes(13, 13)
	btn(a[1], 13, a[3], 13, "- 1m", adj); btn(b[1], 13, b[3], 13, "+ 1m", adj)
	a, b = pairBoxes(15, 17, true)
	btn(a[1], 15, a[3], 17, clock.running and "Pause" or "Start", clock.running and colors.orange or colors.green)
	btn(b[1], 15, b[3], 17, "Reset", colors.red)
end

-- === Config ===
local function swatchGeom()
	local sw, gs = 2, 1
	if wide then sw, gs = 4, 2 end
	return sw, gs, math.floor((width - (7 * sw + 6 * gs)) / 2) + 1
end
local SW, GS, SX0 = swatchGeom()
local function swatchX(i) return SX0 + ((i - 1) % 7) * (SW + GS) end
local function swatchY(i, y0) return y0 + math.floor((i - 1) / 7) * 2 end

local function drawPalette(y0, current)
	for i, c in ipairs(palette) do
		local px, py = swatchX(i), swatchY(i, y0)
		paintutils.drawFilledBox(px, py, px + SW - 1, py, c)
		if c == current then put(px + (SW - 2) / 2, py, "[]", contrast(c), c) end
	end
end

-- === Config -> System: разделы с крупными кнопками, Sleep / Reboot / Shutdown сверху ===
-- Если не влезает на экран, список листается колёсиком мыши (или стрелками ^ / v в правой колонке).
function X.sysItems()
	local armed = os.clock() < shutdown_armed
	local sleeping = current_state.sleeping
	local tl = { auto = "Text: auto", on = "Text: UTF-8 on", driver = "Text: Driver", off = "Text: Latin only" }
	return {
		{ kind = "head", text = "Account" },
		{ kind = "btn", id = "nick", text = "Nick: " .. (((config.nick or "") ~= "") and config.nick or "not set"), bg = colors.blue },
		{ kind = "btn", id = "netkey", text = X.acc.net.key() ~= "" and ("Net key " .. X.acc.net.tag():sub(2)) or "Network: open", bg = X.acc.net.key() ~= "" and colors.green or colors.gray },
		{ kind = "btn", id = "nettest", text = "Test network", bg = colors.gray },
		{ kind = "btn", id = "myavatar", text = "My avatar", bg = colors.gray },
		{ kind = "head", text = "Power" },
		{ kind = "btn", id = "sleep", text = sleeping and "Wake up" or "Sleep", bg = sleeping and colors.green or colors.red },
		{ kind = "pair", id1 = "reboot", text1 = "Reboot", bg1 = colors.brown,
		id2 = "shutdown", text2 = armed and "Confirm?" or "Shutdown", bg2 = armed and colors.red or colors.gray },
		{ kind = "head", text = "Display" },
		{ kind = "btn", id = "marquee", text = config.scroll_text and "Marquee: moving" or "Marquee: static", bg = config.scroll_text and colors.green or colors.red },
		{ kind = "btn", id = "unicode", text = tl[config.unicode] or tl.auto, bg = ({ on = colors.green, driver = colors.orange, off = colors.gray })[config.unicode] or colors.cyan },
		{ kind = "note", text = uni_on() and "Привет, мир!" or "Privet, mir!" }, -- проверка: так будет выглядеть русский текст
		{ kind = "head", text = "Alot storage" },
		{ kind = "btn", id = "storage", text = config.storage == "rs" and "System: RS Bridge" or "System: ME Bridge (AE2)", bg = config.storage == "rs" and colors.orange or colors.cyan },
		{ kind = "btn", id = "alotmod", text = config.alot_mod and "Mod ID: show" or "Mod ID: hide", bg = config.alot_mod and colors.green or colors.gray },
		{ kind = "head", text = "BetterTab" },
		{ kind = "btn", id = "tabdoomed", text = config.tab_doomed and "Doomed data: on" or "Doomed data: off", bg = config.tab_doomed and colors.green or colors.gray },
		{ kind = "btn", id = "alarm", text = config.health_alarm and "Health alarm: on" or "Health alarm: off", bg = config.health_alarm and colors.green or colors.gray },
		{ kind = "head", text = "B.AI" },
		{ kind = "btn", id = "aiapps", text = config.ai_apps and "AI apps: yes" or "AI apps: off", bg = config.ai_apps and colors.green or colors.gray },
		{ kind = "btn", id = "debug", text = config.debug_text and "Debug bytes: on" or "Debug bytes: off", bg = config.debug_text and colors.green or colors.gray },
	}
end

function X.sysH(it) return (it.kind == "btn" or it.kind == "pair") and 3 or 1 end -- высота пункта (кнопки нечётной высоты: текст точно по центру)
function X.sysGap(it) return it.kind == "head" and 0 or 1 end                      -- пустых строк после пункта

-- Что сейчас видно: пункты с первого по порядку (X.scroll) подряд, пока влезают; и до какого пункта можно листать
function X.sysView()
	local items = X.sysItems()
	local vp1, vp2 = 3, height - 2
	local rows = vp2 - vp1 + 1
	local maxs = math.max(0, #items - 1)
	for s = 0, #items do
		local total = 0
		for i = s + 1, #items do total = total + X.sysH(items[i]) + (i < #items and X.sysGap(items[i]) or 0) end
		if total <= rows then maxs = s; break end
	end
	X.scroll = math.max(0, math.min(X.scroll, maxs))
	local view, y = {}, vp1
	for i = X.scroll + 1, #items do
		local it = items[i]
		local h = X.sysH(it)
		if y + h - 1 > vp2 then break end
		view[#view + 1] = { it = it, y = y }
		y = y + h + X.sysGap(it)
	end
	return view, maxs
end

function X.drawSystem()
	local view, maxs = X.sysView()
	for _, v in ipairs(view) do
		local it, y = v.it, v.y
		if it.kind == "head" then ctext(y, it.text, colors.yellow, cur_bg)
		elseif it.kind == "note" then ctext(y, it.text, colors.lightGray, cur_bg)
		elseif it.kind == "btn" then btn(L, y, R, y + 2, it.text, it.bg)
		else
			local a, b = pairBoxes(y, y + 2)
			btn(a[1], y, a[3], y + 2, it.text1, it.bg1)
			btn(b[1], y, b[3], y + 2, it.text2, it.bg2)
		end
	end
	if X.scroll > 0 then put(width, 3, "^", colors.white, cur_bg) end
	if X.scroll < maxs then put(width, height - 2, "v", colors.white, cur_bg) end
end

function X.sysAct(id)
	if id == "sleep" then send(current_state.sleeping and "wakeup" or "standby")
	elseif id == "reboot" then send("reboot")
	elseif id == "shutdown" then
		if os.clock() < shutdown_armed then send("shutdown"); shutdown_armed = 0
		else shutdown_armed = os.clock() + 3 end -- двойное нажатие, чтобы случайно не выключить базу
	elseif id == "marquee" then config.scroll_text = not config.scroll_text; saveConfig()
	elseif id == "unicode" then
		config.unicode = ({ auto = "on", on = "driver", driver = "off", off = "auto" })[config.unicode] or "auto" -- авто -> UTF-8 (мод) -> Driver -> только латиница
		saveConfig()
	elseif id == "storage" then config.storage = (config.storage == "rs") and "ae2" or "rs"; saveConfig() -- AE2 <-> Refined Storage
	elseif id == "alotmod" then config.alot_mod = not config.alot_mod; saveConfig()
	elseif id == "nick" then
		local v = askInput("Minecraft nick:", nil, config.nick)
		if X.acc.valid(v) then config.nick = v; saveConfig(); X.bt.pushAvatar() end
	elseif id == "netkey" then
		local v = askInput("New network key:", nil, X.acc.net.key())
		if v ~= nil then
			X.acc.net.changeKey(v) -- сообщает остальным устройствам с нашим ключом и меняет у себя
			pcall(rednet.broadcast, { from = os.getComputerID() }, "profile_req") -- подтянуть профиль с устройств с этим же ключом
			ui.pushProfile()
		end
	elseif id == "nettest" then
		local ok, text = X.acc.net.selftest() -- сообщение самому себе через метку ключа
		addLog(ok and "ok" or "warn", "network", (ok and "Test OK: " or "Test FAILED: ") .. text)
	elseif id == "myavatar" then X.bt.openAvatar()
	elseif id == "tabdoomed" then config.tab_doomed = not config.tab_doomed; saveConfig(); X.bt.detail = nil; X.bt.refresh()
	elseif id == "alarm" then config.health_alarm = not config.health_alarm; saveConfig()
	elseif id == "aiapps" then config.ai_apps = not config.ai_apps; saveConfig()
	elseif id == "debug" then config.debug_text = not config.debug_text; saveConfig() end
end

function X.clickSystem(x, y)
	local view, maxs = X.sysView()
	if x == width then -- стрелки прокрутки для касания
		if y <= 4 then X.scroll = math.max(0, X.scroll - 2)
		elseif y >= height - 3 then X.scroll = math.min(maxs, X.scroll + 2) end
		return
	end
	for _, v in ipairs(view) do
		local it = v.it
		if y >= v.y and y <= v.y + 2 then
			if it.kind == "btn" and x >= L and x <= R then X.sysAct(it.id); return
			elseif it.kind == "pair" then
				local k = pairSide(x, y, v.y, v.y + 2)
				if k == 1 then X.sysAct(it.id1) elseif k == 2 then X.sysAct(it.id2) end
				return
			end
		end
	end
end

local function drawConfig()
	term.setBackgroundColor(cur_bg); term.clear()
	drawTabs({ "Colors", "System", "Logs" }, config_tab)
	drawHomeButton()

	if config_tab == 1 then
		local app = APPS[config_app]
		local is_desk = app == "desktop"
		local tile = is_desk and config.btn_color or config.tile[app]
		btn(L, 3, L + 4, 5, "<", colors.gray)
		btn(R - 4, 3, R, 5, ">", colors.gray)
		btn(L + 6, 3, R - 6, 5, APP_NAMES[app], tile)
		ctext(7, "Background", colors.yellow, cur_bg); drawPalette(8, config.bg[app])
		ctext(12, is_desk and "Header color" or "Button color", colors.yellow, cur_bg); drawPalette(13, tile)
	elseif config_tab == 3 then
		drawLogs()
	else
		X.drawSystem()
	end
end

local app_of = { home = "desktop", clock = "desktop", burgerfy = "burgerfy", meatshow = "meatshow", bai = "bai", bai_load = "bai", alot = "alot", bettertab = "bettertab", config = "config" }

local function redraw()
	cur_bg = config.bg[app_of[os_state]] or colors.black
	cur_bar = nil
	if ui.ext[os_state] then ui.ext[os_state].draw()
	elseif os_state == "burgerfy" then ({ drawRemote, drawSearch, drawPlaylist, drawQueue })[tab]()
	else ({ welcome = drawWelcome, home = drawHome, clock = drawClock, meatshow = drawMeatShow, config = drawConfig, bai = drawBAI, bai_load = drawBAILoad, alot = drawAlot, bettertab = function() X.bt.draw() end })[os_state]() end
	if opts.margin then opts.margin(cur_bar or cur_bg, cur_bg) end
end

-- === Приём состояния (вызывает remote.lua / main_pc.lua) ===
function ui.sync(message) -- состояние музыкальной системы ("music_sync")
	local c = current_state
	c.link_at = os.clock() -- когда последний раз слышали главный ПК
	c.playing, c.now_playing, c.queue = message.playing, message.now_playing, message.queue or {}
	c.looping, c.volume, c.sleeping = message.looping or 0, message.volume or 1.5, message.sleeping or false
	c.loading, c.err = message.loading, message.err
	c.err_kind, c.err_text = message.err_kind, message.err_text -- почему не загрузился трек (слишком длинное видео и т.п.)
	c.paused, c.pause_pos, c.t0, c.dur = message.paused, message.pause_pos, message.t0, message.dur
	if message.default_playlist then
		c.default_playlist = message.default_playlist
		saveLocalPlaylist()
	end
	if not in_search_result and not selected and (os_state == "burgerfy" or os_state == "config") then os.queueEvent("redraw_os") end
end

function ui.meat(message) -- состояние MeatShow ("meatshow_state"): общее и по каждому экрану отдельно
	if message.id then
		local sc = meat_screens[message.id] or {}
		sc.who, sc.gpu, sc.mode, sc.image = tostring(message.who or ("#" .. message.id)), message.gpu, message.mode, message.image
		sc.images, sc.scale = message.images or sc.images, message.scale
		meat_screens[message.id] = sc
	end
	if message.err then meat_note = { text = tostring(message.who or "screen") .. ": " .. tostring(message.err), t = os.clock() } end
	show_mode = message.mode or show_mode
	meat_image, meat_count = message.image, message.count or 0
	meat_scale = message.scale or meat_scale
	if os_state == "meatshow" then os.queueEvent("redraw_os") end
end

function ui.net(m, protocol) -- сообщение из сети для интерфейса
	if type(m) ~= "table" then return end
	local h = ({ music_sync = ui.sync, meatshow_state = ui.meat, alot_res = ui.alot, tab_res = ui.tab,
		profile_sync = ui.profile, profile_req = ui.profileReq })[protocol]
	for state, app in pairs(ui.ext) do
		if app.net(m, protocol) then
			if os_state == state then os.queueEvent("redraw_os") end
			return
		end
	end
	if h then h(m)
	elseif protocol == "burger_log" or protocol == "burger_beat" then ui.log(m, protocol) end
end

local function executeSearch(query)
	if not query or query == "" then return end
	query = tostring(query); last_search = query
	addQueryToHistory(query, query)
	is_searching, search_results, search_error, find_scroll = true, nil, false, 0
	redraw()
	local response = http.get({ url = net.API .. "&search=" .. textutils.urlEncode(query), binary = true })
	is_searching = false
	if response then
		search_results = ai.decode(response.readAll())
		response.close()
		if search_results then
			for _, r in ipairs(search_results) do
				r.name, r.artist = asciiClean(r.name), asciiClean(cleanArtist(r.artist))
				for _, it in ipairs(r.playlist_items or {}) do it.name, it.artist = asciiClean(it.name), asciiClean(cleanArtist(it.artist)) end
			end
			if search_results[1] and search_results[1].name and history[1] and history[1].query == query then
				history[1].name = tostring(search_results[1].name)
				saveHistory()
			end
		end
	end
	search_error = search_results == nil
	os.queueEvent("redraw_os")
end

-- === Громкость: точный ввод ===
local function setVolFromX(x) -- клик/перетаскивание по ползунку -> точный процент
	local p = math.floor((x - VOL_BAR.x1) / (VOL_BAR.x2 - VOL_BAR.x1) * 100 + 0.5)
	send("vol_set", { pct = math.max(0, math.min(100, p)) })
end

local function startHold(dir) -- "-" / "+": один шаг сразу, при удержании проценты бегут (с ускорением)
	send(dir > 0 and "vol_up" or "vol_down", { step = 1 })
	hold = { dir = dir, n = 0 }
	hold_timer = os.startTimer(0.35)
end

-- === Клики ===
local function clickSearch(x, y)
	if not in_search_result then
		if y >= 3 and y <= 5 then
			last_search, search_results, find_scroll = nil, nil, 0
			paintutils.drawFilledBox(L, 3, R, 5, colors.black)
			local input = X.readLine(L + 1, 4, R - L - 1)
			if input and #input > 0 then executeSearch(input) end
		elseif y == 7 then
			search_results, last_search, is_searching, search_error, find_scroll = nil, nil, false, false, 0
		elseif search_results then
			for i = 1, math.min(#search_results - find_scroll, max_results) do
				local row = 9 + (i - 1) * 2
				if y == row or y == row + 1 then in_search_result, clicked_result = true, i + find_scroll end
			end
		else
			for i = 1, math.min(#history - find_scroll, hist_rows) do
				if y == 9 + i then executeSearch(history[i + find_scroll].query); break end
			end
		end
	else
		local idx = dialogIndex(y, 5)
		local acts = { "play_now", "play_next", "add_queue", "add_to_playlist" }
		if idx and acts[idx] then send(acts[idx], { item = search_results[clicked_result] }) end
		if idx then in_search_result = false end
	end
end

local function clickList(x, y)
	local list = getList()
	if not selected then
		if tab == 4 and y == 3 and x >= R - 4 then send("clear_queue"); return end
		if tab == 3 and y == 3 and x >= R - 6 then send("shuffle_playlist"); return end
		for i = 1, visible_slots do
			local row = 5 + (i - 1) * 2
			local k = i + scrolls[tab]
			if list[k] and (y == row or y == row + 1) then selected = { i = k, it = list[k] }; break end
		end
	else
		local acts = tab == 3 and { "play_now", "play_playlist", "add_queue", "play_next", "remove_from_playlist" } or { "queue_play", "remove_from_queue" }
		local idx = dialogIndex(y, #acts + 1)
		if idx then
			if idx <= #acts then send(acts[idx], { index = selected.i, item = selected.it }) end -- main_pc сверит номер по id
			selected = nil
		end
	end
end

local function clickRemote(x, y)
	local c = current_state
	if c.sleeping then
		if y >= 9 and y <= 11 then send("wakeup") end
		return
	end
	if y == RR.prog then
		if c.dur and c.dur > 0 then send("seek_to", { pos = (x - L) / (R - L) * c.dur }) end -- нажатие на полосу = перемотка
	elseif y == RR.seek then
		for _, b in ipairs(seekBoxes()) do
			if x >= b[1] and x <= b[2] then send("seek", { delta = b[4] }) end
		end
	elseif y >= RR.play1 and y <= RR.play2 then
		local k = pairSide(x, y, RR.play1, RR.play2)
		if k == 1 then send("toggle") elseif k == 2 then send("pause") end
	elseif y >= RR.pair1 and y <= RR.pair2 then
		local k = pairSide(x, y, RR.pair1, RR.pair2)
		if k == 1 then send("skip") elseif k == 2 then send("loop") end
	elseif y == RR.vol then
		if x >= L and x <= L + 4 then startHold(-1)
		elseif x >= R - 4 and x <= R then startHold(1)
		elseif x >= VOL_BAR.x1 and x <= VOL_BAR.x2 then dragging_vol = true; setVolFromX(x) end
	end
end

local function clickBurgerfy(x, y)
	if y == 1 then
		tab = tabAt(x, #burgerfy_tabs)
		in_search_result, selected = false, nil
		scroll_offset, playlist_scroll_offset = 0, 0
	elseif tab == 1 then clickRemote(x, y)
	elseif tab == 2 then clickSearch(x, y)
	else clickList(x, y) end
end

local function palettePick(x, y, y0, kind)
	local app = APPS[config_app]
	for i, c in ipairs(palette) do
		local px, py = swatchX(i), swatchY(i, y0)
		if x >= px and x <= px + SW - 1 and y == py then
			if kind == "bg" then
				config.bg[app] = c
				if app == "desktop" and config.btn_color == c then config.btn_color = (c == colors.white) and colors.black or colors.white end
			elseif app == "desktop" then
				config.btn_color = c
				if config.bg.desktop == c then config.bg.desktop = (c == colors.black) and colors.white or colors.black end
			else
				config.tile[app] = c
			end
			saveConfig()
			return
		end
	end
end

local function clickConfig(x, y)
	if y == 1 then config_tab = tabAt(x, 3); X.scroll = 0; return end
	if config_tab == 1 then
		if y >= 3 and y <= 5 then
			if x <= L + 4 then config_app = (config_app - 2) % #APPS + 1
			elseif x >= R - 4 then config_app = config_app % #APPS + 1 end
		else
			palettePick(x, y, 8, "bg")
			palettePick(x, y, 13, "tile")
		end
	elseif config_tab == 3 then
		if y == height - 2 then
			logs.entries, logs.scroll = {}, 0
			saveData("burger_log.dat", logs.entries)
		end
	else X.clickSystem(x, y)
	end
end

local function clickClock(x, y)
	if y == 1 then
		config.clock_mode = (tabAt(x, 2) == 2) and "timer" or "clock"
		saveConfig()
	elseif config.clock_mode == "timer" then
		local k = pairSide(x, y, 11, 11)
		if k then timerAdjust(k == 1 and -10 or 10) end
		k = pairSide(x, y, 13, 13)
		if k then timerAdjust(k == 1 and -60 or 60) end
		k = pairSide(x, y, 15, 17, true)
		if k == 1 then timerToggle() elseif k == 2 then timerReset() end
	end
end

local function clickMeat(x, y)
	if y == 1 then
		meat_tab, meat_sel, meat_pick = tabAt(x, 2), nil, false
		meatSend({ command = "get_state" }) -- заодно обновляем список экранов
		return
	end
	if meat_tab == 2 then
		if meat_pick then
			if y == height - 2 then meat_pick = false; return end
			local sc = meat_screens[meat_sel]
			for i = 1, height - 7 do
				if y == 4 + i then
					local nm = sc and sc.images and sc.images[i + meat_scroll]
					if nm then
						meatSend({ command = "set_mode", mode = 1, target = meat_sel }) -- выбранная картинка показывается статично
						meatSend({ command = "show_image", image = nm, target = meat_sel })
						meat_pick, meat_sel = false, nil
					end
					break
				end
			end
			return
		end
		if meat_sel then
			local idx = dialogIndex(y, #MS.opts)
			local sc = meat_screens[meat_sel]
			if idx == 1 then meat_pick, meat_scroll = true, 0
			elseif idx == 2 then meatSend({ command = "next_image", target = meat_sel }); meat_sel = nil
			elseif idx == 3 then meatSend({ command = "prev_image", target = meat_sel }); meat_sel = nil
			elseif idx == 4 then meatSend({ command = "set_mode", mode = ((sc and sc.mode or 1) % 3) + 1, target = meat_sel }); meat_sel = nil
			elseif idx == 5 then meat_sel = nil end
			return
		end
		for i, e in ipairs(MS.list()) do
			local y0 = 3 + (i - 1) * 3
			if y0 + 1 <= height - 4 and y >= y0 and y <= y0 + 1 then meat_sel = e.id end
		end
		return
	end
	if y >= MR.cyc1 and y <= MR.cyc2 then
		show_mode = (show_mode % 3) + 1
		meatSend({ command = "set_mode", mode = show_mode })
		return
	end
	local k = pairSide(x, y, MR.pair1, MR.pair2)
	if k == 1 then meatSend({ command = "prev_image" })
	elseif k == 2 then meatSend({ command = "next_image" })
	elseif y >= MR.sc1 and y <= MR.sc2 and (x <= L + 4 or x >= R - 4) then
		local new = math.max(0.5, math.min(5, (meat_scale or 1) + ((x <= L + 4) and -0.5 or 0.5)))
		meat_scale = new -- сразу показываем; receiver подтвердит и запомнит
		meatSend({ command = "set_scale", scale = new })
	end
end

local function handleClick(x, y)
	hold, dragging_vol = nil, false
	if os_state ~= "welcome" and os_state ~= "home" and y == height and x >= HOME_X1 and x <= HOME_X1 + 7 then
		os_state = "home"
		in_search_result, selected = false, nil
	elseif os_state == "welcome" then os_state = "home"
	elseif os_state == "home" then
		if y == height and X.mini() then
			if x <= L + 3 then send((current_state.playing or current_state.paused) and "pause" or "toggle")
			elseif x >= R - 3 then send("skip")
			else os_state, tab = "burgerfy", 1 end
		elseif y == 1 and X.bt.alarm and x > 7 and x < width - 8 then -- тревога в шапке: открыть свои показатели
			os_state = "bettertab"; X.bt.open(); X.bt.openSelf()
		elseif y == 1 and logs.unread > 0 and x >= width - 8 then os_state, config_tab = "config", 3 -- журнал
		elseif y == 1 and x <= 12 then os_state = "clock" -- нажатие на время в шапке
		else
			for _, it in ipairs(home_items) do
				if x >= it.x1 and x <= it.x2 and y >= it.y1 and y <= it.y2 then
					os_state, tab, config_tab, ai.tab = it.state, 1, 1, 1; X.scroll = 0
					scroll_offset, playlist_scroll_offset = 0, 0
					if it.state == "bai" then os_state, ai.load_start = "bai_load", os.clock() end -- сначала экран загрузки
					if it.state == "meatshow" then meat_sel, meat_pick = nil, false; meatSend({ command = "get_state" }) end -- узнать реальное состояние экранов
					if it.state == "alot" then alot.open() end
					if it.state == "bettertab" then X.bt.open() end
					if ui.ext[it.state] then ui.ext[it.state].open() end
					break
				end
			end
		end
	elseif ui.ext[os_state] then ui.ext[os_state].click(x, y)
	elseif os_state == "clock" then clickClock(x, y)
	elseif os_state == "burgerfy" then clickBurgerfy(x, y)
	elseif os_state == "meatshow" then clickMeat(x, y)
	elseif os_state == "bai" then ai.click(x, y)
	elseif os_state == "alot" then alot.click(x, y)
	elseif os_state == "bettertab" then X.bt.click(x, y)
	elseif os_state == "config" then clickConfig(x, y) end
end

function ui.run()
	X.setup() -- первый запуск: ключ сети и ник
	redraw()
	send("get_state") -- сразу узнать, что играет, и получить плейлист
	ui.started = os.clock()
	local ticker = os.startTimer(0.25)
	local function onEvent(event, p1, p2, p3)
		if event == "redraw_os" then redraw()
		elseif event == "timer" and p1 == ticker then
			if config.scroll_text then
				tick_counter = tick_counter + 1
				scroll_offset = scroll_offset + 1
				if tick_counter % 2 == 0 then playlist_scroll_offset = playlist_scroll_offset + 1 end
			end
			if os_state == "bai_load" and os.clock() - ai.load_start >= 1.2 then os_state = "bai" end
			if ai.pending and os.clock() - ai.pending_since > ai.timeout() then ai.fail("Timeout: no reply") end
			checkLogs()
			X.acc.watch()
			if os_state == "bettertab" then X.bt.tick() end
			X.bt.watch()
			if ai.cmd_rid and os.clock() - (ai.cmd_at or 0) > 8 then ai.cmdResult({ ok = false, err = "no answer from the " .. (ai.cmd_what or "storage computer") }) end
			if os_state == "alot" then
				if alot.loading and os.clock() - alot.req_at > 6 then alot.loading, alot.err = false, "No answer from the storage computer" end
				if alot.need and os.clock() - alot.req_at > 0.35 then alot.need = false; alot.refresh()
				elseif not alot.loading and alot.sel == nil and os.clock() - alot.req_at > 15 then alot.refresh() end -- автообновление
			end
			if clock.running and timerLeft() <= 0 then -- таймер сработал (в любом приложении)
				clock.running, clock.left, clock.done = false, 0, true
				beep()
			end
			redraw()
			ticker = os.startTimer(0.25)
		elseif event == "timer" and p1 == hold_timer then
			if hold and hold.n < 250 then -- предохранитель, если mouse_up потерялся
				hold.n = hold.n + 1
				send(hold.dir > 0 and "vol_up" or "vol_down", { step = hold.n < 6 and 1 or (hold.n < 16 and 2 or 4) })
				hold_timer = os.startTimer(0.08)
			end
		elseif event == "mouse_up" then hold, dragging_vol = nil, false
		elseif event == "mouse_drag" and dragging_vol then setVolFromX(p2)
		elseif event == "mouse_scroll" and ui.ext[os_state] then ui.ext[os_state].scroll(p1); redraw()
		elseif event == "mouse_scroll" and os_state == "meatshow" and meat_tab == 2 and meat_pick then
			meat_scroll = math.max(0, meat_scroll + p1)
			redraw()
		elseif event == "mouse_scroll" and os_state == "config" and config_tab == 2 then
			local _, maxs = X.sysView()
			X.scroll = math.max(0, math.min(maxs, X.scroll + (p1 > 0 and 1 or -1)))
			redraw()
		elseif event == "mouse_scroll" and os_state == "config" and config_tab == 3 then
			logs.scroll = math.max(0, math.min(math.max(0, #logs.entries - 1), logs.scroll + p1))
			redraw()
		elseif event == "mouse_scroll" and os_state == "alot" and alot.tab < 3 and not alot.sel then
			alot.scroll = math.min(math.max(0, alot.total - alot.vis()), math.max(0, alot.scroll + p1 * 3))
			alot.need = true
			redraw()
		elseif event == "mouse_scroll" and os_state == "alot" and alot.tab == 4 then
			alot.chest_top = math.max(0, (alot.chest_top or 0) + p1)
			redraw()
		elseif event == "mouse_scroll" and os_state == "bettertab" then
			X.bt.wheel(p1)
			redraw()
		elseif event == "mouse_scroll" and os_state == "bai" and ai.tab == 1 then
			ai.scroll = math.max(0, ai.scroll + (p1 < 0 and 3 or -3)) -- вверх = старые сообщения
			redraw()
		elseif event == "mouse_scroll" and os_state == "burgerfy" and tab == 1 and not current_state.sleeping then
			send(p1 < 0 and "vol_up" or "vol_down", { step = WHEEL_STEP }) -- колёсико: вверх = громче
		elseif event == "mouse_scroll" and os_state == "burgerfy" and tab == 2 and not in_search_result then
			local total = search_results and #search_results or #history
			local vis = search_results and max_results or hist_rows
			find_scroll = math.min(math.max(0, total - vis), math.max(0, find_scroll + p1))
			redraw()
		elseif event == "mouse_scroll" and os_state == "burgerfy" and (tab == 3 or tab == 4) then
			local max_scroll = math.max(0, #getList() - visible_slots)
			scrolls[tab] = math.min(max_scroll, math.max(0, scrolls[tab] + p1))
			redraw()
		elseif event == "mouse_click" and p1 == 1 then
			handleClick(p2, p3)
			redraw()
			-- read() и http.get выше "съедают" события, в т.ч. наш таймер: перезапускаем его
			ticker = os.startTimer(0.25)
		end
	end
	local function uiLoop()
		local last_err
		while true do
			local event, p1, p2, p3 = pull()
			local ok, err = pcall(onEvent, event, p1, p2, p3)
			if not ok then
				if err == "Terminated" then error(err, 0) end
				if tostring(err) ~= last_err then -- одна и та же ошибка не забивает журнал и не выкидывает на стол по кругу
					last_err = tostring(err)
					os_state, selected, in_search_result = "home", nil, false
					addLog("warn", "ui", last_err)
				end
				pcall(redraw)
				ticker = os.startTimer(0.25)
			end
		end
	end
	local function aiLoop()
		while true do
			local event, url, a, b = os.pullEvent()
			if (event == "http_success" or event == "http_failure") and ai.pending and url == ai.pending then
				local ok, err = pcall(ai.onResponse, event == "http_success", event == "http_failure" and a or nil, event == "http_success" and a or b)
				if not ok then ai.cq, ai.pending = nil, nil; ai.add("err", tostring(err)) end
				os.queueEvent("redraw_os")
			end
		end
	end
	parallel.waitForAny(uiLoop, aiLoop)
end

return ui
end