-- Run in ios/ with Lua 5.1. Exercise the installed menu's button and timer handlers.
local data, commands, players, labels = "", {}, {}, {}
package.preload["T6.BO2StockMainMenu"] = function() end
package.preload["T6.Menus.PrivateLocalGameLobby"] = function() end
table.insert(package.loaders,function(module)
    if string.match(module,"^T6%.BO2UNCList_%d+$") then return function() return data end end
    local hex = string.match(module,"^T6%.BO2UNCAction_(%x+)$")
    if hex then return function()
        commands[#commands+1] = string.gsub(hex,"..",function(pair) return string.char(tonumber(pair,16)) end)
    end end
end)

local node = {}
node.__index = node
local function new() return setmetatable({buttons={},events={}},node) end
local function noop() end
for _,name in ipairs({"setLeftRight","setTopBottom","setPriority","setImage","setupGlobe","setShaderVector",
        "setRGB","setAlpha","setFont","setAlignment","addElement","setOwner","addTitle","addBackButton","addSelectButton","close"}) do
    node[name]=noop
end
function node:registerEventHandler(name,callback) self.events[name]=callback end
function node:processEvent(e)
    if self.events[e.name] then return self.events[e.name](self,e) end
end
function node:addButton(label)
    local button=new()
    button.label=label
    self.buttons[#self.buttons+1]=button
    return button
end
function node:isInFocus() return false end
function node:setLeftRight(leftAnchor,rightAnchor,left,right) self.width=right-left end
function node:setLabel(label) self.label=label end
function node:setTitle(title) self.title=title end
function node:setText(text) self.text=text end
function node:enable() self.enabled=true end
function node:disable() self.enabled=false end
function node:openPopup(name,controller) self.popup=LUI.createMenu[name](controller) end
local function press(menu,label)
    for _,button in ipairs(menu.buttonList.buttons) do
        if button.label==label then button:processEvent({name="button_action",controller=0}); return end
    end
    error("Missing action " .. label)
end
local function tick(menu,event) menu:processEvent({name=event}) end
RegisterMaterial=noop
CoD={Menu={New=new,TitleHeight=36},ButtonList={new=new},ButtonPrompt={Height=20},PrivateLocalGameLobby={},fonts={Default="font"}}
LUI={UIElement={new=new},UIImage={new=new},UITimer={new=new},createMenu={},Alignment={Left=0},
    UIText={new=function() local label=new(); labels[#labels+1]=label; return label end}}
Engine={GetPlayersInLobby=function() return players end}
local fullNames,friendlyNames=0,0
Engine.SetProfileVar=function(controller,key,value)
    assert(controller==0 and key=="team_indicator" and value==0)
    fullNames=fullNames+1
end
Engine.SetDvar=function(key,value)
    assert(key=="cg_drawFriendlyNames" and value==1)
    friendlyNames=friendlyNames+1
end
local systemLink,online,privateMode
local offline=false
CoD.SESSIONMODE_OFFLINE=0
Engine.SessionModeIsMode=function(mode) assert(mode==0) return offline end
Engine.SessionModeSetOffline=function(value) offline=value end
CoD.GAMEMODE_PRIVATE_MATCH=1
Engine.SessionModeSetOnlineGame=function(v) online=v end
Engine.SessionModeSetSystemLink=function(v) systemLink=v end
Engine.GameModeSetMode=function(v) privateMode=v end
local map="mp_test"
Dvar={ui_mapname={get=function() return map end},ui_gametype={get=function() return "tdm" end}}
local lobby, starts, cancelled
LUI.createMenu.PrivateLocalGameLobby=function()
    lobby=new()
    lobby.title="SYSTEM LINK"
    lobby.panelManager={panels={buttonPane={titleText=lobby.title}}}
    lobby.buttonPane={body={startMatchButton=new()}}
    starts,cancelled=0,0
    lobby:registerEventHandler("start_game",function() starts=starts+1 end)
    lobby:registerEventHandler("cancel_start_game",function() cancelled=cancelled+1 end)
    return lobby
end
LUI.createMenu.MainMenu=function()
    local menu=new()
    menu.buttonList=new()
    menu.localButton=new()
    menu:registerEventHandler("open_system_link_lobby",function(_,event)
        assert(event.controller==0)
        LUI.createMenu.PrivateLocalGameLobby(event.controller)
    end)
    return menu
end
dofile("unc_mainmenu.lua")
local main=LUI.createMenu.MainMenu(0)
assert(fullNames==1 and friendlyNames==1)
for _,button in ipairs(main.buttonList.buttons) do
    if button.label=="SERVER BROWSER" or button.label=="ONLINE OPTIONS" then assert(button.width>=260) end
end
local function request()
    press(main,"HOST MATCH")
    return assert(string.match(commands[#commands],"^bo2_unc_find setup:(%d+)$"))
end
local first=request()
local queued=#commands
press(main,"HOST MATCH")
for i=1,25 do tick(main,"bo2_unc_overview") end
assert(#commands==queued)
data="H\topen\t999999\n"
for i=1,8 do tick(main,"bo2_unc_setup") end
assert(not lobby and #commands==queued+1 and commands[#commands]=="bo2_unc_find setup:"..first)
data="H\tcancel\t"..first.."\n"
tick(main,"bo2_unc_setup")
assert(not lobby)
local second=request()
assert(first~=second)
data="H\topen\t"..first.."\n"
tick(main,"bo2_unc_setup")
assert(not lobby)
data="H\topen\t"..second.."\n"
tick(main,"bo2_unc_setup")
assert(lobby and lobby.title=="UNC LOBBY" and lobby.panelManager.panels.buttonPane.titleText=="UNC LOBBY")
local start=lobby.buttonPane.body.startMatchButton
players={{},{isBot=1},{isGuest=true}}
data="H\tstatus\tNO DIRECTORY REPLY. RETRYING\n"
tick(lobby,"bo2_unc_wait")
assert(start.label=="START MATCH" and not start.enabled)
assert(string.find(labels[#labels-1].text,"NO DIRECTORY REPLY",1,true))
assert(string.match(commands[#commands],"^bo2_unc_find host:"..second..":1:0:mp_test:tdm:%d+$"))
tick(start,"button_action")
assert(starts==0)
data="H\tstatus\tLIVE - ABC\n"
tick(lobby,"bo2_unc_wait")
assert(start.label=="START MATCH" and start.enabled and labels[#labels].text=="WAITING FOR PLAYERS")
tick(start,"button_action")
assert(starts==1 and string.match(commands[#commands],"^bo2_unc_find host:"..second..":1:1:"))
assert(offline and systemLink and online==false and privateMode==CoD.GAMEMODE_PRIVATE_MATCH)
for i=1,3 do tick(lobby,"bo2_unc_wait") end
assert(starts==1 and cancelled==0 and string.match(commands[#commands],"^bo2_unc_find host:"..second..":1:1:"))
map="mp_other"
tick(lobby,"bo2_unc_wait")
assert(cancelled==1)
players={{},{}}
for i=1,5 do tick(lobby,"bo2_unc_wait") end
assert(starts==2)
assert(string.match(commands[#commands],"^bo2_unc_find host:"..second..":2:1:"))
players={{}}
tick(lobby,"bo2_unc_wait")
assert(cancelled==1 and string.match(commands[#commands],"^bo2_unc_find host:"..second..":2:1:"))
players={}
tick(lobby,"bo2_unc_wait")
assert(cancelled==1)
players={{},{}}
tick(lobby,"bo2_unc_wait")
assert(starts==2 and cancelled==1)
players={{}}
for i=1,3 do tick(lobby,"bo2_unc_wait") end
assert(cancelled==2)
players={{},{}}
for i=1,5 do tick(lobby,"bo2_unc_wait") end
assert(starts==3)

data="I\tstatus\tRefresh\nS\tabc\tlobby\ttdm\t1\t18\tmp_a\t1\t0\t1\tRecent room\n"..
    "S\tdef\tmatch\ttdm\t8\t18\tmp_b\t0\t0\t0\tBusy room\n"
tick(main,"bo2_unc_overview")
assert(labels[3].text=="1/18   Recent room" and labels[4].text=="")
assert(labels[5].text=="8/18   Busy room" and labels[6].text=="1/18   Recent room")
assert(labels[7].text=="[PIN] IN LOBBY  |  a  |  tdm")
assert(labels[9].text=="PLAYING  |  b  |  tdm")
press(main,"SERVER BROWSER")
local browser=main.popup
press(browser,"RECENT")
local recent=browser.popup.buttonList.buttons
assert(string.find(recent[#recent].label,"[PIN] Recent room",1,true))
recent[#recent]:processEvent({name="button_action"})
assert(commands[#commands]=="bo2_unc_join abc")
press(browser,"POPULAR")
local popular=browser.popup.buttonList.buttons
assert(string.find(popular[#popular-1].label,"Busy room",1,true))
press(browser,"FILTERS")
press(browser.popup,"MAP  ALL")
local filtered=LUI.createMenu.BO2Servers(0)
local filteredRows=filtered.buttonList.buttons
assert(string.find(filteredRows[#filteredRows].label,"Recent room",1,true))
for _,row in ipairs(filteredRows) do assert(not string.find(row.label,"Busy room",1,true)) end
data="I\tstatus\tRefresh\nS\tdef\tmatch\ttdm\t18\t18\tmp_b\t0\t0\t0\tBusy room\n"
tick(main,"bo2_unc_overview")
assert(labels[7].text=="" and labels[9].text=="FULL  |  b  |  tdm" and labels[10].text=="")
press(filtered,"FILTERS")
press(filtered.popup,"MAP  mp_a")
assert(filtered.popup.buttonList.buttons[3].label=="MAP  mp_b")
local lan=LUI.createMenu.PrivateLocalGameLobby(0)
assert(lan.title=="SYSTEM LINK" and lan.panelManager.panels.buttonPane.titleText=="SYSTEM LINK")
main=LUI.createMenu.MainMenu(0)
assert(fullNames==1 and friendlyNames==1) -- allow manual changes after opening settings
assert(offline==false)
local steamTicket=request()
data="H\topen\t"..steamTicket.."\nA\tsteam\tonline\n"
tick(main,"bo2_unc_setup")
assert(not offline and lobby.title=="UNC LOBBY")
print("UNC host menu: setup retry, stale response, cancel, confirm, membership, manual/automatic start, directory views passed")
