require("T6.BO2StockZombieMainMenu")

-- Read the local member of the stock replicated roster, including changes
-- made by the game when it creates a fresh party or resets a player's state.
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

local installed = false
local function installReady()
    if installed then return end
    require("T6.Menus.PrivateLocalGameLobby")
    local populate = CoD.PrivateLocalGameLobby.PopulateButtons
    CoD.PrivateLocalGameLobby.PopulateButtons = function(pane, ...)
        local result = populate(pane, ...)
        addReady(pane)
        return result
    end
    installed = true
end

local stock = LUI.createMenu.MainMenu
LUI.createMenu.MainMenu = function(controller, ...)
    local menu = stock(controller, ...)
    if not CoD.isZombie or not menu.buttonList then return menu end
    installReady()
    if not menu.localButton then
        local button = menu.buttonList:addButton("LOCAL")
        button:registerEventHandler("button_action", function(_, event)
            menu:processEvent({name="open_local_match_lobby",controller=event.controller or controller})
            return true
        end)
    end
    return menu
end
