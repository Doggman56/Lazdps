-- Starts lazdps.lua when this whole folder is in the MacroQuest lua folder: /lua run Lazdps-main small
-- Nothing to change here. Updates replace lazdps.lua, not this file.
local here = debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or ''
local run, problem = loadfile(here .. 'lazdps.lua')
if not run then
    print('\ar[LazDPS]\ax lazdps.lua has to be in the same folder as init.lua. ' .. tostring(problem))
    return
end
setfenv(run, getfenv(1))
return run(...)
