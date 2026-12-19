-- Zombies main menu: the stock menu's rows plus SERVER BROWSER, STEAM, the same as
-- Multiplayer (unc_mainmenu.lua, whose helpers and server browser this file shares in text), and the ready-up row of the
-- Zombies lobby (zombie_ready.lua), and hosting (the HOST MATCH popup and the UNC lobby of unc_mainmenu.lua, adapted: ZM-HOST-098).
-- Load the mode's original menu constructors before adding UNC navigation.
require("T6.BO2StockZombieMainMenu")
local sequence = 0
local function snapshot()
    sequence = sequence + 1
    local module = "T6.BO2UNCList_" .. tostring(sequence)
    local padded = require(module)
    package.loaded[module] = nil
    local last = string.find(padded, "\n ", 1, true)
    return last and string.sub(padded, 1, last) or padded
end

-- The engine remembers a module name once it has loaded it, even after package.loaded is cleared: a second press of the same
-- row never reached the launcher. Every request gets a name of its own (an extra folder level; the game reads only the last part).
local requests = 0
local function send(command)
    local encoded = string.gsub(command, ".", function(ch)
        return string.format("%02x", string.byte(ch))
    end)
    requests = requests + 1
    local module = "T6.R" .. requests .. ".BO2UNCAction_" .. encoded
    package.loaded[module] = nil
    require(module)
    package.loaded[module] = nil
end

-- The Multiplayer pages draw the UNC globe (the material ui_globe); the Zombies zone has no such material (it draws as a
-- checkerboard), so the pages here get a plain dark backdrop over the blurred main menu.
local function addOnlineGlobe(menu)
    local backdrop = LUI.UIImage.new()
    backdrop:setLeftRight(true, true, 0, 0)
    backdrop:setTopBottom(true, true, 0, 0)
    backdrop:setRGB(0.03, 0.035, 0.04)
    backdrop:setAlpha(0.82)
    backdrop:setPriority(-100)
    menu:addElement(backdrop)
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
        -- ONLINE OPTIONS was merged into this page: its rows now live here.
        action(menu,"FIND MATCH",function() send("bo2_unc_find popular") end)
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

-- 0.8.21: the RECENT / POPULAR panel beside the main menu is gone (it polled the directory every 20 s); both lists stay in SERVER BROWSER.

-- READY UP in the local lobby (the same as zombie_ready.lua).
local function localMember(controller)
    for _, member in pairs(Engine.GetPlayersInLobby() or {}) do
        if type(member) == "table" and (member.isLocal == true or member.isLocal == 1)
            and member.controller == controller then return member end
    end
end
local function addReady(pane)
    if not pane.body or not pane.body.buttonList then return end
    local list = pane.body.buttonList
    local button = list:addButton("READY UP")
    local start = pane.body.startMatchButton
    local first = list:getFirstChild()
    if start and start:getParent() == list then
        button:close()
        button:addElementAfter(start)
    elseif first and first ~= button then
        button:close()
        button:addElementBefore(first)
    end
    if list.setLayoutCached then list:setLayoutCached(false) end
    if LUI.UIVerticalList and LUI.UIVerticalList.UpdateNavigation then LUI.UIVerticalList.UpdateNavigation(list) end
    button:registerEventHandler("bo2_ready_update", function(self)
        local player = localMember(pane.panelManager.m_ownerController)
        if player then
            self:enable()
            self:setLabel((player.isReady == true or player.isReady == 1) and "UNREADY" or "READY UP")
        else
            self:disable()
        end
        return true
    end)
    button:registerEventHandler("button_action", function(_, event)
        local player = localMember(event.controller)
        if player then
            local ready = player.isReady == true or player.isReady == 1
            Engine.ExecNow(event.controller, ready and "xpartyready 0" or "xpartyready 1")
        end
        return true
    end)
    button:processEvent({name="bo2_ready_update"})
    button:addElement(LUI.UITimer.new(250, "bo2_ready_update", false, button))
end
local readyInstalled = false
local function installReady()
    if readyInstalled then return end
    require("T6.Menus.PrivateLocalGameLobby")
    local populate = CoD.PrivateLocalGameLobby.PopulateButtons
    CoD.PrivateLocalGameLobby.PopulateButtons = function(pane, ...)
        local result = populate(pane, ...)
        addReady(pane)
        return result
    end
    readyInstalled = true
end


-- ---- UNC lobby for Zombies hosting ----
local wantsLobby
local leftLobby = false
local uncPrepInfo
-- Zombies: the same System Link private session the Multiplayer host uses (spike of ZM-HOST-098: with these four calls the
-- Zombies lobby starts a party host, words 0x11d0ad4/dc/e0 = 1).
local function localHostSession()
    Engine.SessionModeSetOnlineGame(false)
    Engine.SessionModeSetOffline(true)
    Engine.SessionModeSetSystemLink(true)
    Engine.GameModeSetMode(CoD.GAMEMODE_PRIVATE_MATCH)
end
local function token(value)
    return (string.gsub(value or "", "[^%w_%-]", ""))
end
local function prepareLobby()
    require("T6.Menus.PrivateLocalGameLobby")
    if CoD.PrivateLocalGameLobby.uncInstalled then return end
    CoD.PrivateLocalGameLobby.uncInstalled = true
    local original = LUI.createMenu.PrivateLocalGameLobby
    LUI.createMenu.PrivateLocalGameLobby = function(controller, ...)
        local lobby = original(controller, ...)
        -- After a match this game may still be hosting. Its lobby then takes over the same listing.
        local resumed = not wantsLobby and not leftLobby and string.match(snapshot(),"H\tresume\t(%d+)\n")
        local ticket = wantsLobby or resumed
        local wasWanted = wantsLobby
        wantsLobby = nil
        if not ticket then return lobby end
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
        directory:setTopBottom(false,false,-48,-25)
        directory:setFont(CoD.fonts.Default)
        directory:setAlignment(LUI.Alignment.Left)
        directory:setRGB(1,0.66,0.31)
        lobby:addElement(directory)
        local activity = LUI.UIText.new()
        activity:setLeftRight(true,false,0,450)
        activity:setTopBottom(false,false,-17,6)
        activity:setFont(CoD.fonts.Default)
        activity:setAlignment(LUI.Alignment.Left)
        lobby:addElement(activity)
        local function settingsNow()
            local mode = token(Dvar.ui_gametype:get())
            local group = token(Dvar.ui_zm_gamemodegroup:get())
            -- The group dvar can still be 0 while the lobby builds; the stock pairs are zclassic, zsurvival (standard) and zencounter (grief).
            if group == "" or group == "0" then
                group = (mode == "zstandard" and "zsurvival") or (mode == "zgrief" and "zencounter") or mode
            end
            return token(Dvar.ui_mapname:get()), mode, token(Dvar.ui_zm_mapstartlocation:get()), group
        end
        local function report()
            sequence = sequence + 1
            local map, mode, location, group = settingsNow()
            send("bo2_unc_find host:" .. ticket .. ":" .. tostring(math.max(1,players)) .. ":" .. (starting and "1" or "0") .. ":" ..
                map .. ":" .. mode .. ":" .. location .. ":" .. group .. ":" .. tostring(sequence))
        end
        local function start(reason)
            if canStart and not starting then
                -- Same three calls as the Multiplayer menu (qa095): the offline bit stays as the lobby set it, or the game comes back to a LOCAL lobby.
                Engine.SessionModeSetOnlineGame(false)
                Engine.SessionModeSetSystemLink(true)
                Engine.GameModeSetMode(CoD.GAMEMODE_PRIVATE_MATCH)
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
            local map, mode, location, group = settingsNow()
            local settings = map .. ":" .. mode .. ":" .. location .. ":" .. group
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
                    -- After a match, leave time for everyone's menus to load and for a map change.
                    local countdown = resumed and 30 or 5
                    activity:setText((resumed and "NEXT MATCH IN " or "STARTING IN ") .. tostring(countdown+1-ticks))
                    if ticks >= countdown then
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

-- HOST MATCH popup. The game keeps the lobby name, the access and the PIN (the PIN never leaves it). This menu shows the
-- form line the game publishes ("F", form, last verb acknowledged, name, private, PIN set) and sends short verbs. The
-- game has a single command slot and every publish replaces the whole snapshot, so a verb is repeated until the form
-- line acknowledges it. Cancelling and opening the lobby are finished by the main menu's timer: the popup may be gone.
local hostForm
local function hostSend(form, verb)
    send("bo2_unc_find hf:" .. form.ticket .. ":" .. tostring(form.seq) .. ":" .. verb)
    form.sentAt = form.polls
end
local function hostCommand(verb)
    local form = hostForm
    if not form or form.closing or form.result then return end
    form.seq = form.seq + 1
    form.verb = verb
    hostSend(form, verb)
end
local function hostCancel()
    local form = hostForm
    if not form or form.closing or form.result then return end
    form.closing = true
    form.seq = form.seq + 1
    form.verb = "no"
    hostSend(form, "no")
end
local function closeHostPopup(form)
    if form.popup and not form.popupClosing then
        form.popupClosing = form.polls
        form.popup:processEvent({name="button_prompt_back", controller=form.owner})
    end
end
local function hostPump()
    local form = hostForm
    if not form then return end
    form.polls = form.polls + 1
    local data = snapshot()
    local ticket, ack, name, private, pin = string.match(data, "F\t(%d+)\t(%d+)\t([^\t\n]*)\t(%d)\t(%d)\n")
    local state, answered = string.match(data, "H\t(%a+)\t(%d+)\n")
    if ticket == form.ticket then
        form.seen, form.ack, form.name = true, tonumber(ack), name
        form.private, form.pinSet = private == "1", pin == "1"
    end
    if answered == form.ticket and (state == "open" or state == "cancel") and not form.result then
        form.result = state
    end
    if form.result then
        closeHostPopup(form)
        -- Let the popup leave before the lobby opens over the main menu.
        if form.popupClosing and form.polls - form.popupClosing < 2 then return end
        hostForm = nil
        if form.result == "open" then
            prepareLobby()
            wantsLobby = form.ticket
            localHostSession()
            form.menu:processEvent({name="open_system_link_lobby", controller=form.owner})
        end
        return
    end
    if form.verb and form.ack < form.seq then
        if form.polls - form.sentAt >= 8 then hostSend(form, form.verb) end
    elseif not form.seen then
        if form.polls % 8 == 0 then send("bo2_unc_find setup:" .. form.ticket) end
    elseif not form.opened then
        form.opened = true
        form.menu:openPopup("BO2HostLobby", form.owner)
    end
end

LUI.createMenu.BO2HostLobby = function(controller)
    local form = hostForm
    local popup = CoD.Menu.NewSmallPopup("BO2HostLobby")
    popup:setOwner(controller)
    -- Taller than the stock small popup: title, two lines and five rows do not fit its 256.
    popup:setTopBottom(false, false, -150, 150)
    -- The stock background keeps its own 256 height. Cover it with a panel the height of the list.
    local function panelPiece(x1, x2, y1, y2, left, right, top, bottom, r, g, b, a)
        local piece = LUI.UIImage.new()
        piece:setLeftRight(left, right, x1, x2)
        piece:setTopBottom(top, bottom, y1, y2)
        piece:setRGB(r, g, b)
        piece:setAlpha(a)
        popup:addElement(piece)
    end
    panelPiece(-12, 12, 0, -34, true, true, true, true, 0.13, 0.135, 0.15, 0.97)
    panelPiece(-12, 12, 0, 2, true, true, true, false, 0.45, 0.46, 0.5, 1)
    panelPiece(-12, 12, -36, -34, true, true, false, true, 0.45, 0.46, 0.5, 1)
    panelPiece(-12, -10, 0, -34, true, false, true, true, 0.45, 0.46, 0.5, 1)
    panelPiece(10, 12, 0, -34, false, true, true, true, 0.45, 0.46, 0.5, 1)
    if form then form.popup = popup end
    -- Text at height 22 or more only: the small font the game picks below 21 draws garbled or blank on iOS.
    local function line(top, rightAligned, orange, text, big)
        local control = LUI.UIText.new()
        control:setLeftRight(true, true, 14, -14)
        control:setTopBottom(true, false, top, top + 22)
        control:setFont(CoD.fonts.Default)
        control:setAlignment(rightAligned and LUI.Alignment.Right or LUI.Alignment.Left)
        if orange then control:setRGB(1, 0.62, 0.28) end
        control:setText(text)
        popup:addElement(control)
        return control
    end
    popup:addTitle("UNC LOBBY")
    line(8, true, true, "MOD: NONE")
    line(48, false, false, "Public: anyone in the SERVER BROWSER can join.")
    line(70, false, false, "Private lobbies stay listed, with a lock.")
    local list = CoD.ButtonList.new({leftAnchor=true, rightAnchor=true, left=14, right=-14,
        topAnchor=true, bottomAnchor=false, top=98, bottom=98 + 5 * 44})
    popup:addElement(list)
    local hostButton = list:addButton("HOST LOBBY")
    local nameButton = list:addButton("NAME: ")
    local accessButton = list:addButton("ACCESS: PUBLIC")
    local pinButton = list:addButton("PIN: NONE")
    local cancelButton = list:addButton("CANCEL")
    local function press(button, callback)
        button:registerEventHandler("button_action", function()
            callback()
            return true
        end)
    end
    press(hostButton, function() hostCommand("go") end)
    press(nameButton, function() hostCommand("name") end)
    press(accessButton, function() hostCommand("acc") end)
    press(pinButton, function() hostCommand("pin") end)
    press(cancelButton, function()
        hostCancel()
        local f = hostForm
        if f and f.popup == popup then closeHostPopup(f) end
    end)
    popup:registerEventHandler("button_prompt_back", function(self, event)
        local f = hostForm
        if f and f.popup == popup then
            if not f.result then hostCancel() end
            f.popupClosing = f.popupClosing or f.polls
        end
        return CoD.Menu.ButtonPromptBack(self, event)
    end)
    local function refresh()
        local f = hostForm
        if not f or not f.seen then return end
        local name = f.name
        if #name > 22 then name = string.sub(name, 1, 19) .. "..." end
        nameButton:setLabel("NAME: " .. name)
        accessButton:setLabel("ACCESS: " .. (f.private and "PRIVATE" or "PUBLIC"))
        pinButton:setLabel("PIN: " .. (f.pinSet and "SET" or "NONE"))
    end
    popup:registerEventHandler("bo2_host_form", function()
        hostPump()
        refresh()
        return true
    end)
    popup:addElement(LUI.UITimer.new(250, "bo2_host_form", false, popup))
    refresh()
    popup:addBackButton()
    popup:addSelectButton()
    hostButton:processEvent({name="gain_focus", controller=controller})
    return popup
end

local stock = LUI.createMenu.MainMenu
local wantsSteam   -- the controller that chose STEAM while the game was offline
LUI.createMenu.MainMenu = function(controller,...)
    -- A main menu is a new one unless the launcher still holds H resume (published at match end, gone once hosting ends or the lobby
    -- reports again). Not shown to be needed in the simulator tests: the lobby came back without a main menu being built; kept as a guard.
    leftLobby = not string.match(snapshot(),"H\tresume\t(%d+)\n")
    pcall(prepareLobby)
    local menu = stock(controller,...)
    if not CoD.isZombie or not menu.buttonList then return menu end
    installReady()
    local function online() return string.find(snapshot(),"A\tsteam\tonline\n",1,true) ~= nil end
    if menu.mainLobbyButton and menu.mainLobbyButton.setLabel then
        highlight(menu,menu.mainLobbyButton)
        menu.mainLobbyButton:setLabel("STEAM")
        -- The launcher can connect while this menu is open, so look when STEAM is pressed, not when the menu opens.
        local function enterSteam(c)
            wantsSteam = nil
            menu:processEvent({name="open_main_lobby_requested",controller=c or controller})
        end
        menu.mainLobbyButton:registerEventHandler("button_action",function(_,event)
            if online() then
                enterSteam(event.controller)
            else
                wantsSteam = event.controller or controller
                send("bo2_unc_steam")
            end
            return true
        end)
        menu:registerEventHandler("bo2_unc_steam_ready",function()
            if wantsSteam and online() then enterSteam(wantsSteam) end
            return true
        end)
        menu:addElement(LUI.UITimer.new(500,"bo2_unc_steam_ready",false,menu))
    end
    -- Same list placement as the Multiplayer menu (room for the extra rows without the list scrolling), moved down by
    -- most of a row so that QUIT stays where the stock Zombies menu has it and the first row clears the logo.
    local rowHeight, prompt = CoD.CoD9Button.Height, CoD.ButtonPrompt.Height
    local place = {leftAnchor=true,rightAnchor=false,left=6,right=296,
        topAnchor=false,bottomAnchor=true,top=-rowHeight*11-prompt+rowHeight*0.83,bottom=rowHeight-prompt+rowHeight*0.83,alpha=1}
    menu.buttonList:registerAnimationState("default",place)
    menu.buttonList:setLeftRight(true,false,place.left,place.right)
    menu.buttonList:setTopBottom(false,true,place.top,place.bottom)
    if not menu.localButton then
        action(menu,"LOCAL",function(c)
            menu:processEvent({name="open_local_match_lobby",controller=c or controller})
        end)
    end
    action(menu,"SERVER BROWSER",function(c)
        if online() then send("bo2_unc_find unc")
        else menu:openPopup("BO2Servers",c or controller) end
    end)
    local function beginHost(c)
        if hostForm and not hostForm.closing then return end
        sequence = sequence + 1
        hostForm = {ticket=tostring(sequence), owner=c or controller, menu=menu, polls=0, seq=0, ack=0, sentAt=0}
        send("bo2_unc_find setup:" .. hostForm.ticket)
    end
    action(menu,"HOST MATCH",function(c) beginHost(c) end)
    menu:registerEventHandler("bo2_unc_setup",function()
        hostPump()
        return true
    end)
    menu:addElement(LUI.UITimer.new(250,"bo2_unc_setup",false,menu))
    return menu
end
local okPrep, errPrep = pcall(prepareLobby)
uncPrepInfo = tostring(okPrep) .. ":" .. tostring(errPrep)
-- READY UP must not depend on the main menu being built: when a match ends the game re-runs this file (new chunk, fresh CoD
-- tables) and brings the lobby back without a main menu (ZM-HOST-098 / SIM-100: pb=0 ri=false in the resumed lobby), so the
-- PopulateButtons wrapper is installed here as well. installReady() is idempotent (readyInstalled), the main menu still calls it.
pcall(installReady)
