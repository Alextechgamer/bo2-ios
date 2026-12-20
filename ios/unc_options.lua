-- Loaded only in a UNC Multiplayer session.
local createGameTab = CoD.OptionsSettings.CreateGameTab
CoD.OptionsSettings.CreateGameTab = function(manager, controller)
    local tab = createGameTab(manager, controller)
    if UIExpression.IsInGame() ~= 1 then
        local browser = manager.buttonList:addButton("UNC SERVER BROWSER")
        browser:registerEventHandler("button_action", function(_, event)
            Engine.Exec(event.controller or controller, "bo2_unc_browser")
            return true
        end)
    end
    return tab
end
