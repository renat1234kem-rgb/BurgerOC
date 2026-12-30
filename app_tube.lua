-- BurgerTube: интерфейс. Один файл для телефона (плитка в BurgerOC) и для медиа-компьютера.
-- На телефоне просто положи этот файл рядом с startup.lua: BurgerOC сам добавит плитку.
return function(send, localMode)
send = send or function(m) pcall(rednet.broadcast, m, "tube_control") end
local app = { name = "BurgerTube", color = colors.brown, state = "tube" }
local W, H = term.getSize()
local L, R = 2, W - 1
local HOME = math.floor((W - 8) / 2) + 1
local tabs, tab, scroll = { "Play", "Find", "Set" }, 1, 0
local s, seen = { results = {} }, -99      -- состояние медиа-компьютера и когда его слышали

local function put(x, y, text, fg, bg)
	term.setCursorPos(x, y); term.setTextColor(fg or colors.white); term.setBackgroundColor(bg or colors.black); term.write(text)
end
local function btn(x1, y1, x2, y2, text, bg, fg)
	paintutils.drawFilledBox(x1, y1, x2, y2, bg)
	text = text:sub(1, x2 - x1 + 1)
	put(x1 + math.floor((x2 - x1 + 1 - #text) / 2), y1 + math.floor((y2 - y1) / 2), text, fg or colors.white, bg)
end
local function center(y, text, fg) text = text:sub(1, W - 2); put(math.floor((W - #text) / 2) + 1, y, text, fg) end
local function fmt(t) t = math.max(0, math.floor(t or 0)); return string.format("%d:%02d", math.floor(t / 60), t % 60) end
local function pos()
	local p = s.pos or 0
	if s.playing and s.started then p = p + os.clock() - seen end
	return math.min(p, s.dur or p)
end
local mid = math.floor(W / 2)
local function half(side, y1, y2, text, bg)
	if side == 1 then btn(L, y1, mid - 1, y2, text, bg) else btn(mid + 2, y1, R, y2, text, bg) end
end
local SEEK = { -30, -10, 10, 30 }
local function seekX(i) local w = math.floor((R - L + 1 - 3) / 4); local x = L + (i - 1) * (w + 1); return x, i == 4 and R or x + w - 1 end
local perPage = math.floor((H - 7) / 2)

function app.open() send({ action = "get_state" }) end

function app.draw()
	term.setBackgroundColor(colors.black); term.clear()
	local cw = math.floor((W - 2) / #tabs)
	paintutils.drawFilledBox(1, 1, W, 1, colors.gray)
	for i, t in ipairs(tabs) do btn(2 + (i - 1) * cw, 1, 1 + i * cw, 1, t, i == tab and colors.black or colors.gray) end
	btn(HOME, H, HOME + 7, H, "Home", colors.gray)
	if not localMode and os.clock() - seen > 12 then center(math.floor(H / 2), "No BurgerTube computer", colors.red); return end
	if tab == 1 then
		local title = s.title or "Nothing playing"
		center(3, title:sub(1, W - 2), colors.orange); center(4, title:sub(W - 1), colors.orange)
		center(6, s.status or "Ready", s.err and colors.red or colors.lightGray)
		local len = R - L + 1
		local fill = (s.dur or 0) > 0 and math.floor(len * pos() / s.dur) or 0
		paintutils.drawFilledBox(L, 8, R, 8, colors.gray)
		if fill > 0 then paintutils.drawFilledBox(L, 8, L + math.min(fill, len) - 1, 8, colors.orange) end
		center(9, fmt(pos()) .. " / " .. fmt(s.dur), colors.white)
		half(1, 10, 12, s.playing and "PAUSE" or "PLAY", colors.orange)
		half(2, 10, 12, "STOP", colors.red)
		for i, d in ipairs(SEEK) do local a, b = seekX(i); btn(a, 14, b, 14, (d > 0 and "+" or "") .. d, colors.gray) end
		btn(L, 16, L + 3, 16, "-", colors.gray); btn(R - 3, 16, R, 16, "+", colors.gray)
		center(16, "Vol " .. math.floor((s.vol or 1) / 3 * 100 + 0.5) .. "%", colors.white)
	elseif tab == 2 then
		btn(L, 3, R, 3, "SEARCH / PASTE LINK", colors.orange)
		if s.searching then center(5, "Searching...", colors.yellow) end
		for i = 1, perPage do
			local r = s.results and s.results[scroll + i]
			if not r then break end
			local y = 3 + i * 2
			put(L, y, r.title:sub(1, R - L + 1), colors.white)
			put(L, y + 1, fmt(r.dur), colors.gray)
		end
	else
		btn(L, 3, R, 3, "Screen: " .. (s.mode or "auto"), colors.blue)
		btn(L, 5, L + 3, 5, "-", colors.gray); btn(R - 3, 5, R, 5, "+", colors.gray)
		center(5, string.format("Sync %+.2fs", s.offset or 0), colors.white)
		btn(L, 7, R, 7, "Server address", colors.gray)
		center(9, "HQ speakers: " .. tostring(s.speakers or 0), colors.lightGray)
		center(10, "DirectGPU: " .. (s.gpu and "yes" or "no") .. ", monitors: " .. tostring(s.monitors or 0), colors.lightGray)
		center(11, tostring(s.server or ""), colors.lightGray)
	end
end

local function ask(label)
	put(L, H - 1, string.rep(" ", R - L + 1), colors.black, colors.white)
	center(H - 2, label, colors.yellow)
	term.setCursorPos(L, H - 1); term.setBackgroundColor(colors.white); term.setTextColor(colors.black)
	local v = read()
	return v ~= "" and v or nil
end

function app.click(x, y)
	if y == 1 then
		local cw = math.floor((W - 2) / #tabs)
		tab, scroll = math.max(1, math.min(#tabs, math.floor((x - 2) / cw) + 1)), 0
	elseif y == H then
		tab = 1                    -- на телефоне BurgerOC перехватывает Home раньше
	elseif tab == 1 then
		if y >= 10 and y <= 12 then send({ action = x <= mid and "toggle" or "stop" })
		elseif y == 14 then
			for i, d in ipairs(SEEK) do local a, b = seekX(i); if x >= a and x <= b then send({ action = "seek", d = d }) end end
		elseif y == 16 and x <= L + 3 then send({ action = "vol", d = -0.15 })
		elseif y == 16 and x >= R - 3 then send({ action = "vol", d = 0.15 }) end
	elseif tab == 2 then
		if y == 3 then
			local q = ask("Name or link:")
			if q then
				if q:match("^https?://") then tab = 1; send({ action = "play", q = q })
				else scroll = 0; send({ action = "search", q = q }) end
			end
		elseif y >= 5 then
			local r = s.results and s.results[scroll + math.floor((y - 5) / 2) + 1]
			if r and y < 5 + perPage * 2 then tab = 1; send({ action = "play", q = r.id, title = r.title }) end
		end
	else
		if y == 3 then send({ action = "mode" })
		elseif y == 5 and x <= L + 3 then send({ action = "sync", d = -0.25 })
		elseif y == 5 and x >= R - 3 then send({ action = "sync", d = 0.25 })
		elseif y == 7 then
			local v = ask("http://host:port")
			if v then send({ action = "server", url = v }) end
		end
	end
end

function app.scroll(d)
	if tab == 2 then scroll = math.max(0, math.min(math.max(0, #(s.results or {}) - perPage), scroll + d)) end
end

function app.net(m, protocol)
	if protocol ~= "tube_state" or type(m) ~= "table" then return false end
	s, seen = m, os.clock()
	return true
end

return app
end
