-- BurgerTube: медиа-компьютер. Видео: DirectGPU или мониторы. Звук: HQ Speaker.
local net = require("burgernet")
net.ensure()
local has_modem = false
peripheral.find("modem", function(n) rednet.open(n); has_modem = true end)

local cfg = net.load("tube_cfg.dat") or {}
cfg.server, cfg.vol, cfg.offset, cfg.mode = cfg.server or "http://127.0.0.1:8000", cfg.vol or 1.5, cfg.offset or 0, cfg.mode or "auto"
local function save() net.save("tube_cfg.dat", cfg) end

local PART = 300                 -- звук передаётся кусками по 5 минут (лимит колонки 8 МБ)
local P = { gen = 0, base = 0, dur = 0, fps = 10, playing = false, status = "Ready" }
local screen = { kind = "none" }
local results, searching, pending = {}, false, nil
local app

local function speakers() return { peripheral.find("speaker", function(_, p) return p.speakerPlayAll ~= nil end) } end
local function monitors() return { peripheral.find("monitor") } end
local function pos()
	if P.playing and P.clock then return P.base + (os.epoch("utc") - P.clock) / 1000 end
	return P.base
end

local function publish()
	local st = { title = P.title, status = P.status, err = P.err, playing = P.playing, started = P.clock ~= nil and not P.radio,
		pos = pos(), dur = P.dur, vol = cfg.vol, offset = cfg.offset, mode = cfg.mode, server = cfg.server, results = results,
		searching = searching, gpu = peripheral.find("directgpu") ~= nil, monitors = #monitors(), speakers = #speakers() }
	if has_modem then rednet.broadcast(st, "tube_state") end
	app.net(st, "tube_state")
	os.queueEvent("tube_draw")
end
local function say(text, isErr) P.status, P.err = text, isErr; publish() end

local function get(path)
	local h, err, fail = http.get({ url = cfg.server .. path, binary = true, timeout = 60 })
	if not h then
		local body = fail and fail.readAll()
		return nil, body or err
	end
	local data = h.readAll() or ""
	h.close()
	return data
end

-- === Экраны ===
local function blank()
	if screen.kind == "gpu" then
		pcall(function() screen.gpu.clear(screen.id, 0, 0, 0); screen.gpu.updateDisplay(screen.id) end)
	end
	for _, m in ipairs(monitors()) do
		for i = 0, 15 do m.setPaletteColour(2 ^ i, term.nativePaletteColour(2 ^ i)) end
		m.setBackgroundColour(colours.black); m.clear()
	end
end

local function pickScreen()
	local g = peripheral.find("directgpu")
	if g and (cfg.mode == "auto" or cfg.mode == "gpu") then
		local old = net.load("tube_gpu.dat")      -- иначе дисплеи копятся в видеокарте
		if old then pcall(g.removeDisplay, old) end
		local ok, id = pcall(g.autoDetectAndCreateDisplay)
		if ok then
			net.save("tube_gpu.dat", id)
			local i = g.getDisplayInfo(id)
			return { kind = "gpu", gpu = g, id = id, w = i.pixelWidth, h = i.pixelHeight, aw = i.width, ah = i.height,
				fps = i.pixelWidth * i.pixelHeight > 600000 and 8 or 10 }
		end
		say("DirectGPU: " .. tostring(id), true); sleep(2)
	end
	local m = peripheral.find("monitor")
	if m and (cfg.mode == "auto" or cfg.mode == "monitor") then
		for _, mon in ipairs(monitors()) do mon.setTextScale(0.5) end
		local w, h = m.getSize()
		return { kind = "blit", w = w * 2, h = h * 3, aw = w * 2, ah = h * 3, fps = 8, rows = h }
	end
	return { kind = "none", w = 0, h = 0, aw = 0, ah = 0, fps = 1 }
end

local CHARS = {}
for i = 0, 31 do CHARS[string.char(64 + i)] = string.char(128 + i) end

local function render(f)
	if screen.kind == "gpu" then
		pcall(screen.gpu.loadJPEGFullscreen, screen.id, f)   -- updateDisplay тут НЕ нужен: он затёр бы кадр
		return
	end
	for _, m in ipairs(monitors()) do
		for i = 0, 15 do m.setPaletteColour(2 ^ i, tonumber(f[1]:sub(i * 6 + 1, i * 6 + 6), 16)) end
		for y = 1, screen.rows do
			local k = (y - 1) * 3 + 2
			m.setCursorPos(1, y)
			m.blit((f[k]:gsub(".", CHARS)), f[k + 1], f[k + 2])
		end
	end
end

-- === Управление ===
local function hush() local s = speakers()[1]; if s then s.speakerStopAll() end end
local function start(at)
	P.gen = P.gen + 1
	P.base, P.clock, P.playing = math.max(0, math.min(at, math.max(0, P.dur - 1))), nil, true
end
local function pause()
	P.base, P.playing, P.clock = pos(), false, nil
	P.gen = P.gen + 1
	hush()
end
local function stop()
	P.gen, P.cancel = P.gen + 1, (P.cancel or 0) + 1   -- cancel: прервать и подготовку ролика
	P.playing, P.clock, P.base, P.dur, P.job, P.radio, P.title, P.q = false, nil, 0, 0, nil, nil, nil, nil
	hush(); blank()
end
local function setVolume()
	for _, s in ipairs(speakers()) do s.speakerChannel(0, "volume", cfg.vol) end
end

local function handle(m)
	if type(m) ~= "table" then return end
	local a = m.action
	if a == "search" then pending = { q = tostring(m.q), search = true }
	elseif a == "play" then pending = { q = tostring(m.q), title = m.title, at = 0 }
	elseif a == "toggle" and P.job then
		if P.playing then pause(); P.status = "Paused" else start(P.base); P.status = "Playing" end
	elseif a == "stop" then pending = nil; stop(); P.status, P.err = "Stopped", false
	elseif a == "seek" and P.job and not P.radio then
		if P.playing then start(pos() + m.d) else P.base = math.max(0, math.min(P.dur, P.base + m.d)) end
	elseif a == "vol" then cfg.vol = math.max(0, math.min(3, cfg.vol + m.d)); save(); setVolume()
	elseif a == "sync" then cfg.offset = cfg.offset + m.d; save()
	elseif a == "server" then cfg.server = tostring(m.url):gsub("/+$", ""); save()
	elseif a == "mode" then
		cfg.mode = ({ auto = "gpu", gpu = "monitor", monitor = "off", off = "auto" })[cfg.mode] or "auto"; save()
		if P.q then pending = { q = P.q, title = P.title, at = pos() } end   -- другой размер: готовим заново
	end
	publish()
end

local function open(job)
	if job.search then
		searching = true; publish()
		local data, err = get("/search?q=" .. textutils.urlEncode(job.q))
		searching, results = false, {}
		for id, title, dur in (data or ""):gmatch("([^\t\n]+)\t([^\t\n]*)\t(%d+)") do
			results[#results + 1] = { id = id, title = title, dur = tonumber(dur) }
		end
		if not data then say("Server: " .. tostring(err), true) else publish() end
		return
	end
	stop()
	local ticket = P.cancel
	if not speakers()[1] then return say("No HQ speaker attached", true) end
	local path = job.q:lower():gsub("%?.*$", "")
	if job.q:match("^https?://") and (path:match("%.mp3$") or path:match("%.m3u8?$")) then  -- прямой поток, без сервера
		P.radio, P.job, P.q, P.title = job.q, "radio", job.q, "Stream"
		start(0); return say("Streaming")
	end
	say("Contacting server...")
	screen = pickScreen()
	local id, err = get(("/load?q=%s&w=%d&h=%d&aw=%d&ah=%d&fps=%d"):format(textutils.urlEncode(job.q),
		screen.w, screen.h, screen.aw, screen.ah, screen.fps))
	if not id then return say("Server: " .. tostring(err), true) end
	while ticket == P.cancel and not (pending and not pending.search) do
		local r, e = get("/status?job=" .. id)
		if not r then return say("Server: " .. tostring(e), true) end
		local state, msg, title, dur = r:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
		if state == "error" then return say(msg, true) end
		P.title = title ~= "" and title or job.title
		if state == "ready" then
			P.job, P.q, P.dur, P.fps = id, job.q, tonumber(dur), screen.fps
			start(job.at or 0); return say("Playing")
		end
		say(msg)
		sleep(1)
	end
end

local function workLoop()
	while true do
		local job = pending
		pending = nil
		if job then
			local ok, err = pcall(open, job)
			if not ok then if err == "Terminated" then error(err, 0) end; searching = false; stop(); say(tostring(err), true) end
		else sleep(0.1) end
	end
end

local function audio(gen)
	local s = speakers()[1]
	if not s then return pause() end
	local data, err = P.radio, nil
	if not data then data, err = get(("/audio?job=%s&t=%.2f&len=%d"):format(P.job, P.base, PART)) end
	if gen ~= P.gen then return end
	if not data or data == "" then pause(); return say("Audio: " .. tostring(err or "empty"), true) end
	s.speakerStopAll()
	local ok, res = pcall(s.speakerPlayAll, data, cfg.vol)
	if not ok or not res then pause(); return say("Speaker: " .. tostring(res), true) end
	setVolume()
	local t = os.clock()                  -- часы видео пускаем, когда клиент реально начал играть
	while gen == P.gen and os.clock() - t < 3 do
		local p = s.speakerProgress()
		if not p.stale and p.elapsedSamples > 0 then break end
		sleep(0.05)
	end
	if gen == P.gen then P.clock = os.epoch("utc"); publish() end
end

local function audioLoop()
	local done = -1
	while true do
		if P.playing and P.job and done ~= P.gen then
			done = P.gen
			audio(done)
		elseif P.playing and P.clock and not P.radio then
			if pos() >= P.dur then pause(); P.base = 0; say("Finished")
			elseif pos() >= P.base + PART then start(P.base + PART) end
		end
		sleep(0.1)
	end
end

-- === Видео: один цикл качает кадры заранее, другой показывает по часам звука ===
local frames = {}
local function fetchLoop()
	local gen, upto = -1, 0
	while true do
		local idle = 0.2
		if P.playing and P.job and not P.radio and screen.kind ~= "none" then
			local want = math.max(0, math.floor((pos() + cfg.offset) * P.fps))
			if gen ~= P.gen then gen, upto, frames = P.gen, want, {} end
			upto = math.max(upto, want)
			if upto - want < P.fps * 3 and upto < P.dur * P.fps then
				local data = get(("/video?job=%s&f=%d&n=%d&kind=%s"):format(P.job, upto, P.fps * 2, screen.kind))
				if data and data ~= "" and gen == P.gen then
					local lines = {}
					for line in data:gmatch("[^\n]+") do
						if screen.kind == "gpu" then frames[upto], upto = line, upto + 1
						else
							lines[#lines + 1] = line
							if #lines == screen.rows * 3 + 1 then frames[upto], upto, lines = lines, upto + 1, {} end
						end
					end
					idle = 0
				else idle = 0.5 end
			end
		end
		sleep(idle)
	end
end

local function drawLoop()
	local last
	while true do
		if P.playing and P.clock and screen.kind ~= "none" then
			local i = math.max(0, math.floor((pos() + cfg.offset) * P.fps))
			if frames[i] and i ~= last then last = i; render(frames[i]) end
			for k in pairs(frames) do if k < i then frames[k] = nil end end
		end
		sleep(0.05)
	end
end

local function netLoop()
	while true do
		if has_modem then
			local _, m = rednet.receive("tube_control")
			handle(m)
		else sleep(5) end
	end
end

local function stateLoop()
	while true do sleep(1); publish() end
end

local function uiLoop()
	app.draw()
	while true do
		local e, a, b, c = os.pullEvent()
		if e == "mouse_click" then app.click(b, c); app.draw()
		elseif e == "mouse_scroll" then app.scroll(a); app.draw()
		elseif e == "tube_draw" or e == "term_resize" then app.draw() end
	end
end

app = dofile("app_tube.lua")(handle, true)
local ok, err = pcall(net.serve, "tube", uiLoop, netLoop, workLoop, audioLoop, fetchLoop, drawLoop, stateLoop)
pcall(stop)
term.setBackgroundColour(colours.black); term.setTextColour(colours.white); term.clear(); term.setCursorPos(1, 1)
if not ok then error(err, 0) end
