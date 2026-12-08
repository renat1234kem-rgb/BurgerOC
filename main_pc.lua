-- Сначала сеть игрока (ключ) - до любого rednet
local net = require("burgernet")

local api_base_url = "https://ipod-2to6magyna-uc.a.run.app/"
local version = "2.1"
local ui = nil 

local playing = false 
local looping = 1     
local volume = 1.5   
local sleeping = false
local queue, now_playing = {}, nil
local play_seq = 0    

local playing_id, last_download_url, playing_status = nil, nil, 0
local is_loading, is_error = false, false
local BPS = 6000          -- DFPWM 48 кГц: 6000 байт = 1 секунда звука
local track = nil         
local paused, pause_pos = false, 0 
local play_t0, cur_dur = nil, nil  
local needs_next_chunk = 0
local lat_ms, measure_next = 300, true 
local flush_gen = 0       

local speakers = { peripheral.find("speaker") }
if #speakers == 0 then
	error("No speakers attached. You need to connect a speaker to this computer.", 0)
end

local has_modem = false
peripheral.find("modem", function(name) rednet.open(name); has_modem = true end)

local function put(x, y, text, fg, bg)
	if bg then term.setBackgroundColor(bg) end
	if fg then term.setTextColor(fg) end
	term.setCursorPos(x, y); term.write(text)
end

-- === Плейлист (с чисткой мусора) ===
local default_playlist = {}

-- "2:05 · Автор" -> "Автор" (разделитель бывает 1 байт \183 или UTF-8 \194\183 / \226\128\162)
local function cleanArtist(a)
	a = tostring(a or "")
	a = a:gsub("^%d+:%d%d[%s\183\194]*", ""):gsub("^\226\128\162%s*", "")
	return a
end

-- Оставляем только {id, name, artist}; из id убираем хвосты вроде "&t=728s"
local function cleanItem(item)
	local id = tostring(item and item.id or ""):match("^[%w_%-]+")
	if not id then return nil end
	return { id = id, name = tostring(item.name or "Unknown"), artist = cleanArtist(item.artist) }
end

local function savePlaylist()
	local f = io.open("playlist.dat", "w")
	if f then f:write(textutils.serialise(default_playlist)); f:close() end
end

local function addToPlaylist(item) -- без дублей
	item = cleanItem(item)
	if not item then return end
	for _, p in ipairs(default_playlist) do if p.id == item.id then return end end
	table.insert(default_playlist, item)
end

local function loadPlaylist()
	if fs.exists("playlist.dat") then
		local f = io.open("playlist.dat", "r")
		if f then
			local t = textutils.unserialise(f:read("*a")); f:close()
			if type(t) == "table" then for _, v in ipairs(t) do addToPlaylist(v) end end
		end
	end
	if #default_playlist == 0 then
	end
	savePlaylist()
end
loadPlaylist()

local err_kind, err_text -- причина последней ошибки загрузки (для плеера в ОС)

local function broadcastState(cmd)
	local msg = {
		playing = playing, now_playing = now_playing, queue = queue, looping = looping,
		volume = volume, sleeping = sleeping, default_playlist = default_playlist,
		play_seq = play_seq, command = cmd, loading = is_loading, err = is_error, err_kind = is_error and err_kind or nil, err_text = is_error and err_text or nil,
		paused = paused, pause_pos = pause_pos, t0 = play_t0, dur = cur_dur
	}
	if has_modem then rednet.broadcast(msg, "music_sync") end
	if ui then ui.sync(msg) end -- главный ПК видит то же состояние, что и телефон
end

local function finish() -- после любого действия: разослать состояние, перерисовать, разбудить аудио
	broadcastState()
	os.queueEvent("audio_update")
end

local function stopSpeakers()
	for _, sp in ipairs(speakers) do sp.stop() end
	os.queueEvent("playback_stopped")
end

-- Пауза в работе, чтобы Lua не "зависал" на долгом расчёте ("Too long without yielding")
local function yield() os.queueEvent("main_yield"); os.pullEvent("main_yield") end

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

-- Звуковой сигнал (таймер): играем ноты на всех колонках
local function chime()
	for _, sp in ipairs(speakers) do
		for _, p in ipairs({ 12, 16, 19 }) do pcall(sp.playNote, "bell", 3, p) end
	end
end

-- === Громкость: точность до процента ===
local function pct() return math.floor(volume / 3 * 100 + 0.5) end
local function setPct(p) volume = math.max(0, math.min(100, p)) * 3 / 100 end

-- === Действия (общие для сенсорного экрана и телефона) ===
local function expand(item) -- плейлист из поиска -> список треков
	if item.type == "playlist" and item.playlist_items then return item.playlist_items end
	return { item }
end

local function startTrack(item)
	stopSpeakers()
	playing, paused, is_error, playing_id, now_playing = true, false, false, nil, item
end

local function curPos() -- текущая позиция трека в секундах
	if paused then return pause_pos end
	if playing and play_t0 then return math.max(0, (os.epoch("utc") - play_t0) / 1000) end
	return 0
end

local function seekTo(p) -- перемотка (трек уже скачан целиком, поэтому мгновенно)
	if not track or not (playing or paused) then return end
	p = math.max(0, math.min(math.max(0, #track.data / BPS - 1), p))
	track.pos = math.floor(p * BPS)
	if paused then pause_pos = p
	else
		play_t0 = os.epoch("utc") + lat_ms - math.floor(p * 1000) -- звук с позиции p пойдёт через lat_ms
		measure_next = true
		flush_gen = flush_gen + 1
		stopSpeakers() -- сбросить буфер колонок, чтобы звук прыгнул сразу
	end
end

local function resumePlayback()
	paused, playing, is_error = false, true, false
	play_t0 = os.epoch("utc") + lat_ms - math.floor(pause_pos * 1000)
	measure_next = true
	if track then needs_next_chunk = 1 else playing_id = nil end
end

local handlers = {}

function handlers.toggle()
	if playing then -- Stop: следующий Play начнёт трек с начала
		playing, paused = false, false; stopSpeakers()
		playing_id, is_loading, is_error = nil, false, false
	elseif paused then
		resumePlayback()
	elseif now_playing then
		playing_id, playing, is_error = nil, true, false
	elseif #queue > 0 then
		now_playing = table.remove(queue, 1)
		playing_id, playing, is_error = nil, true, false
	end
end

function handlers.pause() -- пауза / продолжить с того же места
	if playing then
		pause_pos = curPos()
		paused, playing = true, false
		if track then track.pos = math.floor(pause_pos * BPS) end
		stopSpeakers()
	elseif paused then
		resumePlayback()
	end
end

function handlers.seek(m) if m.delta then seekTo(curPos() + m.delta) end end
function handlers.seek_to(m) if m.pos then seekTo(m.pos) end end

function handlers.skip()
	if now_playing == nil and #queue == 0 then return end
	is_error, paused = false, false
	if looping == 3 and #queue == 0 then for _, it in ipairs(default_playlist) do table.insert(queue, it) end end
	if playing then stopSpeakers() end
	if #queue > 0 then
		if looping == 1 and now_playing then table.insert(queue, now_playing) end
		now_playing = table.remove(queue, 1)
	else
		now_playing, playing, is_loading = nil, false, false
	end
	playing_id = nil
end

function handlers.loop() looping = (looping + 1) % 4 end -- 0 выкл, 1 очередь, 2 трек, 3 весь плейлист
function handlers.vol_up(m) setPct(pct() + (m.step or 1)) end
function handlers.vol_down(m) setPct(pct() - (m.step or 1)) end
function handlers.vol_set(m) if m.pct then setPct(m.pct) end end

function handlers.play_now(m)
	local item = m.item
	if not item then return end
	local items = expand(item)
	if items == item.playlist_items then
		startTrack(items[1])
		queue = {}
		for i = 2, #items do table.insert(queue, items[i]) end
	else
		startTrack(item)
	end
end

function handlers.play_next(m)
	if not m.item then return end
	local items = expand(m.item)
	for i = #items, 1, -1 do table.insert(queue, 1, items[i]) end
end

function handlers.add_queue(m)
	if not m.item then return end
	for _, t in ipairs(expand(m.item)) do table.insert(queue, t) end
end

function handlers.add_to_playlist(m)
	if not m.item then return end
	for _, t in ipairs(expand(m.item)) do addToPlaylist(t) end
	savePlaylist()
end

function handlers.remove_from_playlist(m)
	if m.index and default_playlist[m.index] then
		table.remove(default_playlist, m.index)
		savePlaylist()
	end
end

function handlers.play_playlist(m) -- играть плейлист с выбранного трека до конца
	local item = m.index and default_playlist[m.index]
	if not item then return end
	startTrack(item)
	queue = {}
	for i = m.index + 1, #default_playlist do table.insert(queue, default_playlist[i]) end
end

function handlers.shuffle_playlist() -- играть весь плейлист в случайном порядке
	if #default_playlist == 0 then return end
	local list = {}
	for i, it in ipairs(default_playlist) do list[i] = it end
	for i = #list, 2, -1 do
		local j = math.random(i)
		list[i], list[j] = list[j], list[i]
	end
	startTrack(table.remove(list, 1))
	queue = list
end

function handlers.queue_play(m) -- сыграть выбранный трек из очереди сейчас
	local item = m.index and table.remove(queue, m.index)
	if item then startTrack(item) end
end

function handlers.remove_from_queue(m)
	if m.index and queue[m.index] then table.remove(queue, m.index) end
end

function handlers.clear_queue() queue = {} end

-- === Команды с телефона ===
local function remoteControlLoop()
	while true do
		local ev, p1, p2, p3 = os.pullEvent()
		if ev == "rednet_message" then p3 = net.fix(p3, p2) end -- снять метку ключа сети (nil = чужое сообщение)
		local message
		if ev == "rednet_message" and p3 == "music_control" then message = p2
		elseif ev == "local_control" then message = p1 end
		if type(message) == "table" then
			local action = message.action
			if action == "standby" then
				sleeping, playing, paused = true, false, false
				stopSpeakers()
			elseif action == "wakeup" then
				sleeping = false
			elseif not sleeping and handlers[action] then
				handlers[action](message)
			end

			if action == "reboot" or action == "shutdown" then
				broadcastState(action)
				sleep(0.5)
				os[action]()
			else
				finish()
			end
		end
	end
end

-- === Аудио ===
local function audioLoop()
	while true do
		if not sleeping and playing and now_playing then
			local this_id = now_playing.id
			if playing_id ~= this_id then
				playing_id = this_id
				last_download_url = api_base_url .. "?v=" .. version .. "&id=" .. textutils.urlEncode(tostring(playing_id))
				needs_next_chunk = 1
				track, play_t0, cur_dur, paused = nil, nil, nil, false
				play_seq = play_seq + 1
				http.request({ url = last_download_url, binary = true })
				is_loading = true
				broadcastState()
				os.queueEvent("audio_update")
			elseif track and needs_next_chunk == 1 then
				local decoder = require("cc.audio.dfpwm").make_decoder()
				measure_next = true
				while true do
					if not playing or sleeping or playing_id ~= this_id then needs_next_chunk = 2; break end -- пауза/стоп между кусочками
					if track.pos == 0 and play_t0 and os.epoch("utc") < play_t0 - lat_ms then
						sleep(0.05) -- ждём общий момент старта: все устройства начинают одновременно
					elseif track.pos >= #track.data then
						-- трек закончился
						if looping == 2 or (looping == 1 and #queue == 0) then
							playing_id = nil
						elseif looping == 1 then
							table.insert(queue, now_playing)
							now_playing = table.remove(queue, 1)
							playing_id = nil
						elseif looping == 3 then -- закончилась очередь: заново ставим весь плейлист
							if #queue == 0 then for _, it in ipairs(default_playlist) do table.insert(queue, it) end end
							now_playing = table.remove(queue, 1)
							playing_id = nil
						elseif #queue > 0 then
							now_playing = table.remove(queue, 1)
							playing_id = nil
						else
							now_playing, playing, playing_id = nil, false, nil
							is_loading, is_error = false, false
						end
						track, play_t0, cur_dur = nil, nil, nil
						broadcastState()
						needs_next_chunk = 0
						break
					else
						local t_start, gen0 = os.epoch("utc"), flush_gen
						local chunk = track.data:sub(track.pos + 1, track.pos + 16384)
						track.pos = track.pos + #chunk
						local buffer = decodeChunk(decoder, chunk)

						local fn, gen = {}, gen0
						for i, speaker in ipairs(speakers) do
							fn[i] = function()
								while not speaker.playAudio(buffer, volume) do
									os.pullEvent()
									if flush_gen ~= gen or not playing or sleeping or playing_id ~= this_id then return end
								end
							end
						end

						local ok, err = pcall(parallel.waitForAll, table.unpack(fn))
						if not ok and err == "Terminated" then error(err, 0) end
						if not ok or not playing or sleeping or playing_id ~= this_id then
							if not ok then is_error = true end -- только реальная ошибка, а не стоп/скип/пауза
							needs_next_chunk = 2
							break
						end
						if measure_next then -- первый кусок после старта/перемотки: меряем реальную задержку
							measure_next = false
							lat_ms = math.max(50, math.min(1500, math.floor(lat_ms * 0.5 + (os.epoch("utc") - t_start) * 0.5)))
						end
						yield()
					end
				end
				os.queueEvent("audio_update")
			end
		end
		os.pullEvent("audio_update")
	end
end

-- === HTTP (загрузка треков) ===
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

local function httpLoop()
	while true do
		local event, url, handle, resp = os.pullEvent()
		if event == "http_success" then
			if url == last_download_url then
				is_loading = false
				local data = handle.readAll()
				handle.close()
				track = { data = data, pos = 0 } -- с начала; перемотка идёт через seek
				cur_dur = math.floor(#data / BPS) -- длина трека известна сразу
				play_t0 = os.epoch("utc") + 1000 -- общий момент старта: за 1 с receiver'ы успевают загрузить трек
				broadcastState()
				os.queueEvent("audio_update")
			elseif type(url) == "string" and url:find(api_base_url, 1, true) == 1 and url:find("&id=", 1, true) then
				handle.close() -- запоздавший ответ на уже пропущенный трек
			end
		elseif event == "http_failure" and url == last_download_url then
			is_loading, is_error, playing, playing_id = false, true, false, nil
			err_kind, err_text = classifyFailure(handle, resp)
			broadcastState() -- телефон, receiver'ы и свой интерфейс узнают об ошибке
			os.queueEvent("audio_update")
		end
	end
end

-- Ответы сервера склада (приложение Alot) -> интерфейс главного ПК
local function alotLoop()
	while true do
		local _, message = rednet.receive("alot_res")
		if type(message) == "table" and ui then ui.alot(message) end
	end
end

-- Ответы BetterTab (список игроков и панель здоровья) -> интерфейс главного ПК
local function tabLoop()
	while true do
		local _, message = rednet.receive("tab_res")
		if type(message) == "table" and ui then ui.tab(message) end
	end
end

-- Профиль игрока (ник, аватар, цвета, настройки): синхронизация с телефоном
local function profileLoop()
	while true do
		local _, _, message, protocol = os.pullEvent("rednet_message")
		protocol = net.fix(protocol, message) -- снять метку ключа сети (nil = чужое сообщение)
		if type(message) == "table" and ui then
			if protocol == "profile_sync" then ui.profile(message)
			elseif protocol == "profile_req" then ui.profileReq(message) end
		end
	end
end

-- Сигналы с телефона (таймер, если у телефона нет колонки)
local function alertLoop()
	while true do
		local _, message = rednet.receive("burger_alert")
		if type(message) == "table" and message.cmd == "beep" then chime() end
	end
end

-- Состояние MeatShow от receiver'а -> интерфейс главного ПК
local function meatStateLoop()
	while true do
		local _, message = rednet.receive("meatshow_state")
		if type(message) == "table" and ui then ui.meat(message) end
	end
end

-- Сигнал "я жив" раз в 10 секунд; сообщения журнала от других компьютеров -> Config -> Logs
local who = os.getComputerLabel() or ("main #" .. os.getComputerID())
-- Раз в 5 секунд повторяем состояние: receiver, пропустивший сообщение (например, время старта), догонит
local function stateLoop()
	while true do
		sleep(5)
		if playing or paused then broadcastState() end
	end
end

local function beatLoop()
	while true do
		pcall(rednet.broadcast, { who = who, role = "main" }, "burger_beat")
		sleep(10)
	end
end

local function logLoop()
	while true do
		local _, _, message, protocol = os.pullEvent("rednet_message")
		protocol = net.fix(protocol, message) -- снять метку ключа сети (nil = чужое сообщение)
		if (protocol == "burger_log" or protocol == "burger_beat") and type(message) == "table" and ui then ui.log(message, protocol) end
	end
end

-- BurgerOC на весь терминал главного ПК
local tw, th = term.getSize()
local ww, wh = tw - (tw % 2), th -- на весь экран; ширина чётная, чтобы центровка была точной
local wx, wy = math.floor((tw - ww) / 2) + 1, math.floor((th - wh) / 2) + 1
term.setBackgroundColor(colors.black); term.clear()
local parent = term.current()
term.redirect(window.create(parent, wx, wy, ww, wh, true))
ui = require("burgeroc")({
	username = "Burger", cache_playlist = false,
	mouse_offset = { x = wx - 1, y = wy - 1 },
	dispatch = function(m) os.queueEvent("local_control", m) end,
	-- лишняя колонка справа (если ширина терминала нечётная) закрашивается цветом шапки / фона
	margin = function(top, bg)
		if tw > ww then
			for y = 1, th do
				parent.setBackgroundColor(y == 1 and top or bg)
				parent.setCursorPos(tw, y); parent.write(" ")
			end
		end
	end,
})

broadcastState()
local ok, err = pcall(parallel.waitForAny, ui.run, audioLoop, httpLoop, remoteControlLoop, meatStateLoop, alertLoop, alotLoop, tabLoop, profileLoop, beatLoop, logLoop, stateLoop)
term.redirect(parent)
if not ok then
	if err == "Terminated" then error(err, 0) end
	term.setBackgroundColor(colors.black); term.setTextColor(colors.red); term.clear(); term.setCursorPos(1, 1)
	print("FATAL: " .. tostring(err))
	while true do -- сообщаем об аварии, пока кто-нибудь не вмешается
		pcall(rednet.broadcast, { who = who, role = "main", level = "fatal", msg = tostring(err):sub(1, 120) }, "burger_log")
		sleep(30)
	end
end