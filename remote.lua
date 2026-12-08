-- Сначала сеть игрока (ключ) - до любого rednet
require("burgernet")

local modem_ok = false
peripheral.find("modem", function(name) rednet.open(name); modem_ok = true end)
if not modem_ok then
	error("No wireless modem attached to the pocket computer!", 0)
end

local ui = require("burgeroc")({ username = "Burger", cache_playlist = true })

local function netListener()
	while true do
		local _, message, protocol = rednet.receive()
		if type(message) == "table" then
			if protocol == "music_sync" then ui.sync(message)
			elseif protocol == "meatshow_state" then ui.meat(message)
			elseif protocol == "alot_res" then ui.alot(message)
			elseif protocol == "tab_res" then ui.tab(message)
			elseif protocol == "profile_sync" then ui.profile(message)
			elseif protocol == "profile_req" then ui.profileReq(message)
			elseif protocol == "burger_log" or protocol == "burger_beat" then ui.log(message, protocol) end
		end
	end
end

parallel.waitForAny(netListener, ui.run)
