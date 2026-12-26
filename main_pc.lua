-- Сначала сеть игрока (ключ) - до любого rednet
local net = require("burgernet")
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
local fails = 0             -- подряд неудачных загрузок
local send_list = true      -- приложить плейлист к следующей рассылке (он большой, поэтому не в каждой)
local lat_ms, measure_next = 300, true 
local flush_gen = 0       

local speakers = { peripheral.find("speaker") }
if #speakers == 0 then
	error("No speakers attached. You need to connect a speaker to this computer.", 0)
end

local has_modem = false
peripheral.find("modem", function(name) rednet.open(name); has_modem = true end)

-- === Плейлист (с чисткой мусора) ===
local default_playlist = {}

-- Оставляем только {id, name, artist}; из id убираем хвосты вроде "&t=728s"
local function cleanItem(item)
	local id = tostring(item and item.id or ""):match("^[%w_%-]+")
	if not id then return nil end
	return { id = id, name = tostring(item.name or "Unknown"), artist = net.cleanArtist(item.artist) }
end

local function savePlaylist()
	net.save("playlist.dat", default_playlist)
	send_list = true
end

local function addToPlaylist(item) -- без дублей
	item = cleanItem(item)
	if not item then return end
	for _, p in ipairs(default_playlist) do if p.id == item.id then return end end
	table.insert(default_playlist, item)
end

for _, v in ipairs(net.load("playlist.dat") or {}) do addToPlaylist(v) end

-- Громкость, повтор и очередь переживают перезагрузку (после неё музыка стоит, Play продолжает)
local saved_state = ""
local st = net.load("music_state.dat")
if type(st) == "table" then
	volume, looping = tonumber(st.volume) or volume, tonumber(st.looping) or looping
	queue, now_playing = type(st.queue) == "table" and st.queue or {}, st.now
end
local function saveState()
	local data = { volume = volume, looping = looping, queue = queue, now = now_playing }
	local text = textutils.serialise(data, { allow_repetitions = true })
	if text ~= saved_state then saved_state = text; net.save("music_state.dat", data) end
end

local err_kind, err_text -- причина последней ошибки загрузки (для плеера в ОС)

local function broadcastState(cmd)
	local msg = {
		playing = playing, now_playing = now_playing, queue = queue, looping = looping,
		volume = volume, sleeping = sleeping, default_playlist = send_list and default_playlist or nil,
		play_seq = play_seq, command = cmd, loading = is_loading, err = is_error, err_kind = is_error and err_kind or nil, err_text = is_error and err_text or nil,
		paused = paused, pause_pos = pause_pos, t0 = play_t0, dur = cur_dur
	}
	send_list = false
	if has_modem then rednet.broadcast(msg, "music_sync") end
	if ui then ui.sync(msg) end -- главный ПК видит то же состояние, что и телефон
	saveState()
end

local function finish() -- после любого действия: разослать состояние, перерисовать, разбудить аудио
	broadcastState()
	os.queueEvent("audio_update")
end

local function stopSpeakers()
	for _, sp in ipairs(speakers) do sp.stop() end
	os.queueEvent("playback_stopped")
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
	fails = 0
	playing, paused, is_error, playing_id, now_playing = true, false, false, nil, item
end

local function refill() for _, it in ipairs(default_playlist) do queue[#queue + 1] = it end end

-- Трек закончился (failed = его нельзя проиграть): что играет дальше
local function advance(failed)
	if failed or not (looping == 2 or (looping == 1 and #queue == 0)) then
		if looping == 1 and not failed then queue[#queue + 1] = now_playing end
		if looping == 3 and #queue == 0 then refill() end
		now_playing = table.remove(queue, 1)
		if not now_playing then playing, is_loading = false, false end
	end
	playing_id, track, play_t0, cur_dur = nil, nil, nil, nil
end

-- Номер трека в списке: телефон мог нажать по списку, который уже успел измениться
local function locate(list, m)
	local i, id = m.index, m.item and m.item.id
	if i and list[i] and (not id or list[i].id == id) then return i end
	for k, it in ipairs(list) do if id and it.id == id then return k end end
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
	local resume = playing or paused -- Skip на паузе тоже запускает следующий трек
	is_error, paused, fails = false, false, 0
	if looping == 3 and #queue == 0 then refill() end
	if playing then stopSpeakers() end
	if #queue > 0 then
		if looping == 1 and now_playing then table.insert(queue, now_playing) end
		now_playing, playing = table.remove(queue, 1), resume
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
	if not items[1] then return end
	startTrack(items[1])
	if items == item.playlist_items then queue = { table.unpack(items, 2) } end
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
	local i = locate(default_playlist, m)
	if i then table.remove(default_playlist, i); savePlaylist() end
end

function handlers.play_playlist(m) -- играть плейлист с выбранного трека до конца
	local i = locate(default_playlist, m)
	if not i then return end
	startTrack(default_playlist[i])
	queue = { table.unpack(default_playlist, i + 1) }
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
	local i = locate(queue, m)
	if i then startTrack(table.remove(queue, i)) end
end

function handlers.remove_from_queue(m)
	local i = locate(queue, m)
	if i then table.remove(queue, i) end
end

function handlers.clear_queue() queue = {} end

-- === Команды: с телефона и из своего интерфейса (один путь: событие local_control) ===
local function controlLoop()
	while true do
		local _, message = os.pullEvent("local_control")
		if type(message) == "table" then
			local action = message.action
			if action == "standby" then
				sleeping, playing, paused = true, false, false
				stopSpeakers()
			elseif action == "wakeup" then
				sleeping = false
			elseif action == "get_state" then -- устройство только что включилось
				send_list = true
			elseif not sleeping and handlers[action] then
				pcall(handlers[action], message) -- кривое сообщение не должно ронять музыку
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

local function remoteLoop()
	while true do
		local _, message = rednet.receive("music_control")
		if type(message) == "table" then os.queueEvent("local_control", message) end
	end
end

-- === Аудио ===
local function audioLoop()
	while true do
		if not sleeping and playing and now_playing then
			local this_id = now_playing.id
			if playing_id ~= this_id then
				playing_id = this_id
				last_download_url = net.trackUrl(this_id)
				needs_next_chunk = 1
				track, play_t0, cur_dur, paused, is_error = nil, nil, nil, false, false
				play_seq = play_seq + 1
				is_loading = true
				http.request({ url = last_download_url, binary = true })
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
						advance()
						broadcastState()
						needs_next_chunk = 0
						break
					else
						local t_start, gen = os.epoch("utc"), flush_gen
						local chunk = track.data:sub(track.pos + 1, track.pos + 16384)
						track.pos = track.pos + #chunk
						local buffer = net.decode(decoder, chunk)
						local ok = net.play(speakers, buffer, volume, function()
							return flush_gen ~= gen or not playing or sleeping or playing_id ~= this_id
						end)
						if not ok or not playing or sleeping or playing_id ~= this_id then
							if not ok then is_error = true end -- только реальная ошибка, а не стоп/скип/пауза
							needs_next_chunk = 2
							break
						end
						if measure_next and flush_gen == gen then -- первый кусок после старта/перемотки: меряем реальную задержку
							measure_next = false
							lat_ms = math.max(50, math.min(1500, math.floor(lat_ms * 0.5 + (os.epoch("utc") - t_start) * 0.5)))
						end
						net.yield()
					end
				end
				os.queueEvent("audio_update")
			end
		end
		os.pullEvent("audio_update")
	end
end

-- === HTTP (загрузка треков) ===
local function httpLoop()
	local prefix = net.API .. "&id="
	while true do
		local event, url, handle, resp = os.pullEvent()
		if event == "http_success" then
			if url == last_download_url then
				is_loading, fails = false, 0
				local data = handle.readAll()
				handle.close()
				track = { data = data, pos = 0 } -- с начала; перемотка идёт через seek
				cur_dur = math.floor(#data / BPS)
				play_t0 = os.epoch("utc") + 1000 -- общий момент старта: за 1 с receiver'ы успевают загрузить трек
				broadcastState()
				os.queueEvent("audio_update")
			elseif type(url) == "string" and url:find(prefix, 1, true) == 1 then
				handle.close() -- запоздавший ответ на уже пропущенный трек
			end
		elseif event == "http_failure" and url == last_download_url then
			err_kind, err_text = net.classify(handle, resp)
			fails = fails + 1
			if err_kind ~= "too_long" and fails <= 2 then -- сеть или сервер занят: ещё две попытки
				sleep(2 * fails)
				if url == last_download_url then playing_id = nil end
			elseif err_kind == "too_long" and #queue > 0 and fails <= 3 then
				advance(true) -- слишком длинное видео не остановит всю очередь
			else
				is_loading, is_error, playing, playing_id = false, true, false, nil
			end
			broadcastState()
			os.queueEvent("audio_update")
		end
	end
end

-- Всё остальное из сети (склад, BetterTab, MeatShow, профиль, журнал) -> интерфейс главного ПК
local function netLoop()
	while true do
		local _, message, protocol = rednet.receive()
		if protocol == "burger_alert" then
			if type(message) == "table" and message.cmd == "beep" then net.chime(speakers) end
		elseif protocol ~= "music_sync" and protocol ~= "music_control" and ui then
			ui.net(message, protocol)
		end
	end
end

-- Раз в 5 секунд повторяем состояние (и во время "стоп"), чтобы receiver, пропустивший сообщение, догнал
local function stateLoop()
	local n = 0
	while true do
		sleep(5)
		n = n + 1
		if n % 6 == 0 then send_list = true end
		broadcastState()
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
local ok, err = pcall(net.serve, "main", function() ui.run() end, audioLoop, httpLoop, controlLoop, remoteLoop, netLoop, stateLoop)
term.redirect(parent)
if not ok then error(err, 0) end
