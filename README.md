# LazDPS

In-game damage, healing, tanking and death meter for Project Lazarus (MacroQuest Lua).

It only reads your log. It never targets, casts or moves.

## Setup
1. Click the green **Code** button at the top of this page, then **Download ZIP**.
2. Open the ZIP and drag the `Lazdps-main` folder into your MacroQuest `lua` folder.
3. On your tank, type `/lua run lazdps-main small`

You only download it once. After that, new versions come through the Update button.

If it won't start, look inside `lua\Lazdps-main`. You should see `init.lua` right there. If there is another `Lazdps-main` folder instead, move that one up into `lua`.

It turns that character's log on by itself. Run it on one character only.

## Using it
- **Small box:** the current fight: mob, total damage, DPS, and a bar for each person. Put your mouse on it for the buttons, or to drag it.
- **Icon:** press Icon in either window, or type `/ldps icon`. Click it to open again, right-click for the Big window, drag to move it. It has a green edge during a fight and a green dot when an update is out.
- **Big window:** damage, healing, tanking and deaths. Click a name for their abilities, or a death to see what killed them.
- **By group:** adds up each raid group and compares them. Click one to see who is in it. It reads the groups from your raid window and remembers them for older fights.
- **Compare:** two raid groups, two people or two fights side by side, with the difference. Click a line to see those two ability by ability. For a fight from another day, use Two fights, keep one on the left, then open the other with Find.
- **Themes:** Options, then Theme. There is one for every class, and My class picks yours. Class themes have their own icon; tick Keep the sword icon if you would rather not.
- **Older fights:** open the list at the top, or step with < and >. Nameds are gold.
- **Find:** type part of a mob's name and it lists every fight with it in your whole log. Click one to open it, along with every log line of that fight.
- **Log:** every log line of the fight you are looking at, or a search of the last 8 hours, 24 hours, 7, 14 or 30 days, or the whole log. Two search words with And / Or / Excluding, then a filter that includes or excludes from the results. You can also show just missed casts, casting or deaths. Copy the lines or save them to a file, or click up to five to post just those in chat. Chat is left out unless you tick Chat.
- **Pet with no owner?** Click its name and pick whose it is.
- **Tank dies or gets ported?** Options > Second log. Pick another of your characters on the same PC, running E3. Whatever your tank missed gets filled in, and nothing is counted twice.
- **Updates:** when a new version is out, an Update button shows up in the Big window. Your old version is kept as a backup.

## Commands
| Command | What it does |
|---|---|
| `/ldps` | show or hide |
| `/ldps small`, `/ldps big`, `/ldps icon` | switch between the three |
| `/ldps post raid` | post the fight (or group, guild, say) |
| `/ldps post Bob` | send it to one person |
| `/ldps copy` | copy the fight, then paste it into Discord or anywhere with Ctrl+V (or press Copy) |
| `/ldps find Vasella` | every fight with that mob in the log |
| `/ldps log` | the log lines of this fight, or search the whole log |
| `/ldps groups` | add up raid groups instead of people |
| `/ldps compare` | two of something side by side |
| `/ldps group Bob Fred` | Bob is in Fred's group (`/ldps group Bob auto` to undo) |
| `/ldps keep 30` | seconds a fight stays in the small box after the mob dies |
| `/ldps top 10` | how many names to show |
| `/ldps second Bob` | add Bob's log (`off` for one log) |
| `/ldps pet Fluffy Bob` | Fluffy is Bob's pet |
| `/ldps pet Big Fluffy Bob` | same, for a pet with two names |
| `/ldps gap 4` | quiet seconds that end a fight (normally 10) |
| `/ldps load 50` | read back further, in MB of log |
| `/ldps update` | look for a new version |
| `/ldps stop` | turn it off |

## Good to know
- It only sees what is near the character running it.
- Logs get big. Delete or move old ones now and then, with EQ closed.
- Updates and the check for them use `curl`, which comes with Windows 10 and 11.
