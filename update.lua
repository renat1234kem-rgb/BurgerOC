-- update.lua: поставить или обновить BurgerOC на этом компьютере прямо с GitHub.
-- Первый раз:  wget run https://raw.githubusercontent.com/renat1234kem-rgb/BurgerOC/main/update.lua <роль>
-- Потом:       update          (роль запоминается)
-- Роли: phone, main, receiver, alot, tab, tube. Настройки, плейлист и ключ сети не трогаются.
local BASE = "https://raw.githubusercontent.com/renat1234kem-rgb/BurgerOC/main/"
local ROLES = { -- первый файл роли сохраняется как startup.lua
	phone = { "remote.lua", "burgeroc.lua", "burgernet.lua" },
	main = { "main_pc.lua", "burgeroc.lua", "burgernet.lua" },
	receiver = { "receiver_pc.lua", "burgernet.lua" },
	alot = { "alot_pc.lua", "burgernet.lua" },
	tab = { "tab_pc.lua", "burgernet.lua" },
	tube = { "tube_pc.lua", "app_tube.lua", "burgernet.lua" },
}
local ROLE_FILE = ".burger_role"

local role = ...
if not role and fs.exists(ROLE_FILE) then
	local f = fs.open(ROLE_FILE, "r"); role = f.readAll(); f.close()
end
local files = ROLES[role]
if not files then print("Usage: update <phone|main|receiver|alot|tab|tube>"); return end

-- сначала скачиваем всё: если хоть один файл не пришёл, ничего не меняем
local wanted, got, need = { "update.lua", table.unpack(files) }, {}, 0
if role ~= "tube" and fs.exists("app_tube.lua") then wanted[#wanted + 1] = "app_tube.lua" end -- телефон: обновить и приложение
for _, name in ipairs(wanted) do
	write(name .. " ... ")
	local h, err = http.get(BASE .. name, nil, true)
	if not h then printError("failed: " .. tostring(err) .. ". Nothing was changed."); return end
	got[name] = h.readAll(); h.close()
	print("ok")
end
local function target(name) return name == files[1] and "startup.lua" or name end
for _, name in ipairs(wanted) do
	need = need + #got[name] - (fs.exists(target(name)) and fs.getSize(target(name)) or 0)
end
if need > fs.getFreeSpace("") then printError("Not enough disk space: free " .. need - fs.getFreeSpace("") .. " bytes more."); return end

for _, name in ipairs(wanted) do
	local f = fs.open(target(name), "wb")
	f.write(got[name]); f.close()
end
local f = fs.open(ROLE_FILE, "w"); f.write(role); f.close()
print("Installed: " .. role .. ". Type: reboot")
