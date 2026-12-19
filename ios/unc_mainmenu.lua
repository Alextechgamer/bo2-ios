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
    if menu.uncRowWidth then
        -- The stock list sizes rows for short mode names. Keep its left edge and vertical navigation.
        button:setLeftRight(true,false,0,menu.uncRowWidth)
        if button.label and button.label.setLeftRight then button.label:setLeftRight(true,true,0,0) end
    end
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

local filters = {state="ALL", mode="ALL", access="ALL", seats="ALL", map="ALL"}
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
    local modes, seen, maps, seenMaps = {}, {}, {}, {}
    local rows = parseServers(snapshot())
    for _,row in ipairs(rows) do
        if not seen[row.mode] then modes[#modes+1] = row.mode; seen[row.mode] = true end
        if not seenMaps[row.map] then maps[#maps+1] = row.map; seenMaps[row.map] = true end
    end
    if filters.mode ~= "ALL" and not seen[filters.mode] then modes[#modes+1] = filters.mode end
    table.sort(modes)
    table.insert(modes,1,"ALL")
    if filters.map ~= "ALL" and not seenMaps[filters.map] then maps[#maps+1] = filters.map end
    table.sort(maps)
    table.insert(maps,1,"ALL")
    local first = choice("state","STATUS",{"ALL","lobby","match"})
    choice("mode","GAME MODE",modes)
    choice("map","MAP",maps)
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
    if view == "BO2Servers" then
        action(menu,"RECENT",function(c) menu:openPopup("BO2Recent",c or controller) end)
        action(menu,"POPULAR",function(c) menu:openPopup("BO2Popular",c or controller) end)
    end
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
        local selected = table.concat({filters.state,filters.mode,filters.map,filters.access,filters.seats},"\t")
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
                    (filters.map=="ALL" or filters.map==r.map) and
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

local function overview(menu, setupPending)
    local panel = LUI.UIElement.new()
    panel:setLeftRight(false,true,-324,-12)
    panel:setTopBottom(false,false,-98,184)
    menu:addElement(panel)
    local background = LUI.UIImage.new()
    background:setLeftRight(true,true,0,0)
    background:setTopBottom(true,true,0,0)
    background:setRGB(0.05,0.06,0.07)
    background:setAlpha(0.86)
    panel:addElement(background)
    local function line(top,height,header)
        local text = LUI.UIText.new()
        text:setLeftRight(true,true,14,-10)
        text:setTopBottom(true,false,top,top+height)
        text:setFont(CoD.fonts.Default)
        text:setAlignment(LUI.Alignment.Left)
        if header then text:setRGB(1,0.62,0.28) end
        panel:addElement(text)
        return text
    end
    line(9,18,true):setText("RECENT")
    line(143,18,true):setText("POPULAR")
    local recent = {line(32,18),line(82,18)}
    local popular = {line(166,18),line(216,18)}
    local recentInfo = {line(52,16),line(102,16)}
    local popularInfo = {line(186,16),line(236,16)}
    local function display(controls,details,rows,empty)
        for i,control in ipairs(controls) do
            local r=rows[i]
            local info=details[i]
            if r then
                local name=r.name
                if #name>22 and not string.find(name,"[^ -~]") then name=string.sub(name,1,19).."..." end
                control:setText(tostring(r.players).."/"..tostring(r.capacity).."   "..name)
                local state=r.state=="lobby" and "IN LOBBY" or "PLAYING"
                if r.players>=r.capacity then state="FULL" end
                local map=string.gsub(r.map,"^mp_","")
                info:setText((r.locked and "[PIN] " or "")..state.."  |  "..map.."  |  "..r.mode)
                if state=="IN LOBBY" then info:setRGB(0.62,0.91,0.66) else info:setRGB(0.78,0.8,0.84) end
            else
                control:setText(i==1 and empty or "")
                info:setText("")
            end
        end
    end
    local previous, ticks
    ticks = 0
    local function update()
        if setupPending() then return true end
        local data = snapshot()
        if string.match(data,"^H\topen\t") or string.match(data,"^H\tstatus\t") then return true end
        if data ~= previous then
            previous = data
            local rows,status = parseServers(data)
            local joined = {}
            for _,row in ipairs(rows) do if row.recent>0 then joined[#joined+1]=row end end
            table.sort(joined,function(a,b) return a.recent<b.recent end)
            table.sort(rows,function(a,b)
                if a.players~=b.players then return a.players>b.players end
                return a.id<b.id
            end)
            local loading = status=="REFRESH" and "Loading…" or nil
            local unavailable = string.find(status,"failed",1,true) and "Directory unavailable" or nil
            display(recent,recentInfo,joined,unavailable or loading or "No recent servers online")
            display(popular,popularInfo,rows,unavailable or loading or "No servers listed")
        end
        if ticks % 20 == 0 then send("bo2_unc_refresh") end
        ticks = ticks + 1
        return true
    end
    menu:registerEventHandler("bo2_unc_overview",update)
    menu:addElement(LUI.UITimer.new(1000,"bo2_unc_overview",false,menu))
    update()
end
local wantsLobby
local restoreOffline
local function localHostSession()
    -- Establish the local session before party creation, not just at countdown.
    -- Keep System Link networking and the private game type for UNC peers.
    Engine.SessionModeSetOnlineGame(false)
    Engine.SessionModeSetOffline(true)
    Engine.SessionModeSetSystemLink(true)
    Engine.GameModeSetMode(CoD.GAMEMODE_PRIVATE_MATCH)
end
local function prepareLobby()
    require("T6.Menus.PrivateLocalGameLobby")
    if CoD.PrivateLocalGameLobby.uncInstalled then return end
    CoD.PrivateLocalGameLobby.uncInstalled = true
    local original = LUI.createMenu.PrivateLocalGameLobby
    LUI.createMenu.PrivateLocalGameLobby = function(controller, ...)
        local lobby = original(controller, ...)
        if not wantsLobby then return lobby end
        local ticket, localHost = wantsLobby.ticket, wantsLobby.localHost
        wantsLobby = nil
        if localHost then localHostSession() end
        lobby:setTitle("UNC LOBBY")
        -- The panel manager restores this title when returning from game setup.
        lobby.panelManager.panels.buttonPane.titleText = "UNC LOBBY"
        local ticks = 0
        local starting
        local missingRoster = 0
        local canStart = false
        local current, players
        local directory = LUI.UIText.new()
        directory:setLeftRight(true,false,0,450)
        directory:setTopBottom(false,false,-46,-25)
        directory:setFont(CoD.fonts.Default)
        directory:setAlignment(LUI.Alignment.Left)
        directory:setRGB(1,0.66,0.31)
        lobby:addElement(directory)
        local activity = LUI.UIText.new()
        activity:setLeftRight(true,false,0,450)
        activity:setTopBottom(false,false,-15,5)
        activity:setFont(CoD.fonts.Default)
        activity:setAlignment(LUI.Alignment.Left)
        lobby:addElement(activity)
        local function report()
            sequence = sequence + 1
            send("bo2_unc_find host:" .. ticket .. ":" .. tostring(math.max(1,players)) .. ":" .. (starting and "1" or "0") .. ":" .. current .. ":" .. tostring(sequence))
        end
        local function start(reason)
            if canStart and not starting then
                -- UNC hosts use the same private System Link session as joining peers.
                if localHost then localHostSession()
                else
                    Engine.SessionModeSetOnlineGame(false)
                    Engine.SessionModeSetSystemLink(true)
                    Engine.GameModeSetMode(CoD.GAMEMODE_PRIVATE_MATCH)
                end
                starting = reason
                missingRoster = 0
                report()
                lobby:processEvent({name="start_game",controller=controller})
            end
            return true
        end
        local function update()
            local body = lobby.buttonPane and lobby.buttonPane.body
            local button = body and body.startMatchButton
            if not button then return true end
            local previousPlayers = players
            players = 0
            for _,member in pairs(Engine.GetPlayersInLobby() or {}) do
                if type(member)=="table" and member.isBot~=true and member.isBot~=1
                    and member.isGuest~=true and member.isGuest~=1 then players = players + 1 end
            end
            local map = Dvar.ui_mapname:get() or ""
            local mode = Dvar.ui_gametype:get() or ""
            local settings = map .. ":" .. mode
            -- The frontend can send one last empty roster while unloading.
            -- Keep the launch report and its longer timeout through that gap.
            if starting == "auto" and players < 2 and settings == current then
                missingRoster = missingRoster + 1
                if missingRoster < 3 then
                    players = previousPlayers
                    report()
                    return true
                end
            else
                missingRoster = 0
            end
            if settings ~= current or (players < 2 and starting ~= "manual") then
                if starting then lobby:processEvent({name="cancel_start_game",controller=controller}) end
                ticks = 0
                starting = nil
                current = settings
            end
            local status = string.match(snapshot(),"H\tstatus\t([^\n]+)") or "CONNECTING"
            local ready = string.sub(status,1,4)=="LIVE"
            canStart = ready and players >= 1
            if not button.uncStart then
                button.uncStart = true
                button:setLabel("START MATCH")
                button:registerEventHandler("button_action",function() return start("manual") end)
            end
            if button.uncAvailable ~= canStart then
                button.uncAvailable = canStart
                if canStart then button:enable() else button:disable() end
            end
            directory:setText("UNC   " .. status)
            if not starting then
                if not ready then
                    ticks = 0
                    activity:setText("")
                elseif players < 2 then
                    activity:setText("WAITING FOR PLAYERS")
                else
                    ticks = ticks + 1
                    activity:setText("STARTING IN " .. tostring(6-ticks))
                    if ticks >= 5 then
                        start("auto")
                    end
                end
            else activity:setText("STARTING MATCH") end
            -- A unique module name forces the engine to deliver every roster sample.
            report()
            return true
        end
        lobby:registerEventHandler("bo2_unc_wait",update)
        lobby:addElement(LUI.UITimer.new(1000,"bo2_unc_wait",false,lobby))
        update()
        return lobby
    end
end
LUI.createMenu.BO2UNCOnline = function(c)
    local menu = page("BO2UNCOnline","ONLINE OPTIONS",c)
    local first = action(menu,"FIND MATCH",function() send("bo2_unc_find popular") end)
    action(menu,"PLAYLISTS",function(controller) menu:openPopup("BO2Playlists",controller) end)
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

local customLobbyInstalled = false
local function installCustomLobby(data)
    if customLobbyInstalled then return end
    require("T6.Menus.PrivateLocalGameLobby")
    local rules, map, pos = {}, nil, 1
    while pos <= #data do
        local first = string.find(data,"\t",pos,true)
        local second = first and string.find(data,"\t",first+1,true)
        local stop = second and string.find(data,"\n",second+1,true)
        if not stop then break end
        local kind = string.sub(data,pos,first-1)
        local key = string.sub(data,first+1,second-1)
        local value = string.sub(data,second+1,stop-1)
        if kind == "R" then rules[#rules+1] = {key,tonumber(value)}
        elseif kind == "M" and key == "map" then map = value end
        pos = stop+1
    end
    local function addRules(pane)
        local list = pane and pane.body and pane.body.buttonList
        if not list or (list.customRulesButton and list.customRulesButton:getParent()==list) then return end
        local button = list:addButton(map and ("PLAY "..map) or "APPLY CUSTOM RULES")
        list.customRulesButton=button
        local start = pane.body.startMatchButton
        if start and start:getParent()==list then
            button:close()
            button:addElementAfter(start)
        end
        if list.setLayoutCached then list:setLayoutCached(false) end
        if LUI.UIVerticalList and LUI.UIVerticalList.UpdateNavigation then LUI.UIVerticalList.UpdateNavigation(list) end
        button:registerEventHandler("button_action",function(_,event)
            for _,rule in ipairs(rules) do Engine.SetGametypeSetting(rule[1],rule[2]) end
            for _,rule in ipairs(rules) do
                if Engine.GetGametypeSetting(rule[1]) ~= rule[2] then
                    button:setLabel("COULD NOT APPLY "..rule[1])
                    return true
                end
            end
            if map then Engine.Exec(event.controller,"map "..map)
            elseif #rules==1 then button:setLabel(rules[1][1].." = "..Engine.GetGametypeSetting(rules[1][1]))
            else button:setLabel("CUSTOM RULES APPLIED") end
            return true
        end)
    end
    local populate = CoD.PrivateLocalGameLobby.PopulateButtons
    CoD.PrivateLocalGameLobby.PopulateButtons = function(pane,...)
        local result = populate(pane,...)
        addRules(pane)
        return result
    end
    local stockLobby = LUI.createMenu.PrivateLocalGameLobby
    LUI.createMenu.PrivateLocalGameLobby = function(...)
        local lobby = stockLobby(...)
        addRules(lobby.buttonPane)
        return lobby
    end
    customLobbyInstalled = true
end

local stock = LUI.createMenu.MainMenu
local indicatorsInitialized = false
local function enableTeamNames(controller)
    if indicatorsInitialized or controller == nil then return end
    -- Same value and setter as OptionsSettings' Full team indicator.
    -- Let the engine handle team membership, visibility and mode rules.
    local profile = Engine.SetProfileVar and pcall(Engine.SetProfileVar,controller,"team_indicator",0)
    local draw = Engine.SetDvar and pcall(Engine.SetDvar,"cg_drawFriendlyNames",1)
    indicatorsInitialized = profile and draw
    if print then print("[unc-hud] full names " .. tostring(profile) .. " friendly " .. tostring(draw)) end
end
LUI.createMenu.MainMenu = function(controller,...)
    if restoreOffline ~= nil then
        Engine.SessionModeSetOffline(restoreOffline)
        restoreOffline = nil
    end
    local data = snapshot()
    local custom = string.find(data,"A\tcustom\tlocal\n",1,true)
    local menu = stock(controller,...)
    enableTeamNames(controller)
    if menu.buttonList then
        if custom then
            installCustomLobby(data)
            local function enter(c)
                menu:processEvent({name="open_local_match_lobby",controller=c or controller})
            end
            if menu.mainLobbyButton then
                menu.mainLobbyButton:setLabel("LOCAL")
                menu.mainLobbyButton:registerEventHandler("button_action",function(_,event) enter(event.controller);return true end)
            elseif not menu.localButton then action(menu,"LOCAL",enter) end
            return menu
        end
        if menu.mainLobbyButton and menu.mainLobbyButton.setLabel then
            highlight(menu,menu.mainLobbyButton)
            menu.mainLobbyButton:setLabel("STEAM")
            if not string.find(data, "A\tsteam\tonline\n", 1, true) then
                menu.mainLobbyButton:registerEventHandler("button_action",function()
                    send("bo2_unc_steam")
                    return true
                end)
            end
        end
        menu.uncRowWidth = 290
        if not menu.localButton then
            action(menu,"LOCAL",function(c)
                menu:processEvent({name="open_local_match_lobby",controller=c or controller})
            end)
        end
        action(menu,"SERVER BROWSER",function(c) menu:openPopup("BO2Servers",c or controller) end)
        local pending, owner, polls
        action(menu,"HOST MATCH",function(c)
            if pending then return end
            sequence = sequence + 1
            pending, owner, polls = tostring(sequence), c or controller, 0
            send("bo2_unc_find setup:" .. pending)
        end)
        menu:registerEventHandler("bo2_unc_setup",function()
            if pending then
                local decision = snapshot()
                local state, ticket = string.match(decision,"^H\t(%a+)\t(%d+)\n")
                if ticket == pending and (state == "open" or state == "cancel") then
                    pending = nil
                    if state == "open" then
                        prepareLobby()
                        local localHost = not string.find(decision,"A\tsteam\tonline\n",1,true)
                            and Engine.SessionModeSetOffline ~= nil and Engine.SessionModeIsMode ~= nil
                            and CoD.SESSIONMODE_OFFLINE ~= nil
                        wantsLobby = {ticket=ticket,localHost=localHost}
                        if localHost then
                            local before = Engine.SessionModeIsMode(CoD.SESSIONMODE_OFFLINE)
                            restoreOffline = before == true or before == 1
                            localHostSession()
                        end
                        menu:processEvent({name="open_system_link_lobby",controller=owner})
                    end
                else
                    -- The game has a single command slot. Retry with the same form identity.
                    polls = polls + 1
                    if polls % 8 == 0 then send("bo2_unc_find setup:" .. pending) end
                end
            end
            return true
        end)
        menu:addElement(LUI.UITimer.new(250,"bo2_unc_setup",false,menu))
        action(menu,"ONLINE OPTIONS",function(c) menu:openPopup("BO2UNCOnline",c or controller) end)
        overview(menu,function() return pending~=nil end)
    end
    return menu
end
