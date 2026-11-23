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

local function addOnlineGlobe(menu)
    local globe = LUI.UIImage.new()
    globe:setLeftRight(false, false, -810, -90)
    globe:setTopBottom(false, false, -260, 460)
    globe:setPriority(-100)
    globe:setImage(RegisterMaterial("ui_globe"))
    globe:setupGlobe()
    -- The stock shader reads x/y; z/w mark this draw for the UNC heat texture.
    globe:setShaderVector(0, 2, 2, 617, 953)
    menu:addElement(globe)
end

local function page(id, title, controller)
    local menu = CoD.Menu.New(id)
    menu:setOwner(controller)
    addOnlineGlobe(menu)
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

local function playlistsMenu(controller)
    local menu = page("BO2Playlists", "PLAYLISTS", controller)
    local function refresh() send("bo2_unc_refresh") end
    local refreshButton = action(menu, "REFRESH", refresh)
    local controls, previous, ticks = {}, nil, 0
    local function update()
        local data = snapshot()
        if data ~= previous then
            previous = data
            local seen = {}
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
                if kind == "P" then
                    seen[key] = true
                    if controls[key] then
                        controls[key]:setLabel(title)
                    else
                        local command = "bo2_unc_find " .. key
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
LUI.createMenu.BO2Playlists = playlistsMenu

local function parseServers(data)
    local rows, status = {}, "REFRESH"
    local pos = 1
    while pos <= #data do
        local stop = string.find(data, "\n", pos, true)
        if not stop then break end
        local fields = {}
        local fieldStart = pos
        while fieldStart <= stop do
            local tab = string.find(data, "\t", fieldStart, true)
            local fieldEnd = (tab and tab < stop) and tab or stop
            fields[#fields+1] = string.sub(data, fieldStart, fieldEnd-1)
            fieldStart = fieldEnd + 1
        end
        pos = stop + 1
        if fields[1] == "I" then status = fields[3] end
        if fields[1] == "S" and #fields == 11 then
            rows[#rows+1] = {id=fields[2], state=fields[3], mode=fields[4], players=tonumber(fields[5]),
                capacity=tonumber(fields[6]), map=fields[7], locked=fields[8]=="1",
                modded=fields[9]=="1", recent=tonumber(fields[10]), name=fields[11]}
        end
    end
    return rows, status
end

local filters = {state="ALL", mode="ALL", access="ALL", seats="ALL"}
LUI.createMenu.BO2ServerFilters = function(c)
    local menu = page("BO2ServerFilters", "SERVER FILTERS", c)
    local function choice(key, title, values)
        local index = 1
        for i,value in ipairs(values) do if value == filters[key] then index = i end end
        local button
        button = action(menu,title.."  "..filters[key],function()
            index = index % #values + 1
            filters[key] = values[index]
            button:setLabel(title.."  "..filters[key])
        end)
        return button
    end
    local modes, seen = {}, {}
    local rows = parseServers(snapshot())
    for _,row in ipairs(rows) do
        if not seen[row.mode] then modes[#modes+1] = row.mode; seen[row.mode] = true end
    end
    if filters.mode ~= "ALL" and not seen[filters.mode] then modes[#modes+1] = filters.mode end
    table.sort(modes)
    table.insert(modes,1,"ALL")
    local first = choice("state","STATUS",{"ALL","lobby","match"})
    choice("mode","GAME MODE",modes)
    choice("access","ACCESS",{"ALL","PUBLIC","PIN"})
    choice("seats","CAPACITY",{"ALL","HAS SPACE","FULL"})
    first:processEvent({name="gain_focus",controller=c})
    return menu
end

local function serverBrowser(controller, view, title)
    local menu = page(view,title,controller)
    local pageNumber, pageSize, ticks = 1, 5, 0
    local controls, rows, previous, previousFilters = {}, {}, nil, nil
    local refresh = action(menu,"REFRESH",function() send("bo2_unc_refresh") end)
    action(menu,"FILTERS",function(c) menu:openPopup("BO2ServerFilters",c) end)
    local pagination, render
    pagination = action(menu,"PAGE 1 / 1",function()
        pageNumber = pageNumber % math.max(1,math.ceil(#rows/pageSize)) + 1
        render()
    end)
    render = function()
        local pages = math.max(1,math.ceil(#rows/pageSize))
        pageNumber = math.min(pageNumber,pages)
        pagination:setLabel(#rows>0 and ("PAGE "..pageNumber.." / "..pages) or
            (view=="BO2Recent" and "NO RECENT SERVERS LISTED" or "NO MATCHING SERVERS"))
        local focused
        for _,slot in ipairs(controls) do
            if slot.button:isInFocus() then focused = slot.id end
        end
        local nextFocus
        for i=1,pageSize do
            local row,slot = rows[(pageNumber-1)*pageSize+i],controls[i]
            if row then
                local label = (row.locked and "[PIN] " or "")..(row.modded and "[MOD] " or "")..
                    row.name.."   "..row.map.."   "..row.state.."   "..row.mode.."   "..row.players.."/"..row.capacity
                if not slot then
                    slot = {}
                    slot.button = action(menu,label,function() send("bo2_unc_join "..slot.id) end)
                    controls[i] = slot
                else
                    slot.button:setLabel(label)
                end
                slot.id = row.id
                if focused == row.id then nextFocus = slot.button end
            elseif slot then
                slot.button:close()
                controls[i] = nil
            end
        end
        if focused then (nextFocus or refresh):processEvent({name="gain_focus",controller=controller}) end
    end
    local function update()
        local data = snapshot()
        local selected = table.concat({filters.state,filters.mode,filters.access,filters.seats},"\t")
        if data ~= previous or selected ~= previousFilters then
            if selected ~= previousFilters then pageNumber = 1 end
            previous, previousFilters = data, selected
            local all, status = parseServers(data)
            refresh:setLabel(status)
            rows = {}
            for _,r in ipairs(all) do
                if (view ~= "BO2Recent" or r.recent>0) and
                    (filters.state=="ALL" or filters.state==r.state) and
                    (filters.mode=="ALL" or filters.mode==r.mode) and
                    (filters.access=="ALL" or (filters.access=="PIN")==r.locked) and
                    (filters.seats=="ALL" or (filters.seats=="FULL")==(r.players==r.capacity)) then
                    rows[#rows+1] = r
                end
            end
            if view ~= "BO2Servers" then
                table.sort(rows,function(a,b)
                    if view=="BO2Recent" then return a.recent < b.recent end
                    if a.players~=b.players then return a.players>b.players end
                    return a.id<b.id
                end)
            end
            render()
        end
        ticks = ticks + 1
        if ticks == 40 then ticks = 0; send("bo2_unc_refresh") end
        return true
    end
    menu:registerEventHandler("bo2_unc_update",update)
    menu:addElement(LUI.UITimer.new(500,"bo2_unc_update",false,menu))
    send("bo2_unc_refresh")
    update()
    refresh:processEvent({name="gain_focus",controller=controller})
    return menu
end
LUI.createMenu.BO2Servers = function(c) return serverBrowser(c,"BO2Servers","UNC SERVER BROWSER") end
LUI.createMenu.BO2Recent = function(c) return serverBrowser(c,"BO2Recent","RECENT SERVERS") end
LUI.createMenu.BO2Popular = function(c) return serverBrowser(c,"BO2Popular","POPULAR SERVERS") end
LUI.createMenu.BO2UNCOnline = function(c)
    local menu = page("BO2UNCOnline","MULTIPLAYER",c)
    local first = action(menu,"FIND MATCH",function() send("bo2_unc_find popular") end)
    action(menu,"PLAYLISTS",function(controller) menu:openPopup("BO2Playlists",controller) end)
    action(menu,"SERVER BROWSER",function(controller) menu:openPopup("BO2Servers",controller) end)
    action(menu,"RECENT",function(controller) menu:openPopup("BO2Recent",controller) end)
    action(menu,"POPULAR",function(controller) menu:openPopup("BO2Popular",controller) end)
    action(menu,"CREATE A CLASS",function(controller)
        controller = controller or c
        require("T6.Menus.CACChooseClass")
        Engine.SessionModeSetOnlineGame(false)
        Engine.SessionModeSetSystemLink(true)
        Engine.GameModeSetMode(CoD.GAMEMODE_PRIVATE_MATCH)
        menu:openPopup("CACChooseClass",controller)
    end)
    first:processEvent({name="gain_focus",controller=c})
    return menu
end

local stock = LUI.createMenu.MainMenu
LUI.createMenu.MainMenu = function(controller,...)
    local menu = stock(controller,...)
    if menu.buttonList then
        if string.find(snapshot(),"A\tcustom\tlocal\n",1,true) then
            local function enter(c) menu:processEvent({name="open_local_match_lobby",controller=c or controller}) end
            if menu.mainLobbyButton then
                menu.mainLobbyButton:setLabel("LOCAL")
                menu.mainLobbyButton:registerEventHandler("button_action",function(_,event) enter(event.controller);return true end)
            elseif not menu.localButton then action(menu,"LOCAL",enter) end
            return menu
        end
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
