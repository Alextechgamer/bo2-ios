-- Run from the ios directory with a Lua 5.1 interpreter.
package.preload["T6.BO2StockZombieMainMenu"] = function() end
package.preload["T6.Menus.PrivateLocalGameLobby"] = function() end
CoD = {isZombie=true, PrivateLocalGameLobby={PopulateButtons=function() return "stock" end}}
local roster = {{isLocal=0, controller=0, isReady=1}, {isLocal=1, controller=0, isReady=0}}
local sent = {}
Engine = {
    GetPlayersInLobby=function() return roster end,
    ExecNow=function(controller, cmd) assert(controller == 0); table.insert(sent, cmd) end
}
LUI = {UITimer={new=function() return {} end}}
local button = {
    close=function() end,
    addElementAfter=function(self, other) self.after=other end,
    addElementBefore=function(self, other) self.before=other end,
    registerEventHandler=function(self, name, fn) self[name]=fn end,
    processEvent=function(self, event) self[event.name](self, event) end,
    setLabel=function(self, text) self.label=text end,
    enable=function(self) self.enabled=true end, disable=function(self) self.enabled=false end,
    addElement=function() end
}
local first = {}
local list = {addButton=function() return button end, getFirstChild=function() return first end}
local start = {getParent=function() return list end}
local pane = {body={buttonList=list, startMatchButton=start}, panelManager={m_ownerController=0}}
LUI.createMenu = {MainMenu=function() return {buttonList=list, localButton=true} end}
dofile("zombie_ready.lua")
LUI.createMenu.MainMenu(0)
assert(CoD.PrivateLocalGameLobby.PopulateButtons(pane) == "stock" and button.after == start)
assert(button.enabled and button.label == "READY UP")
button:processEvent({name="button_action", controller=1})
assert(#sent == 0)
button:processEvent({name="button_action", controller=0})
assert(sent[1] == "xpartyready 1")
roster[2].isReady=true
button:processEvent({name="bo2_ready_update"})
assert(button.label == "UNREADY")
button:processEvent({name="button_action", controller=0})
assert(sent[2] == "xpartyready 0")
pane.body.startMatchButton=nil
CoD.PrivateLocalGameLobby.PopulateButtons(pane)
assert(button.before == first)
roster = {}
button:processEvent({name="bo2_ready_update"})
button:processEvent({name="button_action", controller=0})
assert(not button.enabled and #sent == 2)
