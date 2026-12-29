--[[
  LazDPS - in-game damage, healing, tanking and death meter for Project Lazarus. Runs on ONE character, best on the tank.

  Install : put the whole folder in your MacroQuest lua folder. It runs by the folder's name.
  Run     : /lua run lazdps            (or /lua run lazdps small, to start as the little box)
  It reads that character's own EQ log as it is written, so nobody else needs logging or a script.
  It never targets, casts or moves. It only talks in chat when you press Post.

  Window  : bars for the current fight, colored by class (change the colors in COLOR below). Click a name for its
            abilities. Pick older fights from the list at the top (nameds are gold) or step through them with < and >. Small shrinks it to a little box.
            The little box shows only the current fight: the mob, total damage and DPS, then a bar with each total and
            the DPS next to the name. The fight clears 30 seconds after the mob dies (Keep). It has no background;
            put the mouse on it for the buttons, and to drag it. When somebody dies it says what killed them
            for 15 seconds; click that line for the whole story. It always starts on damage.
  Two logs: when this character dies or gets ported out, its log goes blind. Options has "Second log": pick another
            character on this PC, and whatever only that one saw is added in. Nothing is counted twice.
  Counting: pets count for their owner. DPS is damage over the length of the whole fight, the same clock for
            everyone. Laz logs many dagger throws twice; the second line is dropped.
            Damage too far from this character never reaches the log, so keep the group near.
  Healing : only what landed. Laz logs the healing that did something, so overhealing is not in here.
  Tanking : complete for this character. For everyone else the log has melee and DoTs, but not mob spells.
  Deaths  : who killed each player, and the last 10 seconds of hits, heals and mob casts before it.

  Commands: /ldps                 show / hide
            /ldps damage | healing | tanking | deaths     which one to show
            /ldps post [group|raid|guild|say]
            /ldps post Bob        send it to one person
            /ldps copy            copy the fight, to paste into Discord or anywhere else (Ctrl+V)
            /ldps log             the log of the fight you are looking at, or a search of the whole log: two words, a time, a results filter
            /ldps find Vasella    every fight with that mob in the whole log; click one to open it (part of a name is enough)
            /ldps small           small box on / off
            /ldps icon            just an icon. Click it to open again, right-click for the Big window, drag to move it
            /ldps big             the Big window
            /ldps scale 1.5       size of the small box, 0.7 to 3 (the - and + on it do the same)
            /ldps keep 30         seconds the small box keeps a fight after the mob dies (or: keep next, until the next fight)
            /ldps compare         two groups, two people or two fights side by side
            /ldps group Bob Fred  put Bob in Fred's group (remembered); /ldps group Bob auto goes back to the raid window
            /ldps groups          add up each raid group and compare them; again to go back to people
            /ldps top 5           how many names to show and post, 1 to 72 (or: top all)
            /ldps pet Fluffy Bob  say whose pet a named pet is (remembered). Two names is fine: /ldps pet Big Fluffy Bob
            /ldps gap 10          seconds without fighting that end a fight (default 10)
            /ldps load 50         read back further, in MB of log (it starts with the last 6 hours, or what Options says)
            /ldps second Bob      use this character's log too, for what this one misses (dead, ported, too far away).
                                  They have to be on this PC and on E3. "off" goes back to one. A full file name works too.
            /ldps log <file>      use this log file instead of finding it
            /ldps theme warrior   any class, my class, gold, glass, ember, stone or plain (also in Options)
            /ldps update          look for a new version now, or install the one it found
            /ldps stop
  Names   : optional file lazdps_names.txt in the MacroQuest config folder. One per line: Pet=Owner, or just a player.
--]]
local mq = require('mq')
local ImGui = require('ImGui')
local VERSION = '3.23'
local WHATS_NEW = 'Lighter in raids: fewer pet searches, slower redraw in fights, keeps 100 fights.'   -- one line; people see it before they update
local HOME = 'https://raw.githubusercontent.com/Doggman56/Lazdps/HEAD/init.lua'   -- where updates come from

local LOAD_MB   = { [1] = 75, [3] = 200, [6] = 300, [12] = 300, [0] = 300 }   -- hours to load at the start (0 = today) and the most MB for each
local KEEP      = 100      -- fights to remember
local CHUNK     = 16384    -- log to read at a time
local BUDGET    = .004     -- seconds of work per game frame, so the game never hitches
local POST_MAX  = 230      -- longest chat line to send

-- MacroQuest parks a script after 500 steps every frame ("turboNum"), far too few to read a log. This lifts that
-- for the current frame only (MacroQuest puts it back each frame); BUDGET is what keeps us short instead.
local function free() pcall(function() debug.sethook() end) end
free()

local function say(f, ...) print('\at[LazDPS]\ax ' .. (select('#', ...) > 0 and string.format(f, ...) or f)) end
local function try(f, d) local ok, v = pcall(f); if ok and v ~= nil then return v end return d end
for _ = 1, 120 do                          -- started while still logging in: wait for the character
    if try(function() return mq.TLO.MacroQuest.GameState() end, 'INGAME') == 'INGAME' and try(function() return mq.TLO.Me.CleanName() end) then break end
    mq.delay(500); free()
end
local ME = tostring(try(function() return mq.TLO.Me.CleanName() end, 'Unknown'))
local OWN = ME                             -- whose log the line being read is from ("You" in it means them)

local O = { chan = 'group', only = false, small = false, icon = false, gap = 10, top = 10, second = '', nameds = false, auto = false, theme = 'gold', solid = .94, back = 6, panel = false, scale = 1, keep = 30, mode = 'damage', who = '', groups = false, sword = false, grp = {}, moved = {} }   -- saved options
local began = os.time()                     -- the little box never shows a fight that ended before this
local pets, manual = {}, {}                -- pet name in small letters -> owner; manual = the ones you set
local whole = {}                           -- the log sometimes drops the space in a pet's name: "bigfluffy" -> "Big Fluffy"
local function twoWord(p, o)
    if not p:find(' ', 1, true) then return end
    local k = p:lower():gsub(' ', '')
    pets[k], whole[k] = o, p:gsub('%f[%a]%a', string.upper)
end
local listed, guess = {}, {}               -- pets known only from a list, checked in game when seen; classes from EQLogParser
local pc, npc = { [ME] = true }, {}        -- who is a player, who is a mob
local group, class, charm = {}, {}, {}     -- live: group members, class of each player, charmed pets
local ask = {}                             -- single names nobody has identified yet

-- ------------------------------------------------------------ options file
local OPT = string.format('%s/lazdps_%s.txt', tostring(mq.configDir), ME)
local function saveOptions()
    local fh = io.open(OPT, 'w'); if not fh then return end
    fh:write('chan=', O.chan, '\nwho=', O.who, '\nonly=', tostring(O.only), '\nsmall=', tostring(O.small), '\ngap=', O.gap, '\ntop=', O.top, '\nscale=', O.scale, '\nkeep=', O.keep, '\nsecond=', O.second, '\nnameds=', tostring(O.nameds), '\nauto=', tostring(O.auto), '\ntheme=', O.theme, '\nsolid=', O.solid, '\nback=', O.back, '\npanel=', tostring(O.panel), '\nicon=', tostring(O.icon), '\ngroups=', tostring(O.groups), '\nsword=', tostring(O.sword), '\n')
    for n, l in pairs(O.moved) do fh:write('put=', n, '>', l, '\n') end
    for n, l in pairs(O.grp) do fh:write('grp=', n, '>', l, '\n') end
    if O.log then fh:write('log=', O.log, '\n') end
    for p, o in pairs(manual) do fh:write('pet=', p, '>', o, '\n') end
    for p, o in pairs(pets) do if not listed[p] and not manual[p] then fh:write('own=', p, '>', o, '\n') end end
    for n, c in pairs(class) do fh:write('class=', n, '>', c, '\n') end
    fh:close()
end
do
    local fh = io.open(OPT, 'r')
    if fh then
        for l in fh:lines() do
            local k, v = l:match('^(%a+)=([^\r\n]+)')
            if k == 'who' then O.who = v:match('^%a+$') or ''
            elseif k == 'chan' or k == 'log' or k == 'second' or k == 'theme' then O[k] = v
            elseif k == 'only' or k == 'small' or k == 'nameds' or k == 'auto' or k == 'panel' or k == 'icon' or k == 'groups' or k == 'sword' then O[k] = v == 'true'
            elseif k == 'back' then O.back = LOAD_MB[tonumber(v)] and tonumber(v) or 6
            elseif k == 'solid' then O.solid = math.max(.3, math.min(1, tonumber(v) or O.solid))
            elseif k == 'gap' then O.gap = tonumber(v) or O.gap
            elseif k == 'top' then O.top = tonumber(v) or O.top
            elseif k == 'keep' then O.keep = math.max(0, tonumber(v) or O.keep)
            elseif k == 'scale' then O.scale = math.max(.7, math.min(3, tonumber(v) or 1))
            elseif k == 'class' then
                local n, c = v:match('^(%a+)>(%u%u%u)$')
                if n then class[n], pc[n] = c, true end   -- only players the game itself named are saved
            elseif k == 'own' then
                local p, o = v:match('^(%a+)>(%u%l+)$')
                if p and not pets[p] then pets[p], listed[p] = o, true end   -- checked in game again when seen
            elseif k == 'grp' then
                local n, l = v:match('^(%a+)>(%a+)$')
                if n then O.grp[n] = l end
            elseif k == 'put' then
                local n, l = v:match('^(%a+)>(%a+)$')
                if n then O.moved[n] = l end
            elseif k == 'pet' then
                local p, o = v:match('^(.-)>(.+)$')
                if p then p = p:lower(); manual[p], pets[p] = o, o; twoWord(p, o) end
            end
        end
        fh:close()
    end
end

do
    local how = tostring((...) or ''):lower()
    if how == 'small' then O.small, O.icon = true, false elseif how == 'icon' then O.icon = true end
end

local function fromList(p, o)
    p = p:lower()
    if not pets[p] then pets[p], listed[p] = o, true end
    pc[o] = true
end
do
    local fh = io.open(tostring(mq.configDir) .. '/lazdps_names.txt', 'r')
    if fh then
        for l in fh:lines() do
            local p, o = l:match('^(%a[%a ]*)=(%u%l+)%s*$')
            if p then fromList(p, o); twoWord(p, o) else
                p = l:match('^(%u%l+)%s*$')
                if p then pc[p] = true end
            end
        end
        fh:close()
    end
end
do
    local dir = tostring(os.getenv('APPDATA') or '') .. '/EQLogParser/config/Project/'
    local fh = io.open(dir .. 'petmapping.txt', 'r')
    if fh then
        for l in fh:lines() do
            local p, o = l:match('^(%a+)=(%u%l+)%s*$')
            if p then fromList(p, o) end
        end
        fh:close()
    end
    local SHORT = { Warrior = 'WAR', Cleric = 'CLR', Paladin = 'PAL', Ranger = 'RNG', ['Shadow Knight'] = 'SHD', Druid = 'DRU',
        Monk = 'MNK', Bard = 'BRD', Rogue = 'ROG', Shaman = 'SHM', Necromancer = 'NEC', Wizard = 'WIZ', Magician = 'MAG',
        Enchanter = 'ENC', Beastlord = 'BST', Berserker = 'BER' }
    fh = io.open(dir .. 'players.txt', 'r')
    if fh then                              -- used for colors only: some names on it are mobs
        for l in fh:lines() do
            local n, c = l:match('^(%u%l+)=%d*,([%a ]-)%s*$')
            if n and SHORT[c] then guess[n] = SHORT[c] end
        end
        fh:close()
    end
end

-- ------------------------------------------------------------ fights
local fights, F = {}, nil                  -- F = the fight going on
local stat = { repeats = 0, unread = 0 }
local dirty = true

local function cap(s) return (s:gsub('^%l', string.upper)) end
local function newPile() return { dmg = 0, att = {}, act = {} } end
local function closeFight() if F then F.over = true; F = nil; dirty = true end end
-- Hits taken and heals before anybody has struck a blow wait here, and are added if a fight does start.
-- Heals after the last blow wait in F.tail, and only count if the fight goes on.
local early = {}
local function touch(ts)
    F.any = math.max(F.any, ts)
    local tail = F.tail
    if tail then F.tail = nil; for _, e in ipairs(tail) do e[2]() end end
end
local function wait(ts, f, heal)
    while early[1] and (ts - early[1][1] > O.gap or #early > 2000) do table.remove(early, 1) end
    early[#early + 1] = { ts, f, heal }
end
local function fightAt(ts)
    if F and (ts - F.any > O.gap or ts < F.first - 5) then closeFight() end
    if not F then
        F = { first = ts, last = ts, any = ts, mobs = {}, act = {}, other = 0, tank = {}, heal = {}, t0 = ts, n = #fights > 0 and fights[#fights].n + 1 or 1 }
        fights[#fights + 1] = F
        if #fights > KEEP then table.remove(fights, 1) end
        local list = early
        early = {}
        for _, e in ipairs(list) do
            if ts - e[1] <= O.gap and ts >= e[1] and (not e[3] or F.t0 < ts) then
                F.t0 = math.min(F.t0, e[1])
                e[2]()
            end
        end
    end
    return F
end

-- "Bob`s doppelganger" -> Bob, "doppelganger"
local petOf
do
local PETWORD = { pet = true, doppelganger = true, warder = true, ward = true, familiar = true }
function petOf(name)
    local o, what = name:match("^(%u%l+)[`']s (.+)$")
    if o and (pc[o] or (PETWORD[what] and not npc[o])) then return o, what end
    local own = pets[name:lower()]
    if own then return own, name end
    own = charm[name:lower()]
    if own then return own, name end
end
end
-- A name nobody has introduced is judged by what it does: hitting mobs or trading heals with us speaks for it,
-- trading blows with us speaks against it. One charmed player or stray hit is not enough to change sides.
local score, friend = {}, {}
local function vote(n, d)
    if pc[n] or not n:match('^%u%l+$') or petOf(n) then return end
    local v = math.max(-60, math.min(60, (score[n] or 0) + d))
    score[n] = v
    local bad, good = v <= -3 or nil, v >= 3 or nil
    if npc[n] ~= bad or friend[n] ~= good then npc[n], friend[n], dirty, stat.sides = bad, good, true, (stat.sides or 0) + 1 end
end
local function ally(name)
    if name == 'You' or name == 'YOU' or name == 'Yourself' then return true end
    if pc[name] or friend[name] then return true end
    local o = petOf(name)
    return o ~= nil and (pc[o] or friend[o]) == true
end
-- The log sometimes writes a mob's name without its spaces: "TheLegendaryNexona`s pet"
local spaced = {}
local function mobName(name)
    name = cap(name:match("^(.+)[`']s corpse$") or name)
    if name:find(' ', 1, true) then
        local k = name:gsub(' ', ''):lower()
        local had = spaced[k]
        if not had or select(2, name:gsub(' ', '')) > select(2, had:gsub(' ', '')) then spaced[k] = name end
        return spaced[k]
    end
    return spaced[name:lower()] or name
end
-- is this one of ours being hit? A pet whose owner we do not know could be a mob's pet, so look at who is hitting it
local function onOurSide(mob, who)
    return ally(mob) or (petOf(mob) ~= nil and not ally(who))
end

local function pile(m, who, ts)
    local a = m.att[who]
    if not a then a = { dmg = 0, ab = {}, unseen = 0 }; m.att[who] = a end
    return a
end
local function skill(a, what)
    local s = a.ab[what]
    if not s then s = { dmg = 0, hits = 0, crits = 0, miss = 0, max = 0 }; a.ab[what] = s end
    return s
end
local function mobIn(f, name, ts)
    name = mobName(name)
    local m = f.mobs[name]
    if not m then m = { name = name, dmg = 0, att = {}, act = {}, first = ts, last = ts }; f.mobs[name] = m end
    return m
end

-- who really gets credit: name to file it under, and a prefix for a pet's abilities. nil = not ours
local function credit(who)
    if who == 'You' or who == 'YOU' then return OWN, '' end
    if pc[who] then return who, '' end
    if pets[who:lower()] then               -- filed under its own name; build() adds it to whoever owns it by then
        if listed[who:lower()] then ask[who] = ask[who] or 0 end   -- make sure the list is still right
        return whole[who:lower()] or who, ''
    end
    local o, what = petOf(who)
    if o then return o, '(' .. what .. ') ', who end
    if npc[who] or not who:match('^%a+$') or spaced[who:lower()] then return nil end
    ask[who] = ask[who] or 0
    return who, ''
end

local function active(ts) return F and ts - F.any <= O.gap end
local function tankRec(who, mob)
    if who == 'You' or who == 'YOU' then who = OWN end
    local t = F.tank[who]
    if not t then t = {}; F.tank[who] = t end
    mob = mobName(mob)
    local m = t[mob]
    if not m then m = { ab = {}, sec = {}, av = {} }; t[mob] = m end
    return m
end
-- the last seconds of what happened to each player, kept so a death can be explained
local RECAP = 10
local recent, order = {}, 0                 -- recent['*'] = mobs starting to cast
local function note(ts, who, e)
    if who == 'You' or who == 'YOU' then who = OWN end
    local list = recent[who]
    if not list then list = {}; recent[who] = list end
    while list[1] and (list[1].ts < ts - RECAP or list[1].ts > ts + 60 or #list > 400) do table.remove(list, 1) end
    order = order + 1
    e.ts, e.order = ts, order
    list[#list + 1] = e
end
local alerts = {}                           -- deaths that just happened, for the little box
local function died(ts, who, by)
    local d = { ts = ts, who = who, by = cap(by), ev = {}, took = 0, healed = 0, from = {} }
    for _, key in ipairs({ who, '*' }) do
        for _, e in ipairs(recent[key] or {}) do
            if e.ts >= ts - RECAP and e.ts <= ts then d.ev[#d.ev + 1] = e end
        end
    end
    table.sort(d.ev, function(a, b) if a.ts ~= b.ts then return a.ts < b.ts end return a.order < b.order end)
    local by = {}
    for _, e in ipairs(d.ev) do
        if e.hit then
            d.took = d.took + e.n
            if not d.biggest or e.n > d.biggest.n then d.biggest = e end
            local k = e.src .. ': ' .. e.what
            if not by[k] then by[k] = { name = k, n = 0, hits = 0 }; d.from[#d.from + 1] = by[k] end
            by[k].n, by[k].hits = by[k].n + e.n, by[k].hits + 1
        elseif e.heal then d.healed = d.healed + e.n end
    end
    table.sort(d.from, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.name < b.name end)
    recent[who] = nil
    if os.time() - ts <= 15 then alerts[#alerts + 1] = d end
    local function add(f) f.deaths = f.deaths or {}; f.deaths[#f.deaths + 1] = d; dirty = true end
    local last = fights[#fights]
    if active(ts) then add(F)
    elseif last and ts >= last.any and ts - last.any <= 30 then add(last)   -- died just after it ended
    else wait(ts, function() add(F) end) end                                -- ambushed: the fight is about to start
end

local taken, avoided, healed
function taken(ts, who, mob, n, what, again)
    if not again then note(ts, who, { hit = true, src = cap(mob), what = what, n = n }) end
    if not active(ts) then wait(ts, function() taken(ts, who, mob, n, what, true) end); return end
    local m = tankRec(who, mob)
    local s = skill(m, what)
    s.dmg, s.hits, s.max = s.dmg + n, s.hits + 1, math.max(s.max, n)
    m.sec[ts] = (m.sec[ts] or 0) + n
    dirty = true
end
function avoided(ts, who, mob, what, how)
    if not active(ts) then wait(ts, function() avoided(ts, who, mob, what, how) end); return end
    local m = tankRec(who, mob)
    local s = skill(m, what)
    s.miss = s.miss + 1
    m.av[how] = (m.av[how] or 0) + 1
    dirty = true
end
function healed(ts, who, target, n, spell, crit, again)
    if not again then
        note(ts, target, { heal = true, src = who or 'Unnamed', what = spell, n = n })
        if not active(ts) then wait(ts, function() healed(ts, who, target, n, spell, crit, true) end, true); return end
        if ts - F.any > 2 then
            F.tail = F.tail or {}
            F.tail[#F.tail + 1] = { ts, function() healed(ts, who, target, n, spell, crit, true) end }
            return
        end
    end
    local pre = ''
    if who and not pc[who] then
        local o, what = petOf(who)
        if o then who, pre = o, '(' .. what .. ') ' end
    end
    who = who or ''                         -- '' = the log does not say who healed
    local h = F.heal[who]
    if not h then h = { ab = {}, to = {} }; F.heal[who] = h end
    local s = skill(h, pre .. spell)
    s.dmg, s.hits, s.max = s.dmg + n, s.hits + 1, math.max(s.max, n)
    if crit then s.crits = s.crits + 1 end
    h.to[target] = (h.to[target] or 0) + n
    dirty = true
end

local function hit(ts, who, mob, n, what, crit, tag)
    if onOurSide(mob, who) or cap(mob) == cap(who) then
        if ally(mob) and cap(mob) ~= cap(who) then taken(ts, mob, who, n, tag and what .. ' ' .. tag or what) end
        if not ally(who) then
            local o = who:match("^(%u%l+)[`']s ") or who:match('^%a+$')
            if o and ally(mob) then vote(o, -1) end
            if active(ts) then touch(ts) end
        end
        if friend[mob] and ally(who) and mob ~= who then vote(mob, -1) end   -- we keep hitting it: maybe not a friend
        return
    end
    if ally(who) then vote(mob, -1) end
    if mob:find(' ', 1, true) and not mob:find("[`']s ") then vote(who, 1) end
    local name, pre = credit(who)
    if not name then
        if F and ts - F.any <= O.gap then F.other = F.other + n end
        return
    end
    local f = fightAt(ts)
    f.first, f.last = math.min(f.first, ts), math.max(f.last, ts)
    f.t0 = math.min(f.t0, ts)
    touch(ts)
    local m = mobIn(f, mob, ts)
    m.first, m.last, m.dmg = math.min(m.first, ts), math.max(m.last, ts), m.dmg + n
    f.sum = (f.sum or 0) + n
    local a = pile(m, name)
    a.dmg = a.dmg + n
    local s = skill(a, pre .. what)
    s.dmg, s.hits, s.max = s.dmg + n, s.hits + 1, math.max(s.max, n)
    if crit then s.crits = s.crits + 1 end
    for _, z in ipairs({ m, f }) do         -- seconds in which he did something, on this mob and in the whole fight
        local act = z.act[name]
        if not act then act = { n = 0, on = {} }; z.act[name] = act end
        if not act.on[ts] then act.on[ts] = true; act.n = act.n + 1 end
    end
    dirty = true
end

local function miss(ts, who, mob, what, how)
    if onOurSide(mob, who) then
        if ally(mob) then avoided(ts, mob, who, what, how) end
        if active(ts) and not ally(who) then touch(ts) end
        return
    end
    if not F or ts - F.any > O.gap then return end
    local name, pre = credit(who)
    if not name then return end
    touch(ts)
    local s = skill(pile(mobIn(F, mob, ts), name), pre .. what)
    s.miss = s.miss + 1
end

-- ------------------------------------------------------------ two logs
local two, fromTwo, resetTwo, event, settle
do
-- With a second log, everything this character's own log saw is counted as before, and remembered here for a while.
-- What the second log saw waits HOLD seconds, then is crossed off against that. Only what is left over, because this
-- character was dead, gone or too far away, is added. So nothing is counted twice.
local HOLD, NEAR = 3, 2                     -- seconds to wait; how far apart the two logs may put the same thing
two = nil                             -- the second log, while there is one
fromTwo = false                       -- is the line being read from it?
local book, older, bookAt = {}, {}, nil     -- key -> times seen in the main log; two pages, so old ones drop off
local held, heldAt, heldTo = {}, 1, 0        -- a queue: first and last one waiting
local tally = { same = 0, filled = 0 }
function resetTwo()
    book, older, bookAt, held, heldAt, heldTo, tally = {}, {}, nil, {}, 1, 0, { same = 0, filled = 0 }
end
local function low(n) return (n:lower():gsub(' ', '')) end
local KEY = {
    hit = function(who, mob, n) return low(who) .. '>' .. low(mob) .. n end,
    taken = function(who, mob, n) return low(mob) .. '>' .. low(who) .. n end,   -- the same blow as a hit, seen from the other side
    miss = function(who, mob, what, how) return 'm' .. low(who) .. '>' .. low(mob) .. what .. how end,
    healed = function(_, target, n) return 'h' .. low(target) .. n end,          -- one of the logs may not name the healer
    died = function(who) return 'd' .. low(who) end,
    cast = function(who, spell) return 'c' .. low(who) .. spell end,
}
local DO = { hit = hit, taken = taken, miss = miss, healed = healed, died = died,
    cast = function(ts, who, spell) note(ts, '*', { cast = true, src = cap(who), what = spell }) end }
function event(kind, ts, a, b, c, d, e, f)
    if a == 'You' or a == 'YOU' then a = OWN end
    if b == 'You' or b == 'YOU' then b = OWN end
    if not two then DO[kind](ts, a, b, c, d, e, f); return end
    local k = KEY[kind](a, b, c, d)
    if not fromTwo then
        if not bookAt or ts - bookAt > 30 then older, book, bookAt = book, {}, ts end
        local list = book[k]
        if list then list[#list + 1] = ts else book[k] = { ts } end
        if kind ~= 'died' then DO[kind](ts, a, b, c, d, e, f); return end        -- a death waits too, for the blows only the other log saw
    end
    heldTo = heldTo + 1
    held[heldTo] = { ts, k, fromTwo, OWN, kind, a, b, c, d, e, f }
end
local function known(k, ts)                 -- did the main log see this one? Each line there can answer for one line here
    local best, from, gap                   -- the closest in time, over both pages
    for _, page in ipairs({ older, book }) do
        for i, t in ipairs(page[k] or {}) do
            local d = math.abs(t - ts)
            if d <= NEAR and (not gap or d < gap) then best, from, gap = i, page[k], d end
        end
    end
    if best then table.remove(from, best); return true end
end
function settle(clock)                -- the main log has been read up to this time
    local wait, mine = math.min(HOLD, O.gap - 1), OWN
    while held[heldAt] and clock - held[heldAt][1] >= wait do
        local x = held[heldAt]
        held[heldAt] = nil
        heldAt = heldAt + 1
        local ts, second, kind = x[1], x[3], x[5]
        if second and known(x[2], ts) then tally.same = tally.same + 1
        else
            local had = F and F.sum or 0
            OWN = x[4]
            DO[kind](ts, x[6], x[7], x[8], x[9], x[10], x[11])
            if second then
                tally.filled = tally.filled + 1
                if kind == 'hit' and F and (F.sum or 0) > had then F.filled = (F.filled or 0) + x[8] end
            end
        end
    end
    OWN = mine
    if not held[heldAt] then held, heldAt, heldTo = {}, 1, 0 end
end
end

-- ------------------------------------------------------------ reading log lines
local VERB = {}
for v in ('backstab bite claw frenzy gore hit kick maul pierce rend shoot slam slice sting strike sweep'):gmatch('%a+') do
    local nice = cap(v); VERB[v] = nice
    VERB[v == 'frenzy' and 'frenzies' or v .. 's'] = nice
end
for v in ('bash crush punch slash smash'):gmatch('%a+') do VERB[v] = cap(v); VERB[v .. 'es'] = cap(v) end

-- "Bob pierces a mob" -> Bob, Pierce, a mob. The verb is the first one that has a name in front of it.
local function split(s)
    local from = 1
    while true do
        local a, b, w = s:find(' (%l+) ', from)
        if not a then return nil end
        if VERB[w] then
            local mob = s:sub(b + 1)
            if VERB[w] == 'Frenzy' then mob = mob:gsub('^on ', '') end
            return s:sub(1, a - 1), VERB[w], mob, w
        end
        from = b                            -- the space that ended this word starts the next
    end
end
local function badName(s) return s:find("[,\"]") or s:find(" '", 1, true) end   -- somebody quoting damage in chat

local HOW = { { 'magical skin', 'absorbed' }, { 'parr', 'parried' }, { 'dodge', 'dodged' }, { 'ripost', 'riposted' }, { 'block', 'blocked' },
    { 'miss', 'missed' }, { 'INVULNERABLE', 'invulnerable' } }
local bigHeal                              -- "performs an exceptional heal!", always right before its heal
local critAt, blast, throw = {}, {}, nil   -- crit notices waiting for their hit; the last non-melee line
local function person(s)                     -- "Bobscorpse" is Bob: a spell that landed after he died
    if s == 'You' then return OWN end
    local o, what = s:match("^(%u%l+[`']s)_(.-)%d*$")
    if o then return o .. ' ' .. what:gsub('_', ' ') end
    return s:match("^(%u%l+)[`']?s ?corpse$") or s
end

local function readLine(ts, t)
    local before, big = throw, bigHeal
    throw, bigHeal = nil, nil
    if t:find(' points? of damage%.') then
        local mob, n, sp = t:match('^(.+) was hit by non%-melee for (%d+) points? of damage%.%s*(.*)$')
        if mob and ally(mob) then return end
        if mob then                         -- only the owner of a damage shield is told about it
            sp = sp:match('^%((.+)%)$')
            event('hit', ts, OWN, mob, tonumber(n), sp and 'Shield: ' .. sp or 'Damage shield')
            return
        end
        local left
        left, n = t:match('^(.-)%s*You have taken (%d+) points? of damage%.$')
        if left then                        -- a mob's spell on us: the log has its message, not the caster
            if left:find(" '", 1, true) or left:find('"', 1, true) then return end
            left = left:gsub('%.$', '')
            event('taken', ts, OWN, 'Spells', tonumber(n), left ~= '' and left or 'Spell')
            if active(ts) then touch(ts) end
            return
        end
        n = t:match('^You have been healed for (%d+) points? of damage%.')
        if n then event('healed', ts, nil, OWN, tonumber(n), 'No healer named', false); return end
        left, n, sp = t:match('^(.+) for (%d+) points? of damage%.%s*(.*)$')
        if not left then return end
        if left:find(' healed ', 1, true) then
            local who, target = left:match('^(.-) ha[sv]e? healed (.+)$')
            if not who or badName(who) then return end
            who = person(who)
            if target == 'himself' or target == 'herself' or target == 'itself' or target == 'yourself' then target = who end
            if target == 'you' or target == 'You' or target == 'YOU' then target = OWN end
            target = person(target)
            if who ~= target then
                if ally(who) then vote(target, 1) end
                if ally(target) then vote(who, 1) end
            end
            if not ally(target) or not ally(who) and who ~= 'The gods' then return end
            n, sp = tonumber(n), sp:match('^%((.+)%)$') or 'Heal'
            event('healed', ts, who, target, n, sp, big ~= nil and big.who == who and big.ts == ts and n <= big.n)
            return
        end
        local who, what, target, word = split(left)
        if not who or badName(who) then return end
        who, n = person(who), tonumber(n)
        if before and (word == 'hits' or word == 'hit') and before.who == who and before.n == n and before.ts == ts and before.mob == target:lower() then
            stat.repeats = stat.repeats + 1 -- the same throw, logged a second time
            return
        end
        local c = critAt[who] == ts
        critAt[who] = nil
        event('hit', ts, who, target, n, what, c, sp:find('Rampage', 1, true) and '(' .. sp:match('^%(?(.-)%)?$') .. ')' or nil)
    elseif t:find('non-melee damage', 1, true) then
        local who, mob, n, sp = t:match('^(.-) hit (.+) for (%d+) points? of non%-melee damage%.%s*(.*)$')
        if not who or badName(who) then return end
        who, n = person(who), tonumber(n)
        local b = blast[who]
        blast[who] = nil
        event('hit', ts, who, mob, n, sp:match('^%((.+)%)$') or 'Spell', b ~= nil and b.ts == ts and n <= b.n)   -- less when the mob's Spellshield took some
        throw = { who = who, mob = mob:lower(), n = n, ts = ts }
    elseif t:find(' damage from ', 1, true) then
        local n, who, sp = t:match('^You have taken (%d+) damage from (.-) by (.-)%.?$')
        if n then
            if who ~= OWN and who ~= 'You' then event('taken', ts, OWN, person(who), tonumber(n), sp .. ' (DoT)') end
            return
        end
        local mob
        mob, n, sp = t:match('^(.+) has taken (%d+) damage from your (.-)%.?$')
        if mob then
            if not badName(mob) then event('hit', ts, OWN, mob, tonumber(n), sp .. ' (DoT)') end
            return
        end
        mob, n, who, sp = t:match('^(.+) has taken (%d+) damage from (.-) by (.-)%.?$')
        if mob and who ~= '' and not badName(mob) then event('hit', ts, person(who), mob, tonumber(n), sp .. ' (DoT)') end
    elseif t:find(' begins to cast a spell. <', 1, true) then
        local who, spell = t:match('^(.+) begins to cast a spell%. <(.+)>$')
        if who and not badName(who) and not ally(who) and not petOf(who) then event('cast', ts, who, spell) end
    elseif t:find(' performs an exceptional heal! ', 1, true) then
        local who, n = t:match('^(.-) performs an exceptional heal! %((%d+)%)')
        if who then bigHeal = { ts = ts, who = person(who), n = tonumber(n) } end
    elseif t:find('^You were hit by non%-melee for %d+ damage%.') then
        event('taken', ts, OWN, 'Other', tonumber(t:match('for (%d+)')), 'Damage shield or falling')
    elseif t:find(' critical ', 1, true) or t:find('Crippling', 1, true) then
        local who, n = t:match('^(.-) delivers? a critical blast! ?%((%d+)%)')
        if who then blast[person(who)] = { ts = ts, n = tonumber(n) }; return end
        who = t:match('^(.-) scores? a critical hit! ?%(') or t:match('^(.-) lands? a Crippling Blow! ?%(')
        if who then
            who = person(who)
            if critAt[who] and F and not fromTwo then       -- the last crit's hit never showed up
                local nm = credit(who)
                if nm then F.unseen = F.unseen or {}; F.unseen[nm] = (F.unseen[nm] or 0) + 1 end
            end
            critAt[who] = ts
        end
    elseif t:find(', but ', 1, true) and t:sub(-1) == '!' then
        local who, word, mob = t:match('^(.-) tr[yi]e?s? to (%l+) (.-), but ')
        if who and VERB[word] and not badName(who) then
            local why, how = t:match(', but (.+)!$') or '', 'missed'
            for _, h in ipairs(HOW) do if why:find(h[1], 1, true) then how = h[2]; break end end
            if VERB[word] == 'Frenzy' then mob = mob:gsub('^on ', '') end
            event('miss', ts, person(who), mob, VERB[word], how)
        end
    elseif t:find(' slain ', 1, true) then
        local mob = t:match('^(.+) has been slain by ') or t:match('^You have slain (.+)!')
        if mob and F and F.mobs[mobName(mob)] then F.mobs[mobName(mob)].dead = true; dirty = true end
        local by = t:match('^You have been slain by (.+)!$')
        if by then event('died', ts, OWN, by)
        elseif mob and pc[mob] then
            by = t:match(' has been slain by (.+)!$')
            if by then event('died', ts, mob, by) end
        end
    elseif t:find('^You have entered ') and not t:find('an area', 1, true) then
        if not two then closeFight() end       -- with two logs the fight may well go on without us
    elseif t:find('My leader is ', 1, true) then
        local p, o = t:match("^(.-) says,? 'My leader is (%a+)%.'")
        if p and p:match('^%a+$') and not pc[p] and not manual[p:lower()] then
            pets[p:lower()], listed[p:lower()], pc[o], dirty = o, nil, true, true
        end
    else
        local p = t:match('^(%u%l+) tells the ') or t:match('^(%u%l+) says out of character') or t:match('^(%u%l+) has joined the ')
        if p and (not pets[p:lower()] or listed[p:lower()]) then pc[p] = true; npc[p] = nil; ask[p] = nil end
    end
end

local stampOf, whenOf
do
local MONTH = { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }
local dayText, dayBase
function stampOf(l)                   -- [Fri Dec 25 21:05:43 2026] as a time
    local mon, day, h, m, sec, yr = l:match('^%[%a+ (%a+) +(%d+) (%d+):(%d+):(%d+) (%d+)%]')
    if not MONTH[mon or ''] then return nil end
    return os.time({ year = tonumber(yr), month = MONTH[mon], day = tonumber(day), hour = 12, min = 0, sec = 0 }) - 43200 + h * 3600 + m * 60 + sec
end
function whenOf(l)                    -- [Fri Dec 25 21:05:43 2026] text; the day is only worked out when it changes
    if #l < 29 or l:byte(1) ~= 91 or l:byte(26) ~= 93 then return end
    local d = l:sub(6, 11) .. l:sub(22, 25)
    if d ~= dayText then
        local mon, day, yr = MONTH[l:sub(6, 8)], tonumber(l:sub(10, 11)), tonumber(l:sub(22, 25))
        if not (mon and day and yr) then return end
        dayText, dayBase = d, os.time({ year = yr, month = mon, day = day, hour = 12, min = 0, sec = 0 }) - 43200
    end
    local h, m, s = tonumber(l:sub(13, 14)), tonumber(l:sub(16, 17)), tonumber(l:sub(19, 20))
    if h and m and s then return dayBase + h * 3600 + m * 60 + s end
end
end

-- ------------------------------------------------------------ the log file
local R, sizeOf, findLog, openLog, readLog, reading
do
R = { pos = nil, rest = '', size = 0, note = 'Looking for the log', who = ME, q = {}, at = 1 }
function sizeOf(p)
    local fh = io.open(p, 'rb'); if not fh then return nil end
    local n = fh:seek('end'); fh:close(); return n
end
function findLog()
    if O.log and sizeOf(O.log) then return O.log end
    local server = tostring(try(function() return mq.TLO.EverQuest.Server() end, 'Project Lazarus'))
    local dirs = { 'Logs', '.' }
    local p = try(function() return mq.TLO.EverQuest.Path() end)
    if p then dirs[#dirs + 1] = tostring(p) .. '/Logs' end
    for _, d in ipairs(dirs) do
        for _, s in ipairs({ server, 'Project Lazarus' }) do
            local f = string.format('%s/eqlog_%s_%s.txt', d, ME, s)
            if sizeOf(f) then return f end
        end
    end
    local ok, lfs = pcall(require, 'lfs')   -- any other server name: take the newest
    if ok then
        local best, when
        for _, d in ipairs(dirs) do
            pcall(function()
                for f in lfs.dir(d) do
                    if f:find('^eqlog_' .. ME .. '_.*%.txt$') then
                        local t = lfs.attributes(d .. '/' .. f, 'modification') or 0
                        if not when or t > when then best, when = d .. '/' .. f, t end
                    end
                end
            end)
        end
        return best
    end
end
local function placeOf(path, when, from, to)   -- where in the log that time starts, by halving; reads only a few KB
    local fh = io.open(path, 'rb'); if not fh then return from end
    while to - from > 65536 do
        local mid = math.floor((from + to) / 2)
        fh:seek('set', mid)
        local t
        for l in (fh:read(8192) or ''):gmatch('\n([^\n]+)') do t = stampOf(l); if t then break end end
        if t and t >= when then to = mid else from = mid end
    end
    fh:close()
    return from
end
local function openAt(S, mb)                -- S = one of the logs
    S.size, S.stop = sizeOf(S.path) or 0, nil
    if R.slice then                         -- an old fight out of the search: only that part, with ten minutes before it to learn who is who
        S.pos = placeOf(S.path, R.slice.t0 - 600, 0, S.size)
        S.stop = math.min(S.size, placeOf(S.path, R.slice.t1 + 120, S.pos, S.size) + 65536)
        S.rest, S.skip, S.q, S.at, S.last = '', S.pos > 0, {}, 1, 0
        return
    end
    S.pos = math.max(0, S.size - math.floor((mb or LOAD_MB[O.back]) * 1048576))
    if not mb then S.pos = placeOf(S.path, O.back > 0 and os.time() - O.back * 3600 or os.time({ year = os.date('%Y'), month = os.date('%m'), day = os.date('%d'), hour = 0 }), S.pos, S.size) end
    S.rest, S.skip, S.q, S.at, S.last = '', S.pos > 0, {}, 1, 0
end
function openLog(mb)
    R.path = findLog()
    if not R.path then R.note = 'No log yet. Type /log on, then wait a few seconds.'; return false end
    openAt(R, mb)
    R.goal, R.note, R.from = R.stop or R.size, nil, R.pos
    if two then openAt(two, mb) end
    return true
end
local function more(S) return S.pos ~= nil and S.pos < S.size end
local function fetch(S)                     -- the next piece of one log, cut into lines
    if not S.pos then return end
    local fh = io.open(S.path, 'rb')        -- opened fresh each time, so you can still move or delete the log
    if not fh then S.note = 'The log file is gone.'; S.pos = nil; return end
    local size = fh:seek('end')
    if size < S.pos then S.pos, S.rest, S.skip, S.stop = 0, '', false, nil end   -- it was emptied or replaced
    if S.stop and S.pos >= S.stop then      -- the old part is read: on to what is being written now
        S.stop, S.rest, S.pos = nil, '', size
        fh:seek('set', math.max(0, size - 1))
        S.skip = fh:read(1) ~= '\n'
    end
    S.size = size
    if size == S.pos then fh:close(); return end
    fh:seek('set', S.pos)
    local data = fh:read(math.min(CHUNK, size - S.pos)) or ''
    fh:close()
    S.pos = S.pos + #data
    data = S.rest .. data
    local from = 1
    if S.skip then                          -- we started in the middle of a line
        local e = data:find('\n', 1, true)
        if not e then return end
        from, S.skip = e + 1, false
    end
    while true do
        local e = data:find('\n', from, true)
        if not e then break end
        local stop = data:byte(e - 1) == 13 and e - 2 or e - 1
        local l = data:sub(from, stop)
        local ts = whenOf(l)
        if ts then S.q[#S.q + 1] = { ts, l:sub(28) } end
        from = e + 1
    end
    S.rest = data:sub(from)
end
-- Searching the whole log for a mob. It only looks for the name, a little every frame, so a big log takes a few seconds
-- and the meter keeps running. Lines less than a minute apart are one fight.
function R.search(text)
    text = tostring(text or ''):gsub('^%s+', ''):gsub('%s+$', ''):gsub("'", '`')
    if #text < 3 then say('Type at least 3 letters of the name.'); return end
    if not R.path then say('There is no log to search yet.'); return end
    if R.find and R.find.fh then R.find.fh:close() end
    R.find = { text = text, low = text:lower(), pos = 0, size = sizeOf(R.path) or 0, rest = '', list = {}, busy = true }
end
local function found(q, ts, t)
    if t:find(", '", 1, true) or t:find(", `", 1, true) then return end       -- somebody talking about it
    local dead = t:match('^(.+) has been slain by ') or t:match('^You have slain (.+)!')
    if dead and not dead:lower():find(q.low, 1, true) then dead = nil end
    if not dead and not t:find(' points? of ') and not t:find(', but ', 1, true) then return end
    local x = q.cur
    if not x or ts - x.t1 > 60 or ts < x.t0 - 60 then
        x = { t0 = ts, t1 = ts, n = 0, kills = 0 }
        q.cur, q.list[#q.list + 1] = x, x
        if #q.list > 1 and q.list[#q.list - 1].n < 3 and q.list[#q.list - 1].kills == 0 then table.remove(q.list, #q.list - 1) end   -- a stray hit, not a fight
        if #q.list > 200 then table.remove(q.list, 1) end
    end
    x.t1, x.n = math.max(x.t1, ts), x.n + 1
    if dead then x.kills, x.name, q.name = x.kills + 1, dead, dead end
end
function R.searchSome(budget)
    local q, c0 = R.find, os.clock()
    if not q or not q.busy then return false end
    local fh = q.fh or io.open(R.path, 'rb')     -- kept open while it searches: opening a huge log every frame is slow
    if not fh then q.busy = false; return false end
    q.fh = fh
    repeat
        local data = q.pos < q.size and fh:read(math.min(65536, q.size - q.pos))
        if not data or data == '' then
            q.busy, q.pos, q.rest = false, q.size, ''
            local x = q.list[#q.list]
            if x and x.n < 3 and x.kills == 0 then table.remove(q.list) end
            say('%s: %d fight%s in the log.', q.text, #q.list, #q.list == 1 and '' or 's')
            break
        end
        q.pos = q.pos + #data
        data = q.rest .. data
        local last = data:match('.*()\n') or 0
        q.rest = data:sub(last + 1)
        if #q.rest > 65536 then q.rest = '' end
        local low, at = data:lower(), 1
        while true do
            local a = low:find(q.low, at, true)
            if not a or a > last then break end
            local b = a
            while b > 1 and data:byte(b - 1) ~= 10 do b = b - 1 end
            local e = data:find('\n', a, true)
            local l = data:sub(b, data:byte(e - 1) == 13 and e - 2 or e - 1)
            local ts = whenOf(l)
            if ts then found(q, ts, l:sub(28)) end
            at = e + 1
        end
    until os.clock() - c0 > budget
    if not q.busy then fh:close(); q.fh = nil end
    return q.busy
end
-- The Log window: every line of one fight, from 15 seconds before the first blow to 5 seconds after the last, or a search
-- of the log as far back as you say. For a fight all its lines are kept, so the words can be changed as you type. A search
-- keeps only the lines that match, up to MOST, and starts over when you press Search.
R.KINDS = { 'Everything', 'All but damage', 'Missed casts', 'Casting', 'Deaths' }
R.JOINS = { 'And', 'Or', 'Excluding' }
R.SCOPES = { 'This fight', 'Last 8 hours', 'Last 24 hours', 'Last 7 days', 'Last 14 days', 'Last 30 days', 'Whole log' }
R.HOURS = { ['Last 8 hours'] = 8, ['Last 24 hours'] = 24, ['Last 7 days'] = 168, ['Last 14 days'] = 336, ['Last 30 days'] = 720 }
R.ask = { kind = 'Everything', join = 'And', scope = 'This fight', text = '', text2 = '', filter = '', without = false, chat = false }   -- what is filled in
R.MOST = 100000
local MISSED = { ' interrupted', ' fizzles', ' resisted the ', 'did not take hold', 'too far away', 'cannot see your target', "can't hit them", 'out of range' }
function R.missed(l) for _, w in ipairs(MISSED) do if l:find(w, 1, true) then return true end end return false end
local function words(x)                     -- small letters, and without spaces: the log writes "TirranuntheRebornFlame" now and then
    x = x:lower():gsub('^%s+', '')
    return x, x:find('%S %S') and x:gsub(' ', '') or nil
end
function R.refilter()
    local q, k = R.log, R.ask
    if not q then return end
    q.show, q.at, q.sel = {}, 0, {}
    q.f1, q.f2 = words(k.filter)
    if not q.wide then q.a, q.a2 = words(k.text); q.b, q.b2 = words(k.text2); q.kind, q.join, q.chat = k.kind, k.join, k.chat end
end
local function has(low, x, x2) return low:find(x, 28, true) ~= nil or x2 ~= nil and low:find(x2, 28, true) ~= nil end
local function wanted(q, l)
    if not q.chat and l:find(", '", 28, true) then return false end
    if q.kind == 'Missed casts' then if not R.missed(l) then return false end
    elseif q.kind == 'All but damage' then if l:find(' points? of ', 28) or l:find(', but ', 28, true) or l:find(' critical ', 28, true) or l:find('Crippling Blow', 28, true) or l:find(' has taken ', 28, true) then return false end
    elseif q.kind == 'Casting' then if not l:find(' begins? to cast ', 28) and not l:find('You begin casting', 28, true) then return false end
    elseif q.kind == 'Deaths' then if not l:find(' slain ', 28, true) then return false end end
    if q.a == '' and q.b == '' then return true end
    l = l:lower()
    if q.join == 'Excluding' then return (q.a == '' or has(l, q.a, q.a2)) and not (q.b ~= '' and has(l, q.b, q.b2)) end
    if q.a == '' then return has(l, q.b, q.b2) elseif q.b == '' then return has(l, q.a, q.a2) end
    if q.join == 'Or' then return has(l, q.a, q.a2) or has(l, q.b, q.b2) end
    return has(l, q.a, q.a2) and has(l, q.b, q.b2)
end
local function open(q)
    if R.log and R.log.fh then R.log.fh:close() end
    q.size = sizeOf(q.S.path) or 0
    q.pos = q.t0 > 0 and placeOf(q.S.path, q.t0, 0, q.size) or 0
    q.from, q.skip = q.pos, q.pos > 0
    q.all, q.show, q.at, q.rest, q.busy = {}, {}, 0, '', true
    R.log = q
    R.refilter()
end
function R.openFight(f, S)
    if not f then say('No fight to show yet.'); return end
    S = S or R
    if not S.path then return end
    R.ask.scope = 'This fight'
    open({ f = f, S = S, t0 = f.t0 - 15, t1 = f.any + 5 })
end
function R.openNone()                       -- no fight yet: the window can still search
    R.ask.scope = 'Last 24 hours'
    R.log = { wide = true, S = R, name = 'the log', scope = '', all = {}, show = {}, at = 0, pos = 0, from = 0, size = 0, busy = false, f1 = '', sel = {} }
end
function R.searchLog(S)                     -- everything outside one fight
    local k = R.ask
    S = S or R.log and R.log.S or R
    if S ~= two then S = R end
    if not S.path then return end
    local q = { wide = true, S = S, f = R.log and R.log.f, kind = k.kind, join = k.join, chat = k.chat, t1 = math.huge, scope = k.scope }
    q.a, q.a2 = words(k.text); q.b, q.b2 = words(k.text2)
    -- the words to look for first, so that most of the log is skipped without looking at each line
    local first = q.a ~= '' and (q.join ~= 'Or' or q.b == '') and { q.a, q.a2 } or q.b ~= '' and q.join ~= 'Excluding' and (q.a == '' and { q.b, q.b2 } or nil) or nil
    if q.a ~= '' and q.b ~= '' and q.join == 'Or' then first = { q.a, q.b, q.a2 or q.b2, q.a2 and q.b2 } end
    if not first and q.kind == 'Missed casts' then first = MISSED
    elseif not first and q.kind == 'Casting' then first = { ' to cast ', 'you begin casting' }
    elseif not first and q.kind == 'Deaths' then first = { ' slain ' } end
    if not first or first[1] and #first[1] < 2 then say('Type a word to search for first.'); return end
    q.first = first
    q.t0 = R.HOURS[k.scope] and os.time() - R.HOURS[k.scope] * 3600 or 0
    q.name = (k.text ~= '' and k.text or k.text2 ~= '' and k.join ~= 'Excluding' and k.text2 or k.kind) .. (k.text ~= '' and k.text2 ~= '' and ' ' .. k.join:lower() .. ' ' .. k.text2 or '')
    open(q)
end
local function piece(q, data, last)         -- a search: jump from word to word
    local low, nextAt, at = data:lower(), {}, 1
    while true do
        local a
        for i, w in ipairs(q.first) do
            if nextAt[i] ~= false and (nextAt[i] or 0) < at then nextAt[i] = low:find(w, at, true) or false end
            if nextAt[i] and (not a or nextAt[i] < a) then a = nextAt[i] end
        end
        if not a or a > last then return end
        local b = a
        while b > 1 and data:byte(b - 1) ~= 10 do b = b - 1 end
        local e = data:find('\n', a, true)
        local l = data:sub(b, data:byte(e - 1) == 13 and e - 2 or e - 1)
        if #l > 28 and wanted(q, l) and (q.t0 == 0 or q.old or (whenOf(l) or 0) >= q.t0) then
            q.old = true                    -- past the start of the time asked for; no need to look at the clock again
            if #q.all >= R.MOST then        -- too many: let go of the older half
                local keep, half = {}, math.floor(R.MOST / 2)
                for i = half + 1, #q.all do keep[i - half] = q.all[i] end
                q.all, q.show, q.at, q.full, q.sel = keep, {}, 0, true, {}
            end
            q.all[#q.all + 1] = l
        end
        at = e + 1
    end
end
function R.logSome(budget)                  -- true while there is more to do
    local q, c0 = R.log, os.clock()
    if not q or not q.busy and q.at >= #q.all then return false end
    if q.busy then
        local fh = q.fh or io.open(q.S.path, 'rb')
        if not fh then q.busy = false; return false end
        q.fh = fh
        fh:seek('set', q.pos)
        repeat
            local data = q.pos < q.size and fh:read(math.min(q.wide and 65536 or 32768, q.size - q.pos))
            if not data or data == '' or #q.all > 400000 then q.busy = false; break end
            q.pos = q.pos + #data
            data = q.rest .. data
            local from = 1
            if q.wide then
                local last = data:match('.*()\n') or 0
                piece(q, data, last)
                from = last + 1
            else
                while true do
                    local e = data:find('\n', from, true)
                    if not e then break end
                    local l = data:sub(from, data:byte(e - 1) == 13 and e - 2 or e - 1)
                    from = e + 1
                    if q.skip then q.skip = false
                    else
                        local ts = whenOf(l)
                        if ts and ts > q.t1 then q.busy = false; break end
                        if ts and ts >= q.t0 then q.all[#q.all + 1] = l end
                    end
                end
            end
            q.rest = data:sub(from)
        until not q.busy or os.clock() - c0 > budget
        if not q.busy then fh:close(); q.fh = nil end
    end
    local k = R.ask
    while q.at < #q.all and os.clock() - c0 <= budget do
        for _ = 1, 50 do
            q.at = q.at + 1
            local l = q.all[q.at]
            if not l then q.at = #q.all; break end
            if (q.wide or wanted(q, l)) and (q.f1 == '' or has(l:lower(), q.f1, q.f2) ~= k.without) then q.show[#q.show + 1] = l end
        end
    end
    return q.busy or q.at < #q.all
end
function R.picked()                         -- the lines clicked in the Log window, in order
    local n, list = {}, {}
    for i in pairs(R.log and R.log.sel or {}) do n[#n + 1] = i end
    table.sort(n)
    for k, i in ipairs(n) do list[k] = R.log.sel[i] end
    return list
end
function R.saveFight(name)
    local q = R.log
    local dir = q.S.path:match('^(.*[/\\])') or ''
    local p = string.format('%slazdps %s %s.txt', dir, (name:gsub('[^%w %-]', '')), os.date('%Y-%m-%d %H%M', not q.wide and q.f.first or nil))
    local fh = io.open(p, 'wb')
    if not fh then say('Could not write %s', p); return end
    fh:write(table.concat(q.show, '\r\n'), '\r\n'); fh:close()
    say('Saved %d lines to %s', #q.show, p)
end
reading = R                           -- crit notices and the like belong to the log they were in
local function use(S)
    if S == reading then return end
    reading.crit, reading.blast, reading.throw, reading.big = critAt, blast, throw, bigHeal
    critAt, blast, throw, bigHeal = S.crit or {}, S.blast or {}, S.throw, S.big
    reading, OWN, fromTwo = S, S.who, S ~= R
end
function readLog()                    -- true while there is more waiting. Two logs are read side by side, by time.
    if not R.q[R.at] then R.q, R.at = {}, 1; fetch(R) end
    if two and not two.q[two.at] then two.q, two.at = {}, 1; fetch(two) end
    while true do
        local a, b = R.q[R.at], two and two.q[two.at]
        local S
        if not two then S = a and R
        elseif a and b then S = b[1] < a[1] and two or R
        elseif a then if more(two) then break end; S = R
        elseif b then if more(R) then break end; S = two end
        if not S then break end
        local l = S.q[S.at]
        S.q[S.at] = false
        S.at, S.last = S.at + 1, l[1]
        if two and S == R then settle(l[1]) end   -- first, so what only the other log saw goes in ahead of this line
        use(S)
        readLine(l[1], l[2])
    end
    use(R)
    local left = more(R) or R.q[R.at] ~= nil or two and (more(two) or two.q[two.at] ~= nil) or false
    if two and not more(R) and not R.q[R.at] then settle(left and math.max(R.last, two.last) or os.time()); OWN = ME end
    return left
end
end

-- ------------------------------------------------------------ choosing the second log
local seek, openTwo, pathOf
do
-- The other character runs "lazdps share" for a moment: it turns its log on and writes down where the file is, in the
-- MacroQuest config folder, which every character on this PC has in common.
local function noteOf(n) return string.format('%s/lazdps_path_%s.txt', tostring(mq.configDir), n) end
if tostring((...) or ''):lower() == 'share' then
    mq.cmd('/squelch /log on')
    for _ = 1, 20 do
        local p = findLog()
        if p then
            if not p:find('^%a:') then p = tostring(try(function() return mq.TLO.EverQuest.Path() end, '.')) .. '/' .. p end
            local fh = io.open(noteOf(ME), 'w')
            if fh then fh:write(p, '\n'); fh:close() end
            say('Sharing the log of %s.', ME)
            return
        end
        mq.delay(500); free()
    end
    say('No log found for %s.', ME)
    return
end
do                                          -- say where this log is too, so somebody else can pick this character
    local p = findLog()
    local fh = p and io.open(noteOf(ME), 'w')
    if fh then
        if not p:find('^%a:') then p = tostring(try(function() return mq.TLO.EverQuest.Path() end, '.')) .. '/' .. p end
        fh:write(p, '\n'); fh:close()
    end
end
seek = nil                            -- { name, until } while waiting for the other character to answer
function openTwo(name, path)
    two = { path = path, who = name, size = 0, rest = '', q = {}, at = 1, last = 0 }
    pc[name], npc[name] = true, nil
end
function pathOf(n)
    if n:find('[/\\]') then return sizeOf(n) and n, n:match('eqlog_(%a+)_') end
    local fh = io.open(noteOf(n), 'r'); if not fh then return nil end
    local p = fh:read('*l'); fh:close()
    if p then p = p:gsub('%s+$', '') end
    if p and sizeOf(p) then return p, n end
end
end

-- ------------------------------------------------------------ updates
-- Downloads the current init.lua from HOME with curl (part of Windows 10 and 11), hidden, without holding up the
-- game. Nothing in it is run until you press Update. It is only offered if it is newer, whole, and loads cleanly.
local RUN = 'lazdps'                       -- what goes after "/lua run" to start this copy: lazdps, or the folder it is in
do
    local me = tostring(try(function() return debug.getinfo(1, 'S').source end, '')):gsub('^@', ''):gsub('\\', '/')
    local dir = tostring(try(function() return mq.luaDir end, '')):gsub('\\', '/'):gsub('/+$', '') .. '/'
    if #dir > 1 and me:sub(1, #dir):lower() == dir:lower() then
        RUN = me:sub(#dir + 1):gsub('%.lua$', '')
        local folder = RUN:match('^(.+)/[^/]+$')
        local fh = folder and io.open(dir .. folder .. '/init.lua', 'rb')
        if fh then fh:close(); RUN = folder end
        if RUN:find(' ', 1, true) then RUN = '"' .. RUN .. '"' end
    end
end
local U = { state = 'idle' }               -- ready = { version, note, text } once a good, newer file is here
do
    local ffiOK, ffi = pcall(require, 'ffi')
    if ffiOK then pcall(ffi.cdef, 'unsigned int __stdcall WinExec(const char* cmd, unsigned int show);') end
    local base = string.format('%s/lazdps_update_%s', (tostring(mq.configDir):gsub('\\', '/')), ME)   -- curl reads a backslash as something else
    local SELF = tostring(try(function() return debug.getinfo(1, 'S').source end, '')):match('^@(.+)$')
    local altLookup, altCert = false, false
    local function read(p)
        local fh = p and io.open(p, 'rb'); if not fh then return nil end
        local d = fh:read('*a'); fh:close()
        return d
    end
    local function write(p, d)
        local fh = io.open(p, 'wb'); if not fh then return false end
        local ok = fh:write(d)
        fh:close()
        return ok and read(p) == d
    end
    local function newer(a, b)              -- 3.10 is newer than 3.9
        local a1, a2 = a:match('^(%d+)%.(%d+)$')
        local b1, b2 = b:match('^(%d+)%.(%d+)$')
        a1, a2, b1, b2 = tonumber(a1), tonumber(a2), tonumber(b1), tonumber(b2)
        return a1 and b1 and (a1 > b1 or a1 == b1 and a2 > b2) or false
    end
    local function tidy() os.remove(base .. '.lua'); os.remove(base .. '.err'); os.remove(base .. '.cfg') end
    function U.clipFile(text)               -- the other way to the clipboard: a file, handed to Windows' own clip.exe
        local p = base:gsub('lazdps_update_', 'lazdps_copy_') .. '.txt'
        if not write(p, text) then return false end
        local cmd = 'cmd.exe /c clip < "' .. p:gsub('/', '\\') .. '"'
        if ffiOK then
            local ok, x = pcall(function() return tonumber(ffi.C.WinExec(cmd, 0)) end)
            if ok then return x > 31 end
        end
        os.execute('start "" /min ' .. cmd)
        return true
    end
    function U.check(asked)
        if U.state == 'busy' then U.asked = U.asked or asked; return end      -- already looking: just say how it went
        tidy()
        U.asked, U.at = asked, os.time()
        local cfg = { 'url = "' .. HOME .. '"', 'output = "' .. base .. '.lua"', 'stderr = "' .. base .. '.err"',
            'user-agent = "LazDPS ' .. VERSION .. '"', 'fail', 'silent', 'show-error', 'max-time = 20' }
        if altLookup then cfg[#cfg + 1] = 'doh-url = "https://1.1.1.1/dns-query"' end   -- some VPNs cannot look the site up
        if altCert then cfg[#cfg + 1] = 'ssl-revoke-best-effort' end   -- only the list of revoked certificates may be missing; the certificate is still checked
        if not write(base .. '.cfg', table.concat(cfg, '\n') .. '\n') then U.state = 'idle'; return end
        local cmd, ran = 'curl.exe -q -K "' .. base .. '.cfg"', false
        if ffiOK then
            local ok, x = pcall(function() return tonumber(ffi.C.WinExec(cmd, 0)) end)
            ran = ok
            if ok and x <= 31 then U.state = 'idle'; if asked then say('Could not start curl.exe, so there is no update check.') end return end
        end
        if not ran then os.execute('start "" /min ' .. cmd) end
        U.state = 'busy'
    end
    function U.poll()                       -- has the download arrived?
        if U.state ~= 'busy' or os.time() == U.last then return end
        U.last = os.time()
        local text = read(base .. '.lua') or ''
        local done = text:find('\n%-%- end of lazdps%s*$') ~= nil
        local why = not done and (read(base .. '.err') or ''):match('curl:[^\r\n]+')
        if not done and not why and os.time() - U.at < 25 then return end
        U.state = 'idle'
        tidy()
        if why and why:lower():find('resolv', 1, true) and not altLookup then altLookup = true; U.check(U.asked); return end
        if why and why:find('REVOCATION', 1, true) and not altCert then altCert = true; U.check(U.asked); return end
        if not done then
            if U.asked then say('Could not look for an update: %s', why or text == '' and 'curl did not answer' or 'the file did not arrive whole') end
            return
        end
        local v = text:match("\nlocal VERSION = '([%d%.]+)'")
        if not v or not newer(v, VERSION) then
            if U.asked then say('You have the newest version (%s).', VERSION) end
            return
        end
        local works, problem = loadstring(text, 'lazdps')
        if not works then
            if U.asked then say('Version %s is out, but the file is broken: %s', v, tostring(problem)) end
            return
        end
        local note = (text:match("\nlocal WHATS_NEW = '([^\n]-)' ") or ''):gsub("\\'", "'"):gsub('[^%w%p ]', ''):sub(1, 160)
        U.ready = { version = v, note = note, text = text }
        say('\agVersion %s is out.\ax %s Press Update in the Big window, or type /ldps update.', v, note)
    end
    function U.install()                    -- true when the new one is in place and about to start
        local x = U.ready; if not x then return false end
        local old = read(SELF)
        if not old then say('\arCould not find my own file, so nothing was changed.'); U.ready = nil; return false end
        local keep = (SELF:match('^.*[/\\]') or '') .. 'lazdps_' .. VERSION .. '.lua.bak'
        if not write(keep, old) then say('\arCould not save a backup, so nothing was changed.'); return false end
        if not write(SELF, x.text) then
            write(SELF, old)
            say('\arCould not write the new version. You still have %s.', VERSION)
            return false
        end
        say('\agUpdated to %s.\ax Starting it now. The old one is saved as lazdps_%s.lua.bak.', x.version, VERSION)
        U.ready = nil
        mq.cmd('/timed 20 /lua run ' .. RUN)
        return true
    end
end

-- ------------------------------------------------------------ what the window shows (built outside the drawing)
local pick, pickMob, open1 = nil, nil, nil  -- chosen fight (nil = latest), chosen mob (nil = all), opened name
local V = { rows = {}, list = {}, mobs = {}, unseen = {}, total = 0, dps = 0, secs = 1, best = 1, other = 0, mode = 'damage', title = 'No fight yet' }

local function short(n)
    if n >= 1e9 then return string.format('%.2fb', n / 1e9) end
    if n >= 1e6 then return string.format('%.2fm', n / 1e6) end
    if n >= 1e3 then return string.format('%.1fk', n / 1e3) end
    return string.format('%d', n)
end
local function clock(s) return string.format('%d:%02d', math.floor(s / 60), s % 60) end
local title
do
local TRASH = { ['Slumbering Audience Member'] = true }   -- trash with a name; add more here
local function isNamed(n) return not TRASH[n] and not n:find('^[Aa]n? ') and not n:find("[`']s ") end   -- "a bat" and somebody's pet are not
function title(f)                     -- the named if there is one, else the mob that took the most
    local best, n, named = nil, 0, false
    for _, m in pairs(f.mobs) do
        if m.dmg > 0 and not (pc[m.name] or friend[m.name]) then
            n = n + 1
            local q = isNamed(m.name)
            if not best or q and not named or q == named and m.dmg > best.dmg then best, named = m, q end
        end
    end
    if not best then return 'Nothing hit', 0, false end
    return best.name .. (n > 1 and string.format(' +%d', n - 1) or ''), n, named
end
end
local function summary(f)                   -- one line of the fight list; worked out again only when something in it changed
    local key = string.format('%s %s %s %s', f.sum or 0, #(f.deaths or {}), stat.sides or 0, tostring(O.only))
    local x = f.line
    if x and x.key == key then return x end
    x = { key = key, f = f, dmg = 0, deaths = #(f.deaths or {}) }
    x.name, x.mobs, x.named = title(f)
    local from, to
    for name, m in pairs(f.mobs) do
        if m.dmg > 0 and not (pc[name] or friend[name]) then
            from, to = math.min(from or m.first, m.first), math.max(to or m.last, m.last)
            for who, a in pairs(m.att) do
                if (pc[who] or not npc[who]) and (not O.only or group[who] or who == ME or group[petOf(who) or '']) then x.dmg = x.dmg + a.dmg end
            end
        end
    end
    x.secs = from and to - from + 1 or 1
    x.time = os.date('%I:%M %p', f.first):gsub('^0', '')
    if os.date('%j', f.first) ~= os.date('%j') then x.time = os.date('%m/%d ', f.first) .. x.time end
    x.text = string.format('%s  %s  (%s)', x.time, x.name, clock(x.secs))
    f.line = x
    return x
end

local MODE = {
    damage  = { name = 'Damage',  per = 'DPS',  word = 'damage', col = 'Damage', heads = { 'DPS', 'Damage', 'Share', 'Hits', 'Crit', 'Avoid', 'Max' } },
    healing = { name = 'Healing', per = 'HPS',  word = 'healed', col = 'Healed', heads = { 'HPS', 'Healed', 'Share', 'Heals', 'Crit', 'Max' } },
    tanking = { name = 'Tanking', per = 'taken/s', word = 'taken', col = 'Taken', heads = { 'Per sec', 'Taken', 'Share', 'Hits', 'Avoid', 'Max' } },
    deaths  = { name = 'Deaths' },
}
local MODES = { 'damage', 'healing', 'tanking', 'deaths' }
local function add(ab, k, s)
    local z = ab[k]
    if not z then z = { name = k, dmg = 0, hits = 0, crits = 0, miss = 0, max = 0 }; ab[k] = z end
    z.dmg, z.hits, z.crits, z.miss, z.max = z.dmg + s.dmg, z.hits + s.hits, z.crits + s.crits, z.miss + s.miss, math.max(z.max, s.max)
end
local function healRows(f, all)
    for who, h in pairs(f.heal) do
        local r = { name = who == '' and 'Unnamed' or who, dmg = 0, ab = {}, to = h.to }
        for k, s in pairs(h.ab) do r.dmg = r.dmg + s.dmg; add(r.ab, k, s) end
        all[r.name] = r
    end
end
local function tankRows(f, all)
    local got = {}                          -- healing received
    for _, h in pairs(f.heal) do for who, n in pairs(h.to) do got[who] = (got[who] or 0) + n end end
    for who, mobs in pairs(f.tank) do
        local r = { name = who, dmg = 0, ab = {}, av = {}, sec = {}, swings = 0, dodged = 0, got = got[who] or 0, known = true }
        if not pc[who] then r.owner = petOf(who) end
        local many = 0
        for mob in pairs(mobs) do if not pickMob or mob == pickMob then many = many + 1 end end
        for mob, m in pairs(mobs) do
            if not pickMob or mob == pickMob then
                for k, s in pairs(m.ab) do r.dmg = r.dmg + s.dmg; add(r.ab, many > 1 and mob .. ': ' .. k or k, s) end
                for t, n in pairs(m.sec) do r.sec[t] = (r.sec[t] or 0) + n end
                for how, n in pairs(m.av) do r.av[how] = (r.av[how] or 0) + n; r.dodged = r.dodged + n end
                for k, s in pairs(m.ab) do if s.miss > 0 or mob ~= 'Spells' and not k:find('(DoT)', 1, true) and VERB[k:lower():match('^%a+') or ''] then r.swings = r.swings + s.hits + s.miss end end
            end
        end
        r.burst = 0                         -- the worst 4 seconds in a row
        for t in pairs(r.sec) do
            local n = 0
            for i = t, t + 3 do n = n + (r.sec[i] or 0) end
            r.burst = math.max(r.burst, n)
        end
        all[who] = r
    end
end

local function finished(f)                  -- closed, or every mob in it is dead
    if f.over then return true end
    for _, m in pairs(f.mobs) do if m.dmg > 0 and not m.dead then return false end end
    return next(f.mobs) ~= nil
end
local hideAt                                -- when the little box should clear the finished fight
local function build(posting)
    if R.goal then return end               -- old fights are being read: hold what is on screen instead of flashing through them
    local f = pick or fights[#fights]
    hideAt = nil
    if O.small and not pick and f then
        if R.goal or f.any + O.gap < began then f = nil
        elseif O.keep > 0 and not posting and finished(f) then
            if os.time() - f.any >= O.keep then f = nil else hideAt = f.any + O.keep end
        end
    end
    local v = { list = {}, mobs = {}, rows = {}, total = 0, secs = 1, title = 'No fight yet', dps = 0, unseen = {}, best = 1, mode = O.mode }
    for i = #fights, 1, -1 do
        local x = summary(fights[i])
        if not O.nameds or x.named then v.list[#v.list + 1] = x end
    end
    if f then
        local all, from, to, dead = {}, nil, nil, true
        for name, m in pairs(f.mobs) do
            if m.dmg > 0 and not (pc[name] or friend[name]) then   -- charmed players are not mobs
                v.mobs[#v.mobs + 1] = { name = name, dmg = m.dmg, text = string.format('%s  %s%s', name, short(m.dmg), m.dead and '  dead' or '') }
                if not pickMob or pickMob == name then
                    from, to = math.min(from or m.first, m.first), math.max(to or m.last, m.last)
                    if O.mode == 'damage' then for who, a in pairs(m.att) do if pc[who] or not npc[who] then   -- drops a mob we first took for a player
                        local row = who
                        local own = petOf(who)      -- a named pet whose owner we learned later
                        local pre = ''
                        if own and not pc[who] then row, pre = own, '(' .. who .. ') ' end
                        local r = all[row]
                        if not r then r = { name = row, dmg = 0, ab = {}, secs = {} }; all[row] = r end
                        r.dmg = r.dmg + a.dmg
                        r.secs[who] = pickMob and m.act[who] or f.act[who]
                        for k, s in pairs(a.ab) do
                            add(r.ab, pre .. k, s)
                        end
                    end end end
                end
            end
        end
        table.sort(v.mobs, function(a, b) if a.dmg ~= b.dmg then return a.dmg > b.dmg end return a.name < b.name end)
        v.secs = from and to - from + 1 or 1
        if O.mode == 'deaths' then
            v.deaths = {}
            for _, d in ipairs(f.deaths or {}) do
                if not O.only or group[d.who] or d.who == ME then v.deaths[#v.deaths + 1] = { d = d, name = d.who, at = d.ts - f.t0 } end
            end
        elseif O.mode ~= 'damage' then
            if O.mode == 'healing' or not pickMob then v.secs = f.any - f.t0 + 1 end   -- first blow to last, theirs or ours
            if O.mode == 'healing' then healRows(f, all) else tankRows(f, all) end
        end
        for name, r in pairs(all) do
            if r.dmg > 0 and (not O.only or group[name] or name == ME or group[r.owner or '']) then
                local n, list = 0, {}
                local one, more = nil, false
                for _, a in pairs(r.secs or {}) do if one then more = true else one = a end end
                if more then                -- he and his pet: a second in which both hit counts once
                    local on = {}
                    for _, a in pairs(r.secs) do for s in pairs(a.on) do if not on[s] then on[s] = true; n = n + 1 end end end
                elseif one then n = one.n end
                for _, z in pairs(r.ab) do list[#list + 1] = z end
                table.sort(list, function(a, b) if a.dmg ~= b.dmg then return a.dmg > b.dmg end return a.name < b.name end)
                r.active, r.list, r.dps = math.min(1, n / v.secs), list, r.dmg / v.secs
                r.known = r.known or pc[name] == true or name == 'Unnamed' or name == 'The gods'
                v.total = v.total + r.dmg
                v.rows[#v.rows + 1] = r
            end
        end
        if O.groups and O.mode ~= 'deaths' then
            local map, by, list, order = f.grp or O.grp, {}, {}, {}
            for _, r in ipairs(v.rows) do
                local who = r.owner or r.name
                local k = O.moved[who] and (O.moved[who] == who and who or O.moved[O.moved[who]] or map[O.moved[who]] or O.moved[who]) or map[who] or ''
                local w = by[k]
                if not w then
                    w = { name = k == '' and 'No group' or k .. (k:sub(-1) == 's' and "'" or "'s") .. ' group', key = k, isGroup = true, known = true, dmg = 0, list = {}, active = 0 }
                    by[k], list[#list + 1] = w, w
                    if k ~= '' then order[#order + 1] = k end
                end
                w.dmg, w.list[#w.list + 1] = w.dmg + r.dmg, r
            end
            table.sort(order)               -- the same color for the same group, whoever is ahead
            for i, k in ipairs(order) do by[k].color = ({ 'BRD', 'DRU', 'MNK', 'ENC', 'ROG', 'BER', 'WIZ', 'SHD', 'NEC', 'RNG', 'PAL', 'WAR' })[(i - 1) % 12 + 1] end
            for _, w in ipairs(list) do
                w.dps = w.dmg / v.secs
                table.sort(w.list, function(a, b) if a.dmg ~= b.dmg then return a.dmg > b.dmg end return a.name < b.name end)
            end
            v.rows, v.byGroup, v.keys = list, true, order
        end
        table.sort(v.rows, function(a, b) if a.dmg ~= b.dmg then return a.dmg > b.dmg end return a.name < b.name end)
        for _, r in ipairs(v.rows) do r.share = r.dmg / math.max(1, v.total) end
        v.best = v.rows[1] and v.rows[1].dmg or 1
        v.title = (O.mode == 'damage' or O.mode == 'tanking') and pickMob or (title(f))
        v.dps, v.live, v.other, v.unseen, v.filled = v.total / v.secs, f == F, f.other, f.unseen or {}, f.filled
    end
    v.f = f
    V = v
end

-- ------------------------------------------------------------ posting
local CHAN = { group = '/g', raid = '/rs', guild = '/gu', say = '/say' }
local CHANS = { 'group', 'raid', 'guild', 'say', 'tell' }
local out, nextOut = {}, 0
local function queue(head, parts)
    local line = head
    for i, p in ipairs(parts) do
        local join = i == 1 and ' ' or ', '
        if #line + #join + #p > POST_MAX then out[#out + 1] = line; line = p else line = line .. join .. p end
    end
    out[#out + 1] = line
    out.cmd = out.to and '/tell ' .. out.to or O.chan == 'tell' and '/tell ' .. O.who or CHAN[O.chan] or '/g'
end
U.queue = queue
function U.where() return O.chan == 'tell' and (O.who ~= '' and O.who or 'one person') or O.chan end     -- "group", or whose tells
function U.canPost(to)                      -- to = one person, just this once
    out.to = to
    if not to and O.chan == 'tell' and O.who == '' then say('Who to? Put a name under Post to in Options, or type /ldps post Bob'); return false end
    return true
end
function U.postLines(list)                  -- lines out of the log, as they are
    if out[1] or not U.canPost() then return end
    for _, l in ipairs(list) do out[#out + 1] = l:sub(28):gsub('^%s+', ''):sub(1, POST_MAX); end
    out.cmd = O.chan == 'tell' and '/tell ' .. O.who or CHAN[O.chan] or '/g'
end
local function post(name, to)
    if out[1] or not U.canPost(to) then return end
    if dirty then build() end
    if V.mode == 'deaths' then
        local list = V.deaths or {}
        if #list == 0 then say('Nobody died in this fight.'); return end
        for i, x in ipairs(list) do
            if (not name and i > #list - 5) or name == i then   -- one of them, or the last five
                local d, from = x.d, {}
                for k = 1, math.min(3, #d.from) do from[k] = string.format('%s %s', d.from[k].name, short(d.from[k].n)) end
                queue(string.format('%s died %s into %s, killed by %s. Last %d seconds: took %s, healed %s |', d.who, clock(x.at), V.title, d.by, RECAP, short(d.took), short(d.healed)), from)
            end
        end
        return
    end
    if #V.rows == 0 then say('Nothing to post yet.'); return end
    local parts = {}
    if name then
        for _, r in ipairs(V.rows) do
            if r.name == name then
                for i = 1, math.min(8, #r.list) do
                    local z = r.list[i]
                    if z.dmg > 0 then parts[#parts + 1] = string.format('%s %s (%.0f%%)', z.name, short(z.dmg / V.secs), 100 * z.dmg / r.dmg) end
                end
                local m = MODE[V.mode]
                local extra = V.mode == 'tanking' and (r.swings or 0) > 0 and string.format(', avoided %.0f%%, worst 4 seconds %s', 100 * r.dodged / r.swings, short(r.burst)) or ''
                queue(string.format('%s%s on %s, %s: %s %s%s |', V.mode == 'damage' and '' or m.name .. ', ', name, V.title, clock(V.secs), short(r.dps), m.per, extra), parts)
            end
        end
        return
    end
    for i = 1, math.min(O.top == 0 and 20 or O.top, 20, #V.rows) do   -- never more than 20 names in chat
        local r = V.rows[i]
        parts[#parts + 1] = string.format('%s %s (%.0f%%)', r.name, short(r.dps), 100 * r.share)
    end
    local m = MODE[V.mode]
    queue(string.format('%s%s in %s: %s %s, %s %s |', V.mode == 'damage' and '' or m.name .. ' on ', V.title, clock(V.secs), short(V.total), m.word, short(V.dps), m.per), parts)
end

function U.copyText(name)                   -- what the Copy buttons put on the clipboard: like Post, but one name a line and nobody left out
    local f, m, t = V.f, MODE[V.mode], {}
    if not f then return nil end
    t[1] = string.format('%s  (%s)', V.title, (os.date('%a %b %d, %I:%M %p', f.first):gsub(' 0', ' ')))
    if V.mode == 'deaths' then
        for i, x in ipairs(V.deaths or {}) do
            if not name or name == i then
                local from = {}
                for k = 1, math.min(3, #x.d.from) do from[k] = x.d.from[k].name .. ' ' .. short(x.d.from[k].n) end
                t[#t + 1] = string.format('%s  %s, killed by %s. Last %d seconds: took %s, healed %s%s', clock(x.at), x.name, x.d.by, RECAP, short(x.d.took), short(x.d.healed), from[1] and ' (' .. table.concat(from, ', ') .. ')' or '')
            end
        end
        return t[2] and table.concat(t, '\n')
    end
    if name then
        for _, r in ipairs(V.rows) do
            if r.name == name then
                t[#t + 1] = string.format('%s: %s %s, %s %s, %s', r.name, short(r.dmg), m.word, short(r.dps), m.per, clock(V.secs))
                for _, z in ipairs(r.list) do
                    if z.dmg > 0 then t[#t + 1] = string.format('%s: %s %s, %s (%.0f%%)', z.name, short(z.dmg / V.secs), m.per, short(z.dmg), 100 * z.dmg / r.dmg) end
                end
            end
        end
    else
        t[#t + 1] = string.format('%s %s, %s %s, %s', short(V.total), m.word, short(V.dps), m.per, clock(V.secs))
        for i, r in ipairs(V.rows) do t[#t + 1] = string.format('%d. %s: %s %s, %s (%.0f%%)', i, r.name, short(r.dps), m.per, short(r.dmg), 100 * r.share) end
    end
    return t[3] and table.concat(t, '\n')
end

-- ------------------------------------------------------------ comparing two of something
local CMP = { kind = 'groups', who = 'Everyone' }        -- a, b = the names picked; fa, fb = two fights
do
local CLASSNAME = { WAR = 'Warrior', CLR = 'Cleric', PAL = 'Paladin', RNG = 'Ranger', SHD = 'Shadow Knight', DRU = 'Druid', MNK = 'Monk', BRD = 'Bard',
    ROG = 'Rogue', SHM = 'Shaman', NEC = 'Necromancer', WIZ = 'Wizard', MAG = 'Magician', ENC = 'Enchanter', BST = 'Beastlord', BER = 'Berserker' }
function CMP.rows(f, grouped, all)          -- what build() makes of any fight, without touching the window
    local keep = { V, pick, pickMob, O.groups, O.only, O.small, hideAt, O.mode }
    pick, O.groups, O.only, O.small = f, grouped, false, false
    if all then pickMob = nil end
    if O.mode == 'deaths' then O.mode = 'damage' end
    local ok, err = pcall(build, true)
    local v = V
    V, pick, pickMob, O.groups, O.only, O.small, hideAt, O.mode = keep[1], keep[2], keep[3], keep[4], keep[5], keep[6], keep[7], keep[8]
    if not ok then error(err, 0) end
    return v
end
function CMP.pet(k) return (k:gsub('^%b() ', '(pet) ')) end          -- so that two people's pets line up
local function byDps(a, b) if a.top ~= b.top then return a.top > b.top end return a.name < b.name end
local function pair(name, l, r, key)
    local a, b = l and l.dps or 0, r and r.dps or 0
    return { name = name, l = l, r = r, a = a, b = b, top = math.max(a, b), key = key }
end
function CMP.byClass(L, R)                  -- monk against monk; whoever is left over by damage
    local out, spare = {}, {}
    local function sorted(list) local by = {}; for _, x in ipairs(list) do local c = CMP.classOf(x) or '?'; by[c] = by[c] or {}; table.insert(by[c], x) end return by end
    local l, r = sorted(L), sorted(R)
    local restL, restR = {}, {}
    for c, list in pairs(l) do for i, x in ipairs(list) do
        if c ~= '?' and r[c] and r[c][i] then out[#out + 1] = pair(CLASSNAME[c] or c, x, r[c][i], c) else restL[#restL + 1] = x end
    end end
    for c, list in pairs(r) do for i, x in ipairs(list) do if c == '?' or not (l[c] and l[c][i]) then restR[#restR + 1] = x end end end
    local function down(a, b) if a.dmg ~= b.dmg then return a.dmg > b.dmg end return a.name < b.name end
    table.sort(restL, down); table.sort(restR, down)
    for i = 1, math.max(#restL, #restR) do
        local x, y = restL[i], restR[i]
        local n = {}
        for _, z in ipairs({ x or false, y or false }) do if z then n[#n + 1] = CMP.classOf(z) or '?' end end
        out[#out + 1] = pair(table.concat(n, ' / '), x, y)
    end
    table.sort(out, byDps)
    return out
end
function CMP.byName(L, R, secsL, secsR)     -- the same name on both sides: abilities, or people in two fights
    local by, out = {}, {}
    for side, list in ipairs({ L, R }) do
        for _, z in ipairs(list) do
            local k = secsL and CMP.pet(z.name) or z.name
            local p = by[k]
            if not p then p = { name = k }; by[k], out[#out + 1] = p, p end
            local d = secsL and z.dmg / (side == 1 and secsL or secsR) or z.dps
            local x = p[side] or { name = z.name, dps = 0, dmg = 0, src = z }
            x.dps, x.dmg = x.dps + d, x.dmg + z.dmg
            p[side] = x
        end
    end
    for i, p in ipairs(out) do out[i] = pair(p.name, p[1], p[2]) end
    table.sort(out, byDps)
    return out
end
function CMP.facts(x)                       -- crit rate, biggest hit and so on of one person
    local h, c, m, top = 0, 0, 0, 0
    for _, z in ipairs(x.list or {}) do h, c, m, top = h + z.hits, c + z.crits, m + z.miss, math.max(top, z.max) end
    return { active = x.active, crit = h > 0 and c / h or 0, avoid = h + m > 0 and m / (h + m) or 0, max = top }
end
local function find(rows, name) for _, x in ipairs(rows) do if x.name == name then return x end end end
function CMP.make()                         -- everything the window shows, worked out away from the drawing
    local D = { rows = {}, names = {}, kind = CMP.kind, mode = MODE[O.mode ~= 'deaths' and O.mode or 'damage'] }
    if CMP.kind ~= 'fights' then
        local f = V.f
        if not f then return D end
        local v = CMP.rows(f, CMP.kind == 'groups')
        for _, x in ipairs(v.rows) do D.names[#D.names + 1] = x.name end
        D.title, D.secsA, D.secsB = v.title, v.secs, v.secs
        local mine, a, b
        if CMP.kind == 'groups' then
            for _, x in ipairs(v.rows) do for _, p in ipairs(x.list) do if p.name == ME then mine = x.name end end end
            a = find(v.rows, CMP.ga or '') or find(v.rows, mine or '') or v.rows[1]
            b = find(v.rows, CMP.gb or '')
            if not b or b == a then b = nil; for _, x in ipairs(v.rows) do if x ~= a and (not b or b.key == '') then b = x end end end
        else
            a = find(v.rows, CMP.a or '') or find(v.rows, ME) or v.rows[1]
            b = find(v.rows, CMP.b or '')
            if not b or b == a then
                b = nil
                for _, x in ipairs(v.rows) do if x ~= a and CMP.classOf(x) and CMP.classOf(x) == CMP.classOf(a) then b = x; break end end
                if not b then for _, x in ipairs(v.rows) do if x ~= a then b = x; break end end end
            end
        end
        D.a, D.b = a, b
        if not (a and b) then return D end
        D.nameA, D.nameB = a.name, b.name
    else
        local fa, fb = CMP.fa or V.f, CMP.fb
        if not fb then                      -- the last time we fought the same thing, else the fight before
            for i = #fights, 1, -1 do
                local x = fights[i]
                if x ~= fa and fa and title(x) == title(fa) then fb = x; break end
            end
        end
        D.fa, D.fb = fa, fb
        if not (fa and fb) then return D end
        local va, vb = CMP.rows(fa, false, true), CMP.rows(fb, false, true)
        local ga, gb = CMP.rows(fa, true, true), CMP.rows(fb, true, true)
        local seen = { Everyone = true }
        D.names[1] = 'Everyone'
        for _, list in ipairs({ ga.rows, va.rows, vb.rows }) do for _, x in ipairs(list) do if not seen[x.name] then seen[x.name] = true; D.names[#D.names + 1] = x.name end end end
        local who = seen[CMP.who] and CMP.who or 'Everyone'
        local function side(v, g)
            if who == 'Everyone' then return { name = 'Everyone', dps = v.dps, dmg = v.total, list = v.rows, isGroup = true } end
            return find(g.rows, who) or find(v.rows, who)
        end
        D.who, D.a, D.b = who, side(va, ga), side(vb, gb)
        D.nameA, D.nameB = summary(fa).text, summary(fb).text
        D.title, D.secsA, D.secsB = who, va.secs, vb.secs
        if not (D.a and D.b) then return D end
    end
    local a, b = D.a, D.b
    if a.isGroup then
        D.people = true
        D.rows = CMP.kind == 'groups' and CMP.byClass(a.list, b.list) or CMP.byName(a.list, b.list)
        D.each = { a.dps / math.max(1, #a.list), b.dps / math.max(1, #b.list) }
    else
        D.rows = CMP.byName(a.list, b.list, D.secsA, D.secsB)
        D.factsA, D.factsB = CMP.facts(a), CMP.facts(b)
    end
    D.best = math.max(1, D.rows[1] and D.rows[1].top or 1)
    -- one line that says where the difference is
    local worst, only = {}, {}
    for _, p in ipairs(D.rows) do
        if p.l and p.r and p.a < p.b then worst[#worst + 1] = p end
        if not p.l and p.b > .02 * b.dps then only[#only + 1] = p.name end
    end
    table.sort(worst, function(x, y) return x.b - x.a > y.b - y.a end)
    local t = {}
    for i = 1, math.min(2, #worst) do t[i] = string.format('%s (-%s)', worst[i].name, short(worst[i].b - worst[i].a)) end
    D.note = #only > 0 and not D.people and 'Only on the right: ' .. table.concat(only, ', ', 1, math.min(3, #only)) or t[1] and 'Behind most on: ' .. table.concat(t, ', ') or 'Ahead on everything'
    return D
end
end
function CMP.words(lines)                   -- to post (one line) or to copy (a line each)
    local D = CMP.D
    if not (D and D.a and D.b) then return nil end
    local head = D.kind == 'fights' and string.format('%s: %s vs %s', D.who, D.nameA, D.nameB) or string.format('%s vs %s on %s, %s', D.nameA, D.nameB, D.title, clock(D.secsA))
    local function num(x, v) return lines and x and string.format('%s (%s)', short(v), short(x.dmg)) or short(v) end      -- copied text has the damage too
    local t = { string.format('Total %s vs %s %s', num(D.a, D.a.dps), num(D.b, D.b.dps), D.mode.per) }
    for i, p in ipairs(D.rows) do
        if not lines and i > 8 then break end
        local n = D.people and D.kind == 'groups' and string.format('%s (%s, %s)', p.name, p.l and p.l.name or 'nobody', p.r and p.r.name or 'nobody') or p.name
        t[#t + 1] = string.format('%s %s vs %s', n, num(p.l, p.a), num(p.r, p.b))
    end
    if lines then return head .. '\n' .. table.concat(t, '\n') end
    return head .. ' |', t
end

-- ------------------------------------------------------------ window
local running, shown, broken = true, true, nil
local want = {}                             -- set by buttons, handled in the main loop
local KEEPS = { 5, 10, 15, 30, 60, 120, 0 }  -- seconds the little box keeps a finished fight; 0 = until the next one
local function keepName(n) return n == 0 and 'until next' or n < 60 and n .. ' sec' or n % 60 == 0 and n / 60 .. ' min' or n .. ' sec' end
local function setKeep(n) O.keep = n; want.save = true; dirty = true end
local TOPS = { 5, 10, 15, 20, 0 }           -- 0 = everyone
local function topName(n) return n == 0 and 'All' or 'Top ' .. n end
-- the rows to show: the top so many, then this character with his real place if he is further down
local function eachRow(most, f)
    local n = (O.top == 0 or V.byGroup) and #V.rows or math.min(O.top, #V.rows)
    if most then n = math.min(n, most) end
    for i = 1, n do f(V.rows[i], i) end
    for i = n + 1, #V.rows do if V.rows[i].name == ME then f(V.rows[i], i); n = n + 1 end end
    return #V.rows - n
end
local COLOR = {                             -- red, green, blue, each 0 to 1
    WAR = { 0.80, 0.62, 0.43 }, CLR = { 0.95, 0.95, 0.95 }, PAL = { 0.97, 0.60, 0.77 }, RNG = { 0.62, 0.82, 0.40 },
    SHD = { 0.97, 0.14, 0.17 }, DRU = { 1.00, 0.56, 0.10 }, MNK = { 0.15, 0.95, 0.60 }, BRD = { 1.00, 0.66, 0.60 },
    ROG = { 1.00, 0.93, 0.35 }, SHM = { 0.35, 0.58, 1.00 }, NEC = { 0.57, 0.51, 0.79 }, WIZ = { 0.69, 0.83, 1.00 },
    MAG = { 0.30, 0.88, 0.95 }, ENC = { 0.91, 0.43, 0.98 }, BST = { 0.72, 0.67, 0.19 }, BER = { 0.87, 0.35, 0.52 },
}
local bor = (bit32 or require('bit')).bor

-- Looks. Colors are web colors. To add one, copy a block, change it, and put its name in ORDER.
--   bg = background, or four of them (top left, top right, bottom right, bottom left) for a fade
--   edge = border, round = its corners, bars = corners of the bars, double = second border, grain = stone pattern, fade = bars fade in
local TH = { ORDER = { 'class', 'gold', 'glass', 'ember', 'stone', 'plain',        -- class = the one for whoever runs this
    'war', 'clr', 'pal', 'rng', 'shd', 'dru', 'mnk', 'brd', 'rog', 'shm', 'nec', 'wiz', 'mag', 'enc', 'bst', 'ber' } }
TH.gold = { name = 'Gold trim', bg = '16191e', edge = 'c9a24a', round = 6, bars = 3, double = true,
    text = 'e8e4da', hi = 'f0c070', dim = 'a8a296', line = '554730', on = '2a2e38', off = '0d1013', trim = '8a6d30', track = '0a0c0f', bad = 'ff7060' }
TH.glass = { name = 'Night glass', bg = { '1c2a45', '18243c', '0a1019', '0e1626' }, edge = '47638f', round = 11, bars = 8, fade = true,
    text = 'e8f0ff', hi = '8fd0ff', dim = '9fb2d0', line = '2f4467', on = '2f5f96', off = '14203a', trim = '47638f', track = '080e19', bad = 'ff7a70' }
TH.ember = { name = 'Ember', bg = { '1c0f0d', '5a2212', '1a0e0d', '3c140d' }, edge = 'd0592a', round = 8, bars = 5, fade = true,
    text = 'ffe9dc', hi = 'ffb064', dim = 'dba48c', line = '61271a', on = '8f3618', off = '2a1310', trim = 'a5482a', track = '120706', bad = 'ff9a80' }
TH.stone = { name = 'Carved stone', bg = { '45433d', '45433d', '2a2926', '2a2926' }, edge = 'b8923f', round = 3, bars = 1, grain = true, thick = 2,
    text = 'f0e6cf', hi = 'f2cd72', dim = 'c9bda0', line = '6d5f40', on = '6d5422', off = '24221e', trim = '8a6d30', track = '1a1815', bad = 'ff8068' }
TH.plain = { name = 'Plain', bg = '1b1c1f', edge = '5a5d64', round = 4, bars = 3,
    text = 'e8e8e8', hi = 'ffffff', dim = '9fa2a8', line = '3a3c42', on = '3f4550', off = '111215', trim = '50545c', track = '0b0c0e', bad = 'ff7060' }
-- One for every class. art = its emblem, from TH.EMB below
TH.war = { name = 'Warrior', art = 'war', bg = {'3a3f47', '2b2f36', '1a1517', '2a1a1a'}, edge = 'b0483c', round = 4, bars = 2, thick = 2,
    text = 'f0ece6', hi = 'ff8a6a', dim = 'b8b2ac', line = '5a3a36', on = '7a2a22', off = '17181c', trim = '8a4a40', track = '0d0c0e', bad = 'ff7a68' }
TH.clr = { name = 'Cleric', art = 'clr', bg = {'4a4638', '3a3a42', '22242e', '2e2c2c'}, edge = 'e8d48a', round = 10, bars = 6, double = true,
    text = 'fbf6e8', hi = 'ffe9a0', dim = 'cfc8b0', line = '7a6f4a', on = '6a5e34', off = '24242a', trim = 'a8965a', track = '121218', bad = 'ff7a68' }
TH.pal = { name = 'Paladin', art = 'pal', bg = {'3a4a6a', '2c3c60', '161e34', '243050'}, edge = 'd4dae8', round = 7, bars = 4, double = true,
    text = 'f4f6ff', hi = 'ffe08a', dim = 'b4bed4', line = '5a6888', on = '3c5690', off = '141c30', trim = '98a4c0', track = '0a0f1c', bad = 'ff7a68' }
TH.rng = { name = 'Ranger', art = 'rng', bg = {'33301c', '263420', '12160e', '241f14'}, edge = 'a08a4a', round = 5, bars = 3, grain = true,
    text = 'f0ecd8', hi = 'd6c878', dim = 'b0aa88', line = '544c2a', on = '4a5228', off = '17180e', trim = '7c6c3a', track = '0b0c07', bad = 'ff7a68' }
TH.shd = { name = 'Shadow Knight', art = 'shd', bg = {'1c0c0e', '320c10', '0d0607', '1a0809'}, edge = 'a8202a', round = 5, bars = 2, fade = true, thick = 2,
    text = 'f4e6e4', hi = 'ff5a52', dim = 'bb9e9c', line = '5c1a1e', on = '7c1419', off = '150a0b', trim = '8a282d', track = '090506', bad = 'ff7a68' }
TH.dru = { name = 'Druid', art = 'dru', bg = {'1e2e1a', '2c3a1c', '121c12', '1c2414'}, edge = '7fa84a', round = 12, bars = 8, fade = true,
    text = 'eef4e2', hi = 'c4e880', dim = 'a8b894', line = '425a2a', on = '3e5c24', off = '142010', trim = '5e7e38', track = '0a120a', bad = 'ff7a68' }
TH.mnk = { name = 'Monk', art = 'mnk', bg = {'2c2219', '362a1c', '1a130e', '231a12'}, edge = 'c98a3c', round = 2, bars = 1, grain = true,
    text = 'f6ead6', hi = '6fe0b0', dim = 'c4ac8c', line = '6a4c2a', on = '2c5a48', off = '1c1510', trim = '8e6430', track = '100c08', bad = 'ff7a68' }
TH.brd = { name = 'Bard', art = 'brd', bg = {'16283a', '3a1c44', '1c1030', '102238'}, edge = 'd070c8', round = 12, bars = 8, fade = true,
    text = 'f6eafa', hi = '6fe6f0', dim = 'b8a6cc', line = '5a3a72', on = '6a2f78', off = '1a1430', trim = '8a4c98', track = '0c0a18', bad = 'ff7a68' }
TH.rog = { name = 'Rogue', art = 'rog', bg = {'14161a', '1a1f16', '0a0c0a', '101410'}, edge = '8fae2e', round = 3, bars = 2,
    text = 'eaf0dc', hi = 'd8f04a', dim = '9ea88a', line = '3c4a1e', on = '3c4c14', off = '0e110c', trim = '62782a', track = '070907', bad = 'ff7a68' }
TH.shm = { name = 'Shaman', art = 'shm', bg = {'1c2f3c', '24403e', '101a22', '18262e'}, edge = 'c8b48a', round = 7, bars = 4, grain = true, thick = 2,
    text = 'f0eadc', hi = '7ac8ff', dim = 'b0b8b0', line = '54605a', on = '26567a', off = '13202a', trim = '8a7c5c', track = '0a1218', bad = 'ff7a68' }
TH.nec = { name = 'Necromancer', art = 'nec', bg = {'10180f', '16241a', '070a08', '0e130e'}, edge = '4fae5c', round = 6, bars = 3, double = true,
    text = 'e2f0e0', hi = '7dff8e', dim = '93ab92', line = '254a2a', on = '1d5a2c', off = '0a0f0a', trim = '357a40', track = '040604', bad = 'ff7a68' }
TH.wiz = { name = 'Wizard', art = 'wiz', bg = {'182048', '2a2468', '0c0e28', '141a40'}, edge = '6f86ff', round = 9, bars = 6, fade = true,
    text = 'eceeff', hi = '9fc2ff', dim = 'a4aad8', line = '3a4490', on = '3444a8', off = '10153a', trim = '505cc0', track = '080a1e', bad = 'ff7a68' }
TH.mag = { name = 'Magician', art = 'mag', bg = {'3a160e', '4a2a10', '141a2c', '1a1220'}, edge = 'ff9a3c', round = 8, bars = 4, fade = true,
    text = 'fff0e0', hi = 'ffc25a', dim = 'd0b0a0', line = '6a3c24', on = '8a4418', off = '1c1218', trim = 'b06a30', track = '0e080a', bad = 'ff7a68' }
TH.enc = { name = 'Enchanter', art = 'enc', bg = {'341a48', '4a2058', '160c26', '281438'}, edge = 'e08af0', round = 12, bars = 8, double = true,
    text = 'faecff', hi = 'ffb0f4', dim = 'c4a8d4', line = '6a3c80', on = '7a3490', off = '1e1030', trim = 'a05ab4', track = '0e0716', bad = 'ff7a68' }
TH.bst = { name = 'Beastlord', art = 'bst', bg = {'4a2c1a', '3a2a24', '1a120e', '2c1a12'}, edge = 'd08a52', round = 8, bars = 5, thick = 2, fade = true,
    text = 'fbeee0', hi = 'ffb878', dim = 'ccae98', line = '6a4632', on = '7a4826', off = '1e130d', trim = '96623c', track = '0e0806', bad = 'ff7a68' }
TH.ber = { name = 'Berserker', art = 'ber', bg = {'3a1a0a', '2e160c', '120905', '241006'}, edge = 'ff7a1e', round = 2, bars = 1, grain = true, thick = 2,
    text = 'ffeee0', hi = 'ffd24a', dim = 'd2ac94', line = '6a3a1a', on = '8a4014', off = '1a0d06', trim = 'b0622a', track = '0c0603', bad = 'ff7a68' }
do
    local function rgb(h) return { tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255, tonumber(h:sub(5, 6), 16) / 255 } end
    for _, k in ipairs(TH.ORDER) do
        local t = TH[k]
        if t then
            for _, c in ipairs({ 'edge', 'text', 'hi', 'dim', 'line', 'on', 'off', 'trim', 'track', 'bad' }) do t[c] = rgb(t[c]) end
            local b = t.bg
            t.bg = type(b) == 'table' and { rgb(b[1]), rgb(b[2]), rgb(b[3]), rgb(b[4]) } or { rgb(b), rgb(b), rgb(b), rgb(b) }
        end
    end
    function TH.now()                       -- nil = the basic window, drawn with nothing but standard parts: the backup if a theme fails, or /ldps theme basic
        if TH.off or O.theme == 'basic' then return nil end
        local t = TH[O.theme == 'class' and (class[ME] or ''):lower() or O.theme]
        return type(t) == 'table' and t.bg and t or TH.gold
    end
    function TH.label(k) return k == 'class' and 'My class' or TH[k] and TH[k].name or 'Basic' end
    local function u32(c, a) return IM_COL32(math.floor(c[1] * 255 + .5), math.floor(c[2] * 255 + .5), math.floor(c[3] * 255 + .5), math.floor((a or 1) * 255 + .5)) end
    TH.u32 = u32
    -- a box with round corners whose color runs between its four corners: a, b, c, d = top left, top right, bottom right, bottom left
    function TH.box(list, x1, y1, x2, y2, round, a, b, c, d, alpha)
        local w, h = x2 - x1, y2 - y1
        if w < 1 or h < 1 then return end
        local k = math.floor(math.min(round, w / 2, h / 2))
        if a == b and b == c and c == d then list:AddRectFilled(ImVec2(x1, y1), ImVec2(x2, y2), u32(a, alpha), k); return end
        local function at(u, v)
            local z = {}
            for i = 1, 3 do z[i] = (a[i] * (1 - u) + b[i] * u) * (1 - v) + (d[i] * (1 - u) + c[i] * u) * v end
            return u32(z, alpha)
        end
        local function part(px, py, qx, qy)
            if qx <= px or qy <= py then return end
            local u1, u2, v1, v2 = (px - x1) / w, (qx - x1) / w, (py - y1) / h, (qy - y1) / h
            list:AddRectFilledMultiColor(ImVec2(px, py), ImVec2(qx, qy), at(u1, v1), at(u2, v1), at(u2, v2), at(u1, v2))
        end
        if k > 0 then                       -- 16, 32, 128, 64: round only the top left, top right, bottom right, bottom left
            list:AddRectFilled(ImVec2(x1, y1), ImVec2(x1 + k, y1 + k), at(0, 0), k, 16)
            list:AddRectFilled(ImVec2(x2 - k, y1), ImVec2(x2, y1 + k), at(1, 0), k, 32)
            list:AddRectFilled(ImVec2(x2 - k, y2 - k), ImVec2(x2, y2), at(1, 1), k, 128)
            list:AddRectFilled(ImVec2(x1, y2 - k), ImVec2(x1 + k, y2), at(0, 1), k, 64)
            part(x1 + k, y1, x2 - k, y1 + k)
            part(x1 + k, y2 - k, x2 - k, y2)
        end
        part(x1, y1 + k, x2, y2 - k)
    end
    function TH.back(t)                     -- the whole window: background, pattern, borders
        local x, y = ImGui.GetWindowPos()
        local w, h = ImGui.GetWindowSize()
        local list, g = ImGui.GetWindowDrawList(), t.double and 3 or 0
        list:PushClipRect(ImVec2(x, y), ImVec2(x + w, y + h), false)
        local ok, err = pcall(function()
            local x1, y1, x2, y2 = x + g, y + g, x + w - g, y + h - g
            TH.box(list, x1, y1, x2, y2, t.round, t.bg[1], t.bg[2], t.bg[3], t.bg[4], O.solid)
            if t.grain then
                local dark, light = u32({ 0, 0, 0 }, .10 * O.solid), u32({ 1, 1, 1 }, .035 * O.solid)
                list:PushClipRect(ImVec2(x1 + 1, y1 + 1), ImVec2(x2 - 1, y2 - 1), true)
                for i = -h, w, 11 do
                    list:AddLine(ImVec2(x1 + i, y2), ImVec2(x1 + i + h * .45, y1), dark)
                    list:AddLine(ImVec2(x1 + i + 2, y2), ImVec2(x1 + i + 2 + h * .45, y1), light)
                end
                list:PopClipRect()
            end
            if t.art and w > 300 and h > 200 then       -- the class emblem, faint, in the corner of the bigger windows
                local f, b = {}, t.bg[3]
                for i = 1, 3 do f[i] = b[i] + (t.hi[i] - b[i]) * .17 end
                TH.emblem(list, t.art, x + w - 78, y + h - 92, 58, f, 1, b)
            end
            for i = 0, (t.thick or 1) - 1 do list:AddRect(ImVec2(x1 + i, y1 + i), ImVec2(x2 - i, y2 - i), u32(t.edge), t.round) end
            if t.double then list:AddRect(ImVec2(x, y), ImVec2(x + w, y + h), u32(t.edge), 0) end
        end)
        list:PopClipRect()
        if not ok then error(err, 0) end
    end
    function TH.bar(t, part, w, h, c, text)  -- one bar, with its number at the right end
        local x, y = ImGui.GetCursorScreenPos()
        if w <= 0 then w = math.max(20, (ImGui.GetContentRegionAvail())) end
        local list = ImGui.GetWindowDrawList()
        local full, soft = { c[1] * .62, c[2] * .62, c[3] * .62 }, { c[1] * .26, c[2] * .26, c[3] * .26 }
        TH.box(list, x, y, x + w, y + h, t.bars, t.track, t.track, t.track, t.track, .9)
        local fill = math.floor(w * math.max(0, math.min(1, part)) + .5)
        if fill >= 2 then
            local k = math.floor(math.min(t.bars, h / 2))
            if t.fade and fill > 4 * k then      -- solid round ends, fading in between them
                list:AddRectFilled(ImVec2(x, y), ImVec2(x + k, y + h), u32(soft), k, 80)
                list:AddRectFilled(ImVec2(x + fill - k, y), ImVec2(x + fill, y + h), u32(full), k, 160)
                list:AddRectFilledMultiColor(ImVec2(x + k, y), ImVec2(x + fill - k, y + h), u32(soft), u32(full), u32(full), u32(soft))
            else TH.box(list, x, y, x + fill, y + h, t.bars, full, full, full, full, 1) end
        end
        local tw, th = ImGui.CalcTextSize(text)
        local tx, ty = math.floor(x + w - tw - 6), math.floor(y + (h - th) / 2)
        list:AddText(ImVec2(tx + 1, ty + 1), u32({ 0, 0, 0 }, .85), text)
        list:AddText(ImVec2(tx, ty), u32({ 1, 1, 1 }), text)
        ImGui.Dummy(w, h)
    end
    function TH.dress(t)                    -- colors and shapes for buttons, lists and so on; returns how to take them off again
        local nc, nv = 0, 0
        local function col(i, c, a) if i and pcall(ImGui.PushStyleColor, i, c[1], c[2], c[3], a or 1) then nc = nc + 1 end end
        local function var(i, x, y)
            if not i then return end
            local ok
            if y then ok = pcall(ImGui.PushStyleVar, i, x, y) else ok = pcall(ImGui.PushStyleVar, i, x) end
            if ok then nv = nv + 1 end
        end
        local C, S = ImGuiCol, ImGuiStyleVar or {}
        local lit = { math.min(1, t.on[1] * 1.35 + .03), math.min(1, t.on[2] * 1.35 + .03), math.min(1, t.on[3] * 1.35 + .03) }
        col(C.Text, t.text); col(C.TextDisabled, t.dim)
        col(C.WindowBg, t.bg[1], 0); col(C.ChildBg, t.bg[1], 0); col(C.PopupBg, t.off, .98)
        col(C.Border, t.trim, .9); col(C.Separator, t.line)
        col(C.FrameBg, t.off); col(C.FrameBgHovered, t.on); col(C.FrameBgActive, t.on)
        col(C.Button, t.off); col(C.ButtonHovered, t.on); col(C.ButtonActive, lit)
        col(C.Header, t.on); col(C.HeaderHovered, t.on, .8); col(C.HeaderActive, lit)
        col(C.CheckMark, t.hi); col(C.SliderGrab, t.trim); col(C.SliderGrabActive, t.hi)
        col(C.TableHeaderBg, t.off); col(C.TableBorderLight, t.line, .6); col(C.TableBorderStrong, t.line)
        col(C.TableRowBg, t.off, 0); col(C.TableRowBgAlt, { 1, 1, 1 }, .025)
        col(C.ScrollbarBg, t.off, .5); col(C.ScrollbarGrab, t.trim, .8); col(C.ScrollbarGrabHovered, t.trim); col(C.ScrollbarGrabActive, t.hi)
        col(C.ResizeGrip, t.trim, 0); col(C.ResizeGripHovered, t.trim, .6); col(C.ResizeGripActive, t.hi)
        var(S.WindowPadding, t.double and 13 or 11, t.double and 11 or 9); var(S.WindowBorderSize, 0); var(S.WindowRounding, t.round)
        var(S.FramePadding, 7, 3); var(S.FrameRounding, math.min(5, t.bars)); var(S.FrameBorderSize, 1)
        var(S.ItemSpacing, 6, 5); var(S.CellPadding, 4, 2); var(S.PopupRounding, math.min(5, t.bars)); var(S.PopupBorderSize, 1)
        var(S.ScrollbarSize, 11); var(S.ScrollbarRounding, t.bars)
        return function()
            if nv > 0 then ImGui.PopStyleVar(nv) end
            if nc > 0 then ImGui.PopStyleColor(nc) end
        end
    end
    function TH.width(text) local w = ImGui.CalcTextSize(text); return w end
    function TH.head(t, text, right)        -- a thin line, a gold heading, and maybe something at the right end
        ImGui.Spacing()
        ImGui.Separator()
        ImGui.TextColored(t.hi[1], t.hi[2], t.hi[3], 1, text)
        if right then
            ImGui.SameLine(math.max(80, ImGui.GetCursorPosX() + (ImGui.GetContentRegionAvail()) - TH.width(right)))
            ImGui.TextUnformatted(right)
        end
    end
end
-- emblems, in a square from -1 to 1:  l = line x1 y1 x2 y2 thickness, c = disc, t = triangle, q = four corners, r = ring x y radius thickness; a dash in front cuts out
TH.EMB = {
    war = 'l -.75 .8 .7 -.7 .16;t .62 -.86 .86 -.62 .9 -.9;l -.72 .36 -.36 .72 .13;l .75 .8 -.7 -.7 .16;t -.62 -.86 -.86 -.62 -.9 -.9;l .72 .36 .36 .72 .13',
    clr = 'c 0 0 .34;l 0 -.95 0 -.48 .13;l 0 .95 0 .48 .13;l -.95 0 -.48 0 .13;l .95 0 .48 0 .13;l -.67 -.67 -.36 -.36 .1;l .67 .67 .36 .36 .1;l .67 -.67 .36 -.36 .1;l -.67 .67 -.36 .36 .1;-l 0 -.2 0 .22 .1;-l -.15 -.06 .15 -.06 .1',
    pal = 'q -.7 -.82 .7 -.82 .7 .08 -.7 .08;q -.7 .08 .7 .08 .46 .56 -.46 .56;t -.46 .56 .46 .56 0 .96;l -.68 .08 .68 .08 .07;l -.44 .56 .44 .56 .07;-l 0 -.62 0 .62 .16;-l -.46 -.24 .46 -.24 .16',
    rng = 'l -.3 -.92 .22 -.74 .11;l .22 -.74 .54 -.34 .11;l .54 -.34 .6 0 .12;l .6 0 .54 .34 .12;l .54 .34 .22 .74 .11;l .22 .74 -.3 .92 .11;c .22 -.74 .055;c .54 -.34 .057;c .6 0 .06;c .54 .34 .057;c .22 .74 .055;l -.3 -.92 -.42 0 .04;l -.42 0 -.3 .92 .04;l -.8 0 .76 0 .075;t .7 -.15 .7 .15 1 0;l -.78 0 -.95 -.16 .07;l -.78 0 -.95 .16 .07;l -.62 0 -.79 -.16 .07;l -.62 0 -.79 .16 .07',
    shd = 'q 0.837 -0.837 0.837 -0.837 0.779 -0.533 0.533 -0.779;q 0.533 -0.779 0.779 -0.533 0.64 -0.443 0.443 -0.64;q 0.443 -0.64 0.64 -0.443 0.681 -0.336 0.336 -0.681;q 0.336 -0.681 0.681 -0.336 0.447 -0.242 0.242 -0.447;q 0.242 -0.447 0.447 -0.242 0.492 -0.131 0.131 -0.492;q 0.131 -0.492 0.492 -0.131 0.246 -0.033 0.033 -0.246;q 0.033 -0.246 0.246 -0.033 0.295 0.082 -0.082 -0.295;q -0.082 -0.295 0.295 0.082 0.049 0.18 -0.18 -0.049;q -0.18 -0.049 0.049 0.18 -0.131 0.361 -0.361 0.131;l 0.681 -0.681 0.632 -0.632 0.313;l 0.566 -0.566 0.517 -0.517 0.244;l 0.533 -0.533 0.484 -0.484 0.452;l 0.369 -0.369 0.32 -0.32 0.255;l 0.336 -0.336 0.287 -0.287 0.476;l 0.164 -0.164 0.115 -0.115 0.267;l 0.131 -0.131 0.082 -0.082 0.499;l -0.041 0.041 -0.09 0.09 0.29;-l 0.607 -0.607 -0.131 0.131 0.052;q -0.221 0.221 0.033 0.525 -0.066 0.623 -0.361 0.361;q 0.016 0.509 0.262 0.591 0.197 0.722 -0.082 0.607;t 0.246 0.574 0.205 0.73 0.607 0.41;q -0.221 0.221 -0.525 -0.033 -0.623 0.066 -0.361 0.361;q -0.509 -0.016 -0.591 -0.262 -0.722 -0.197 -0.607 0.082;t -0.574 -0.246 -0.73 -0.205 -0.41 -0.607;l -0.386 0.189 -0.189 0.386 0.186;l -0.197 0.197 -0.361 0.361 0.186;c 0.025 0.517 0.07;c -0.517 -0.025 0.07;l -0.328 0.328 -0.623 0.623 0.116;-l -0.451 0.369 -0.336 0.418 0.029;-l -0.525 0.443 -0.41 0.492 0.029;-l -0.599 0.517 -0.484 0.566 0.029;c -0.705 0.705 0.174;q -0.845 0.697 -0.697 0.845 -0.808 0.931 -0.931 0.808;-c -0.746 0.648 0.049;-c -0.648 0.746 0.049;-l -0.796 0.796 -0.869 0.869 0.023',
    dru = 'l 0 -.9 0 .6 .06;q 0 -.95 .5 -.35 .42 .3 0 .62;q 0 -.95 -.5 -.35 -.42 .3 0 .62;l 0 .5 0 .97 .09;-l 0 -.6 0 .6 .05;-l 0 .3 .3 .02 .045;-l 0 .3 -.3 .02 .045;-l 0 0 .32 -.28 .045;-l 0 0 -.32 -.28 .045',
    mnk = 'l -.46 -.5 -.46 .1 .27;l -.155 -.58 -.155 .1 .27;l .155 -.58 .155 .1 .27;l .46 -.5 .46 .1 .27;c -.46 -.5 .135;c -.155 -.58 .135;c .155 -.58 .135;c .46 -.5 .135;q -.6 .05 .6 .05 .46 .62 -.46 .62;q -.36 .6 .36 .6 .36 .95 -.36 .95;-l -.62 .06 .33 .06 .06;-l -.5 .4 .3 .4 .06;-c .3 .23 .2;c .24 .23 .14;-l -.4 .68 .4 .68 .06',
    brd = 'c -.42 .62 .24;c .46 .44 .24;l -.23 .62 -.23 -.6 .1;l .65 .44 .65 -.8 .1;q -.28 -.62 .7 -.86 .7 -.54 -.28 -.3',
    rog = 'l -.02 .02 .5 -.5 .2;t .42 -.62 .62 -.42 .92 -.92;l -.3 -.06 .06 .3 .11;l -.5 .5 -.12 .12 .13;c -.55 .55 .11;c .5 .42 .17;t .35 .34 .65 .34 .5 0;c .1 .78 .1;t .01 .73 .19 .73 .1 .52',
    shm = 'c 0 .32 .42;c -.62 -.08 .19;c -.26 -.5 .21;c .26 -.5 .21;c .62 -.08 .19;q -.36 .5 .36 .5 .3 .78 -.3 .78',
    nec = 'c 0 -.22 .62;q -.38 .2 .38 .2 .32 .8 -.32 .8;-c -.26 -.16 .19;-c .26 -.16 .19;-t 0 .1 -.1 .32 .1 .32;-l -.13 .52 -.13 .82 .05;-l .13 .52 .13 .82 .05',
    wiz = 'r 0 0 .88 .07;l 0 -.82 .48 .66 .07;l .48 .66 -.78 -.25 .07;l -.78 -.25 .78 -.25 .07;l .78 -.25 -.48 .66 .07;l -.48 .66 0 -.82 .07;c 0 0 .13',
    mag = 't 0 -.95 -.36 -.3 .36 -.3;c 0 -.24 .37;-t 0 -.5 -.17 -.12 .17 -.12;-c 0 -.12 .17;l -.8 .42 -.4 .28 .09;l -.4 .28 0 .42 .09;l 0 .42 .4 .28 .09;l .4 .28 .8 .42 .09;l -.8 .72 -.4 .58 .09;l -.4 .58 0 .72 .09;l 0 .72 .4 .58 .09;l .4 .58 .8 .72 .09',
    enc = 'q -.95 0 0 -.58 .95 0 0 .58;-c 0 0 .36;c 0 0 .22;-c .06 -.07 .07;l 0 -.72 0 -.95 .07;l -.45 -.55 -.6 -.78 .07;l .45 -.55 .6 -.78 .07',
    bst = 'q -.3 -.95 -.36 .02 -.88 .85 -.62 -.1;q .2 -.95 .16 .1 -.4 .95 -.1 -.02;q .7 -.95 .68 .02 .12 .85 .4 -.1',
    ber = 'l 0 -.92 0 .95 .13;q -.05 -.55 -.62 -.86 -.62 .12 -.05 -.18;q .05 -.55 .62 -.86 .62 .12 .05 -.18;t -.62 -.86 -.9 -.37 -.62 .12;t .62 -.86 .9 -.37 .62 .12;t -.62 -.86 -.82 -.68 -.9 -.37;t -.62 .12 -.82 -.06 -.9 -.37;t .62 -.86 .82 -.68 .9 -.37;t .62 .12 .82 -.06 .9 -.37;l -.62 -.8 -.62 .06 .07;l .62 -.8 .62 .06 .07;l -.8 -.6 -.8 -.14 .06;l .8 -.6 .8 -.14 .06',
}
function TH.emblem(list, key, cx, cy, r, c, a, cut)
    if type(TH.EMB[key]) == 'string' then   -- taken apart once, the first time it is drawn
        local ops = {}
        for op in TH.EMB[key]:gmatch('[^;]+') do
            local neg, k, rest = op:match('^(%-?)(%a) (.+)$')
            local v = { k = k, cut = neg == '-' }
            for n in rest:gmatch('%S+') do v[#v + 1] = tonumber(n) end
            ops[#ops + 1] = v
        end
        TH.EMB[key] = ops
    end
    local main, back = TH.u32(c, a), TH.u32(cut, 1)
    for _, v in ipairs(TH.EMB[key]) do
        local col, k = v.cut and back or main, v.k
        local function p(i) return ImVec2(cx + v[i] * r, cy + v[i + 1] * r) end
        if k == 'c' then list:AddCircleFilled(p(1), v[3] * r, col)
        elseif k == 't' then list:AddTriangleFilled(p(1), p(3), p(5), col)
        elseif k == 'q' then list:AddQuadFilled(p(1), p(3), p(5), p(7), col)
        elseif k == 'l' then
            local dx, dy = v[3] - v[1], v[4] - v[2]
            local n = math.sqrt(dx * dx + dy * dy)
            local ox, oy = -dy / n * v[5] / 2 * r, dx / n * v[5] / 2 * r
            local x1, y1, x2, y2 = cx + v[1] * r, cy + v[2] * r, cx + v[3] * r, cy + v[4] * r
            list:AddQuadFilled(ImVec2(x1 + ox, y1 + oy), ImVec2(x2 + ox, y2 + oy), ImVec2(x2 - ox, y2 - oy), ImVec2(x1 - ox, y1 - oy), col)
        else
            for i = 0, 27 do                -- a ring
                local a1, a2, o, q = i / 28 * 2 * math.pi, (i + 1) / 28 * 2 * math.pi, v[3] + v[4] / 2, v[3] - v[4] / 2
                local function at(g, d) return ImVec2(cx + (v[1] + math.cos(g) * d) * r, cy + (v[2] + math.sin(g) * d) * r) end
                list:AddQuadFilled(at(a1, o), at(a2, o), at(a2, q), at(a1, q), col)
            end
        end
    end
end
local function clicked() return ImGui.IsItemClicked() end

-- Everything opened while drawing is noted here. If something fails halfway, it all gets closed again,
-- because a window left half-drawn pauses the whole MacroQuest overlay.
local opened = {}
local function opens(ok, close) if ok then opened[#opened + 1] = close end return ok end
local function shut() local close = table.remove(opened); if close then close() end end
local function endCombo() ImGui.EndCombo() end
local function endTable() ImGui.EndTable() end
local function popColor() ImGui.PopStyleColor(1) end
local function combo(id, text) return opens(ImGui.BeginCombo(id, text), endCombo) end
local function grid(id, n, flags) return opens(ImGui.BeginTable(id, n, flags), endTable) end
local function safely(f)
    local ok, err = pcall(f)
    while #opened > 0 do pcall(shut) end
    if not ok then return tostring(err) end
end

local openDeath, options, hovered = nil, false, 0
local CTL = {}                              -- each option by itself, so every look can lay them out its own way
function CTL.pick(id, w, now, list, name, set)
    ImGui.SetNextItemWidth(w)
    if not combo('##' .. id, name(now)) then return end
    for _, x in ipairs(list) do
        ImGui.Selectable(name(x) .. '##' .. id, x == now)
        if clicked() then set(x) end
    end
    shut()
end
function CTL.check(text, key, after)
    local v = ImGui.Checkbox(text, O[key])
    if v ~= O[key] then O[key] = v; want.save = true; if after then after() end end
end
function CTL.chan(w) CTL.pick('chan', w, O.chan, CHANS, tostring, function(x) O.chan = x; want.save = true end) end
function CTL.who(w)                         -- whose tells
    ImGui.SetNextItemWidth(w)
    local text = ImGui.InputText('##who', O.who)
    if type(text) == 'string' and text ~= O.who and not text:find('[^%a]') then O.who = cap(text:lower()); want.save = true end
end
function CTL.top(w) CTL.pick('top', w, O.top, TOPS, topName, function(x) O.top = x; want.save = true end) end
function CTL.keep(w) CTL.pick('keep', w, O.keep, KEEPS, keepName, setKeep) end
function CTL.theme(w)
    CTL.pick('theme', w, O.theme, TH.ORDER, TH.label, function(k) O.theme, TH.off = k, nil; want.save = true end)
end
function CTL.second(w)
    local names = {}
    for n in pairs(group) do if n ~= ME then names[#names + 1] = n end end
    table.sort(names)
    table.insert(names, 1, '')
    CTL.pick('second', w, O.second, names, function(n) return n == '' and 'none' or n:match('eqlog_(%a+)_') or n end, function(n) want.second = n end)
end
function CTL.back(w)
    CTL.pick('back', w, O.back, { 1, 3, 6, 12, 0 }, function(n) return n == 0 and 'all of today' or n == 1 and '1 hour' or n .. ' hours' end,
        function(n) O.back = n; want.save = true; want.load = 'start' end)
end
function CTL.only() CTL.check('Group only', 'only', function() dirty = true end) end
local function drawOptions()                -- the plain look: all of it in the window
    if ImGui.Button('Check for update') then want.update = true end
    ImGui.SameLine(); CTL.check('Update by itself', 'auto')
    ImGui.SameLine(); ImGui.TextUnformatted('Theme'); ImGui.SameLine(); CTL.theme(110)
    ImGui.TextUnformatted('Post to'); ImGui.SameLine(); CTL.chan(75)
    if O.chan == 'tell' then ImGui.SameLine(); CTL.who(90) end
    ImGui.SameLine(); ImGui.TextUnformatted('Show'); ImGui.SameLine(); CTL.top(75)
    ImGui.TextUnformatted('Second log'); ImGui.SameLine(); CTL.second(120)
    ImGui.SameLine(); ImGui.TextUnformatted('Load the last'); ImGui.SameLine(); CTL.back(100)
    ImGui.SameLine(); ImGui.TextUnformatted('Small box keeps a fight'); ImGui.SameLine(); CTL.keep(90)
    ImGui.SameLine(); CTL.only()
end
function CTL.window(t)                      -- the other looks: a little window of its own
    local function row(text, f) ImGui.AlignTextToFramePadding(); ImGui.TextUnformatted(text); ImGui.SameLine(105); f(120) end
    ImGui.TextColored(t.hi[1], t.hi[2], t.hi[3], 1, 'Options')
    ImGui.SameLine(207); if ImGui.Button('x##options') then options = false end
    TH.head(t, 'Logs'); row('Second log', CTL.second); row('Load the last', CTL.back)
    TH.head(t, 'Showing'); row('Names', CTL.top); CTL.only()
    TH.head(t, 'Small box'); row('Keep a fight', CTL.keep); CTL.check('Panel behind it', 'panel')
    TH.head(t, 'Chat'); row('Post to', CTL.chan)
    if O.chan == 'tell' then row('Who', CTL.who) end
    TH.head(t, 'Look'); row('Theme', CTL.theme)
    if t.art then CTL.check('Keep the sword icon', 'sword') end
    row('Solid', function(w)
        ImGui.SetNextItemWidth(w)
        local v = ImGui.SliderFloat('##solid', O.solid * 100, 30, 100, '%.0f%%')
        v = math.floor(v + .5) / 100
        if math.abs(v - O.solid) > .004 then O.solid = math.max(.3, math.min(1, v)); want.save = true end
    end)
    TH.head(t, 'Updates', 'version ' .. VERSION); CTL.check('Update by itself', 'auto')
    if ImGui.Button('Check now') then want.update = true end
end

local PLAIN = { .75, .75, .75 }             -- class not known
local function classOf(r) return class[r.name] or guess[r.name] end
function CMP.classOf(r) return class[r.name] or guess[r.name] or r.owner and (class[r.owner] or guess[r.owner]) or nil end
local function colorOf(r) return COLOR[r.color or r.isGroup and '-' or classOf(r) or r.owner and classOf({ name = r.owner }) or ''] or PLAIN end
local function setMode(m) O.mode = m; dirty = true end
local function label(r, i) return string.format('%d. %s%s', i, r.name, classOf(r) and ' ' .. classOf(r) or '') end

local function setScale(n)
    O.scale = math.max(.7, math.min(3, math.floor(n * 10 + .5) / 10)); want.save = true
end

local function bar(r, w, h, n)
    local c = colorOf(r)                    -- darker than the name, so the number on it stays easy to read
    local t = TH.now()
    if t then TH.bar(t, r.dmg / math.max(1, V.best), w, h or 18, c, short(n or r.dps)); return end
    ImGui.PushStyleColor(ImGuiCol.PlotHistogram, c[1] * .55, c[2] * .55, c[3] * .55, 1)
    opens(true, popColor)
    ImGui.ProgressBar(r.dmg / V.best, w, h or 18, short(n or r.dps))
    shut()
end

function TH.group(r)                        -- one raid group, opened: who is in it
    local t = TH.now()
    if t then TH.head(t, r.name) else ImGui.Separator() end
    local m, n = MODE[V.mode], #r.list
    ImGui.TextUnformatted(string.format('%s %s, %d in it, %s %s each', short(r.dmg), m.word, n, short(r.dps / n), m.per))
    ImGui.SameLine(); if ImGui.Button('Post group') then want.post, want.who = true, r.name end
    ImGui.SameLine(); if ImGui.Button((TH.copyName('Copy group') == 'Copied!' and 'Copied!' or 'Copy') .. '###copygroup') then want.copy, TH.copiedBy = r.name, 'Copy group' end
    if grid('##inside', 4, bor(ImGuiTableFlags.RowBg, ImGuiTableFlags.BordersInnerH)) then
        ImGui.TableSetupColumn('Name', ImGuiTableColumnFlags.WidthStretch)
        for _, h in ipairs({ m.per, 'Of group', m.col }) do ImGui.TableSetupColumn(h, ImGuiTableColumnFlags.WidthFixed, 60) end
        ImGui.TableHeadersRow()
        for i, x in ipairs(r.list) do
            ImGui.TableNextRow(); ImGui.TableNextColumn()
            local c = colorOf(x)
            ImGui.PushStyleColor(ImGuiCol.Text, c[1], c[2], c[3], 1); opens(true, popColor)
            ImGui.Selectable(label(x, i) .. '##in' .. x.name, TH.mover == x.name)
            shut()
            if clicked() then TH.mover = TH.mover ~= x.name and x.name or nil end
            for _, text in ipairs({ short(x.dps), string.format('%.0f%%', 100 * x.dmg / math.max(1, r.dmg)), short(x.dmg) }) do ImGui.TableNextColumn(); ImGui.TextUnformatted(text) end
        end
        shut()
    end
    for _, x in ipairs(r.list) do
        if x.name == TH.mover then          -- put somebody in another group, until lazdps restarts
            local who, list = x.owner or x.name, { 'Choose' }
            for _, k in ipairs(V.keys) do if k ~= r.key then list[#list + 1] = k end end
            if r.key ~= who then list[#list + 1] = who end
            if O.moved and O.moved[who] then list[#list + 1] = 'Back' end
            ImGui.AlignTextToFramePadding(); ImGui.TextUnformatted('Move ' .. who .. ' to the group of'); ImGui.SameLine()
            CTL.pick('mover', 120, 'Choose', list, function(k) return k == who and 'his own' or k == 'Back' and 'back where he was' or k end, function(k)
                if k == 'Choose' then return end
                O.moved[who], TH.mover, dirty, want.save = k ~= 'Back' and k or nil, nil, true, true
            end)
        end
    end
end
local function drawAbilities(r)
    if r.isGroup then TH.group(r); return end
    local t = TH.now()
    if t then TH.head(t, r.name) else ImGui.Separator() end
    local gold = t and t.dim or { 1, .85, .4 }
    ImGui.TextColored(gold[1], gold[2], gold[3], 1, V.mode == 'damage' and string.format('%s: %s damage, hitting %.0f%% of the time', r.name, short(r.dmg), 100 * r.active)
        or string.format('%s: %s %s', r.name, short(r.dmg), MODE[V.mode].word))
    ImGui.SameLine()
    if ImGui.Button('Post abilities') then want.post, want.who = true, r.name end
    ImGui.SameLine(); if ImGui.Button((TH.copyName('Copy ability') == 'Copied!' and 'Copied!' or 'Copy') .. '###copyab') then want.copy, TH.copiedBy = r.name, 'Copy ability' end
    if not r.known then
        ImGui.TextUnformatted('Not a player I know. If this is a pet, whose is it?')
        ImGui.SetNextItemWidth(130)
        if combo('##owner', 'Choose') then
            local names, others, seen = {}, {}, { [r.name] = true }   -- your group first, then the raid and anyone else in the fight
            local function add(list, n) if n and not seen[n] then seen[n] = true; list[#list + 1] = n end end
            add(names, ME)
            for n in pairs(group) do add(names, n) end
            for n in pairs(stat.raid or {}) do add(others, n) end
            for _, x in ipairs(V.rows) do if x.known and not x.isGroup then add(others, x.name) end end
            table.sort(names); table.sort(others)
            for _, n in ipairs(others) do names[#names + 1] = n end
            for _, n in ipairs(names) do
                ImGui.Selectable(n .. '##owner', false)
                if clicked() then want.pet = { r.name, n } end
            end
            shut()
        end
    end
    if V.mode == 'damage' and (V.unseen[r.name] or 0) > 0 then
        ImGui.TextColored(1, .6, .35, 1, string.format('%d crits had no hit after them, so some damage may have been out of range.', V.unseen[r.name]))
    end
    if r.to then                            -- healing: who it went to
        local list = {}
        for who, n in pairs(r.to) do list[#list + 1] = { who, n } end
        table.sort(list, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1] < b[1] end)
        for i, x in ipairs(list) do list[i] = i <= 8 and string.format('%s %.0f%%', x[1], 100 * x[2] / math.max(1, r.dmg)) or nil end
        ImGui.TextWrapped('Healed: ' .. table.concat(list, ', '))
    elseif r.av then
        local list = {}
        for how, n in pairs(r.av) do list[#list + 1] = { how, n } end
        table.sort(list, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1] < b[1] end)
        for i, x in ipairs(list) do list[i] = string.format('%s %.0f%%', x[1], 100 * x[2] / math.max(1, r.swings)) end
        if r.swings > 0 then
            ImGui.TextWrapped(string.format('Avoided %.0f%% of %d swings%s', 100 * r.dodged / r.swings, r.swings, #list > 0 and ': ' .. table.concat(list, ', ') or ''))
        end
        ImGui.TextWrapped(string.format('Worst 4 seconds: %s    Healing received: %s', short(r.burst), short(r.got)))
        if r.name ~= ME then ImGui.TextColored(.6, .6, .6, 1, 'Melee and DoTs only. The log has no numbers for mob spells on others.') end
    end
    local heads = MODE[V.mode].heads
    if grid('##ab' .. V.mode, #heads + 1, bor(ImGuiTableFlags.RowBg, ImGuiTableFlags.BordersInnerH)) then
        ImGui.TableSetupColumn('Ability', ImGuiTableColumnFlags.WidthStretch)
        for i, h in ipairs(heads) do ImGui.TableSetupColumn(h, ImGuiTableColumnFlags.WidthFixed, i == 2 and 54 or (h == 'Crit' or h == 'Avoid' or h == 'Hits') and 38 or 46) end
        ImGui.TableHeadersRow()
        for _, z in ipairs(r.list) do
            ImGui.TableNextRow()
            local tries = z.hits + z.miss
            ImGui.TableNextColumn(); ImGui.TextUnformatted(z.name)
            for i, h in ipairs(heads) do
                local text = i == 1 and short(z.dmg / V.secs) or i == 2 and short(z.dmg) or h == 'Share' and string.format('%.1f%%', 100 * z.dmg / math.max(1, r.dmg))
                    or h == 'Crit' and (z.hits > 0 and string.format('%.0f%%', 100 * z.crits / z.hits) or '-')
                    or h == 'Avoid' and (z.miss > 0 and string.format('%.0f%%', 100 * z.miss / tries) or '-')
                    or h == 'Max' and short(z.max) or tostring(z.hits)
                ImGui.TableNextColumn(); ImGui.TextUnformatted(text)
            end
        end
        shut()
    end
end

local function drawDeaths()
    if #(V.deaths or {}) == 0 then ImGui.TextUnformatted('Nobody died in this fight.'); return end
    for i, x in ipairs(V.deaths) do
        local d, c = x.d, colorOf(x)
        ImGui.PushStyleColor(ImGuiCol.Text, c[1], c[2], c[3], 1)
        opens(true, popColor)
        ImGui.Selectable(string.format('%s  %s, killed by %s##death%d', clock(x.at), d.who, d.by, i), openDeath == d)
        shut()
        if clicked() then openDeath = openDeath ~= d and d or nil end
        if openDeath == d then
            if ImGui.Button('Post this death') then want.post, want.who = true, i end
            ImGui.SameLine(); if ImGui.Button('Copy###copydeath') then want.copy = i end
            ImGui.TextColored(1, .85, .4, 1, string.format('Last %d seconds: took %s, healed %s', RECAP, short(d.took), short(d.healed)))
            if d.biggest then ImGui.TextWrapped(string.format('Biggest hit: %s from %s (%s)', short(d.biggest.n), d.biggest.src, d.biggest.what)) end
            for k = 1, math.min(5, #d.from) do
                ImGui.TextUnformatted(string.format('  %s  %s in %d hit%s', short(d.from[k].n), d.from[k].name, d.from[k].hits, d.from[k].hits == 1 and '' or 's'))
            end
            if d.who ~= ME then ImGui.TextColored(.6, .6, .6, 1, 'Mob spells that hit others have no numbers in the log. Look at the casts.') end
            local first = math.max(1, #d.ev - 39)
            if grid('##recap', 3, ImGuiTableFlags.RowBg) then
                ImGui.TableSetupColumn('Before', ImGuiTableColumnFlags.WidthFixed, 45)
                ImGui.TableSetupColumn('What', ImGuiTableColumnFlags.WidthStretch)
                ImGui.TableSetupColumn('Amount', ImGuiTableColumnFlags.WidthFixed, 60)
                ImGui.TableHeadersRow()
                for k = first, #d.ev do
                    local e = d.ev[k]
                    ImGui.TableNextRow()
                    ImGui.TableNextColumn(); ImGui.TextUnformatted(string.format('%ds', d.ts - e.ts))
                    ImGui.TableNextColumn()
                    if e.cast then ImGui.TextColored(1, .85, .35, 1, string.format('%s casts %s', e.src, e.what))
                    else ImGui.TextUnformatted(string.format('%s: %s', e.src, e.what)) end
                    ImGui.TableNextColumn()
                    if e.hit then local b = TH.now() and TH.now().bad or { 1, .45, .4 }; ImGui.TextColored(b[1], b[2], b[3], 1, '-' .. short(e.n)) elseif e.heal then ImGui.TextColored(.45, 1, .5, 1, '+' .. short(e.n)) end
                end
                shut()
            end
        end
    end
end

local function drawFights()                 -- the list of fights, newest first
    if ImGui.Button('Find') then TH.finding = not TH.finding end
    ImGui.SameLine(0, 3)
    if ImGui.Button('Log') then want.flog = true end
    ImGui.SameLine(0, 3)
    ImGui.SetNextItemWidth(-1)
    local flags = ImGuiComboFlags and ImGuiComboFlags.HeightLargest or 0
    if not opens(ImGui.BeginCombo('##fight', pick and pick.line and pick.line.text or 'Latest fight', flags), endCombo) then return end
    local only = ImGui.Checkbox('Nameds only', O.nameds)
    if only ~= O.nameds then O.nameds = only; want.save = true; dirty = true end
    ImGui.Selectable('Latest fight', pick == nil)
    if clicked() then want.pick = false end
    if grid('##fights', 6, ImGuiTableFlags.RowBg) then
        local days = false                  -- a date in front needs more room
        for _, x in ipairs(V.list) do days = days or x.time:find('/', 1, true) ~= nil end
        for _, c in ipairs({ { 'Time', days and 100 or 64 }, { 'Fight' }, { 'Length', 46 }, { 'Damage', 52 }, { 'DPS', 48 }, { 'Deaths', 46 } }) do
            if c[2] then ImGui.TableSetupColumn(c[1], ImGuiTableColumnFlags.WidthFixed, c[2]) else ImGui.TableSetupColumn(c[1], ImGuiTableColumnFlags.WidthStretch) end
        end
        ImGui.TableHeadersRow()
        local wide = ImGuiSelectableFlags and ImGuiSelectableFlags.SpanAllColumns or 0
        for _, x in ipairs(V.list) do
            ImGui.TableNextRow()
            ImGui.TableNextColumn()
            ImGui.Selectable(x.time .. '##fight' .. x.f.n, x.f == pick, wide)
            if clicked() then want.pick = x.f end
            ImGui.TableNextColumn()
            if x.named then ImGui.TextColored(1, .84, .35, 1, x.name) else ImGui.TextUnformatted(x.name) end
            ImGui.TableNextColumn(); ImGui.TextUnformatted(clock(x.secs))
            ImGui.TableNextColumn(); ImGui.TextUnformatted(short(x.dmg))
            ImGui.TableNextColumn(); ImGui.TextUnformatted(short(x.dmg / x.secs))
            ImGui.TableNextColumn(); if x.deaths > 0 then local b = TH.now() and TH.now().bad or { 1, .4, .35 }; ImGui.TextColored(b[1], b[2], b[3], 1, tostring(x.deaths)) end
        end
        shut()
    end
    if #V.list == 0 then ImGui.TextUnformatted(O.nameds and 'No nameds yet' or 'No fights yet') end
    shut()
end
local function mobList()                    -- all mobs in the fight, or one
    if not ((#V.mobs > 1 or pickMob) and (V.mode == 'damage' or V.mode == 'tanking')) then return end
    ImGui.SetNextItemWidth(-1)
    if not combo('##mob', pickMob or string.format('All %d mobs', #V.mobs)) then return end
    ImGui.Selectable('All mobs', pickMob == nil)
    if clicked() then want.mob = false end
    for _, m in ipairs(V.mobs) do
        ImGui.Selectable(m.text .. '##' .. m.name, m.name == pickMob)
        if clicked() then want.mob = m.name end
    end
    shut()
end
local function nameCell(r, i)
    local c = colorOf(r)
    ImGui.PushStyleColor(ImGuiCol.Text, c[1], c[2], c[3], 1)
    opens(true, popColor)
    ImGui.Selectable(label(r, i) .. (r.known and '' or ' ?') .. '##row' .. r.name, open1 == r.name)
    shut()
    if clicked() then open1 = open1 ~= r.name and r.name or nil end
end
local function endChild() ImGui.EndChild() end
function TH.progress()                   -- how far along the old log is; it is read twice
    local span = math.max(1, (R.goal or 0) - (R.from or 0))
    return math.floor(math.min(1, math.max(0, ((R.pos or 0) - (R.from or 0)) / span)) * 50) + (R.again and 50 or 0)
end
function TH.copyName(name) return TH.copied and mq.gettime() < TH.copied and TH.copiedBy == name and 'Copied!' or name end   -- says so for a moment
local function drawThemed(t)                -- title row, tabs, fight, bars, and a line along the bottom
    local M, deaths, right = MODE[V.mode], V.mode == 'deaths', ImGui.GetWindowWidth() - (t.double and 13 or 11)
    ImGui.AlignTextToFramePadding()
    ImGui.TextColored(t.hi[1], t.hi[2], t.hi[3], 1, 'LazDPS')
    local list, w = {}, 0                   -- from the right end
    if U.ready then list[#list + 1] = 'Update to ' .. U.ready.version .. '###update' end
    for _, b in ipairs({ 'Post', TH.copyName('Copy') .. '###copyfight', 'Small', 'Icon', 'Options', 'x' }) do list[#list + 1] = b end
    for i, b in ipairs(list) do w = w + TH.width((b:gsub('###.*', ''))) + 14 + (i > 1 and 4 or 0) end
    ImGui.SameLine(math.max(70, right - w))
    for i, b in ipairs(list) do
        if i > 1 then ImGui.SameLine(0, 4) end
        local hot = b:find('^Update') ~= nil
        if hot then ImGui.PushStyleColor(ImGuiCol.Text, .4, 1, .5, 1); opens(true, popColor) end
        if ImGui.Button(b) then
            if hot then want.update = true elseif b == 'Post' then want.post = true elseif b:find('###copyfight', 1, true) then want.copy, TH.copiedBy = true, 'Copy' elseif b == 'Small' then want.small = true elseif b == 'Icon' then want.view = 'icon'
            elseif b == 'Options' then options = not options else shown = false; say('Hidden. Type /ldps to show it again.') end
        end
        if hot then shut() end
    end
    for i, m in ipairs(MODES) do
        if i > 1 then ImGui.SameLine(0, 3) end
        local on, c = m == O.mode, m == O.mode and t.hi or t.dim
        ImGui.PushStyleColor(ImGuiCol.Text, c[1], c[2], c[3], 1); opens(true, popColor)
        c = on and t.on or t.off
        ImGui.PushStyleColor(ImGuiCol.Button, c[1], c[2], c[3], 1); opens(true, popColor)
        if ImGui.Button(MODE[m].name) then setMode(m) end
        shut(); shut()
    end
    do                                      -- people, or raid groups
        ImGui.SameLine(0, 12)
        local c = O.groups and t.hi or t.dim
        ImGui.PushStyleColor(ImGuiCol.Text, c[1], c[2], c[3], 1); opens(true, popColor)
        c = O.groups and t.on or t.off
        ImGui.PushStyleColor(ImGuiCol.Button, c[1], c[2], c[3], 1); opens(true, popColor)
        if ImGui.Button('By group') then want.groups = true end
        shut(); shut()
        ImGui.SameLine(0, 3); if ImGui.Button('Compare') then TH.comparing = not TH.comparing end
    end
    if ImGui.Button('<') then want.step = -1 end
    ImGui.SameLine(0, 3); if ImGui.Button('>') then want.step = 1 end
    ImGui.SameLine(0, 3)
    drawFights()
    mobList()
    TH.head(t, V.title, deaths and string.format('%d death%s   %s', #(V.deaths or {}), #(V.deaths or {}) == 1 and '' or 's', clock(V.secs))
        or string.format('%s   %s %s   %s', short(V.total), short(V.dps), M.per, clock(V.secs)))
    ImGui.BeginChild('##body', 0, -(ImGui.GetTextLineHeight() + 12))   -- this part scrolls; the line under it stays put
    opens(true, endChild)
    if deaths then drawDeaths()
    else
        local more = 0
        if grid('##dps', 3, 0) then
            ImGui.TableSetupColumn('Name', ImGuiTableColumnFlags.WidthFixed, 130)
            ImGui.TableSetupColumn(M.per, ImGuiTableColumnFlags.WidthStretch)
            ImGui.TableSetupColumn(M.col, ImGuiTableColumnFlags.WidthFixed, 52)
            more = eachRow(nil, function(r, i)
                ImGui.TableNextRow()
                ImGui.TableNextColumn(); nameCell(r, i)
                ImGui.TableNextColumn(); bar(r, -1, ImGui.GetTextLineHeight() + 2)
                ImGui.TableNextColumn(); ImGui.TextUnformatted(short(r.dmg))
            end)
            shut()
        end
        if more > 0 then ImGui.TextColored(t.dim[1], t.dim[2], t.dim[3], 1, string.format('and %d more, counted in the total', more)) end
        if V.mode == 'damage' and (V.other or 0) > 0 then ImGui.TextColored(t.dim[1], t.dim[2], t.dim[3], 1, 'Not counted (mobs or charmed pets hitting mobs): ' .. short(V.other)) end
        for _, r in ipairs(V.rows) do if r.name == open1 then drawAbilities(r) end end
    end
    shut()
    ImGui.Separator()
    local foot = R.goal and string.format(R.show and 'Opening that fight... %d%%' or 'Reading old fights... %d%%', TH.progress()) or seek and 'Asking ' .. seek[1] .. ' for a log...' or two and ME .. ' + ' .. two.who or ME
    ImGui.TextColored(t.dim[1], t.dim[2], t.dim[3], 1, foot)
    if two and (V.filled or 0) > 0 then
        foot = string.format('only %s saw: %s', two.who, short(V.filled))
        ImGui.SameLine(math.max(120, right - TH.width(foot)))
        ImGui.TextColored(t.dim[1], t.dim[2], t.dim[3], 1, foot)
    end
end
local function drawFull()
    if U.ready then
        if ImGui.Button('Update to ' .. U.ready.version .. '###update') then want.update = true end
        ImGui.SameLine()
        ImGui.TextColored(.4, 1, .5, 1, U.ready.note)
    end
    for i, m in ipairs(MODES) do
        if i > 1 then ImGui.SameLine() end
        if ImGui.Button(m == O.mode and '[' .. MODE[m].name .. ']' or MODE[m].name) then setMode(m) end
    end
    ImGui.SameLine(); if ImGui.Button(O.groups and '[By group]' or 'By group') then want.groups = true end
    ImGui.SameLine(); if ImGui.Button('Compare') then TH.comparing = not TH.comparing end
    if ImGui.Button('<') then want.step = -1 end
    ImGui.SameLine(); if ImGui.Button('>') then want.step = 1 end
    ImGui.SameLine()
    drawFights()
    if two then
        ImGui.TextColored(.6, .8, 1, 1, string.format('Logs: %s + %s%s', ME, two.who, (V.filled or 0) > 0 and string.format('   %s of this fight only %s saw', short(V.filled), two.who) or ''))
    elseif seek then ImGui.TextColored(.6, .8, 1, 1, 'Asking ' .. seek[1] .. ' for a log...') end
    mobList()
    ImGui.TextColored(V.live and .4 or .8, V.live and 1 or .8, V.live and .5 or .8, 1, V.title)
    local M, deaths = MODE[V.mode], V.mode == 'deaths'
    if deaths then ImGui.TextUnformatted(string.format('%d death%s    %s', #(V.deaths or {}), #(V.deaths or {}) == 1 and '' or 's', clock(V.secs)))
    else ImGui.TextUnformatted(string.format('%s %s    %s %s    %s', short(V.dps), M.per, short(V.total), M.word, clock(V.secs))) end
    if ImGui.Button('Post to ' .. U.where() .. '###post') then want.post = true end
    ImGui.SameLine(); if ImGui.Button(TH.copyName('Copy') .. '###copyfight') then want.copy, TH.copiedBy = true, 'Copy' end
    ImGui.SameLine(); if ImGui.Button('Small') then want.small = true end
    ImGui.SameLine(); if ImGui.Button('Icon') then want.view = 'icon' end
    ImGui.SameLine(); if ImGui.Button('Options') then options = not options end
    if options then drawOptions() end
    if deaths then drawDeaths(); return end
    local more = 0
    if grid('##dps', 4, ImGuiTableFlags.RowBg) then
        ImGui.TableSetupColumn('Name', ImGuiTableColumnFlags.WidthFixed, 135)
        ImGui.TableSetupColumn(M.per, ImGuiTableColumnFlags.WidthStretch)
        ImGui.TableSetupColumn('Share', ImGuiTableColumnFlags.WidthFixed, 42)
        ImGui.TableSetupColumn(M.col, ImGuiTableColumnFlags.WidthFixed, 58)
        ImGui.TableHeadersRow()
        more = eachRow(nil, function(r, i)
            ImGui.TableNextRow()
            ImGui.TableNextColumn()
            nameCell(r, i)
            ImGui.TableNextColumn(); bar(r, -1)
            ImGui.TableNextColumn(); ImGui.TextUnformatted(string.format('%.0f%%', 100 * r.share))
            ImGui.TableNextColumn(); ImGui.TextUnformatted(short(r.dmg))
        end)
        shut()
    end
    if more > 0 then ImGui.TextColored(.6, .6, .6, 1, string.format('and %d more, counted in the total', more)) end
    for _, r in ipairs(V.rows) do if r.name == open1 then drawAbilities(r) end end
    if V.mode == 'damage' and (V.other or 0) > 0 then ImGui.TextColored(.6, .6, .6, 1, 'Not counted (mobs or charmed pets hitting mobs): ' .. short(V.other)) end
end

-- With no background behind it, text gets a black edge so it can be read over anything
local edge
do
local edges = true
function edge(text, down)
    if not edges then return end
    edges = pcall(function()
        local x, y = ImGui.GetCursorScreenPos()
        if type(x) ~= 'number' then x, y = x.x, x.y end
        y = y + (down or 0)
        local list, black = ImGui.GetWindowDrawList(), IM_COL32(0, 0, 0, 255)
        for _, o in ipairs({ { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 }, { 1, 1 } }) do list:AddText(ImVec2(x + o[1], y + o[2]), black, text) end
    end)
end
end
local function edged(c, text, down) edge(text, down); ImGui.TextColored(c[1], c[2], c[3], 1, text) end

local function drawAlerts()
    while alerts[1] and (#alerts > 3 or os.time() - alerts[1].ts > 15) do table.remove(alerts, 1) end
    for i, d in ipairs(alerts) do
        if not O.only or group[d.who] or d.who == ME then
            ImGui.PushStyleColor(ImGuiCol.Text, 1, .45, .4, 1)
            opens(true, popColor)
            local text = string.format('%s: %s, took %s, healed %s', d.who, d.by, short(d.took), short(d.healed))
            edge(text)
            ImGui.Selectable(text .. '##alert' .. i, false)
            shut()
            if clicked() then want.death = d end
        end
    end
end

-- Is the mouse on the box? Holding a button down can count as "not on it", so the buttons stay a second longer.
local function mouseHere()
    local ok, on = pcall(function() return ImGui.IsWindowHovered(ImGuiHoveredFlags.AllowWhenBlockedByActiveItem) end)
    if not ok then hovered = math.huge; return true end   -- cannot tell: always show them
    local t = mq.gettime()
    if on then hovered = t + 1000 end
    return t < hovered
end

local function drawSmall()
    ImGui.SetWindowFontScale(O.scale)
    if V.mode == 'deaths' then
        local list = V.deaths or {}
        if #list == 0 then edged(PLAIN, 'No deaths') end
        for i = math.max(1, #list - 7), #list do edged(colorOf(list[i]), string.format('%s %s: %s', clock(list[i].at), list[i].name, list[i].d.by)) end
    elseif #V.rows == 0 then edged(PLAIN, R.goal and string.format('LazDPS: starting... %d%%', TH.progress()) or 'LazDPS: waiting for a fight')
    else
        edged(V.live and { .4, 1, .5 } or TH.now() and TH.now().hi or { .85, .85, .85 }, string.format('%s  %s', V.title, clock(V.secs)))
        edged({ 1, 1, 1 }, string.format('%s %s   %s %s', short(V.total), MODE[V.mode].word, short(V.dps), MODE[V.mode].per))
    end
    ImGui.PushStyleColor(ImGuiCol.FrameBg, 0, 0, 0, .35)   -- the empty part of a bar
    opens(true, popColor)
    eachRow(20, function(r, i)
        bar(r, 90 * O.scale, 18 * O.scale, r.dmg)
        ImGui.SameLine()                    -- next to MacroQuest's own bar, text sits a few pixels lower
        edged(colorOf(r), label(r, i) .. '  ' .. short(r.dps), not TH.now() and try(function() return ImGui.GetStyle().FramePadding.y end, 3) or 0)
    end)
    shut()
    drawAlerts()
    if not mouseHere() then return end      -- the rest goes below the bars, so they stay put when it appears
    if ImGui.Button(MODE[O.mode].name) then setMode(O.mode == 'damage' and 'healing' or O.mode == 'healing' and 'tanking' or O.mode == 'tanking' and 'deaths' or 'damage') end
    ImGui.SameLine(); if ImGui.Button('Post') then want.post = true end
    ImGui.SameLine(); if ImGui.Button('Big') then want.small = true end
    ImGui.SameLine(); if ImGui.Button('Icon') then want.view = 'icon' end
    ImGui.SameLine(); if ImGui.Button('-') then setScale(O.scale - .1) end
    ImGui.SameLine(); if ImGui.Button('+') then setScale(O.scale + .1) end
    if ImGui.Button('Keep: ' .. keepName(O.keep) .. '###keep') then   -- each click is the next choice
        local n = KEEPS[1]
        for i, k in ipairs(KEEPS) do if k == O.keep then n = KEEPS[i % #KEEPS + 1] end end
        setKeep(n)
    end
end

-- Just an icon: a sword over rising bars, with a green edge while something is being fought and a green dot when an
-- update is out. A click opens what you had before, a right-click the Big window, and dragging moves it.
function TH.art(list, x, y, n, t)           -- the picture, n wide
    local function rgb(h) return { tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255, tonumber(h:sub(5, 6), 16) / 255 } end
    local hi = t and t.hi or { .75, .8, .9 }
    local lo = t and (type(t.trim) == 'table' and t.trim or rgb(t.trim)) or { .35, .4, .5 }
    local wide = math.max(2, math.floor(n * .19 + .5))
    for i, k in ipairs({ .36, .56, .78, 1 }) do
        local x1 = math.floor(x + (i - 1) * (n - wide) / 3 + .5)
        local y1, y2 = math.floor(y + n - n * k + .5), math.floor(y + n + .5)
        local a, b = TH.u32(hi, .72), TH.u32(lo, .72)
        list:AddRectFilledMultiColor(ImVec2(x1, y1), ImVec2(x1 + wide, y2), a, a, b, b)
    end
    local r, half = n * 1.24, math.sqrt(.5) -- the sword: length, and its direction (up and to the right)
    local cx, cy = x + n / 2, y + n / 2
    local function at(a, b) return ImVec2(cx + (a + b) * half * r, cy + (b - a) * half * r) end
    local function quad(a1, a2, w, c) list:AddQuadFilled(at(a1, -w), at(a2, -w), at(a2, w), at(a1, w), c) end
    local o, black = math.max(1, n / 24) / r, TH.u32({ 0, 0, 0 }, .85)
    local light, dark = TH.u32({ .97, .98, 1 }), TH.u32({ .60, .66, .74 })
    local w, neck, guard = .068, .35, -.20
    quad(guard, neck, w + o, black)         -- a black edge first
    list:AddTriangleFilled(at(neck, -w - o), at(.5 + o * 1.6, 0), at(neck, w + o), black)
    quad(guard - .045 - o, guard + .045 + o, .18 + o, black)
    quad(-.44 - o, guard, .038 + o, black)
    list:AddCircleFilled(at(-.44, 0), (.062 + o) * r, black)
    list:AddQuadFilled(at(guard, -w), at(neck, -w), at(neck, 0), at(guard, 0), light)
    list:AddQuadFilled(at(guard, 0), at(neck, 0), at(neck, w), at(guard, w), dark)
    list:AddTriangleFilled(at(neck, -w), at(.5, 0), at(neck, 0), light)
    list:AddTriangleFilled(at(neck, 0), at(.5, 0), at(neck, w), dark)
    quad(-.44, guard, .038, TH.u32(lo))
    quad(guard - .045, guard + .045, .18, TH.u32(hi))
    list:AddCircleFilled(at(-.44, 0), .062 * r, TH.u32(hi))
end
function TH.icon(t)
    local n = 30 * O.scale
    ImGui.Dummy(n, n)
    local x, y = ImGui.GetWindowPos()
    local w, h = ImGui.GetWindowSize()
    local list, over = ImGui.GetWindowDrawList(), ImGui.IsWindowHovered()
    local round = t and t.round or 5
    if t then TH.back(t)
    else
        TH.box(list, x, y, x + w, y + h, 5, { .15, .16, .19 }, { .15, .16, .19 }, { .07, .07, .09 }, { .07, .07, .09 }, .95)
        list:AddRect(ImVec2(x, y), ImVec2(x + w, y + h), TH.u32({ .45, .47, .52 }), 5)
    end
    if over then list:AddRectFilled(ImVec2(x + 2, y + 2), ImVec2(x + w - 2, y + h - 2), TH.u32({ 1, 1, 1 }, .10), round) end
    if t and t.art and not O.sword then
        TH.emblem(list, t.art, x + w / 2 + 1, y + h / 2 + 1, n * .52, { 0, 0, 0 }, .8, { 0, 0, 0 })
        TH.emblem(list, t.art, x + w / 2, y + h / 2, n * .52, t.hi, 1, t.bg[3])
    else TH.art(list, x + (w - n) / 2, y + (h - n) / 2, n, t) end
    if F then
        for i = 0, 1 do list:AddRect(ImVec2(x + i, y + i), ImVec2(x + w - i, y + h - i), TH.u32({ .3, 1, .45 }, i == 0 and 1 or .55), t and t.double and i == 0 and 0 or round) end
    end
    if U.ready then
        list:AddCircleFilled(ImVec2(x + w - 8, y + 8), 5, TH.u32({ 0, 0, 0 }))
        list:AddCircleFilled(ImVec2(x + w - 8, y + 8), 4, TH.u32({ .3, 1, .45 }))
    end
    if over and not TH.down then
        ImGui.SetTooltip((U.ready and 'LazDPS: version ' .. U.ready.version .. ' is out' or 'LazDPS') .. '\nClick to open, right-click for the Big window, drag to move')
    end
    if over and ImGui.IsMouseClicked(0) then TH.down = { x, y } end
    if TH.down and ImGui.IsMouseReleased(0) then
        if over and math.abs(TH.down[1] - x) < 3 and math.abs(TH.down[2] - y) < 3 then want.view = 'open' end   -- it did not move, so it was a click
        TH.down = nil
    end
    if over and ImGui.IsMouseReleased(1) then want.view = 'big' end
end

local function drawPlain()                  -- if this MacroQuest does not like something above
    ImGui.TextUnformatted(string.format('%s  %s %s  %s', V.title, short(V.dps), MODE[V.mode].per or '', clock(V.secs)))
    for _, x in ipairs(V.deaths or {}) do ImGui.TextUnformatted(string.format('%s %s, killed by %s', clock(x.at), x.name, x.d.by)) end
    for _, r in ipairs(V.rows) do ImGui.TextUnformatted(string.format('%-12s %8s  %3.0f%%', r.name, short(r.dps), 100 * r.share)) end
    if ImGui.Button('Post') then want.post = true end
end

function TH.find(t)                         -- the search window
    if t then TH.head(t, 'Find a mob', R.find and R.find.busy and string.format('%d%%', 100 * R.find.pos / math.max(1, R.find.size)) or nil) end
    ImGui.SetNextItemWidth(190)
    local text = ImGui.InputText('##find', TH.typed or '')
    if type(text) == 'string' then TH.typed = text end
    local enter = try(function() return ImGui.IsItemDeactivated() and ImGui.IsKeyPressed(ImGuiKey.Enter) end, false)
    ImGui.SameLine(); if ImGui.Button('Search') or enter then want.find = TH.typed end
    ImGui.SameLine(); if ImGui.Button('Close') then TH.finding = false end
    TH.noLog = not ImGui.Checkbox('Show its log too', not TH.noLog)
    local q = R.find
    if not q then ImGui.TextUnformatted('Part of the name is enough. It looks through the whole log.')
    else
        ImGui.TextUnformatted(q.busy and string.format('Searching for %s... %d%%', q.text, 100 * q.pos / math.max(1, q.size))
            or #q.list == 0 and 'No fights with ' .. q.text .. ' in this log.' or string.format('%d fight%s. Click one to open it.', #q.list, #q.list == 1 and '' or 's'))
        if #q.list > 0 then
            ImGui.BeginChild('##found', 440, math.min(12, #q.list) * (ImGui.GetTextLineHeight() + 5) + 8)
            opens(true, endChild)
            for i = #q.list, 1, -1 do
                local x = q.list[i]
                if x.was ~= x.n .. (q.name or '') then
                    x.was = x.n .. (q.name or '')
                    x.text = string.format('%s  %s  %s%s', (os.date('%a %b %d, %I:%M %p', x.t0):gsub(' 0', ' ')), x.name or q.name or cap(q.text), clock(x.t1 - x.t0 + 1),
                        x.kills == 0 and '  not killed' or x.kills > 1 and '  ' .. x.kills .. ' killed' or '')
                end
                ImGui.Selectable(x.text .. '##found' .. x.t0, R.slice == x)
                if clicked() then want.open = x end
            end
            shut()
        end
    end
    if R.slice then if ImGui.Button('Back to the latest fights') then want.load = 'start' end end
end

function TH.fightLog(t)                     -- the log of one fight, or a search of the whole log
    local q, k = R.log, R.ask
    if not q then return end
    local name = q.wide and 'Search ' .. q.name or q.f and title(q.f) or 'Log'
    local when = q.wide and q.scope or q.f and os.date('%a %b %d, %I:%M %p', q.f.first):gsub(' 0', ' ') or ''
    if t then TH.head(t, name, when) else ImGui.TextUnformatted(name .. '   ' .. when) end
    local fight = k.scope == 'This fight'
    local function changed() if fight then if q.wide then want.flog = 'fight' else R.refilter() end end end   -- a fight follows what you type; the rest waits for Search
    local enter = false
    local function box(key, w)
        ImGui.SetNextItemWidth(w)
        local text = ImGui.InputText('##log' .. key, k[key])
        enter = enter or try(function() return ImGui.IsItemDeactivated() and ImGui.IsKeyPressed(ImGuiKey.Enter) end, false)
        if type(text) == 'string' and text ~= k[key] then k[key] = text; return true end
    end
    if box('text', 140) then changed() end
    ImGui.SameLine(); CTL.pick('join', 92, k.join, R.JOINS, tostring, function(x) k.join = x; changed() end)
    ImGui.SameLine(); if box('text2', 140) then changed() end
    ImGui.SameLine(); CTL.pick('scope', 120, k.scope, R.SCOPES, tostring, function(x)
        k.scope = x
        if x == 'This fight' then want.flog = 'fight' elseif k.text ~= '' or k.text2 ~= '' or k.kind ~= 'Everything' and k.kind ~= 'All but damage' then want.flog = 'search' end
    end)
    ImGui.SameLine(); if ImGui.Button('Search###logsearch') or enter then want.flog = fight and 'fight' or 'search' end
    CTL.pick('kind', 125, k.kind, R.KINDS, tostring, function(x) k.kind = x; if fight then changed() else want.flog = 'search' end end)
    ImGui.SameLine(); ImGui.TextUnformatted('Results'); ImGui.SameLine()
    CTL.pick('without', 86, k.without and 'Excludes' or 'Includes', { 'Includes', 'Excludes' }, tostring, function(x) k.without = x == 'Excludes'; R.refilter() end)
    ImGui.SameLine(); if box('filter', 130) then R.refilter() end
    ImGui.SameLine()
    local chat = ImGui.Checkbox('Chat', k.chat)
    if chat ~= k.chat then k.chat = chat; if fight then changed() else want.flog = 'search' end end
    if two then
        ImGui.SameLine()
        if ImGui.Button('From ' .. q.S.who .. '###whose') then want.flog = q.S == R and two or R end   -- the other of the two logs
    end
    local some = 0
    for _ in pairs(q.sel) do some = some + 1 end
    if ImGui.Button((TH.copyName('Copy lines') == 'Copied!' and 'Copied!' or some > 0 and 'Copy ' .. some or 'Copy lines') .. '###copylines') then want.fcopy, TH.copiedBy = true, 'Copy lines' end
    ImGui.SameLine(); if ImGui.Button('Save to a file') then want.fsave = name end
    if some > 0 then
        ImGui.SameLine(); if ImGui.Button(string.format('Post %d to %s###postlines', some, U.where())) then want.lines = true end
        ImGui.SameLine(); if ImGui.Button('Unpick') then q.sel = {} end
    end
    ImGui.SameLine(); if ImGui.Button('Close') then TH.logging = false end
    local busy = q.busy or q.at < #q.all
    ImGui.SameLine(); ImGui.TextUnformatted(q.busy and q.wide and string.format('Searching... %d%%   %d lines', 100 * (q.pos - q.from) / math.max(1, q.size - q.from), #q.all) or busy and 'Reading...'
        or string.format('%d of %d lines', #q.show, #q.all) .. (q.full and '. Too many, so only the newest are here' or ''))
    ImGui.BeginChild('##lines', 0, 0)
    opens(true, endChild)
    local step = ImGui.GetTextLineHeightWithSpacing()
    if TH.logShow ~= q.show then TH.logShow, TH.toEnd = q.show, q.wide; ImGui.SetScrollY(0) end
    if TH.toEnd and not busy then TH.toEnd = false; ImGui.SetScrollY(#q.show * step) end     -- a search ends at the newest line
    local n, _, high = #q.show, ImGui.GetContentRegionAvail()
    local first = math.max(0, math.min(n - 1, math.floor(ImGui.GetScrollY() / step)))
    local count = math.min(n - first, math.ceil((high or 400) / step) + 2)      -- only the lines in view are drawn
    local gap = step - ImGui.GetTextLineHeight()
    if first > 0 then ImGui.Dummy(1, first * step - gap) end
    for i = first + 1, first + count do
        local l = q.show[i]
        local s = q.wide and l:sub(6, 20) .. '  ' .. l:sub(28) or l:sub(13, 20) .. '  ' .. l:sub(28)
        local c = l:find(' slain ', 28, true) and { 1, .42, .38 } or R.missed(l) and { 1, .72, .35 } or l:find(' to cast ', 28, true) and { .62, .78, 1 }
        if c then ImGui.PushStyleColor(ImGuiCol.Text, c[1], c[2], c[3], 1); opens(true, popColor) end
        ImGui.Selectable(s .. '##line' .. i, q.sel[i] ~= nil)
        if c then shut() end
        if clicked() then                   -- pick it, or let it go; five at most, to keep chat readable
            if q.sel[i] then q.sel[i] = nil elseif some < 5 then q.sel[i] = l; some = some + 1 end
        end
    end
    if first + count < n then ImGui.Dummy(1, (n - first - count) * step - gap) end
    shut()
end

function CMP.fit(text, w)                   -- shorten a name to the room there is
    if TH.width(text) <= w then return text end
    CMP.short = CMP.short or {}
    local k = text .. math.floor(w)
    if not CMP.short[k] then
        local n = #text
        while n > 1 and TH.width(text:sub(1, n) .. '..') > w do n = n - 1 end
        CMP.short[k] = text:sub(1, n) .. '..'
    end
    return CMP.short[k]
end
function CMP.line(t, o)                     -- one line: the left bar grows to the left, the right one to the right, what it is in between
    local x, y = ImGui.GetCursorScreenPos()
    if type(x) ~= 'number' then x, y = x.x, x.y end
    local full, h = ImGui.GetContentRegionAvail(), ImGui.GetTextLineHeight() + 4
    local list, side, mid = ImGui.GetWindowDrawList(), 62, o.mid
    local w = full - side
    local half = math.max(40, (w - mid) / 2)
    local a, b = x + half, x + half + mid
    local text, dim, track = t and t.text or { .9, .9, .9 }, t and t.dim or { .65, .65, .65 }, t and t.track or { .05, .05, .06 }
    if type(text) == 'string' then text = CMP.rgb(text) end
    if type(dim) == 'string' then dim = CMP.rgb(dim) end
    if type(track) == 'string' then track = CMP.rgb(track) end
    local function put(tx, s, c)
        tx = math.floor(tx)
        if o.best then list:AddText(ImVec2(tx + 1, math.floor(y + 3)), TH.u32({ 0, 0, 0 }, .85), s) end      -- readable on a light bar too
        list:AddText(ImVec2(tx, math.floor(y + 2)), TH.u32(c), s)
    end
    if o.back then list:AddRectFilled(ImVec2(x - 3, y - 1), ImVec2(x + full + 3, y + h + 1), TH.u32(o.back, .45), 3) end
    if o.best then
        local round, room = t and t.bars or 3, .68   -- a full bar still leaves room for a name
        if o.nameA == nil then room = 1 end
        list:AddRectFilled(ImVec2(x, y), ImVec2(a, y + h), TH.u32(track), round)
        list:AddRectFilled(ImVec2(b, y), ImVec2(b + half, y + h), TH.u32(track), round)
        local function dark(c) return { c[1] * .62, c[2] * .62, c[3] * .62 } end
        if o.a > 0 then list:AddRectFilled(ImVec2(a - half * room * o.a / o.best, y), ImVec2(a, y + h), TH.u32(dark(o.colorA)), round) end
        if o.b > 0 then list:AddRectFilled(ImVec2(b, y), ImVec2(b + half * room * o.b / o.best, y + h), TH.u32(dark(o.colorB)), round) end
        if o.nameA then
            local s = CMP.fit(o.nameA, half * .32 - 8); put(x + 5, s, text)
            s = CMP.fit(o.nameB, half * .32 - 8); put(b + half - 5 - TH.width(s), s, text)
        end
    end
    local wa, wb = TH.width(o.textA), TH.width(o.textB)
    local main = o.head and dim or { 1, 1, 1 }
    put(a - 6 - wa, o.textA, main); put(b + 6, o.textB, main)
    if o.dmgA then                          -- the damage, outside of the DPS, lined up
        local c, gap = o.head and dim or { .90, .89, .85 }, math.max(TH.width('000.0k'), wa, wb) + 16
        put(a - gap - TH.width(o.dmgA), o.dmgA, c); put(b + gap, o.dmgB, c)
    end
    local s = CMP.fit(o.text, mid - 8); put((a + b) / 2 - TH.width(s) / 2, s, o.best and text or dim)
    if o.head then put(x + full - TH.width('Difference'), 'Difference', dim); ImGui.Dummy(full, h); return end
    local d = o.diff or (o.a >= o.b and '+' or '-') .. short(math.abs(o.a - o.b))
    local up = o.up; if up == nil then up = o.a >= o.b end
    put(x + full - TH.width(d), d, up and { .40, .88, .54 } or { 1, .48, .41 })
    ImGui.Dummy(full, h)
end
function CMP.rgb(h) return { tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255, tonumber(h:sub(5, 6), 16) / 255 } end
function CMP.window(t)
    local D = CMP.D
    local gold = t and t.edge or { .60, .62, .70 }
    ImGui.AlignTextToFramePadding()
    if t then ImGui.TextColored(t.hi[1], t.hi[2], t.hi[3], 1, 'Compare') else ImGui.TextUnformatted('Compare') end
    for _, k in ipairs({ { 'groups', 'Groups' }, { 'people', 'People' }, { 'fights', 'Two fights' } }) do
        ImGui.SameLine()
        local on = CMP.kind == k[1]
        if ImGui.Button((on and '[' .. k[2] .. ']' or k[2]) .. '###cmp' .. k[1]) then CMP.kind, CMP.D, CMP.v = k[1], nil, nil end
    end
    ImGui.SameLine(0, 24)
    if ImGui.Button('Post to ' .. U.where() .. '###cmppost') then want.cmp = 'post' end
    ImGui.SameLine(); if ImGui.Button((TH.copyName('Compare') == 'Copied!' and 'Copied!' or 'Copy') .. '###cmpcopy') then want.cmp, TH.copiedBy = 'copy', 'Compare' end
    ImGui.SameLine(); if ImGui.Button('Close###cmpclose') then TH.comparing = false end
    if not D or D.kind ~= CMP.kind then ImGui.TextUnformatted('Working it out...'); return end
    local w = (ImGui.GetContentRegionAvail() - 40) / 2
    local again = function() CMP.v = nil end
    if D.kind == 'fights' then
        local list, name = {}, function(f) return f and summary(f).text or 'Pick a fight' end
        if CMP.fa then list[1] = CMP.fa end
        if CMP.fb and CMP.fb ~= CMP.fa then list[#list + 1] = CMP.fb end
        for _, x in ipairs(V.list) do if x.f ~= CMP.fa and x.f ~= CMP.fb then list[#list + 1] = x.f end end
        local function named(f) return f and name(f) .. (f.n and '##f' .. f.n .. f.first or '') or name(f) end
        CTL.pick('cmpfa', w, D.fa, list, named, function(f) CMP.fa = f; again() end)
        ImGui.SameLine(); ImGui.TextUnformatted('vs'); ImGui.SameLine()
        CTL.pick('cmpfb', w, D.fb, list, named, function(f) CMP.fb = f; again() end)
        CTL.pick('cmpwho', 160, D.who or 'Everyone', D.names[1] and D.names or { 'Everyone' }, tostring, function(n) CMP.who = n; again() end)
        ImGui.SameLine()
        if CMP.fa then if ImGui.Button('Let go of the left fight') then CMP.fa = nil; again() end
        elseif ImGui.Button('Keep this fight on the left') then CMP.fa = V.f; again() end
        if not D.fb then ImGui.TextWrapped('Pick the other fight above. For one from another day: keep this one on the left, press Find, click the old fight, then pick it on the right.') return end
        if not (D.a and D.b) then ImGui.TextUnformatted((D.who or '') .. ' is not in both fights.') return end
    else
        local g = D.kind == 'groups'
        if not (D.a and D.b) then ImGui.TextWrapped(g and 'There are not two groups in this fight. Groups come from your raid window, or type /ldps group Bob Fred to put Bob in the group of Fred.' or 'There are not two people in this fight.') return end
        CTL.pick('cmpa', w, D.nameA, D.names, tostring, function(n) if g then CMP.ga = n else CMP.a = n end again() end)
        ImGui.SameLine(); ImGui.TextUnformatted('vs'); ImGui.SameLine()
        CTL.pick('cmpb', w, D.nameB, D.names, tostring, function(n) if g then CMP.gb = n else CMP.b = n end again() end)
        local s = D.title .. '   ' .. clock(D.secsA) .. (g and '   click a line to see those two ability by ability' or '')
        if t then ImGui.TextColored(t.dim[1], t.dim[2], t.dim[3], 1, s) else ImGui.TextUnformatted(s) end
    end
    ImGui.Separator()
    ImGui.BeginChild('##cmpbody', 0, -(ImGui.GetTextLineHeight() + 12))
    opens(true, endChild)
    local mid, best = D.people and 110 or 150, math.max(D.a.dps, D.b.dps, 1)
    CMP.line(t, { mid = mid, head = true, text = '', textA = D.mode.per, textB = D.mode.per, dmgA = D.mode.col, dmgB = D.mode.col })
    CMP.line(t, { mid = mid, a = D.a.dps, b = D.b.dps, best = best, colorA = gold, colorB = gold, text = 'Total', textA = short(D.a.dps), textB = short(D.b.dps), dmgA = short(D.a.dmg), dmgB = short(D.b.dmg) })
    if D.each then CMP.line(t, { mid = mid, a = D.each[1], b = D.each[2], best = math.max(D.each[1], D.each[2], 1), colorA = gold, colorB = gold, text = 'Per person', textA = short(D.each[1]), textB = short(D.each[2]),
        dmgA = short(D.a.dmg / math.max(1, #D.a.list)), dmgB = short(D.b.dmg / math.max(1, #D.b.list)) }) end
    if D.kind == 'fights' then CMP.line(t, { mid = mid, a = D.secsB, b = D.secsA, text = 'Length', textA = clock(D.secsA), textB = clock(D.secsB), diff = (D.secsA > D.secsB and '+' or '-') .. clock(math.abs(D.secsA - D.secsB)) }) end
    if D.factsA then
        local function pct(text, a, b, less) CMP.line(t, { mid = mid, a = a, b = b, text = text, textA = string.format('%.0f%%', 100 * a), textB = string.format('%.0f%%', 100 * b), diff = string.format('%+.0f%%', 100 * (a - b)), up = less and a <= b or not less and a >= b }) end
        local x, y = D.factsA, D.factsB
        if D.mode == MODE.damage then pct('Hitting', x.active or 0, y.active or 0) end
        if D.mode ~= MODE.tanking then pct('Crit rate', x.crit, y.crit) end
        if x.avoid > 0 or y.avoid > 0 then pct('Avoided', x.avoid, y.avoid, D.mode ~= MODE.tanking) end
        CMP.line(t, { mid = mid, a = x.max, b = y.max, text = 'Biggest', textA = short(x.max), textB = short(y.max) })
    end
    ImGui.Separator()
    for i = 1, math.min(#D.rows, 40) do
        local p = D.rows[i]
        local function color(x, other) return D.people and colorOf(x and (x.src or x) or other and (other.src or other) or {}) or colorOf(D.a.isGroup and {} or x == p.r and D.b or D.a) end
        local names = D.kind == 'groups'
        CMP.line(t, { mid = mid, a = p.a, b = p.b, best = D.best, colorA = color(p.l, p.r), colorB = color(p.r, p.l), text = p.name,
            nameA = names and (p.l and p.l.name or 'nobody') or nil, nameB = names and (p.r and p.r.name or 'nobody') or nil,
            textA = p.l and short(p.a) or 'none', textB = p.r and short(p.b) or 'none', dmgA = p.l and short(p.l.dmg) or '', dmgB = p.r and short(p.r.dmg) or '',
            back = not D.people and not p.l and p.b > .02 * D.b.dps and { .45, .16, .13 } or nil })
        if D.people and p.l and p.r and clicked() then
            if D.kind == 'groups' then CMP.kind, CMP.a, CMP.b = 'people', p.l.name, p.r.name else CMP.who = p.name end
            CMP.D, CMP.v = nil, nil
        end
    end
    shut()
    ImGui.Separator()
    if t then ImGui.TextColored(t.dim[1], t.dim[2], t.dim[3], 1, D.note or '') else ImGui.TextUnformatted(D.note or '') end
end

local function draw()
    if want.clip then                       -- the clipboard only answers while drawing
        local text = want.clip
        want.clip = nil
        pcall(function() ImGui.SetClipboardText(text) end)
        local there = try(function() return ImGui.GetClipboardText() end, '')
        if tostring(there):gsub('%s+', '') == text:gsub('%s+', '') then want.copied = 'yes' else want.clipFile = text end   -- look whether it is really there
    end
    if not shown then return end
    local small, t = O.small and not broken, not broken and TH.now() or nil
    local undress = t and TH.dress(t)
    ImGui.SetNextWindowSize(550, 460, ImGuiCond.FirstUseEver)
    local vis, x, y, w
    local icon = O.icon and not broken
    if icon then
        small = true
        if TH.at then ImGui.SetNextWindowPos(TH.at[1], TH.at[2], ImGuiCond.FirstUseEver) end
        ImGui.PushStyleVar(ImGuiStyleVar.WindowPadding, 8, 8)
        shown, vis = ImGui.Begin('LazDPS icon###lazdps_icon', shown, bor(ImGuiWindowFlags.NoTitleBar, ImGuiWindowFlags.AlwaysAutoResize, ImGuiWindowFlags.NoFocusOnAppearing,
            ImGuiWindowFlags.NoBackground or 0, ImGuiWindowFlags.NoDocking or 0))
        ImGui.PopStyleVar(1)
    elseif small then
        local plate = mq.gettime() < hovered or t and O.panel   -- something behind it?
        shown, vis = ImGui.Begin('LazDPS small###lazdps_small', shown, bor(ImGuiWindowFlags.NoTitleBar, ImGuiWindowFlags.AlwaysAutoResize, ImGuiWindowFlags.NoFocusOnAppearing,
            plate and not t and 0 or ImGuiWindowFlags.NoBackground or 0))
        if vis and t and plate then safely(function() TH.back(t) end) end
    elseif t then
        shown, vis = ImGui.Begin('LazDPS###lazdps', shown, bor(ImGuiWindowFlags.NoTitleBar, ImGuiWindowFlags.NoScrollbar, ImGuiWindowFlags.NoBackground or 0))
    else shown, vis = ImGui.Begin('LazDPS ' .. VERSION .. ' - ' .. ME .. '###lazdps', shown) end
    local function failed(err)
        if t then TH.off = true elseif broken then shown = false else broken = err end   -- the theme, then the plain window, then nothing
        want.broken = err
    end
    if vis then                             -- nothing in here can get past safely(), so End always runs
        local err = safely(function()
            if t and not small then
                TH.back(t)
                x, y = ImGui.GetWindowPos()
                w = ImGui.GetWindowWidth()
            end
            if icon then TH.icon(t); return end
            pcall(function() local px, py = ImGui.GetWindowPos(); TH.at = { px, py } end)   -- where the icon goes the first time
            if R.note then ImGui.TextUnformatted(R.note)
            elseif R.goal and not small and not t then ImGui.TextUnformatted(string.format('Reading old fights... %d%%', TH.progress())) end
            if broken then drawPlain() elseif small then drawSmall() elseif t then drawThemed(t) else drawFull() end
        end)
        if err then failed(err) end
    end
    ImGui.End()
    if TH.finding and not small and not broken then
        if x then ImGui.SetNextWindowPos(x + w + (options and 256 or 6), y, ImGuiCond.FirstUseEver) end   -- beside the options, not on them
        local seen
        TH.finding, seen = ImGui.Begin('LazDPS find###lazdps_find2', true, bor(t and ImGuiWindowFlags.NoTitleBar or 0, ImGuiWindowFlags.AlwaysAutoResize, t and ImGuiWindowFlags.NoBackground or 0))
        if seen then
            local err = safely(function() if t then TH.back(t) end TH.find(t) end)
            if err then failed(err) end
        end
        ImGui.End()
    end
    if TH.comparing and not small and not broken then
        if x then ImGui.SetNextWindowPos(x + w + 6, y, ImGuiCond.FirstUseEver) end
        ImGui.SetNextWindowSize(690, 440, ImGuiCond.FirstUseEver)
        local seen
        TH.comparing, seen = ImGui.Begin('LazDPS compare###lazdps_compare', true, bor(t and ImGuiWindowFlags.NoTitleBar or 0, t and ImGuiWindowFlags.NoBackground or 0))
        if seen then
            local err = safely(function() if t then TH.back(t) end CMP.window(t) end)
            if err then failed(err) end
        end
        ImGui.End()
    end
    if TH.logging and R.log and not small and not broken then
        if x then ImGui.SetNextWindowPos(x + w + 6, y + 200, ImGuiCond.FirstUseEver) end
        ImGui.SetNextWindowSize(690, 440, ImGuiCond.FirstUseEver)
        local seen
        TH.logging, seen = ImGui.Begin('LazDPS fight log###lazdps_log', true, bor(t and ImGuiWindowFlags.NoTitleBar or 0, t and ImGuiWindowFlags.NoBackground or 0))
        if seen then
            local err = safely(function() if t then TH.back(t) end TH.fightLog(t) end)
            if err then failed(err) end
        end
        ImGui.End()
    end
    if t and options and not small and x then
        ImGui.SetNextWindowPos(x + w + 6, y, ImGuiCond.FirstUseEver)
        local _, seen = ImGui.Begin('LazDPS options###lazdps_options', true, bor(ImGuiWindowFlags.NoTitleBar, ImGuiWindowFlags.AlwaysAutoResize, ImGuiWindowFlags.NoBackground or 0))
        if seen then
            local err = safely(function() TH.back(t); CTL.window(t) end)
            if err then failed(err) end
        end
        ImGui.End()
    end
    if undress then undress() end
end

-- ------------------------------------------------------------ who is who, asked from the game now and then
local function learn(n, c)                   -- remembered between runs, so old fights keep their colors
    if c and COLOR[c] and class[n] ~= c then class[n] = c; want.save = true end
end
local function look()
    local g, c = {}, {}
    local function add(m, isMe)
        local n = isMe and ME or try(function() return m.CleanName() end) or try(function() return m.Name() end)
        if not n then return end
        n = n:gsub("[`']s corpse%d*$", '')     -- a dead group member is still the same person
        g[n], pc[n], npc[n] = true, true, nil
        learn(n, try(function() return m.Class.ShortName() end))
        local p = try(function() return m.Pet.CleanName() end)
        if p and p ~= '' and p ~= 'NO PET' and p ~= 'NULL' then
            local k = p:lower()
            if p:match('^%a+$') then
                if not pc[p] and not manual[k] and (pets[k] ~= n or listed[k]) then pets[k], listed[k], dirty, want.save = n, nil, true, true end
            elseif not p:find("[`']s ") then c[k], c[k:gsub(' ', '')] = n, n end
        end
    end
    add(mq.TLO.Me, true)
    for i = 1, tonumber(try(function() return mq.TLO.Group.Members() end, 0)) or 0 do add(mq.TLO.Group.Member(i)) end
    stat.raid = {}
    local num, lead, first, others = {}, {}, {}, {}
    for i = 1, tonumber(try(function() return mq.TLO.Raid.Members() end, 0)) or 0 do
        local n = try(function() return mq.TLO.Raid.Member(i).Name() end)
        if n and n:match('^%u%l+$') then
            pc[n], npc[n], stat.raid[n] = true, nil, true
            local k = tonumber(try(function() return mq.TLO.Raid.Member(i).Group() end, 0)) or 0
            if k > 0 then
                num[n], first[k] = k, first[k] or n
                if try(function() return mq.TLO.Raid.Member(i).GroupLeader() end) == true then lead[k] = n end
            end
            if not class[n] then learn(n, try(function() return mq.TLO.Raid.Member(i).Class.ShortName() end)) end
            if not g[n] then others[#others + 1] = n end
        end
    end
    -- Searching the zone for a pet is slow, and doing it for the whole raid at once stalls the game. Everyone is
    -- looked at the first time, then four at each call.
    stat.pet = stat.pet or {}
    for _ = 1, stat.swept and math.min(4, #others) or #others do
        stat.turn = (stat.turn or 0) % #others + 1
        local n = others[stat.turn]
        local p = try(function() return mq.TLO.Spawn('pc =' .. n).Pet.CleanName() end)
        stat.pet[n] = p and p ~= 'NO PET' and p:find(' ', 1, true) and not p:find("[`']s ") and p or nil
    end
    if #others > 0 then stat.swept = true end
    for _, n in ipairs(others) do
        local p = stat.pet[n]
        if p then
            local k = p:lower()
            c[k], c[k:gsub(' ', '')] = n, n
        end
    end
    group, charm = g, c
    if next(num) then                       -- a new table every time somebody moves, so a fight keeps the groups it had
        local new, same = {}, true
        for n, k in pairs(num) do new[n] = lead[k] or first[k]; same = same and O.grp[n] == new[n] end
        if not same then                    -- whoever is not here now stays in the group he was last in
            local here = {}
            for n, l in pairs(new) do here[n] = l end
            for n, l in pairs(O.grp) do if not here[n] then new[n] = here[l] or l end end
        end
        if not same then O.grp, want.save, dirty = new, true, true end
        stat.inRaid = true
    else
        stat.inRaid = false
        local new                           -- no raid: at least your own group is known
        for n in pairs(g) do if not O.grp[n] then new = new or setmetatable({}, nil); new[n] = O.grp[ME] or ME end end
        if new then for n, l in pairs(O.grp) do new[n] = new[n] or l end; O.grp, dirty = new, true end
    end
    local now = try(function() return mq.TLO.MacroQuest.GameState() end) == 'INGAME' and try(function() return mq.TLO.Me.CleanName() end)
    if now and now ~= ME then running = false end   -- somebody else logged in here
    for _, r in ipairs(V.rows) do
        if pc[r.name] and not class[r.name] then
            learn(r.name, try(function() return mq.TLO.Spawn('pc =' .. r.name).Class.ShortName() end))
        end
    end
    for n, tries in pairs(ask) do           -- names that hit something but nobody has introduced
        local k = n:lower()
        if tries >= 5 or pc[n] or (pets[k] and not listed[k]) then ask[n] = nil   -- asked again the next time it hits something
        else
            ask[n] = tries + 1
            if (tonumber(try(function() return mq.TLO.Spawn('pc =' .. n).ID() end, 0)) or 0) > 0 then pc[n] = true; dirty = true
            else
                local o = try(function() return mq.TLO.Spawn('=' .. n).Master.CleanName() end)
                if o and not pc[o] and o:match('^%u%l+$') and try(function() return mq.TLO.Spawn('=' .. n).Master.Type() end) == 'PC' then pc[o] = true end
                if o and pc[o] then pets[k], listed[k], dirty, want.save = o, nil, true, true end
            end
        end
    end
end

local function setPet(...)                  -- the last word is the owner, everything before it is the pet
    local w = {}
    for x in table.concat({ ... }, ' '):gsub('["_]', ' '):gmatch('%S+') do w[#w + 1] = x end
    local o = cap((table.remove(w) or ''):lower())
    local p = table.concat(w, ' ')
    if not p:match('^%a[%a ]*$') or not o:match('^%u%l+$') then say('Use: /ldps pet Fluffy Bob, or for two names: /ldps pet Big Fluffy Bob'); return end
    local k = p:lower()
    for n in pairs(pc) do if n:lower() == k then pc[n] = nil end end
    manual[k], pets[k], listed[k], pc[o] = o, o, nil, true
    twoWord(p, o)
    if #w > 1 then want.load = 'start' end  -- its damage was left out of the fights so far, so read them again
    dirty = true; saveOptions(); say('%s counts for %s.', p, o)
end

local function restart(mb, again)          -- old log is read twice: once to learn who is who, once to count
    fights, F, pick, pickMob, dirty = {}, nil, nil, nil, true
    critAt, blast, throw, stat.repeats = {}, {}, nil, 0
    early, bigHeal, recent, alerts = {}, nil, {}, {}
    resetTwo()
    R.crit, R.blast, R.throw, R.big, reading, OWN, fromTwo = nil, nil, nil, nil, R, ME, false
    local ok = openLog(mb)
    R.mb, R.again = mb, again
    return ok
end

local function askTwo(n)                    -- "" = no second log
    local was = two
    two, seek = nil, nil
    if n:lower() == 'off' or n:lower() == 'none' then n = '' end
    if not n:find('[/\\]') then n = cap(n:lower()) end
    if n == ME then say('%s is already the first log. Pick somebody else.', ME); n = '' end
    O.second = n
    saveOptions()
    if n == '' then if was then want.load = 'start'; say('One log again: %s.', ME) end return end
    if not n:find('[/\\]') then mq.cmd('/squelch /e3bct ' .. n .. ' /lua run ' .. RUN .. ' share') end
    local path, who = pathOf(n)
    if path and who then openTwo(who, path); want.load = 'start'; say('Second log: %s.', who)
    else seek = { n, os.time() + 15 } end
end

mq.bind('/ldps', function(a, b, c, ...)
    a = tostring(a or ''):lower()
    if a == '' then shown = not shown
    elseif a == 'damage' or a == 'dps' then setMode('damage')
    elseif a == 'healing' or a == 'heal' then setMode('healing')
    elseif a == 'tanking' or a == 'tank' then setMode('tanking')
    elseif a == 'deaths' or a == 'death' then setMode('deaths')
    elseif a == 'post' then
        b = tostring(b or ''):lower()
        if CHAN[b] then O.chan = b
        elseif b:match('^%a+$') then want.to = cap(b) end      -- a name: a tell, this once
        want.post = true
    elseif a == 'copy' then want.copy = true
    elseif a == 'compare' then TH.comparing, want.view = not TH.comparing, 'big'
    elseif a == 'groups' or a == 'group' and not b then want.groups = true
    elseif a == 'group' then
        b, c = cap(tostring(b):lower()), cap(tostring(c or ''):lower())
        if not b:match('^%u%l+$') or not c:match('^%u%l+$') then say('Use: /ldps group Bob Fred to put Bob in the group of Fred, or /ldps group Bob auto')
        else
            O.moved[b] = c ~= 'Auto' and c or nil
            want.save, dirty = true, true
            say(c == 'Auto' and '%s is in the group the raid window says.' or '%s counts in the group of %s.', b, c)
        end
    elseif a == 'log' and not b then want.flog = true; want.view = 'big'
    elseif a == 'find' then
        TH.finding, want.view = true, 'big'
        if b then want.find = table.concat({ b, c, ... }, ' '):gsub('[_"]', ' '); TH.typed = want.find end
    elseif a == 'small' then want.view = O.icon and 'small' or O.small and 'big' or 'small'
    elseif a == 'icon' then want.view = O.icon and 'open' or 'icon'
    elseif a == 'big' then want.view = 'big'
    elseif a == 'pet' then setPet(b or '', c or '', ...)
    elseif a == 'gap' and tonumber(b) then O.gap = math.max(3, math.min(120, tonumber(b))); saveOptions(); say('A fight ends after %d quiet seconds.', O.gap)
    elseif a == 'top' and (tonumber(b) or tostring(b):lower() == 'all') then
        O.top = math.max(0, math.min(72, math.floor(tonumber(b) or 0))); saveOptions(); say('Showing: %s.', topName(O.top))
    elseif a == 'scale' and tonumber(b) then setScale(tonumber(b)); say('Small box size: %.1f', O.scale)
    elseif a == 'keep' and b then
        setKeep(math.max(0, math.min(3600, math.floor(tonumber(b) or 0))))
        say('The small box keeps a finished fight: %s.', keepName(O.keep))
    elseif a == 'second' then want.second = table.concat({ b or '', c, ... }, ' ')
    elseif a == 'load' and tonumber(b) then want.load = math.max(1, math.min(500, tonumber(b)))
    elseif a == 'log' and b then O.log = table.concat({ b, c, ... }, ' '); saveOptions(); want.load = 'start'
    elseif a == 'theme' then
        local k, all = nil, table.concat({ tostring(b or ''), tostring(c or '') }, ' '):lower():gsub('%s+$', '')
        for _, x in ipairs(TH.ORDER) do if all == x or all == TH.label(x):lower() then k = x end end
        if all == 'basic' then k = all end      -- "war", "warrior" or "my class"
        if k then O.theme, TH.off = k, nil; saveOptions(); say('Theme: %s.', TH.label(k))
        else say('Themes: %s', table.concat(TH.ORDER, ', ')) end
    elseif a == 'update' then want.update = true
    elseif a == 'stop' then running = false
    else say('/ldps, damage, healing, tanking, deaths, post [group|raid|guild|say|a name], copy, groups, compare, find <mob>, log, small, big, icon, pet <pet> <owner>, top <number or all>, keep <seconds or next>, second <name or off>, scale <0.7 to 3>, gap <seconds>, load <MB>, log <file>, theme <name>, update, stop') end
end)

look()
mq.cmd('/log on')
if O.second ~= '' then askTwo(O.second) end
want.load = nil
restart()
build()                                     -- have something to show before the window is first drawn
mq.imgui.init('lazdps', draw)
say('v%s on %s. /ldps hides or shows it, /ldps post sends the fight to chat.', VERSION, ME)

local back                                  -- what the little box showed before a death was clicked
local nextLook, nextBuild, nextFind = 0, 0, 0
while running do
    local t = mq.gettime()
    if not R.pos and t >= nextFind then nextFind = t + 5000; openLog() end
    if want.second then askTwo(want.second); want.second = nil end
    if seek then
        local path, who = pathOf(seek[1])
        if path and who then openTwo(who, path); seek, want.load = nil, 'start'; say('Second log: %s.', who)
        elseif os.time() > seek[2] then say('No log from %s. Is that character on this PC, logged in and on E3?', seek[1]); seek = nil end
    end
    local clock0, more = os.clock(), nil
    if want.find then R.search(want.find); want.find = nil end
    local first = R.goal and (R.logSome(BUDGET * 2.5) or R.searchSome(BUDGET * 2.5))   -- what you asked for goes ahead of loading old fights
    if first then more = true
    else repeat more = readLog() until not more or os.clock() - clock0 > (R.goal and BUDGET * 1.5 or BUDGET) end
    if not more and R.goal then
        if R.again then R.goal = nil; dirty = true else 
            if #fights == 0 and not F and not R.asked and R.from > 0 and (R.mb or 0) < 48 then
                restart(math.max(6, (R.mb or 0) * 2))       -- nothing that recent: go further back until there is a fight
            else restart(R.mb, true) end
            more = true
        end
    end
    if want.flog then
        local f, S = pick or fights[#fights], want.flog
        if S == 'fight' then R.openFight(R.log and R.log.f or f, R.log and R.log.S)
        elseif S == 'search' then R.searchLog()
        elseif S ~= true then if R.log.wide then R.searchLog(S) else R.openFight(R.log.f, S) end
        elseif TH.logging and R.log and not R.log.wide and R.log.f == f and f.over then TH.logging = false      -- the button closes it again
        elseif f then R.openFight(f); TH.logging = true
        else R.openNone(); TH.logging = true end
        want.flog = nil
    end
    if want.fcopy and R.log then
        local list = R.picked()
        list = list[1] and list or R.log.show
        want.clip = list[1] and table.concat(list, '\r\n') or nil
        if not want.clip then say(R.log.busy and 'Still reading the log. Try again in a moment.' or 'No lines to copy.') end
        want.fcopy = nil
    end
    if want.lines then U.postLines(R.picked()); want.lines = nil end
    if want.fsave and R.log then R.saveFight(want.fsave); want.fsave = nil end
    if not R.goal and (R.logSome(BUDGET * 2.5) or R.searchSome(BUDGET * 2.5)) then more = true end
    if F and not more and os.time() - F.any > O.gap then closeFight() end
    if want.open then                       -- a fight out of the search
        local x = want.open
        want.open, want.load, R.asked, R.slice = nil, nil, true, x
        restart()
        R.show = { x = x, low = R.find and R.find.low or '' }
        if O.small or O.icon then want.view = 'big' end
    end
    if R.show and not R.goal then           -- it is loaded: show the fight in it that did the most to that mob
        local best, most
        for _, f in ipairs(fights) do
            if f.last >= R.show.x.t0 - 5 and f.first <= R.show.x.t1 + 5 then
                for name, m in pairs(f.mobs) do
                    if name:lower():find(R.show.low, 1, true) and m.dmg > (most or 0) then best, most = f, m.dmg end
                end
            end
        end
        if best then
            want.pick = best
            if not TH.noLog then TH.logging, TH.follow = true, true end      -- picking a fight opens its log when that window is up
        else say('No damage to it could be counted in that fight.') end
        R.show = nil
    end
    if want.load then R.slice, R.show = nil, nil; R.asked = tonumber(want.load) ~= nil; restart(tonumber(want.load)); want.load = nil end
    if want.pick ~= nil then
        pick, pickMob, want.pick, dirty = want.pick or nil, nil, nil, true
        if TH.logging and (TH.follow or not (R.log and R.log.wide)) then want.flog, TH.follow = nil, nil; R.openFight(pick or fights[#fights]) end     -- the log follows the fight you pick
    end
    if want.step then                       -- the fight before or after the one on screen
        local now, to = pick or fights[#fights], nil
        for _, x in ipairs(V.list) do       -- newest first
            if now and want.step > 0 and x.f.n > now.n then to = x.f end
            if now and want.step < 0 and x.f.n < now.n then to = x.f; break end
        end
        if to then pick, pickMob, dirty = to, nil, true
        elseif want.step > 0 then pick, pickMob, dirty = nil, nil, true end
        if pick == fights[#fights] then pick = nil end
        want.step = nil
    end
    if want.mob ~= nil then pickMob, want.mob, dirty = want.mob or nil, nil, true end
    if want.pet then setPet(want.pet[1], want.pet[2]); want.pet = nil end
    if want.death then                      -- clicked a death in the little box: open its story
        local d = want.death
        want.death, O.small, O.icon = nil, false, false
        back = back or O.mode
        for _, f in ipairs(fights) do for _, x in ipairs(f.deaths or {}) do if x == d then pick, pickMob = f, nil end end end
        openDeath = d
        setMode('deaths')
    end
    if want.view then                       -- icon, open (whatever it was before the icon), small or big
        local to = want.view
        want.view = nil
        if to ~= 'open' then O.icon = to == 'icon' else O.icon = false end
        if (to == 'small' or to == 'big') and O.small ~= (to == 'small') then want.small = true end
        shown, want.save, dirty = true, true, true
    end
    if want.small then
        O.small = not O.small; want.small = nil; want.save = true; dirty = true
        if O.small then pick, pickMob = nil, nil end      -- the little box is always the current fight
        if O.small and back then setMode(back); back = nil end   -- and back to how it was
    end
    if want.save then want.save = nil; saveOptions() end
    if not R.goal and not U.began then U.began = true; U.check(false) end   -- once, after the log is read
    U.poll()
    if want.update or U.ready and O.auto and not F and not U.tried then
        if U.ready then
            U.tried = true
            if U.install() then running = false end
        elseif want.update then say('Looking for an update...'); U.check(true) end
        want.update = nil
    end
    if want.broken then say(shown and '\ayUsing a simpler window, because: %s' or '\arWindow hidden, because: %s', want.broken); want.broken = nil end
    if t >= nextLook then nextLook = t + 3000; look() end
    if hideAt and os.time() >= hideAt then dirty = true end
    if dirty and not O.icon and t >= nextBuild then nextBuild = t + (F and 1000 or 500); dirty = false; build() end
    if want.groups then O.groups, open1, TH.mover, want.groups, want.save, dirty = not O.groups, nil, nil, nil, true, true end
    if F and stat.inRaid and not R.goal and not more then F.grp = O.grp end      -- the groups as they are in this fight
    if TH.comparing and not R.goal and CMP.v ~= V and t >= (CMP.next or 0) then       -- only when something in the window changed
        CMP.next, CMP.v = t + 500, V
        CMP.D = CMP.make()
    end
    if want.cmp then
        if want.cmp == 'copy' then
            want.clip = CMP.words(true)
            if not want.clip then say('Nothing to copy yet.') end
        elseif not out[1] and U.canPost() then
            local head, parts = CMP.words()
            if head then U.queue(head, parts) else say('Nothing to post yet.') end
        end
        want.cmp = nil
    end
    if want.copy then
        build(true)
        want.clip = U.copyText(want.copy ~= true and want.copy or nil)
        if not want.clip then say('Nothing to copy yet.') end
        want.copy, dirty = nil, true
    end
    if want.clipFile then want.copied = U.clipFile(want.clipFile) and 'yes' or 'no'; want.clipFile = nil end
    if want.copied then
        say(want.copied == 'yes' and 'Copied. Paste it with Ctrl+V.' or '\arCould not copy.\ax In the Log window you can save it to a file instead.')
        TH.copied = want.copied == 'yes' and mq.gettime() + 2500 or nil
        want.copied = nil
    end
    if want.post then build(true); dirty = false; post(want.who, want.to); want.post, want.who, want.to, dirty = nil, nil, nil, true end
    if out[1] and t >= nextOut then nextOut = t + 700; mq.cmd(out.cmd .. ' ' .. table.remove(out, 1)) end
    mq.doevents()
    mq.delay(more and 1 or 150); free()
end
saveOptions()
mq.unbind('/ldps')
say('Stopped.')
-- end of lazdps
