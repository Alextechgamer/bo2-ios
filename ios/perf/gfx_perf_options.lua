-- Performance Mode row in the game's own Graphics options tab (Multiplayer and Zombies).
-- The runtime serves this chunk in place of ui/t6/menus/optionssettings.lua. The stock chunk (or, in a UNC session, the
-- UNC-extended one) stays reachable under the private name T6.BO2StockOptionsSettings, so it is whatever the game shipped.
-- Nothing here may break the stock menu: every addition is guarded.
require("T6.BO2StockOptionsSettings")

local DVAR = "bo2_performance_mode"

-- Tell the runtime. The runtime answers the require() by name (no file): ...PerfModeOn / ...PerfModeOff.
local function notify(value)
    local name = value == 1 and "T6.BO2PerfModeOn" or "T6.BO2PerfModeOff"
    package.loaded[name] = nil
    pcall(require, name)
    package.loaded[name] = nil
end

-- The selector also calls this while the row is built (once per choice it selects). Only a real change counts: while the row
-- is built nothing is reported, and the dvar is "" until the runtime has set it from the saved default, which must not
-- overwrite that default with Off.
local building = false
local function choose(choice)
    if building then return end
    local current = UIExpression.DvarString(nil, DVAR)
    if current == "" or current == tostring(choice.value) then return end
    Engine.SetDvar(DVAR, choice.value)
    notify(choice.value)
end

local createGraphicsTab = CoD.OptionsSettings and CoD.OptionsSettings.CreateGraphicsTab
if createGraphicsTab then
    CoD.OptionsSettings.CreateGraphicsTab = function(tab, controller)
        local container = createGraphicsTab(tab, controller)
        building = true
        pcall(function()
            local list = tab.buttonList
            if not list or not list.addDvarLeftRightSelector then return end
            list:addSpacer(CoD.CoD9Button.Height / 2)
            local row = list:addDvarLeftRightSelector(controller, "PERFORMANCE MODE", DVAR,
                "40 FPS LIMIT NOW. LOWER RESOLUTION AT NEXT START.")
            row:addChoice(controller, "OFF", 0, nil, choose)
            row:addChoice(controller, "ON", 1, nil, choose)
        end)
        building = false
        return container
    end
end
