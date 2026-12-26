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
		ui.net(message, protocol)
	end
end

parallel.waitForAny(netListener, ui.run)
