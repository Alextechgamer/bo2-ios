-- Load the mode's original menu constructors before adding UNC navigation.
require("T6.BO2StockMainMenu")
local sequence = 0
local function snapshot()
    sequence = sequence + 1
    local module = "T6.BO2UNCList_" .. tostring(sequence)
    local padded = require(module)
    package.loaded[module] = nil
    local last = string.find(padded, "\n ", 1, true)
    return last and string.sub(padded, 1, last) or padded
end

local function send(command)
    local encoded = string.gsub(command, ".", function(ch)
        return string.format("%02x", string.byte(ch))
    end)
    local module = "T6.BO2UNCAction_" .. encoded
    package.loaded[module] = nil
    require(module)
    package.loaded[module] = nil
end

local function page(id, title, controller)
    local menu = CoD.Menu.New(id)
    menu:setOwner(controller)
    menu:addTitle(title)
    menu:addBackButton()
    menu:addSelectButton()
    local list = CoD.ButtonList.new({leftAnchor=true, rightAnchor=false, left=0, right=920,
        topAnchor=true, bottomAnchor=true, top=CoD.Menu.TitleHeight, bottom=-CoD.ButtonPrompt.Height-32})
    menu:addElement(list)
    menu.buttonList = list
    return menu
end

local function highlight(menu, button)
    if not menu.bo2Selectors then
        menu.bo2Selectors = {}
        menu:registerEventHandler("bo2_selection",function()
            for control,frame in pairs(menu.bo2Selectors) do
                if control:getParent() then
                    frame:setAlpha(control:isInFocus() and 1 or 0)
                else
                    menu.bo2Selectors[control] = nil
                end
            end
            return true
        end)
        menu:addElement(LUI.UITimer.new(100,"bo2_selection",false,menu))
    end
    local frame = LUI.UIElement.new()
    frame:setLeftRight(true,true,-4,4)
    frame:setTopBottom(true,true,0,0)
    local function edge(left,right,x1,x2,top,bottom,y1,y2)
        local line = LUI.UIImage.new()
        line:setLeftRight(left,right,x1,x2)
        line:setTopBottom(top,bottom,y1,y2)
        line:setRGB(1,0.42,0.08)
        frame:addElement(line)
    end
    edge(true,true,0,0,true,false,0,2)
    edge(true,true,0,0,false,true,-2,0)
    edge(true,false,0,2,true,true,0,0)
    edge(false,true,-2,0,true,true,0,0)
    frame:setAlpha(0)
    button:addElement(frame)
    menu.bo2Selectors[button] = frame
end

local function action(menu, label, callback)
    local button = menu.buttonList:addButton(label)
    highlight(menu, button)
    button:registerEventHandler("button_action", function(_, event)
        callback(event.controller)
        return true
    end)
    return button
end

local function directory(controller, playlists)
    local id = playlists and "BO2Playlists" or "BO2Servers"
    local menu = page(id, playlists and "PLAYLISTS" or "UNC SERVER BROWSER", controller)
    local function refresh() send("bo2_unc_refresh") end
    local refreshButton = action(menu, "REFRESH", refresh)
    local controls, previous, ticks = {}, nil, 0
    local function update()
        local data = snapshot()
        if data ~= previous then
            previous = data
            local seen = {}
            local wanted = playlists and "P" or "S"
            local position = 1
            while position <= #data do
                local first = string.find(data, "\t", position, true)
                local second = first and string.find(data, "\t", first+1, true)
                local stop = second and string.find(data, "\n", second+1, true)
                if not stop then break end
                local kind = string.sub(data,position,first-1)
                local key = string.sub(data,first+1,second-1)
                local title = string.sub(data,second+1,stop-1)
                position = stop+1
                if kind == wanted then
                    seen[key] = true
                    if controls[key] then
                        controls[key]:setLabel(title)
                    else
                        local command = (playlists and "bo2_unc_find " or "bo2_unc_join ") .. key
                        controls[key] = action(menu, title, function() send(command) end)
                    end
                elseif kind == "I" and refreshButton.setLabel then
                    refreshButton:setLabel(title)
                end
            end
            for key,button in pairs(controls) do
                if not seen[key] then
                    local focused = button.isInFocus and button:isInFocus()
                    button:close()
                    controls[key] = nil
                    if focused then refreshButton:processEvent({name="gain_focus",controller=controller}) end
                end
            end
        end
        ticks = ticks + 1
        if ticks == 40 then ticks = 0; refresh() end
        return true
    end
    menu:registerEventHandler("bo2_unc_update", update)
    menu:addElement(LUI.UITimer.new(500, "bo2_unc_update", false, menu))
    refresh()
    update()
    refreshButton:processEvent({name="gain_focus",controller=controller})
    return menu
end
LUI.createMenu.BO2Servers = function(c) return directory(c,false) end
LUI.createMenu.BO2Playlists = function(c) return directory(c,true) end
LUI.createMenu.BO2UNCOnline = function(c)
    local menu = page("BO2UNCOnline","MULTIPLAYER",c)
    local first = action(menu,"FIND MATCH",function() send("bo2_unc_find popular") end)
    action(menu,"PLAYLISTS",function(controller) menu:openPopup("BO2Playlists",controller) end)
    action(menu,"SERVER BROWSER",function(controller) menu:openPopup("BO2Servers",controller) end)
    first:processEvent({name="gain_focus",controller=c})
    return menu
end

local stock = LUI.createMenu.MainMenu
LUI.createMenu.MainMenu = function(controller,...)
    local menu = stock(controller,...)
    if menu.buttonList then
        if menu.mainLobbyButton and menu.mainLobbyButton.setLabel then
            highlight(menu,menu.mainLobbyButton)
            menu.mainLobbyButton:setLabel("STEAM")
            if not string.find(snapshot(), "A\tsteam\tonline\n", 1, true) then
                menu.mainLobbyButton:registerEventHandler("button_action",function()
                    send("bo2_unc_steam")
                    return true
                end)
            end
        end
        if not menu.localButton then
            action(menu,"LOCAL",function(c)
                menu:processEvent({name="open_local_match_lobby",controller=c or controller})
            end)
        end
        action(menu,"UNC SERVERS",function(c) menu:openPopup("BO2UNCOnline",c or controller) end)
    end
    return menu
end
