-- RECEIVER: музыка (колонки) + MeatShow (мониторы) в одной программе.
-- Колонки и мониторы по отдельности необязательны, но хоть что-то из них должно быть.
-- Сеть игрока: тот же ключ, что на телефоне и главном ПК (спросит один раз при первом запуске)
local net_ok, net = pcall(require, "burgernet") -- если файла нет, работаем в открытой сети, а не падаем
if net_ok then net.ensure() else print("burgernet.lua not found: open network mode"); sleep(2) end

local api_base_url = "https://ipod-2to6magyna-uc.a.run.app/"
local version = "2.1"
local images_dir = "Things"   -- сюда СКАЧИВАЮТСЯ картинки с телефона; искать же картинки можно в нескольких папках (см. imageDirs)
local config_file = "meatshow_config.dat" -- здесь запоминается масштаб (меняется с телефона / главного ПК)
local monitor_scale = 1       -- масштаб текста мониторов (0.5 = мельче, 5 = крупнее)
if fs.exists(config_file) then
	local f = io.open(config_file, "r")
	if f then
		local t = textutils.unserialise(f:read("*a")); f:close()
		if type(t) == "table" and tonumber(t.scale) and t.scale >= 0.5 and t.scale <= 5 then monitor_scale = t.scale end
	end
end

local speakers = { peripheral.find("speaker") }
local monitors = { peripheral.find("monitor") }

-- DirectGPU (необязательный аддон): картинки в полном RGB. Без него всё работает через обычные мониторы.
local gpu, gdisp = nil, nil
local function detectGpu() -- (пере)определить DirectGPU: блок можно убирать и ставить на ходу
	local g = peripheral.find("directgpu")
	if g then
		local ok, d = pcall(g.autoDetectAndCreateDisplay)
		if ok and type(d) == "number" then gpu, gdisp = g, d; return end
	end
	gpu, gdisp = nil, nil
end
detectGpu()
local has_screen = #monitors > 0 or gpu ~= nil

if #speakers == 0 and not has_screen then
	error("No speakers or monitors attached to this receiver computer.", 0)
end

-- Открываем ВСЕ модемы (проводной для периферии не мешает беспроводному)
local modem_ok = false
peripheral.find("modem", function(name) rednet.open(name); modem_ok = true end)
if not modem_ok then
	error("No modem attached. Please attach a wired or wireless modem.", 0)
end

if has_screen and not fs.exists(images_dir) then fs.makeDir(images_dir) end
for _, m in ipairs(monitors) do m.setTextScale(monitor_scale) end

-- === Общее состояние ===
local playing, now_playing, seq, volume, sleeping = false, nil, 0, 1.5, false
local BPS = 6000                  -- DFPWM 48 кГц: 6000 байт = 1 секунда
local lat = 0.3                  -- сколько секунд уходит от выравнивания до первого звука; подстраивается сама
local track = nil                -- скачанный трек { seq, data, pos }; хранится целиком, чтобы работали пауза и перемотка
local t0, resync = nil, false    -- t0: "виртуальный старт" трека от main_pc (мс); resync: перемотка/пауза -> сверить позицию
local show_mode = 1                    -- 1: статично, 2: раз в минуту, 3: раз в 5 сек
local intervals = { [2] = 60, [3] = 5 }
local current_image, images, ready = nil, {}, true

-- Пауза в работе, чтобы Lua не "зависал" на долгом расчёте ("Too long without yielding")
local function yield() os.queueEvent("receiver_yield"); os.pullEvent("receiver_yield") end

local function status(...)
	term.clear(); term.setCursorPos(1, 1)
	for _, line in ipairs({ ... }) do print(line) end
end

local function stopSpeakers()
	for _, sp in ipairs(speakers) do sp.stop() end
end

-- === MeatShow ===
-- Палитра CC по умолчанию (для перевода .nfp в RGB на DirectGPU)
local RGB = {
	[colors.white] = { 240, 240, 240 }, [colors.orange] = { 242, 178, 51 }, [colors.magenta] = { 229, 127, 216 }, [colors.lightBlue] = { 153, 178, 242 },
	[colors.yellow] = { 222, 222, 108 }, [colors.lime] = { 127, 204, 25 }, [colors.pink] = { 242, 178, 204 }, [colors.gray] = { 76, 76, 76 },
	[colors.lightGray] = { 153, 153, 153 }, [colors.cyan] = { 76, 153, 178 }, [colors.purple] = { 178, 102, 229 }, [colors.blue] = { 51, 102, 204 },
	[colors.brown] = { 127, 102, 76 }, [colors.green] = { 87, 166, 78 }, [colors.red] = { 204, 76, 76 }, [colors.black] = { 17, 17, 17 },
}
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64(data) -- DirectGPU принимает JPEG в Base64
	local out = {}
	for i = 1, #data, 3 do
		local a, b, c = data:byte(i, i + 2)
		local n = a * 65536 + (b or 0) * 256 + (c or 0)
		local c1, c2, c3, c4 = math.floor(n / 262144) % 64, math.floor(n / 4096) % 64, math.floor(n / 64) % 64, n % 64
		out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1) .. (b and B64:sub(c3 + 1, c3 + 1) or "=") .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
		if #out % 3000 == 0 then yield() end
	end
	return table.concat(out)
end

-- Папки с картинками: things / Things / downloads / pictures / images (регистр не важен), в корне компьютера
-- и на подключённых дисках (disk, disk2...). Просто положи туда .nfp (а с DirectGPU ещё и .jpg).
local IMAGE_FOLDERS = { things = true, downloads = true, pictures = true, images = true }
local function imageDirs()
	local dirs, seen = {}, {}
	local function scanRoot(root)
		for _, name in ipairs(fs.list(root)) do
			local path = fs.combine(root, name)
			if IMAGE_FOLDERS[name:lower()] and fs.isDir(path) and not seen[path] then seen[path] = true; dirs[#dirs + 1] = path end
		end
	end
	scanRoot("")
	for _, name in ipairs(fs.list("")) do
		if name:match("^disk%d*$") and fs.isDir(name) then scanRoot(name) end
	end
	return dirs
end

local skipped_jpg = 0 -- сколько .jpg найдено, но не показано (нет DirectGPU)
local function scanImages()
	local list = {}
	skipped_jpg = 0
	for _, dir in ipairs(imageDirs()) do
		for _, f in ipairs(fs.list(dir)) do
			local ext = f:lower():match("%.(%w+)$")
			if not fs.isDir(fs.combine(dir, f)) then
				if ext == "nfp" or (gpu and (ext == "jpg" or ext == "jpeg")) then list[#list + 1] = fs.combine(dir, f)
				elseif ext == "jpg" or ext == "jpeg" then skipped_jpg = skipped_jpg + 1 end
			end
		end
	end
	table.sort(list)
	return list
end

-- Найти картинку по имени среди всех папок (телефон присылает только имя файла)
local function findImage(name)
	if fs.exists(name) and not fs.isDir(name) then return name end
	for _, dir in ipairs(imageDirs()) do
		local path = fs.combine(dir, fs.getName(name))
		if fs.exists(path) then return path end
	end
	return fs.combine(images_dir, fs.getName(name))
end

local function gpuText(text, r_, g_, b_)
	gpu.clear(gdisp, 0, 0, 0)
	gpu.drawText(gdisp, text, 10, 10, r_, g_, b_, "Arial", 16, "plain")
	gpu.updateDisplay(gdisp)
end

-- Картинка на DirectGPU: .nfp растягивается целыми клетками по размеру экрана, .jpg выводится во весь экран
local function renderGPU(filename, msg)
	local ok = false
	local info = gpu.getDisplayInfo(gdisp)
	local pw, ph = info.pixelWidth or 164, info.pixelHeight or 164
	gpu.clear(gdisp, 0, 0, 0)
	if filename and fs.exists(filename) then
		local ext = filename:lower():match("%.(%w+)$")
		if ext == "nfp" then
			local img = paintutils.loadImage(filename)
			if img then
				local iw, ih = 0, #img
				for _, row in ipairs(img) do iw = math.max(iw, #row) end
				local cs = math.max(1, math.floor(math.min(pw / iw, ph / ih)))
				local ox, oy = math.floor((pw - iw * cs) / 2), math.floor((ph - ih * cs) / 2)
				for y, row in ipairs(img) do
					local x = 1
					while x <= iw do
						local c = row[x]
						local x2 = x
						while x2 < iw and row[x2 + 1] == c do x2 = x2 + 1 end -- одинаковые клетки подряд рисуем одним прямоугольником
						local rgb = c and RGB[c]
						if rgb then gpu.fillRect(gdisp, ox + (x - 1) * cs, oy + (y - 1) * cs, (x2 - x + 1) * cs, cs, rgb[1], rgb[2], rgb[3]) end
						x = x2 + 1
					end
				end
				ok = true
			end
		elseif ext == "jpg" or ext == "jpeg" then
			local f = fs.open(filename, "rb")
			if f then
				local data = f.readAll(); f.close()
				ok = pcall(gpu.loadJPEGFullscreen, gdisp, b64(data))
			end
		end
	end
	if not ok then gpu.drawText(gdisp, msg, 10, 10, 255, 80, 80, "Arial", 14, "plain") end
	gpu.updateDisplay(gdisp)
end

local function drawReady()
	ready = true
	if gpu and not pcall(gpuText, "MeatShow Ready", 255, 220, 60) then gpu, gdisp = nil, nil end
	for _, m in ipairs(monitors) do
		m.setBackgroundColor(colors.black); m.clear()
		m.setCursorPos(2, 2); m.setTextColor(colors.yellow); m.write("MeatShow Ready")
	end
end

local function renderImage(filename)
	current_image, ready = filename, false
	if sleeping then return end
	local ext = filename and filename:lower():match("%.(%w+)$")
	local img = ext == "nfp" and fs.exists(filename) and paintutils.loadImage(filename)
	local msg = filename and ((ext == "nfp" or not fs.exists(filename)) and ("Missing: " .. filename) or ("Needs DirectGPU: " .. filename)) or (skipped_jpg > 0 and ("Found " .. skipped_jpg .. " jpg: needs DirectGPU") or ("No images in " .. images_dir .. " / downloads"))
	if gpu then
		if pcall(renderGPU, filename, msg) then return end
		gpu, gdisp = nil, nil -- видеокарта пропала: дальше рисуем на обычных мониторах
	end
	for _, m in ipairs(monitors) do
		-- у монитора нет drawImage: перенаправляем term на монитор и рисуем через paintutils
		local old = term.redirect(m)
		term.setBackgroundColor(colors.black); term.clear()
		local ok = img and pcall(paintutils.drawImage, img, 1, 1)
		if not ok then term.setCursorPos(2, 2); term.setTextColor(colors.red); term.write(msg) end
		term.redirect(old)
	end
end

local function blankMonitors()
	if gpu then pcall(function() gpu.clear(gdisp, 0, 0, 0); gpu.updateDisplay(gdisp) end) end
	for _, m in ipairs(monitors) do m.setBackgroundColor(colors.black); m.clear() end
end

local function restoreMonitors()
	if ready then drawReady() else renderImage(current_image) end
end

local function nextImage(step)
	step = step or 1
	images = scanImages()
	if #images == 0 then return renderImage(nil) end
	local idx = 0
	for i, f in ipairs(images) do if f == current_image then idx = i; break end end
	if idx == 0 and step < 0 then idx = 1 end
	renderImage(images[(idx - 1 + step) % #images + 1])
end

local my_id = os.getComputerID()
local who = os.getComputerLabel() or ("screen #" .. my_id)

local function broadcastShowState(extra)
	local list = scanImages()
	local names = {}
	for i = 1, math.min(#list, 40) do names[i] = fs.getName(list[i]) end
	local msg = {
		id = my_id, who = who, gpu = gpu ~= nil, images = names,
		mode = show_mode,
		image = current_image and fs.getName(current_image) or nil,
		count = #list,
		scale = monitor_scale
	}
	for k, v in pairs(extra or {}) do msg[k] = v end
	rednet.broadcast(msg, "meatshow_state")
end

-- Скачать картинку по ссылке в папку Things (нужен DirectGPU: показываются JPEG). Возвращает текст ошибки или nil.
local function fetchImage(m)
	local name = (tostring(m.name or "image.jpg"):gsub("[^%w_%.%-]", "_"))
	local ext = name:lower():match("%.(%w+)$")
	if not gpu then return "this screen needs DirectGPU for pictures" end
	if ext ~= "jpg" and ext ~= "jpeg" then return "only JPEG pictures are supported" end
	local h = http.get({ url = m.url, binary = true, headers = { ["User-Agent"] = "BurgerOC/1.0 (Minecraft ComputerCraft)" } })
	if not h then return "download failed" end
	local data = h.readAll(); h.close()
	if not data or #data < 200 or #data > 3 * 1024 * 1024 then return "bad picture size" end
	local path = fs.combine(images_dir, name)
	local f = fs.open(path, "wb")
	if not f then return "cannot save the picture" end
	f.write(data); f.close()
	if m.show then renderImage(path) end
	return nil, name
end

local function handleShow(m)
	local c = m.command
	if m.target and m.target ~= my_id then return end -- команда для другого экрана
	local extra
	if c == "fetch_image" and m.url then
		local err, saved = fetchImage(m)
		extra = { err = err, fetched = saved }
	elseif c == "show_image" and m.image then
		renderImage(findImage(m.image))
	elseif c == "set_scale" and tonumber(m.scale) and m.scale >= 0.5 and m.scale <= 5 then
		monitor_scale = math.floor(m.scale * 2 + 0.5) / 2
		for _, mon in ipairs(monitors) do mon.setTextScale(monitor_scale) end
		local f = io.open(config_file, "w")
		if f then f:write(textutils.serialise({ scale = monitor_scale })); f:close() end
		if not sleeping then restoreMonitors() end
	elseif c == "next_image" then nextImage(1)
	elseif c == "prev_image" then nextImage(-1)
	elseif c == "set_mode" and (m.mode == 1 or m.mode == 2 or m.mode == 3) then
		show_mode = m.mode
		os.queueEvent("slide_reschedule")
	end
	broadcastShowState(extra) -- также отвечает на "get_state"
end

-- === Музыка: приём состояния от main_pc ===
local function handleMusic(m)
	if m.command == "reboot" then os.reboot() elseif m.command == "shutdown" then os.shutdown() end

	local was_sleeping = sleeping
	sleeping = m.sleeping or false
	if sleeping then
		playing, track = false, nil
		stopSpeakers()
		if not was_sleeping then blankMonitors() end
	else
		playing = m.playing and true or false
		now_playing = m.now_playing
		seq = m.play_seq or seq
		if m.volume then volume = m.volume end
		if m.t0 and t0 and math.abs(m.t0 - t0) > 1500 then resync = true; stopSpeakers() end -- перемотка на main_pc
		t0 = m.t0
		if m.paused and m.pause_pos and track and track.data then -- пауза: встаём ровно на позицию паузы
			track.pos = math.max(0, math.min(#track.data, math.floor(m.pause_pos * BPS)))
			track.started = false -- при продолжении снова выровняемся по t0
		end
		if not playing then
			stopSpeakers()
			if not m.paused then track = nil end -- остановка: освобождаем память
		end
		if was_sleeping then restoreMonitors() end
	end
	os.queueEvent("receiver_update") -- будит audioLoop (в т.ч. из ожидания колонки)
end

local function netLoop()
	while true do
		local _, message, protocol = rednet.receive()
		if type(message) == "table" then
			if protocol == "burger_alert" then
				if message.cmd == "beep" then
					for _, sp in ipairs(speakers) do
						for _, p in ipairs({ 12, 16, 19 }) do pcall(sp.playNote, "bell", 3, p) end
					end
				end
			elseif protocol == "music_sync" then handleMusic(message)
			elseif protocol == "meatshow_channel" and has_screen then handleShow(message) end
		end
	end
end

-- Слайдшоу: событийный таймер, смена режима срабатывает сразу
local function slideLoop()
	local timer
	local function schedule()
		local iv = intervals[show_mode]
		timer = iv and os.startTimer(iv) or nil
	end
	drawReady()
	broadcastShowState()
	schedule()
	while true do
		local ev, p = os.pullEvent()
		if ev == "timer" and p == timer then
			if not sleeping then nextImage(1); broadcastShowState() end
			schedule()
		elseif ev == "slide_reschedule" then schedule()
		elseif ev == "monitor_resize" and not sleeping then restoreMonitors()
		elseif ev == "peripheral" or ev == "peripheral_detach" then -- поставили / убрали видеокарту или монитор
			detectGpu()
			monitors = { peripheral.find("monitor") }
			for _, mm in ipairs(monitors) do mm.setTextScale(monitor_scale) end
			if not sleeping then restoreMonitors() end
		end
	end
end

-- Декодирование кусками по 4 КБ с паузами между ними
local function decodeChunk(decoder, chunk)
	local buffer, n = {}, 0
	for i = 1, #chunk, 4096 do
		local part = decoder(chunk:sub(i, i + 4095))
		for j = 1, #part do n = n + 1; buffer[n] = part[j] end
		yield()
	end
	return buffer
end

-- Почему сервер не отдал трек: читаем код и текст ответа. "too_long" - сервер конвертации не берёт такие длинные видео.
-- Повторять запрос в этом случае бессмысленно. Точные слова ошибки неизвестны, поэтому проверяем несколько признаков;
-- сам текст ответа (до 60 символов) показываем в плеере, чтобы было видно, что именно сказал сервер.
local function classifyFailure(err, resp)
	local code, body = nil, ""
	if type(resp) == "table" then
		if resp.getResponseCode then local ok, c = pcall(resp.getResponseCode); if ok then code = c end end
		if resp.readAll then local ok, b = pcall(resp.readAll); if ok and type(b) == "string" then body = b:sub(1, 200) end end
		if resp.close then pcall(resp.close) end
	end
	local text = (tostring(err or "") .. " " .. body):lower()
	local kind = "failed"
	if code == 429 or text:find("rate limit", 1, true) or text:find("too many", 1, true) then kind = "busy"
	elseif code == 413 or text:find("too long", 1, true) or text:find("too large", 1, true) or text:find("too big", 1, true) or text:find("duration", 1, true)
		or text:find("longer than", 1, true) or text:find("exceed", 1, true) or text:find("max length", 1, true) or text:find("length", 1, true) then kind = "too_long" end
	local shown = body:gsub("[%c]", " "):gsub("%s+", " ")
	shown = (code and ("HTTP " .. code .. (shown ~= "" and ": " or "")) or "") .. shown:sub(1, 60)
	return kind, shown
end

-- Аудио: трек скачивается целиком; main_pc называет момент старта (t0), и все устройства стартуют вместе.
-- Позиция сверяется с t0 при старте, паузе и перемотке; в остальное время трек просто играет подряд.
local function audioLoop()
	while true do
		if not sleeping and playing and now_playing then
			local tr = track -- своя ссылка: пока мы ждём, handleMusic может обнулить track (стоп/скип)
			if not tr or tr.seq ~= seq then
				local t = now_playing
				tr = { seq = seq }
				track = tr
				status("Loading...", tostring(t.name or ""), tostring(t.artist or ""))
				-- Сервер может отказать, когда все компьютеры качают трек одновременно: повторяем с паузой
				local handle, err, resp, kind, shown
				for attempt = 1, 4 do
					handle, err, resp = http.get({ url = api_base_url .. "?v=" .. version .. "&id=" .. textutils.urlEncode(tostring(t.id)), binary = true })
					if handle or not (playing and seq == tr.seq) then break end
					kind, shown = classifyFailure(err, resp)
					if kind == "too_long" then break end -- слишком длинное видео: повторы не помогут
					status("Retrying...", tostring(t.name or ""), "attempt " .. attempt .. " of 4")
					sleep(1 + math.random() * 2)
				end
				if handle then
					tr.data, tr.pos, tr.started, tr.synced = handle.readAll(), 0, false, 0
					pcall(handle.close)
					status("Now Playing:", tostring(t.name or ""), tostring(t.artist or ""))
				elseif kind == "too_long" then
					status("Video too long", tostring(t.name or ""), "not supported by the server")
					-- track остаётся (без данных): до следующего трека запрос не повторяется
				else
					status("Network error", tostring(t.name or ""), (shown and shown ~= "") and shown or nil)
					if track == tr then track = nil end -- следующее сообщение main_pc запустит загрузку заново
				end
			end
			if tr.data and tr.pos < #tr.data then
				local my_seq = tr.seq
				local decoder = require("cc.audio.dfpwm").make_decoder()
				while playing and not sleeping and seq == my_seq and track == tr and tr.pos < #tr.data do
					local exp = t0 and (os.epoch("utc") - t0) / 1000 -- где сейчас должен быть звук по часам main_pc
					if not exp then break end -- main_pc ещё не назвал время старта: ждём
					if (not tr.started or resync) and exp < -lat then
						sleep(0.05) -- общий момент старта ещё впереди
					else
						-- (пере)выравниваемся при старте, паузе и перемотке; в остальное время только страховка:
						-- перескок не чаще раза в 10 секунд и только при сильном уходе (больше 6 сек)
						if not tr.started or resync
							or (os.clock() - tr.synced > 10 and math.abs(exp - (tr.pos / BPS - 4)) > 6) then
							tr.pos = math.max(0, math.min(#tr.data, math.floor((exp + lat) * BPS))) -- lat: время на декодирование
							if not tr.started and now_playing then status("Now Playing:", tostring(now_playing.name or ""), tostring(now_playing.artist or "")) end
							tr.started, tr.synced, resync = true, os.clock(), false
							tr.align_ms = os.epoch("utc")
							stopSpeakers()
							decoder = require("cc.audio.dfpwm").make_decoder()
						end
						if tr.pos >= #tr.data then break end
						local chunk = tr.data:sub(tr.pos + 1, tr.pos + 16384)
						tr.pos = tr.pos + #chunk
						local buffer = decodeChunk(decoder, chunk)
						local fn = {}
						for i, speaker in ipairs(speakers) do
							fn[i] = function()
								while not speaker.playAudio(buffer, volume) do
									os.pullEvent()
									if resync or not playing or sleeping or seq ~= my_seq then return end
								end
							end
						end
						local ok, err = pcall(parallel.waitForAll, table.unpack(fn))
						if not ok then
							if err == "Terminated" then error(err, 0) end
							break
						end
						if tr.align_ms then -- меряем реальную задержку и подстраиваем lat, чтобы звук совпадал с main_pc
							local measured = (os.epoch("utc") - tr.align_ms) / 1000
							lat = math.max(0.05, math.min(1.5, lat * 0.5 + measured * 0.5))
							tr.align_ms = nil
						end
						yield()
					end
				end
			end
		end
		if sleeping then status("System in Standby...")
		elseif track and track.data and not playing and now_playing then status("Paused", tostring(now_playing.name or ""))
		else status("Receiver active...", "Waiting for commands...") end
		os.pullEvent("receiver_update")
	end
end

-- Сигнал "я жив" раз в 10 секунд и отчёт об аварии: их показывает журнал в Config -> Logs
local who = os.getComputerLabel() or ("receiver #" .. os.getComputerID())
local function beatLoop()
	while true do
		pcall(rednet.broadcast, { who = who, role = "receiver" }, "burger_beat")
		sleep(10)
	end
end

status("Receiver active...")
local tasks = { netLoop, beatLoop }
if #speakers > 0 then tasks[#tasks + 1] = audioLoop end
if has_screen then tasks[#tasks + 1] = slideLoop end
local ok, err = pcall(parallel.waitForAny, table.unpack(tasks))
if not ok then
	if err == "Terminated" then error(err, 0) end
	term.setBackgroundColor(colors.black); term.setTextColor(colors.red); term.clear(); term.setCursorPos(1, 1)
	print("FATAL: " .. tostring(err))
	while true do -- сообщаем об аварии, пока кто-нибудь не вмешается
		pcall(rednet.broadcast, { who = who, role = "receiver", level = "fatal", msg = tostring(err):sub(1, 120) }, "burger_log")
		sleep(30)
	end
end