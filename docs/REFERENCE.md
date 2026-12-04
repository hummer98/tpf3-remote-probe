# Remote Probe: command reference

[日本語](REFERENCE.ja.md) · [README](../README.md) · [Known behaviour and checks](KNOWN_BEHAVIOR.md) · [For AI agents](../AGENTS.md)

The full reference for `tools/tf3ctl.py` and the mod, moved here from the README unchanged. Where the text says
see "Safety", "What was checked in game" or "Notes", those sections are in [KNOWN_BEHAVIOR.md](KNOWN_BEHAVIOR.md);
every other section it names is in this file.

A Transport Fever 3 mod (`hummer_remote_probe`) plus a command-line tool (`tools/tf3ctl.py`) that let a script
outside the game drive a running game: set the speed beyond the UI's 4x, run until a date and stop, load and save
games (with other mods or mod settings), start a new game from the main menu, open windows, buy and sell vehicles,
make lines, lay track or roads between two ends (with the Track Connector mod), and read the game log.

It was made to check mods without someone at the keyboard: load a test save with some settings, run a few months,
stop, read the log, repeat. A person can use it from a shell; so can a test script or an AI agent.

**Use it on test saves.** Commands can load other saves (unsaved progress is lost), change the company's money and
buy or sell vehicles.

## How it works

The game's GUI Lua has no sockets and no file access (`io`). What it does have is `app.saveUserdata` /
`app.loadUserdata`, which write and read Lua files in the game's userdata folder. The mod's GUI script
(`content/remote.script.lua`, a `guiUpdateScript`) uses those files as a mailbox:

```
tf3ctl.py  --writes-->  <userdata>/recordings/remote_probe__cmd_<stamp>.lua   { id, cmd, args }
the mod    --reads every 0.25-2 s, runs the command, writes-->
                         <userdata>/recordings/remote_probe__res_<id>.lua     { id, json = "..." }
tf3ctl.py  --reads the answer, prints the JSON, removes old files
```

`<userdata>` is `<Steam>/userdata/<your Steam id>/3493540/local`. The mod also writes a `remote_probe__hello_*`
file on every load (who it is, the game state, the mod settings), which the tool uses to find the folder and to
notice a new load. Each probe reads only the command file of its own stamp: a command written while the game
was still starting (to the last run's stamp) is moved to the new probe's file once its hello appears, when the
old hello is older than the running game's process (a load in the same game keeps the command where it was sent).
Only a game process that was already running when the command was written (the one the owner check saw, with the
same start time) counts: a command written while no game ran stays where it was, and nothing moves under
`TF3_ASSUME_RUNNING`. When the command is not taken, tf3ctl withdraws it at both the stamp it was sent to and the
one it was moved to. If `recordings` does not keep the files, the mod falls back to `keyframes`, then `mod_presets`.
The file format is described at the top of `content/remote.script.lua`.

A few commands need the GUI's react state (opening windows, firing events, the vehicle store's code path). For those
the mod replaces the speed buttons' recipe with the same buttons plus ×8 / ×16 buttons and a small label, and passes requests to that
recipe through the GUI save data. So **the speed buttons must be on screen** for `window`, `event`, `tool`, and the
`--via gui` way of the vehicle and line commands (without them `window`, `event` and `tool` fail after 10 s with
`"relayed": false`, the vehicle and line commands after 60 s with "no word from the speed control").

In the main menu there is no game script yet. For that, the game can be launched with
`--script hummer_remote_probe::/startup.lua`, which runs the same command loop in the menu (status, saves, info,
load, newgame, poll and quit only). `tf3ctl.py launch` and `restart` do this for you.

## Requirements

- Transport Fever 3 (tested on build 40444) through Steam, on Linux.
- Windows: a minimal port only, **not tested on a Windows machine**. The tool builds its paths, locks, process
  list (`tasklist`) and command lines for Windows, so `launch`, `status` and the reading commands are meant to work
  there; please report what does not in an issue or a pull request. `frame` and `pointer` are Linux only: `frame`
  looks for Steam's recordings in Linux's Steam folders only (`~/.local/share/Steam`, `~/.steam/steam`), and
  `pointer` sends X11 events. The configuration file is `~/.config/tf3ctl/config.json` on Windows too (not under
  `%LOCALAPPDATA%`); the launch record goes to `%LOCALAPPDATA%\tf3ctl` there.
- Python 3.8 or newer, and `luajit` on the `PATH` (the tool reads the mod's Lua files with it).
- Optional: `ffmpeg` and Steam's background game recording for `frame`.
- Optional: the Track Connector mod (on mod.io, modId `ethan_track_connector`, written against revision 3 / v1.3, not yet run with it in a game) for
  `connect`, enabled for the save.
- Not together with Time Warp (mod.io 6453396, modId `mobarzik_faster_game_speed`): both replace the same speed
  buttons, so `mod.json` lists it under `incompatibilities` and the game warns when both are enabled. If both
  are enabled anyway, Time Warp's buttons are shown with the label, without this mod's ×8 / ×16.

## Install

1. Clone (or copy) this repository into the game's local mods folder (see [Install in the README](../README.md#install)), for example
   `<Steam>/userdata/<your Steam id>/3493540/local/mods/hummer_remote_probe_1/` (the folder holds `mod.json`).
   If you subscribed on mod.io instead, its download has no `tools/`: get the tool from GitHub and keep it outside
   the mods folders (see the README); `tools/` below is in that copy.
2. In the game, enable "Remote Probe" for a save and load it. Or let the tool start the game (see `launch` below).
3. Check that it answers:

```
python3 tools/tf3ctl.py status
```

The game log then shows `[remote_probe] ready`.

## Usage

All commands print one JSON object. Exit codes: 0 ok, 1 the game answered with an error, 2 no answer, a tool
error, or a configuration file that cannot be read (see "Configuration file"), 3 the game cannot answer where it
is (a menu, loading, the main menu without the probe, closed, crashed with its Fatal Error dialog open; the
`gameState` field says which), 4 refused,
nothing sent: the running game is not this `--owner`'s (see
"Only the owner who started the game changes it"), one of the commands that check for a test save
(`road --ignore-errors`, `lights --off`, `stop --remove`, `running-costs` writes, `eval --write`) on another save, a command
the configuration file does not enable (see "Configuration file"), or `mod ... --read-only` for a command its mod
does not tag `reads` (`"refused": "not-read-only"`).

### Time and speed

```
python3 tools/tf3ctl.py status                        # date, speed, measured rate, mods and their settings
python3 tools/tf3ctl.py speed 8                       # beyond the UI's 4x, up to the game's estimate; 0 pauses
python3 tools/tf3ctl.py pause
python3 tools/tf3ctl.py calendar-speed                # read the calendar speed (the base's 0.25x-4x slider)
python3 tools/tf3ctl.py calendar-speed 0.25           # set it: 0 (the date stands), 0.25, 0.5, 1, 2 or 4
python3 tools/tf3ctl.py calendar-speed --millis-per-day 8000   # or the engine's value itself
python3 tools/tf3ctl.py run --months 2 --speed 4      # or --days N / --until YYYY-MM-DD; then speed 0
python3 tools/tf3ctl.py poll --idle 5 --active 0.5    # how often the mod reads the command file, until the next load
```

`speed` and `run --speed` are capped at the game's own estimate of what it can sustain
(`getEstimatedMaximumGameSpeed`, see Safety): a number above it gives that estimate, not more. How high the
estimate is depends on the save.

`status` also answers `luaLoad`: `gui` and `gs`, each `load`, `loadstring`, `setfenv` as `type()` reads them in that
Lua state (the GUI's, and the game script's as it writes them in its state, only with the setting `gameScript` on;
`"unread"` when they were not read: off (a value an earlier run left in the save is not shown), in the main menu, or
before the script ran; `"raised"` when reading the name raised in that state). Written 2026-11-26, not
checked in a game yet.

In game, the mod adds ×8 and ×16 buttons to the right of the base ⏸ ▶ ▶▶ ▶▶▶ (0/1/2/4), in the same style. The
current speed lights up as with the base buttons. A ×8 / ×16 button sets that speed as it is, even above the game's
estimated maximum (unlike `speed`, which caps: the player chose it). A base button goes back to the base speeds. The
label beside them (`×8 real ×3.2`) still shows for 8 and 16, which the base buttons do not have.

`calendar-speed` is the base's calendar speed slider (the "Calendar Speed" card of the "Weather and Time" window: Paused, 0.25x, 0.5x, 1x, 2x, 4x),
not the simulation speed above. The engine keeps it as `GAME_SPEED.millisPerDay`, the game time in milliseconds
that one calendar day lasts (0: the date stands still). A factor is turned into it as the base slider does:
`round(getDefaultDayDuration() / factor)`, so 0.25 makes a day four times as long and the date moves slower while
vehicles run at the same pace. Without a value it only reads and sends nothing; the answer has `calendar`
(`millisPerDay`, `defaultDayMs`, `factor`, `text`, about as the slider labels it (the base formats and translates its own), `step`: whether it is one of the
slider's steps, `paused`) and `steps`. With a value it sends `makeGameSetCalendarSpeedCmd` and answers `before`,
`after`, `sent` and `requested` once the game shows the new value (an error when the engine refuses it, or when
nothing changes within 5 s). A factor must be one of the slider's steps; `--millis-per-day` takes 0 or a whole
number from 100 to 3600000. Setting it counts as changing the game, as `speed` does (owner check; on a shared game it goes
as `speed` does). It does not stop a `run`, but with the calendar at 0 a run toward a date never gets there.

### Saves and new games

```
python3 tools/tf3ctl.py saves
python3 tools/tf3ctl.py info my-save                  # a save's mods and mod settings
python3 tools/tf3ctl.py load my-save --param example_mod:difficulty=3 --dry-run   # show the plan only
python3 tools/tf3ctl.py load my-save --param example_mod:difficulty=3 [--add MOD] [--remove MOD] [--set-mods a,b]
python3 tools/tf3ctl.py save my-save-after            # overwrites a save of the same name
python3 tools/tf3ctl.py newgame --list                # climates and terrain generators (safe in a game)
python3 tools/tf3ctl.py launch --new --editor --size tiny --no-towns --no-industries   # the map editor
```

`--editor` (with `newgame` or `launch` / `restart --new`) starts the map editor instead of a game:
`StartGameParams.isMapEditor = true`, the rest as a new game. A map keeps the mods it was made with, so its mods are
the official ones installed (`ug_*`) and the probe, not the running game's (`--add` / `--remove` still apply), with
their default settings. `status` answers `mapEditor` (`gui`: `api.gui.game.isMapEditor()`, `modParams`: the base's
`isMapEditor`). **Not checked in game yet** (written 2026-11-22): whether the editor opens this way, and whether
the probe answers inside it.

With `"officialModsByDefault": true` in the configuration file (off by default), a new game (`newgame`, `launch` /
`restart --new`, in the main menu) starts with the official mods installed (`ug_*`) as well: tf3ctl sends
`official: true` and the mod puts them first in the list. `--add` / `--remove` still apply (`--remove ug_x` takes
one out, an `--add` of one already in is not added twice), `--set-mods` replaces the list as before. The answer's
`plan.officialMods` names the official mods the game starts with (the editor's answer too). Off, a new game starts
with the probe and the `--add` ones only, as before. Why: a test game without them is not the game players have
(measured 2026-11-26: `launch --new` started with the probe alone).

A MOD name given to `--add`, `--remove`, `--set-mods` or `--param` (`launch`, `restart`, `load`, `newgame`) is sent as
its modId. When `local/mods/<name>/mod.json` names another modId, the folder name is replaced by it and stderr says so
(`--dry-run` shows the modId). The game finds a mod by modId only: a folder name sent as one made it assert in
GetModDesc (ModRep.cpp:347, 2026-11-27). A name with no such folder, or a `mod.json` that cannot be read, is sent as given.

A new game gets the town and industry placement the base new-game page computes from the base settings
(`locations.towns.frequency`, `locations.towns.populationDensity`, `locations.industry.initialIndustryDensity`,
1-based levels, default 3): `townFrequency`, `populationDensity` and `industryDensity` through the base's
`difficulty_util.getScale` (0.4, 1.0 and 1.0 at the defaults), so `--param :locations.towns.frequency=5` works as
in the menu. If `difficulty_util` cannot be loaded, the mod uses its copy of the same tables (base build 40444) and
the answer carries `warnings` (also printed by the tool). A base setting that is missing is taken as the menu's
default; one out of range gives 1.0, as the base's `getScale` does (the start time and clouds: the first entry);
both with a warning. The start time and clouds follow `gameTimeConfig.timeOfDayMode` and `weatherConfig.dynamicWeather` as in the
menu: 14:00 and clear by default (before 2026-11-23: always 12:00, and the densities were left at the engine's
`Locations.new()` values). `newgame --dry-run` shows them in the plan: `locations` (what is sent as
`locationsConfig`), `startLevels`, `locationsSource` (`difficulty_util` or `copy`), `timeOfDaySeconds`,
`cloudCoverage`.

The base's company progression (company rank, perks, ticket price multiplier) starts from the world's town
population when the game starts: on the start event `initNewGameFromMap` the base's company script stores it as
`basePopulation`, and company_growth does nothing while it is 0. A game started with no town population
(`--no-towns`, or a flat base with towns placed later) keeps `basePopulation` 0: no rank (the bottom-left company
button shows "Achievements"), no ticket price multiplier, and `company_growth.script` logs an error at every ticket
price (when its companyState is nil); towns placed later do not change it. Measured 2026-11-23: a `newgame` game with generated towns had
`basePopulation` 793 and its rank after 10 days with nothing sent; with `--no-towns` it was 0, and still no rank 20
days after towns were placed. After a new game (not the map editor) the tool sends `company init` (below) and keeps
its answer as `companyInit`: it sends nothing when the start gave a `basePopulation`, and with no town population
it says so (`noPopulation`: place towns, then `company init`). `--no-company-init` leaves it out; a failed one is
a warning, the game is started either way.

```
python3 tools/tf3ctl.py company                       # read only: the base's company progression and what is missing
python3 tools/tf3ctl.py company init [--dry-run] [--force]   # meant for test saves: send the start event again
```

- `company` reads the state of `::/game_mechanics/company/company.gs` (`basePopulation`, `version`, `companies`)
  and of `company_progression.gs` (`growth.initialized`; the player's `level`, `potentialLevel`, `experience`,
  `ticketPriceMultiplier`), the towns' population now as the base counts it (`worldPopulation`), `rankButton`
  (`rank` or `achievements`: what the company button shows; the rank only for an entry with experience above 0)
  and a one-line `diagnosis`.
- `company init` sends `api.cmd.makeScriptingSendEventCmd("", "", "initNewGameFromMap", {})` when `company.gs` has
  no `basePopulation`, or has 0 while the towns have population now; `--force` sends in any case. Otherwise it
  sends nothing and says why (`reason`; `alreadyInitialized`, or `noPopulation` when both are 0). After a send it
  waits at most 15 s for a read that shows the event ran (`basePopulation` set anew, or company_growth's entry for
  the player emptied) and answers `before` / `after`, `expectedBasePopulation` (the towns' population) and
  `basePopulationMatches` (within 10 %). company_growth makes the company's level in its own update: run the game
  a few days and look with `company` (`growth.initialized` true, `growth.player.level`, `rankButton` `rank`), as
  `check` in the answer says (`basePopulationMatches` only shows the event took today's towns). Towns just placed
  give a small `basePopulation`, and the ranks then come sooner. Refused in the map editor and in a mission.
- In the base this event also resets the company's progression and the towns' cached ratings, the subventions and
  the notifications, sets the game speed to 1 (as a base new game starts) and the welcome flag, and other mods'
  scripts may listen to it: meant for test saves (tf3ctl does not check which save is loaded). After a send that timed out, another is refused unless `--force`:
  its event may still run later, and a second one would reset the progression again.
- **Not checked in game yet** (written 2026-11-23): whether a sent event reaches the scripts at all (they subscribe
  to event names, and none of the base's subscribes to this one), and whether the game runs it while paused.

`--param mod:key=index` takes the 1-based index into that setting's `values` in the mod's `mod.json` (as mod
presets store them); base game settings are `:key=index`. This mod always stays enabled: without it nobody would
answer.

### Starting, quitting and restarting the game

```
python3 tools/tf3ctl.py launch [--load SAVE | --new ...]   # when the game is not running
python3 tools/tf3ctl.py restart --load my-save [--param ...]
python3 tools/tf3ctl.py restart --new --year 1900 --size small --add example_mod
python3 tools/tf3ctl.py restart --lang de --load my-save   # this start in German (launch takes --lang too)
python3 tools/tf3ctl.py quit [--kill]
python3 tools/tf3ctl.py state                         # in_game / menu / loading / main_menu / starting / closed / crashed
python3 tools/tf3ctl.py state --crashed               # no output; exit 0 only while a Fatal Error dialog is open
python3 tools/tf3ctl.py restore-profile               # put profile.lua back from --lang's backup now
```

`state` and `status` also give `gameState`: `running`, `stopped` (no game process; the old `state` closed or
crashed) or `crashed`, which means the game crashed and its Fatal Error dialog is still open, so the process stays
until someone closes it. That is told from `/proc` and `stdout.txt` only, never by asking the probe: an `ERROR ...
Ungraceful exit` line not older than the start of the game's process (an earlier run's line, still in a
`stdout.txt` the new run has not rewritten yet, is older). `crash` then gives `since` (that line's time, Unix
seconds: the same for one crash however often it is read), `pids`, `evidence` (`ungraceful-exit`, and when seen
`crash-report-uploaded`, `forked-child` (the one-thread process the crash forks), `log-idle`) and `log`; `text`
says "crashed: Fatal Error dialog is open since HH:MM (close it to end the game)" while `state` keeps the log's word.
A game frozen without that line (e.g. out of file descriptors) stays `running`. `status` answers a crashed game at
once with exit 3 and sends nothing; when the probe answers, `gameState` is `running` (on other exit 3 answers
`gameState` is still the object `state` prints, which has its own `gameState`: a watcher reads `state` or
`state --crashed`, whose shape does not change with where the game is). Other commands to a crashed game, and a
load whose game crashes, end at once with exit 3 instead of waiting for the probe. Without `/proc` (Windows) a crash is
not told: `running` with `"crashCheck": "unavailable"`. `state --crashed` prints nothing and only exits: 0 crashed,
1 running or stopped (also when the log is missing), 2 cannot tell (no `/proc`, no log path, an error); it skips the configuration file and the session log. Nothing here closes the
dialog or kills the game.

`launch` runs `steam -applaunch 3493540 --script hummer_remote_probe::/startup.lua` and waits until the probe
answers in the main menu; then it loads a save or starts a new game from there. `restart` quits first and, by
default, SIGKILLs the game when it does not quit (`--no-kill` gives up instead; see Safety). New game options:
`--climate` (default temperate), `--size` (tiny 16x16, small 32x32 (default), medium 44x44, large 56x56, veryLarge
64x64, or WxH), `--year` (default 1900), `--seed`, `--generator` (default: the first one, as the base new-game page
picks it), `--no-towns`, `--no-industries`, and the mod options as for `load`. From the main menu there is no
current game, so the mods are this mod plus those given with `--add` / `--set-mods`; check the plan in the ack.
New games start with the base tutorial off (`:guideSystemConfig.tutorial=1`), since nobody is there to click
through it; `--tutorial` keeps the base default (on), and an explicit `--param :guideSystemConfig.tutorial=N` wins.
The same holds for the `newgame` command.

A save or new game the game cannot start (a mod the save needs is missing, for example) makes the engine log
`Could not init game` with an `errorMsg`, and the main menu comes back without a new probe (PROBE-E3). `launch` /
`restart` with `--load` / `--new` and `load` / `newgame` then end at once with exit 1, `"loadError"` (the
`errorMsg`) and `"error"` in the answer (`launch` / `restart` print both on stderr too), instead of waiting out `--timeout`; for a save, `"hint"` says
to compare the mods it needs (`info <save>`, its `mods`) with the ones installed, or to load it with `--remove` for
a mod that is gone. Only a log line written after the load was sent counts. The menu probe answers again afterwards
(`status`, `quit`, another `load`): it had stopped for the load's hand-over (PROBE-E2).

`--lang CODE` starts the game in another language (`de`, `en`, `ja`, ... or `pt_BR`, `zh_CN`, `zh_TW`; a code the
install's `base/strings` lacks is refused; when the install is not found, a code outside the base game's 13 languages
is refused), e.g. to see a mod's texts fall back to English. The game takes its language only from `profile.lua`
(`language = { code = "ja", ... }`, next to `settings.lua` in the userdata `local` folder); no command-line option
for it was found. So, while the game is not running, the tool copies `profile.lua` to `profile.lua.tf3ctl-backup`
beside it (only when no such backup is there: the first one holds the original) and changes only that code. Putting
it back also changes only the code: the original code from the backup goes into the file as it is now, and once the
file has it, the backup is removed. The game rewrites `profile.lua` while it runs, so whatever it or the player
changed there in the meantime (the last game, other settings) stays, even when the backup was left for days. This
happens after `quit` once the game is gone, before the next `launch` / `restart` (a crashed game leaves the backup
behind; without `--lang` that start is in the original language), and by `restore-profile`; never while the game
runs. When the file or the backup does not have exactly one `language = {` block, or the code does not come out
right, the backup is kept and the command fails. `state` and `status` show `profileBackup` while a backup is there.
The backup, the change and the restore are done under a lock on `profile.lua.tf3ctl-lock` (left beside the file),
so two tf3ctl at once cannot take a changed file as the original. If `restart` fails to put the profile back or
change it after the quit, it prints the quit and `profileError` and exits 1, like `quit`: the game is then stopped.
If another tool keeps its own copy of `profile.lua`, name it in `TF3CTL_OTHER_BACKUPS`: while it exists (a folder
counts only while a file is in it), `--lang` and the restore refuse, so the copies go back in the reverse order.
Not covered: when the game ends without tf3ctl (a crash, or quit from its own menu) and is then started from Steam,
it starts in the `--lang` language; the next tf3ctl `launch` / `restart` / `quit` or `restore-profile` puts it back.

### Looking at the game

The game rewrites `crash_dump/stdout.txt` at every start, so the last run's log (after a crash, a kill or a
quit) is lost once the game starts again. `launch` and `restart` therefore copy it first to
`crash_dump/logs/stdout-<the log's time, UTC>.txt` and keep the newest 20 (the answer's `launch.keptLog`).
A game started by hand from Steam skips this: run `keep-log` before starting it.

```
python3 tools/tf3ctl.py log --grep remote_probe --tail 40   # the game's stdout.txt
python3 tools/tf3ctl.py keep-log [--list]                   # copy stdout.txt to crash_dump/logs now; list the copies
python3 tools/tf3ctl.py clean                               # remove the probe's files from the exchange folders (answer: removed, gameState)
python3 tools/tf3ctl.py entities --kind town --grep ems     # ids and names: town, line, vehicle, station, industry, warehouse
python3 tools/tf3ctl.py entities --kind warehouse           # read only: each WAREHOUSE entity with its construction, stockList, stocks and capacity
python3 tools/tf3ctl.py industry-workers [--entity 51]      # read only: capacity, sims headed there, last visitors (workers script), productivity, nearest town
python3 tools/tf3ctl.py industry-stocks [--entity 51] [--grep mine] [--all-params]  # read only: stocks (cargo, capacity, count), rules (boost), productivity, the construction's .con and params (hummer_aom_upg_*; --all-params: best with --entity)
python3 tools/tf3ctl.py window --town Emsworth --focus      # open its window and move the camera (--close-all)
python3 tools/tf3ctl.py window --line "Bus 1" --manager    # that line in the line manager, as its Manage Line button
python3 tools/tf3ctl.py frame --out shot.png [--crop 1150x170+2690+1450]   # the screen with UI, from Steam's recording
python3 tools/tf3ctl.py tool music [--close]                # base windows that open as a tool: music, calendar, notifications
python3 tools/tf3ctl.py event example_window.show --param '{"page": 2}'   # fire any react event
python3 tools/tf3ctl.py script-event example_mod.apply --id example_mod --param '{"step": 2}'   # a game script event, as a mod's button sends it
python3 tools/tf3ctl.py rename "Chesham" --entity 48064   # rename a station, line, vehicle or depot, as the game's windows do
python3 tools/tf3ctl.py camera                              # x, y, distance, angle, pitch, heightAboveTerrain
python3 tools/tf3ctl.py camera --set 1200,-800,600         # x,y[,distance[,angle[,pitch]]]; the rest stays as it is
python3 tools/tf3ctl.py camera --entity 12345              # or --focus x,y,z [--distance d]
python3 tools/tf3ctl.py build-tool --res depots/road/road_depot/road_depot.con [--template N] [--seconds 60]   # (--close)
python3 tools/tf3ctl.py build-tool --menu rail [--res ...]   # the toolbar's own menu event first (road, rail, water, ...)
python3 tools/tf3ctl.py pointer 0.5,0.47 [--px]          # the game's pointer only, as fractions of its window
```

`camera` answers the values read back after the move. Numbers are checked first: NaN, infinity, a centre beyond
1e6, a distance outside 1-1e5, an angle beyond +-2 pi or a pitch beyond +-pi/2 are refused. `--entity` checks that
the entity exists. Refused in the main menu.

**Free camera** (`camera --free`, `--eye` / `--look`, `--mouse`; not checked in a game yet). For looking where the
ordinary camera does not go, e.g. under the ground into a tunnel:

```
python3 tools/tf3ctl.py camera --free on                                  # the base's eye button: its tool on the tool stack
python3 tools/tf3ctl.py camera --free on --eye 1200,-800,-12 --look 1260,-800,-14   # switch, then place the eye
python3 tools/tf3ctl.py camera --eye 1200,-800,-12 --look 1260,-800,-14 --method focus  # move the eye only
python3 tools/tf3ctl.py camera --free off                                 # back to the ordinary camera
```

- `--free on|off` goes through the speed control (the tool stack is only there): it pushes or pops the base's
  `free_cam_options.FreeCamTool`, as the base's eye button and ESC do. A second `on` (the tool already active)
  pushes nothing. `--via toggle` calls `api.gui.camera.toggleFreeCamera()` alone instead; then the state is this
  probe's own estimate, and a toggle the estimate says is done already is not sent.
- No API sets an eye. `--eye` + `--look` become a centre (the look point), distance, angle and pitch, and are sent
  with `--method data` (`setCameraData`, no height), `focus` (`focusPosition`, with the height) or `both`
  (default, the one then the other). Which way the game turns angle and pitch is not known, so the answer reads the
  eye back: `camera.eye` (`getEye`), `camera.center` (`getCenter`), and `eyeOff`, the distance between the eye asked
  for and the one read. The camera is read at once (`cameraAtOnce`) and 0.3 s later (`camera`).
- `freeCam` in the answer: `on`, `source` (`toolStack` when the tool stack's active tool was read, else
  `estimated`), `action` (`pushed`, `popped`, `toggled`, `none`), `activeBefore` / `activeAfter`. No API reads
  whether the free camera is on; a plain `camera` answers the last estimate as `camera.freeCam`. When the stack
  read right after a push or pop disagrees with it (the stack may take it a frame later), `source` is `estimated`
  and `stackNote` says what was read.
- Do not mix the two ways: a toggle does not put the tool on the stack, so a later `--free off` (tool) finds nothing
  to pop, and ESC may not leave a free camera turned on by a toggle (not checked). `--free off --via toggle` with no
  estimate (nothing sent since the load) is refused, as it might turn the free camera on.
- On a shared game, agree with the user before `--mouse attach` (it takes the user's mouse for the free camera).
- `--mouse attach|detach`: `toggleFreeCameraMouseAttachment` when `isFreeCameraMouseAttached` says otherwise.
- The same fence as `camera --set` (it changes the game; it goes on a shared game). Not with `--set`, `--entity`, `--focus`
  or `--distance`. Refused in the main menu; without the speed control on screen `--free` is not run (answered
  after 10 s) and the eye is not placed.
- Seen in a game (2026-11-26): the free camera's eye does not go under the ground; with `--eye` below it, the eye
  stays above the ground (no frame from inside a tunnel this way).
- Not checked in a game yet: whether `setCameraData` / `focusPosition` move the free camera's eye, and the sign of
  angle and pitch.

**Cockpit** (`camera --cockpit VEHICLE`, `camera --leave-cockpit`; not checked in a game yet). For a frame from a
vehicle's driver's seat, e.g. inside a tunnel where the free camera's eye cannot go.

```
python3 tools/tf3ctl.py vehicles                       # the vehicle's entity id
python3 tools/tf3ctl.py camera --cockpit 12345         # as the vehicle window's Enter Cockpit button
python3 tools/tf3ctl.py frame --out cockpit.png
python3 tools/tf3ctl.py camera --leave-cockpit         # back (pops the same tool, as ESC)
```

- Tried once in a game (2026-11-26), not settled: for a vehicle in its depot, `--cockpit` did not give a frame
  from the driver's seat. Whether a vehicle running on its line does is not checked yet.
- Through the speed control, as `--free`: it pushes the base's `free_cam_options.FreeCamTool` with
  `cockpitCameraForEntity` (its push calls `api.gui.camera.enterFollowCameraCockpit`), and `--leave-cockpit` pops it
  (its pop calls `leaveFollowCameraCockpit`).
- The id is checked before anything is sent, and again in the speed control: an entity that does not exist (`no
  such entity`) or has no `TRANSPORT_VEHICLE` component (`not a vehicle`) is refused, since what the engine does
  with one is not known. Any company's vehicle is taken.
- Refused: a second `--cockpit` while the tool is on (leave first), `--cockpit` while the free camera is on (as
  estimated; `--free off` first), `--free on` in a cockpit, and `--leave-cockpit` when not in one (the tool not on
  the stack) or when no cockpit was entered by `--cockpit` since the load (`--free off` pops the same tool).
  `--free off` in a cockpit pops it too, and the cockpit is forgotten. In a cockpit, moving the camera (`--set`,
  `--entity`, `--focus`, `--eye`, `--distance`, `--mouse`) is refused too (`leaveCockpit first`); a bare `camera` read
  still goes.
- ESC (or the vehicle going) leaves the cockpit without the probe knowing; the next `--leave-cockpit` finds the tool
  gone, says so and forgets it. Until then the probe still thinks it is in the cockpit, so `--free on` and camera
  moves stay refused: run `--leave-cockpit` once after an ESC.
- The answer: `cockpit` (`entity`, `name`, or `leave`; `action` `pushed` / `popped` / `none`, `activeBefore` /
  `activeAfter`), `cameraBefore` / `cameraAtOnce` / `camera` (read 0.3 s later) and `followBefore` / `followAtOnce`
  / `follow` (`getFollowEntity`, nil when none), `relayed`, `seq`. When the tool stack read right after the push or
  pop disagrees with it (a stack may apply it a frame later), `cockpit.stackNote` says so; the action is taken as
  asked.
- Alone: not with any other camera option. The same fence as `camera --set`. Refused in the main menu; without
  the speed control on screen it is not run.
- Not checked in a game yet: that the push enters the cockpit, what `getFollowEntity` and `getEye` read there
  (inside a tunnel), that leaving brings the camera back, what ESC leaves behind, and what a vehicle in a depot
  (which passes the check) does.

`build-tool` opens the construction menu's placing tool for one construction, with two base events sent through
the speed control one after the other (1.5 s apart, so the menu is open before the next one):
`setMenuFilter` with the construction's tag (`resName`, or `resName@N` with `--template`), so the menu lists only
it, then `constructionMenuSelectTabForConstruction`, which opens its tab and picks the first item. Undoing it:

- the mod itself clears the filter `--seconds` after (default 60, at most 600), so a tool that died midway does
  not leave the menu showing one building;
- `build-tool --close` clears it at once;
- loading a game or quitting also clears it (the filter is GUI state; it is not saved).

The resName must exist (`api.res.constructionRep`). A construction not available in the current year is not
listed, and module tabs (dynamic) are not covered.

**Seen in game (2026-11-18): the filter and the select alone did not open the tool** (the road depot: the log said
no construction menu entry was found, and the filtered menu was empty). What did work is the toolbar's own event:
`--menu rail` sends `openRail` (as the rail button does), which opens the rail menu with its first item, a
station, as the placing tool. `--menu` alone sends only that event, with no filter to clear. With `--res` too, the
filter and the select follow it 1.5 s apart; whether that then picks the given construction is not checked yet.

The placement preview and its tooltip only appear when there is a proposal under the mouse, so the game's pointer
has to be over the 3D view: `pointer FX,FY` puts it there without a person. It is off unless the configuration
file has `"pointer": true` (see "Configuration file"); without it the command is refused (exit 4). Linux only (X11). It sends the game window synthetic
X11 `EnterNotify` and `MotionNotify` events (through libX11 with ctypes; TF3 runs under XWayland): the game's hover
and its drawn cursor move, the real pointer does not. It never sends a button or key event. For a cover shot:
`camera --set` to the place, `build-tool --menu rail`, `pointer 0.5,0.47`, then `frame`; reload the save (unsaved)
to put the menu away. With the company's money at 0 the tooltip says "not enough money" instead of the cost.

The events go into the same queue as `window`, `event` and `tool` (see `event` below), so nothing is overwritten;
one of those sent within the 1.5 s gap fires between the build tool's events, which may close its menu. Wait for
`build-tool` to finish before sending them.

### Vehicles, money and lines

```
python3 tools/tf3ctl.py depots [--grep bus]
python3 tools/tf3ctl.py vehicles [--line 21]
python3 tools/tf3ctl.py vehicles --entity 601,602 --state [--since 120000]
python3 tools/tf3ctl.py vehicles --entity 601 --state --at-terminal --every 2 --count 300   # JSON Lines with gameTime
python3 tools/tf3ctl.py persons --vehicle 601 [--limit 200] [--every 5 --count 120]   # or --line 21
python3 tools/tf3ctl.py models [--grep trillium] [--carrier water] [--limit 200]
python3 tools/tf3ctl.py models --mu [shinkansen]   # read only: the multiple units (.mu.lua) and the names buy takes
python3 tools/tf3ctl.py buy --model bus_1900 --depot 301 [--line 21] [--count 2] [--via gui|cmd]
python3 tools/tf3ctl.py buy --model shinkansen_0s.mu.lua --depot 302 [--line 21] [--count 2]   # a multiple unit
python3 tools/tf3ctl.py buy --parts 4240,4396,4396,4396 --depot 302 [--line 21] [--count 2]   # a train of parts, in order
python3 tools/tf3ctl.py duplicate --vehicle 601 [--depot D] [--line L]
python3 tools/tf3ctl.py replace --vehicle 601 --model bus_1920
python3 tools/tf3ctl.py sell --vehicle 601
python3 tools/tf3ctl.py money --set 10000000 | --add -5000
python3 tools/tf3ctl.py stations [--name cent] [--near 11 --radius 800]
python3 tools/tf3ctl.py stations --catchment 47   # what a station (or group) reaches: town buildings, industries
python3 tools/tf3ctl.py stations --catchment 47 --paths 5   # and why: circles, nearest houses, walking
python3 tools/tf3ctl.py lines [--name probe]
python3 tools/tf3ctl.py lines --problems [--line 23]   # path problems, platform modes, the line's mode union
python3 tools/tf3ctl.py line create --stops Central,42 [--name "[probe] A"] [--cargo coal] [--via gui|cmd]
python3 tools/tf3ctl.py line update 21 [--stops 41,42,43] [--name N] [--cargo C]
python3 tools/tf3ctl.py line create --stops 47,48 --terminals 0:2,0:1 [--load-mode all,available]
python3 tools/tf3ctl.py line update 23 [--terminals 0:2,0:1] [--load-mode any]
python3 tools/tf3ctl.py line update 23 --force-unload 0,1   # per stop: unload into a full input stock too
python3 tools/tf3ctl.py line delete 21 [--sell-vehicles]
```

Vehicle answers carry the balance before and after, what was spent, the store price of each part
(`metadata.cost`, read before sending and again when answering), every part's `purchaseTime` and the vehicle's
depreciated value: enough to check a mod that changes vehicle prices. Run them paused, or fares and running costs
end up in the difference too (a `warning` says so when game time moved).

### Track and roads between two ends (`connect`)

```
python3 tools/tf3ctl.py connect --from 5123 --to Harbour                 # plan it and dry-run it; nothing is built
python3 tools/tf3ctl.py connect --from 5123 --to 5200 --build            # build it
python3 tools/tf3ctl.py connect --from 801 --to 802 --road [--template ::/infrastructure/street/country/country_old_medium.street_template]
python3 tools/tf3ctl.py connect --from A --to B [--track standard|high_speed|simple|<template> --electric]
    [--slope 3 --radius 250] [--no-bridges] [--no-tunnels] [--build [--clear]] [--timeout 300]
```

`connect` needs the Track Connector mod (on mod.io), enabled for the save (its game script
joins a save when the save is loaded with it). The probe loads that mod's planner and proposal modules at run
time and sends its game script the events its own tool sends; nothing of that mod is shipped here. The rest (finding
the ends, the map the planner works on, turning its result into the route record the game script takes, reading the
outcome) is the probe's own code, written against those modules' functions and the game script's events and state.
Without the mod, `connect` answers with an error saying so, and every other command works as before.

- Ends (`--from`, `--to`): a free end's node id (a node with exactly one track piece and no road; with `--road`, one
  road piece and no track), or a station group, a station or a station's construction (by id, or a part of a
  station group's name). A station stands for its free platform ends; the pair of ends that face each other best is
  taken. A depot's entity id (as `depots` lists it) stands for its construction's free ends, its frozen nodes left
  out (`getConstructionEntityForDepot`): one is the end; two or more are named and refused (give one node); none
  is refused (its track may be joined to a line already: `depots` lists `joinedEnds`).
- Defaults are Track Connector's default settings: tracks 2.5 % and 300 m curves, roads 6 % and 100 m (a road type that states a
  steepest grade it may be built at lowers a steeper slope to that); bridges and tunnels on. A road without `--template` gets the start road's own type and lanes,
  as Track Connector's road tool does, unless that type is a construction's own entrance road (`street/constructions/`,
  as industries, stations and depots have; not in the player's road menu) or cannot be built in the game's year (its
  `availability`): then it gets the first of the base game's medium and small country roads (new, old) that can be
  built that year, without the start road's lanes, and a note says so.
- A road type given with `--template` that is such an entrance road, or that cannot be built in the game's year, is
  refused before anything is sent. A track type out of its years only gets a note (whether the game refuses one from a
  script is not known). The answer has the game's `year`.
- Without `--build` the answer is the plan and the dry run: `route` (`points`, `pieces`, `pieceKinds`, `length`,
  `straight`, `bridge`, `tunnel` in metres, `steepestPercent`, `maxCut`, `maxFill`), `plan` (seconds, frames, the
  longest frame, search steps, what the map read found), `preview` (Track Connector's verdict: `ok`, `short`,
  `summary`), `estimate` (`cost`, `errors`, `problem`, `blockers`; `clear`, `clearCost`, `clearCount` when it can be
  built once town buildings go), `buildable`, the `settings` sent, `from` / `to` (node, position, the station's free
  ends). `ok` is `buildable`; `error` says why not. A refusal without a cost (the game's "Not buildable" at $0) means
  the game refused the route before pricing it; a note says so, and Track Connector logs the refused pieces a few
  seconds later.
- With `--build`, when the dry run allows it (or `--clear` and the town buildings in the way can go), the route is
  built by Track Connector's game script. `build` then has Track Connector's outcome (`tc`), `balanceBefore`,
  `balanceAfter`, `spent` (the balance difference, so a cost another mod adds after the build is in it),
  `estimatedCost`, `beyondEstimate`, `newEdges` / `newNodes` (pieces and nodes along the route that were not there
  before) and `joined` (both ends now carry the new piece). Track Connector refuses a build the company cannot pay
  for. Run it paused: otherwise fares and running costs are in `spent` too (`warning`).
- First the land along the way is read (a few blocks per frame), then the route is planned. That takes seconds to
  minutes; the tool prints the progress on stderr and waits `--timeout` (default 120 s)
  plus 30 s. One `connect` at a time.
- Track Connector keeps one state for everyone: a player using its tool while a `connect` runs, or the other way
  round, overwrites the picked ends and the route. `connect` checks that the state still shows its own ends and
  route, before and after a build, and ends with an error otherwise. The settings it sends stay in that state: Track Connector's track tool
  starts from them next time (its road tool does not read the settings in the state).
- Removing Track Connector from a save later: its `severityRemove` is Warning. What was built is ordinary track or
  road of the game's own types (a type from another mod, given with `--track` / `--template`, needs that mod), so it
  stays. Track Connector's game script state stays in the save.

### One construction on the map (`build`)

```
python3 tools/tf3ctl.py build --res road_bridge_ramp::/road_bridge_ramp/ramp.con --at 1200,800        # on the terrain
python3 tools/tf3ctl.py build --res road_bridge_ramp::/road_bridge_ramp/ramp.con --at=-300,450,82 --angle 1.5708 \
    --params '{"rbr_height": 8, "rbr_length": 120}' [--name "Ramp A"] [--seed 3] [--dry-run]
python3 tools/tf3ctl.py build --remove 51234[,51240]      # take away constructions the probe built
python3 tools/tf3ctl.py build --remove-all                # all it built since this load
python3 tools/tf3ctl.py build --res <resName> --at 2600,3400,20 --dry-run --engine-check --collision-detail   # the whole ProposalData
```

**Meant for test saves** (not checked). `build` puts one construction (a `.con`: a depot, a station, an asset, an industry, another
mod's construction) at a point, with no click and no key: a `SimpleProposal` with one `ConstructionEntity` goes to
the engine as `api.cmd.makeWorldBuildProposalCmd` from the probe's GUI script, the way a mod's own tool builds. The
engine checks it as it checks a player's build (collisions, terrain, money); a refused build is not built
(`ignoreErrors` is off), and nothing of the player's or of a town is knocked down for it.

- `--res`: the construction's resource name. A mod's `content/<dir>/x.con.lua` is `<modId>::/<dir>/x.con`; a base
  game one starts with `::/` (`depots/...con.lua` is also tried as `::/depots/...con`). A name the game does not know
  is refused before anything is sent, with up to 12 names like it (the same file name, or the same mod's).
- `--at x,y[,z]` in metres (a negative x: `--at=-300,450`). Without z the terrain's height there is used
  (`api.engine.terrain.getHeightAt`); the construction's own terrain alignment then levels or cuts the ground, as
  when a player places it. Under water that height is the bottom, not the surface: **give z for a construction on
  water** (a shipyard, a harbour). `--angle`: radians about the vertical.
- `--params`: a JSON object laid over the construction's own defaults (each param's `numbers[defaultIndex]`, as the
  game's construction menu starts them). The values are the params' values, not indexes into their lists: a param
  with `numbers` takes one of its numbers (`"rbr_height": 8` for 8 m), a param without `numbers` takes its index
  (that is its value). `seed` is 1 unless given (`--seed`, or in `--params`), so the same placement looks the
  same each time. The probe adds `remote_probe_build = 1` to the params, its mark (see `--remove`); the
  construction's updateFn does not know the key and leaves it alone.
- The answer: `entity` (the new construction), `construction` (`fileName`, `name`, `depots`, `stations`,
  `industries`, `stockLists`: the stock lists under it, `entity` / `kind` / `stockList`, e.g. a warehouse's
  WAREHOUSE subconstruction, and `ends`: the free ends of its own road or track pieces with their positions, candidates for
  `connect --from`; and `connectable`: where a `road` can join it, see `road`), `cost` (the engine's), `balanceBefore` / `balanceAfter` / `spent`, `errors`, `warnings`,
  `collisions` (ids in the way), `params` as sent, `at` (with the z used, `zFrom`). A refusal is `ok: false` with
  the engine's messages in `error`.
- The reason of a refusal (`build` and `road`, built or a dry run's engine check): the engine's
  `errorState.messages` (ProposalData, `type.d.tl`), else its `infos` or `warnings` (named so), else
  `no message (...)` with the fields read in `errorStateRead` (e.g. `resultProposalData.errorState: critical true,
  messages 0, warnings 0, infos 0`, or `errorState: none`). A build or a road refused with no message asks the engine about
  the same proposal again (`makeProposalData`, both contexts, nothing sent) and takes its message (`recheck`;
  `recheckNote` when that says buildable). tf3ctl then adds the game log's `ProposalData error: ...` lines written
  while the command ran (`proposalLog`; the Simulation Thread writes them) and, when the answer had no message,
  puts their text in `error` (`errorFrom: "game log"`). Measured 2026-11-23: a construction placed over water at
  the map's edge was refused with no message in the callback, while the log said `ProposalData error: 陸上に配置`
  ("place on land"); collisions (`衝突`) did come with their message. Another mod's proposal in the same seconds
  may write a line too (`proposalLogNote`).
- `--dry-run --engine-check` asks the engine about the same proposal a build sends, building nothing
  (`makeProposalData`, as `road`'s; it counts as changing the game): `buildable`, `verdict`, `errors`,
  `collisions` with `hits`, `cost`, and `footprint`: the box the construction takes there (the engine's
  `toAddData` bounding volume less the point: `x0`, `y0`, `x1`, `y1`, `height`, axis aligned in the world).
  `fit` takes its box from it.
- `--dry-run --engine-check` asks the engine in two contexts: the proposal alone (the engine's own context, the
  form known to work on the GUI thread) and the proposal with the build's Context (player, `gatherFields`,
  `gatherBuildings`, `cleanupStreetGraph` as the build sends them). The verdict is the build's context's, unless
  only the engine's own refuses (the stricter is taken); `engineCheck` names the form, `engineContexts` has both
  (`own`, `build`: each `verdict`, `critical`, `errors`, `warnings`, `infos`, `collisions` count, `cost`, or
  `raised` when that form raised), and when they differ `contextsDisagree: true` with `contextsNote`. Why: the
  engine's own context gathered fields where the build collided, and said buildable on water where the build was
  refused (2026-11-23). Whether the Context form judges as the build does on the GUI thread is **not checked in a
  game yet**; when it raises, the answer is the engine's own context's as before (`engineContext`, `caution`).
- `errorState.infos` with `critical` not set count as a refusal in `--dry-run --engine-check` (`build` and `road`,
  and so in `fit`'s checks): `buildable: false`, `verdict: "refused"`, `infosRefusal: true`, and `error` says the
  infos' text with `(errorState.infos, critical not set: ...)`; `critical` is left out (the engine did not set it). It goes by
  the field, not its words (they change with the game's language). Measured 2026-11-23: a road depot placed over
  water was `critical false` in both contexts with infos `陸上に配置` ("place on land") and 6 collisions, and the
  build was refused all the same (its `errorState` the same, the log `ProposalData error: 陸上に配置`); an earlier
  run had `海岸線に配置` ("place on the coastline") the same way. Infos that do not refuse a build are not seen yet: if
  one turns up, the check says refused where the build would go. `fit` also skips a place whose check is buildable
  with infos (an older mod's answer).
- `errorState.messages` (the check's `errors`) with `critical` not set count as a refusal in the same way:
  `buildable: false`, `verdict: "refused"`, `errorsRefusal: true`, and `error` says the messages with
  `(errorState.messages, critical not set: ...)`; `critical` is left out. Why: a build is sent without ignoreErrors
  (all but `road --ignore-errors`), and the engine builds past non-critical errors only with it. Measured
  2026-11-26: a road depot over a road's node and a piece just built was `critical false` with messages `衝突`
  ("collision") in the check, and the build was refused `衝突` twice; before this the check, and `fit`, said
  `buildable` there. `fit` also skips a place whose check is buildable with messages (an older mod's answer). So
  `road --ignore-errors --dry-run` over such errors answers `ok: false` (its verdict is the unforced one), and a
  refused build's answer keeps `errorsRefusal`. The verdict is still the stricter of the two contexts, so a road's
  dry run with `--remove-buildings` may be refused where only the engine's own context (no buildings taken) has
  such messages (`build` takes `--join-streets` and `--remove-buildings` only without `--dry-run`). Checked in a
  game (2026-11-26, 1.1.1): that depot's place was refused `衝突` with `errorsRefusal` in both contexts, `fit` passed
  it over and its next place was built; a road over a construction was refused in the dry run and the real build
  alike, and built with `--ignore-errors`; a road through town houses with `--remove-buildings` was refused `衝突`
  in the dry run and the real build alike (no over-refusal seen).
- `--collision-detail` (`build` and `road`; with a build, or with `--dry-run --engine-check`; off by default, the
  answer grows): the engine's whole `ProposalData` copied out into `collisionDetail`, field by field as the game's
  types name them (`api/tealdef/api/type.d.tl` `ProposalData`): `collisionInfo` (`collisionEntities[].entity`,
  `autoRemovalEntity2models`, `buildingEntities`, `removableModules`), `errorState`, `old2new`, `toAddData`
  (`boundingVolume.bbox` as `x0`..`z1`, `subconstructionDatas`), `parallelProposal`, `terrainPreviewHeightMod*`,
  `entity2tn` (each network's list lengths only), `tpNetLinkProposal`, `costs`. Maps come as `[{key, value}]`
  (their keys are entity ids). `from` says which ProposalData (`resultProposalData` of the build's callback, or
  the check's form). A field that raises is in `unread` with its error, one that reads nil in `absent`; lists
  longer than 40 items, nesting deeper than 10 and more than 4000 values are cut and named in `truncated` /
  `valuesCut`; keys the types leave out are in `unlisted` (a table's own keys, a userdata's metatable keys) and a
  few guessed names that read something on the collision records in `guessed`. With hits, `overlaps` says how
  each box in the way meets the proposal's own (`build`: the new construction's box; `road`: the piece's ends,
  no width): `overlap` per axis as `[lo, hi]`, or `gap` in metres, `meet`, and `noZ` when a height is unknown.
  The boxes are axis aligned: a T pier's box runs from its foot to its beam, so `meet` says the boxes meet, not
  which model does. With the option a dry run that is buildable but names collisions also gets `hits`, and a
  forced `road --ignore-errors` has the unforced check's detail in `unforced.collisionDetail`. Without the option
  the answers are as before. The game's types give `CollisionInfo.EntityData`
  only an `entity`: which part of the proposal collides, and at what height, is not in them; what the engine
  really hands back is **not checked in a game yet** (written 2026-11-24).
- `--dry-run` alone builds nothing and does **not** ask the engine (`road --dry-run --engine-check` does: `makeProposalData` takes a
  `SimpleProposal` on the GUI thread, though `engine/util.d.tl:939` types it for a `Proposal`; a construction's is
  not asked yet). The probe checks the name, the params it
  would send and the height, and lists the constructions within 30 m of the point (`near`, a rough look by their
  boxes). The answer has `checked: false` and no `buildable`: whether the engine takes it (collisions, terrain,
  money) is known only from a build.
- `--remove` takes away only constructions the probe built: one built since this load, if the engine still has
  the same file at the same place under that id (an id the engine gave again to something else, after ours went
  by hand or unseen, is refused); or, after a load, one whose name starts with `probe-build` (the default name,
  `probe-build N`) **and** whose params carry the probe's mark. A construction given its own `--name` can be
  removed only in the load that built it. One id that does not qualify refuses the whole command. `--remove-all`
  takes what this load built and still stands as built; the rest is dropped from its list unremoved and named in
  `forgotten`.
- No answer from the engine in 30 s: a build is then looked for by its name (each gets its own, `probe-build N`)
  and file within 60 m of the point, and if found answered as built (`why` says so). Otherwise the error names
  what to look for: if it shows up later, it carries that name and the mark, so `build --remove <id>` takes it.
- The engine can answer success and build nothing (measured 2026-11-22: a harbour whose own script failed its check;
  the log says `Error during construction update`). A build is ok only when its construction is read back (among
  the result's entities, or by its name near the point); otherwise `ok: false`, `error` says why, and tf3ctl exits
  with 1 and adds the game log's Main Thread errors written while the command ran (`logErrors`, the first 10). A
  construction that stands but cost nothing (cost and spent 0: a no-costs mod) is ok with a line in `warnings`.
- A refusal for a collision also names what is in the way: `hits`, one entry per id in `collisions`, as `around`
  gives it (`kind`, `name`, the town of a house, `x` / `y`, `box`, `sizeX` / `sizeY`, `dist` from `--at`; for a
  construction its `mouths`). An id the engine no longer has is `kind: "gone"`.
- `construction.at` is where it stands and its turn (`angle`, from its transf); each of its `ends` and
  `connectable` entries has `local` (`dx`, `dy`, `dz`: the point in the construction's own frame, dx along its x
  axis), so where its road leaves it is known wherever it is put. A `mouth` has `joined` (true when a piece that is
  not one of the construction's frozen ones meets it: a road joined to it, or its own free arms) and
  `joinedPieces`. `joins` (after a build): per road mouth its `node`, `wasThere` (the node was a road's before the
  build: the construction took it) and `nodesHere` (other road nodes within 0.5 m: a node beside it, not one with
  it). The nodes "there before" are those of the road pieces within 150 m of `--at`.
- `--remove-buildings`: the Context's `gatherBuildings` on, so the town buildings in the way go, as with the
  player's tools; `buildingsInWay` lists those the engine names (`CollisionInfo.buildingEntities`).
  `--join-streets`: the Context's `cleanupStreetGraph` on, to see whether a road end put right on an old road node
  becomes that node (`joins`). Meant for test saves (they change the game; not checked), and not with `--dry-run` (refused: a dry run
  asks the engine nothing). **Not checked in a game yet** (written
  2026-11-23): what the engine does with either; the answer's `contextNote` says so.
- It changes the game (as `line` and `connect`), so other clients get the usual warning; one build at a time is
  enough (each waits up to 30 s for the engine's answer).
- **Not checked in game yet** (written 2026-11-22): in particular whether the engine takes the default params, the
  mark, the name and `autoFillSlots` as sent, whether `ends` and the mark read back, and the dry run's `near`.

#### A modular construction (a harbour), an industry, and the water (`water`)

```
python3 tools/tf3ctl.py water --at 1500,-300                     # read only: the level, water or land, the height
python3 tools/tf3ctl.py water --grid 1000,-800,2000,200,50       # at most 400 points: rows of ~ (water) and . (land)
python3 tools/tf3ctl.py build --res ::/stations/water/harbor_modular.con --at 1500,-300,5 --dry-run \
    --params '{"modules": {"120001": {"name": "<module resName>"}, "120002": {"name": "<module resName>", "variant": 1}}}'
python3 tools/tf3ctl.py build --res <industry resName> --at 800,600 --no-owner   # no company's (an industry)
```

- `params.modules` is `{slot id: {name, variant, metadata, updateScript}}`, as a modular construction's updateFn
  reads it (`construction_util_serialized.d.tl`, `ModuleUpdateFnParams.modules : {integer : Module}`). A JSON
  object's keys are text; the probe makes each `"120001"` the whole number 120001 before sending, since a module
  under a text key would sit on no slot. `variant` is 0 unless given. Slot ids depend on the construction (its
  updateFn's slots); the probe does not work them out.
- With modules given, `autoFillSlots` is off (only the modules given go on), as AoM's strawberry farm does it.
  Without `params.modules` nothing changes: `autoFillSlots` stays on.
- Each module's `name` is looked up with `api.res.moduleRep.find` first; one the game does not know refuses the
  whole command before anything is sent, with names like it (the same file name, or the same folder's).
- A module without `metadata` or `updateScript` gets the module's own from `moduleRep.get` (its desc's values, as
  they are), so an engine that fills them itself gets the same. `--no-fill-modules` sends each module as given
  (a mod's toll station sends only `name` and `variant`; one sent without `metadata` is named in
  `moduleWarnings`). With filling on, a module whose metadata is neither given nor readable (moduleRep.get fails,
  or an engine map without `asTable`) refuses the whole command: a harbour's module scripts read
  `mod.metadata.platform` unchecked. An empty `modules` is refused. The answer's `params.modules` lists slot, name, variant,
  whether metadata and updateScript went, and what was `filled`.
- After a build, a construction with stations (a harbour) has `terminals` (all its stations' terminals,
  `STATION.terminals`) and `stationTerminals`; 0 comes with a `warning` that the modules may not be on their slots.
- `--no-owner` builds with `playerEntity` -1, no company's, as AoM builds its industries; by default it is the
  company's. (`--owner`, before the command, names the client, as for every command.)
- `water` reads only (no warning to others): `waterLevel` (the world's `TERRAIN.waterLevel`) and per point
  `onWater` (`api.engine.terrain.isOnWater`), `height` (`getHeightAt`, the bottom under water) and `depth` (the
  level minus the height, on water). `--grid x0,y0,x1,y1,step` takes points every step metres in the box, at
  most 400 (step at least 0.1 m), and adds `rows` (one per y from y0 up, each from x0: `~` water, `.` land, `?` not read) and the counts
  `water` / `land`. isOnWater is asked only where `isValidCoordinate` says the point is on the map: off it
  `onWater` is null, `offMap` true (`?` in the rows). The `build --dry-run` answer has `waterLevel` and `onWater` at the point too. For a construction
  on water, give z (the level from `water`).
- **Not checked in game yet** (written 2026-11-22): whether the harbour's modules go on their slots as sent, the
  terminal count, the filled metadata, `--no-owner`, and `water`'s values.

### One straight road (`road`)

```
python3 tools/tf3ctl.py road --from 1500,-300 --to 1620,-300 [--type town_new_small] [--snap 5] [--dry-run]
python3 tools/tf3ctl.py road --from 1500,-300 --to 1620,-300 --dry-run --engine-check   # asks the engine (changes the game)
python3 tools/tf3ctl.py road --from 1500,-300 --to 1620,-260 --align-to-edge from [--align-edge 9010] [--tangent-to 1,0]
python3 tools/tf3ctl.py road --from 2564,2400,110 --to 2636,2400,110 --snap 1 --bridge concrete [--dry-run --engine-check]
python3 tools/tf3ctl.py road --from 0,500 --to 0,700 --edge-decoration alley:left   # trees on one side
python3 tools/tf3ctl.py road --from-node 4077 [--from 1504.5,-300] --to 1620,-300 [--dry-run]   # join node 4077
python3 tools/tf3ctl.py road --inspect-node 4077     # read only: what road reads of one node
python3 tools/tf3ctl.py lights --node 4077 --off [--dry-run]   # test saves only (checked): a junction's light off
python3 tools/tf3ctl.py stop --remove 31660 [--dry-run [--engine-check]]   # test saves only (checked): a road stop off (see `stop --remove`)
python3 tools/tf3ctl.py lanes --edge 9010            # read only: a piece's lanes (see "A road's lanes")
python3 tools/tf3ctl.py strips --edge 9010           # read only: the parallel strips a track is in (see "Parallel strips")
```

- Builds one straight road piece between two points (x,y[,z], metres; no z: the terrain's height), with no click:
  a `SimpleStreetProposal` (one new edge and its new nodes, numbered down from -1, as `type.d.tl` describes it)
  sent as `api.cmd.makeWorldBuildProposalCmd`, the way `build` sends a construction (the same context: nothing
  knocked down, errors not ignored). Changes the game: meant for test saves (not checked, except
  `--ignore-errors`).
- `--bridge RES` builds the piece as a bridge of that type: a bridge type's resName as `api.res.bridgeTypeRep`
  knows it (a mod's: `<modId>::/infrastructure/bridge/<name>.bridge`), or a base bridge's file name (`concrete` is
  `::/infrastructure/bridge/concrete.bridge`). The piece goes with its edge type `BRIDGE` and `typeIndex` the
  type's id (`bridgeTypeRep.find`), as the game's own bridge pieces hold it (`BaseEdge.type` / `typeIndex`). The
  player's road tool picks the bridge type itself, so the engine is taken not to turn a proposal's plain piece into
  a bridge by its height (not checked in a game); both are set here. A type the game does not know is refused with some of the names there; one whose
  carriers read without `ROAD` is refused; nothing is sent either way (dry runs too). The answer's `bridge`: `name`,
  `id`, `carriers`, `carriesRoad` (or `carriersNote` when they do not read), `availability` / `available` (said, not
  refused), and after a build `built` (the new piece's edge type and `typeIndex` read back, `asSent`). A piece in the
  air takes its ends' heights from `--from` / `--to` (x,y,z), or joins a road node there (`--snap`, measured in three
  dimensions). Without `--bridge` the piece is plain (`NORMAL`, `typeIndex` -1), as before. Not checked in a game yet
  (pillars, abutments, a bridge low over the ground): look at it.
- `--edge-decoration RES[:SIDE]` (written 2026-12-01, **not checked in a game yet**) puts edge decorations on the
  piece (trees along a road: `alley`), given at most 8 times (`both` counts once): an edge decoration's resName as
  `api.res.edgeDecorationRep` knows it (`::/infrastructure/edge_addons/alley.edge`, a mod's
  `<modId>::/infrastructure/edge_addons/<name>.edge`), or a base one's file name (`alley`, `barrier_a`), then
  `:left`, `:right` or `:both` (no side: both). `none` alone sends an empty list in place of
  what the piece's record holds; whether that keeps the street type's own off (`town_new_medium_trees` has alley on
  both sides) is not checked: the engine may add them to an empty list as to a piece sent without the field. Each is sent in the piece's
  `BaseEdge.edgeDecorations` as `{ id, flag }` (`engine.d.tl`: `edgeDecorations : {{integer, boolean}}`; the id from
  `edgeDecorationRep.find`), both sides as two entries. Without `--edge-decoration` the field is not set: the piece
  is sent as before. Not with `--bridge` (not looked at on a bridge; alley's `incompatibleTags` include `bridge`); road only (not
  `track`). A name the game does not know is refused with the names there; nothing is sent (dry runs too). One out
  of its years (alley: from 1940) is sent and said (`available: false`, `availabilityNote`), not refused. The
  answer's `edgeDecorations` (always there): `given`, `templateDefaults` (the street type's
  `defaultEdgeDecorations`: `name`, `flag`, `side`, or `"unread"`), `sent` (`name`, `id`, `side`, `flag`,
  `availability`, `available`), and after a build `built` (the new piece's `edgeDecorations` read back: `id`,
  `name`, `flag`, `side`; `"unread"` when they do not read) and `asSent`; `note` says what is not checked.
  **Not checked in a game yet** [guess]: which side `true` is (taken here as left, looking from the from end to the
  to end; read `built` and look at the piece, and if the trees stand on the other side, `left` and `right` are the
  other way round); whether the engine takes the list from a script's proposal at all (`asSent: false` says it did
  not keep it); whether a piece sent without the field gets its street type's defaults (`built` without
  `--edge-decoration` tells); whether `requiredTags` / `incompatibleTags` (alley wants a sidewalk, and goes with no other
  `decorated` one, such as `barrier_a`) are checked by the engine, and whether a proposal against them is refused
  or asserts (first try a road with a sidewalk, in a test save, with `--dry-run --engine-check`); whether the sides
  turn round with the piece when the engine lays it the other way (`built` then names node0 and node1 swapped).
- `--from-node ID` / `--to-node ID` (written 2026-11-26): join that end to an existing road node by its entity id
  (as `road --inspect-node` and `lanes` give them), as it is, never a snap; alone, the end is the node's own point
  (`--from` / `--to` may then be left out). With `--from` / `--to` as well, the piece's end is that point while it
  still joins the node: the edge's `node0` is the node and its `position0` the point (`node1` / `position1` for the
  to end), as a player's narrow road joined beside a wide one's lanes was read (`position0` 4.5 m off `node0`).
  No z: the node's height. A point further than 12 m from its node on the map is refused with nothing sent (dry
  runs too); the same node at both ends is refused. The answer's `from` / `to` then give `position` (the point,
  `zFrom` `given` or `node`) and `endOffset` (point less node: `x`, `y`, `z`, `flat` on the map, `length`), and
  `offsetNote` says it. The piece's length and tangents are taken between the points. **Checked in a game
  (2026-11-26):** one piece with its end 4.5 to 6.25 m beside a four-lane road's end node was built (two-way
  two-lane and one-way roads); a second such piece at the same node was refused ("cannot be built", critical,
  nothing in `collisionEntities`), in one proposal or after the first, also as a dry run with `--ignore-errors`. A
  second piece out of the node's own point was built beside it, and `reach --mode drive` found the way out and
  back through the two (against the one-way pieces: none). **Not checked yet** [guess]: how far the engine
  takes, and which way the offset should run against the lanes; try it with `--dry-run --engine-check` first. The
  same in `--batch` pieces.
- An end within `--snap` metres (default 5, at most 20, 0: never; measured in three dimensions, so a bridge's
  node above the point is not taken) of an end of a road piece is that node, so the piece joins the road there.
  The pieces near the point are found in the octree (`api.engine.util.octree.findEntitiesInCircle` with
  BASE_EDGE, else the octree system's box), roads only (`roadType` STREET; one whose type does not read is left
  out), and their `node0` / `node1` taken; no track node is asked about. The pieces are looked for 25 m beyond
  `--snap` (a town road's seam node was missed from right on it with a snap of 3 m: the octree met neither piece
  near the node); only their ends within `--snap` count. An end that becomes a new node says why in `snapNote`
  (the nearest road node beyond `--snap` and its distance, or that no road piece was met). The pieces at the joined node are then
  read from the street system (`streetSystem.getNodeStreetSegments`; the answer's `piecesFrom: "streetSystem"`),
  and only when that is not there or raises from the octree within 1 m (`"octree"`): at an industry's T the
  octree met none of them. Otherwise the end is a new node; a new node right on an old one (within 0.1 m: with
  `--snap 0`) is refused before sending, as the engine refuses the whole proposal (Construction Not Possible).
- A construction's road: the `build` answer's `construction.connectable` lists where a road (or a track:
  `track: true`, e.g. a rail depot's, for `connect`) can join it, each with `node`, `x` / `y` / `z`, `track`,
  `edges` (pieces of its kind there) and, for a road node, `nodeConfig`: `kind: "mouth"`, the open end of
  a frozen piece (a node of its `frozenEdges` not among its `frozenNodes`; an industry's road stub ends there in
  a T with two free arms), and `kind: "arm"`, the far end of a free piece leaving a mouth (`from`: the mouth,
  `via`: the piece). `ends` (the frozen pieces' ends) does not show the arms. A node that is the construction's
  (`streetConnectorSystem.getConstructionEntityForNode` 0 or more, or a frozen edge of a construction there), a
  station's, depot's or industry's mouth, is joined as a town node is: its junction set-up is taken off and remade
  with its old connections and the new piece's (below). Where its old connections are empty and two or more
  pieces already meet there (an industry's T), the connections among those pieces are written too. The end gets
  `construction`, `constructionFile`, `pieces` and `laneRules`, the answer a `caution`. Earlier versions left such
  a node's set-up as it was (`nodeConfigKept: true`, no longer answered): a bus terminal's mouth joined that way
  kept no lane connections, showed a no-entry sign, and no vehicle could be put on a line through it. Checked in
  a game (2026-11-26) at two bus terminals' mouths and a road depot's: the engine built the pieces with no
  errors (dry run with `--engine-check` too), a mouth read afterwards had four lane connections (from the lanes
  coming in to those going out, none to a sidewalk), and a line between the two terminals had no `noPath`, took
  a bus and was run through both stops. Not checked in a game: an industry's mouth (the T), a construction
  upgraded or replaced afterwards, and whether pedestrians walk there. A construction's frozen node (the stub's
  inner end) is refused before sending, dry run
  too, and so is a node of a construction whose `CONSTRUCTION` does not read.
- Junction set-ups (`BaseNodeConfig`, sent as `nodeConfigsToAdd` / `nodeConfigsToRemove`): each new node gets
  one (a dead end: no lane connections), and a joined node keeps its own connections and gets the new piece's:
  between the new piece and each other piece there, straight on lane for lane where the node then has two
  pieces of the same lane count, else every arriving road (tram) lane to every leaving road (tram) lane. Lanes
  are numbered over all of a piece's `laneConfigs`, sidewalks too, from the node outwards. So pieces of this
  command can be chained and branched. The answer's `newNodeConfigs` reads the new nodes' set-ups back,
  `nodeConfigs` counts those sent, an end's `laneRules` the connections added there. Refused before anything is
  sent: a joined node with traffic lights, one whose own connections number lanes otherwise, and lanes or a
  set-up that cannot be read (all of these by the dry run too), or a set-up record that cannot be made (only a
  build finds that).
- A node without a set-up (a road a script built without them, as this command did before 2026-11-23) is never
  joined: the next nearest node within `--snap` is (`passedOver` names the ones left out), and with none the
  command is refused before anything is sent. The game died right after a piece was joined to such a node that
  had two pieces (twice, 2026-11-22 23:46 and 11-23 01:03 JST, both `Engine.h:322 GetComponentDataIndex`, BaseNodeConfig). At a node with a set-up the third piece made a T junction and the game went on. When whether a node has one
  cannot be read, the command is refused too (dry run included).
- `--type` is a street template's resName, or a base road's file name (`town_new_small`, `country_old_medium`)
  looked for under the base's town, country and highway roads; a track type, or one not to be had in the game's
  year, is refused. The default is the base medium town road of the year (old until 1940, new from then). The
  piece gets the template's `laneConfigs` and `streetStyle`, type NORMAL (`typeIndex` -1: no bridge or tunnel) and
  the company's `PlayerOwned`; both tangents are the chord (a straight piece) unless a way is given (next).
- A curved piece: `--tangent-from DX,DY` / `--tangent-to DX,DY` give the way the road leaves the from end and
  arrives at the to end (a direction only; both point the way from -> to, so a straight east piece is `1,0` at
  both ends). `--align-to-edge from|to|both` follows the road at a joined end (a road node within `--snap`): the
  way that road runs on out past the node (a dead end: straight on), read from its `BASE_EDGE` tangent there
  (`tangent1` at its node1, `tangent0` turned round at its node0), else from its chord. A node with one road piece
  is followed; with more than one the command refuses unless `--align-edge ID` names the piece (give it once per
  end; each id is taken at the end it is at; an id at no aligned end is refused). An end on a new node has no road
  to follow: refused. `--tangent-*` and `--align-to-edge` for the same end are refused; for different ends they go
  together. The piece is sent as a cubic Hermite curve: each tangent as long on the map as the chord (the usual
  length; a straight piece's tangents are its chord) and climbing the chord's whole rise, so the height still runs
  evenly. A negative dx is written with `=` (`--tangent-to=-1,0`). Refused before sending (the dry run too): a way of length 0, ends under 1 m apart on the map, an end
  turned more than 90 degrees off the line from -> to (the curve would run back behind its end).
- Every answer (the dry run too) gives `tangent0` / `tangent1` (sent, rounded to mm), `curved`, and on a curve
  `turnOffChord` (`from` / `to`, degrees). A joined end gives `kinks` (each road piece at the node: `edge`, `kinkDeg`:
  the angle between the way it runs on out past the node and the way the new piece leaves it, 0 = straight on;
  `wayFrom`: `tangent` or `chord`), `kinkDeg` (the followed piece's, or the only one's) and with `--align-to-edge`
  `alignedTo` (`edge`, `from`). A straight piece's `kinkDeg` shows how bent the chord joins the road. `length` (and its 2000 m limit) stays the
  chord's on a curve too; the curve itself is longer.
  **Not checked in a game yet** (written 2026-11-23): whether the engine takes these curves (and refuses less
  than the bent straight piece did), and how close the chord-long tangents keep it to a circle.
- The answer: `from` / `to` (`node` and `snapped` when joined, else `zFrom`), `template`, `year`, `length`,
  `edges` / `nodes` (the result's new entities), `edge`, `node0` / `node1`, `cost`, `spent`, the engine's
  `errors`, `warnings` and `collisions` when refused. Without ids in the result, or with no callback in 30 s, the
  piece is looked for between the two ends, leaving out the pieces that were there before it was sent; built with
  no new piece found gives a `warning`. A template or the `BaseEdgeType` / `RoadType` enum that does not read
  refuses the command before anything is sent.
- `--dry-run` sends nothing and does not ask the engine: it answers the plan, checked by the probe only
  (`checked: false`, `engineCheck: "not asked (use --engine-check)"`), so it is safe to run as other dry runs.
- `--dry-run --engine-check` (`--engine-check` goes with `--dry-run` only): it also makes the same proposal the
  road's build sends (set-ups included) and asks the engine about it with `api.engine.util.proposal.makeProposalData` (the proposal alone and with the build's context, as `build`'s), in
  the guiUpdate (never in a recipe's body). The answer has `checked: true`, `engineCheck` (the form taken),
  `buildable`, the engine's `cost`, `errors`, `warnings`, `collisions`, `critical`, and `balance`; one the engine
  would refuse is `ok: false` with its messages in `error`. When `makeProposalData` is not there or raises both
  ways, the answer is the probe's own plan (`checked: false`, `engineCheck: "not available: ..."`). The engine's
  evaluation runs native code a `pcall` cannot guard (an assertion there would end the game), so tf3ctl counts
  this as changing the game: ask for the game first, and keep it to test saves (not checked).
  `verdict` is `buildable`, `buildable with warnings` or `refused` (`engineContexts` and `contextsDisagree` as
  `build`'s). Where only the proposal alone answers, the engine judges it in its own context, not the build's
  (`engineContext` says which): that one gathers farm fields, so a field in
  the way is only a warning ("3 fields will be removed") where the build without `--remove-fields` collides with
  it (2026-11-23, a road by a forest). Then the answer has a `caution`.
- `--remove-fields` lets the road take farm fields in its way: the build's context gathers fields
  (`gatherFields`, as Track Connector's does; buildings are still not gathered), so the engine removes them and
  builds. Anything else in the way (buildings, tracks, constructions) is still refused. A road refused for a
  collision without it gets a `hint`. Changes the game: meant for test saves (not checked). **Not checked in a game yet**
  (written 2026-11-23): that only fields go (buildings, tracks and an industry's own parts still refuse it), that
  the forest's entities in the way were its fields, and that the engine's own context gathers fields (a guess from
  its warning); the answer says so (`removeFieldsNote`). With `--remove-fields` the dry run's `caution` says a
  warning of anything but fields may still be a collision in the build.
- `--remove-buildings`: the Context's `gatherBuildings` on (town buildings in the way go, as with the player's
  tools). Meant for test saves (the save is not checked). A road through town houses was refused `衝突` in the dry run and the build alike (2026-11-26; a build that took buildings away has not been seen yet). A dry run's engine check judged in the engine's own context
  (`engineContext`) did not use it: `removeBuildingsNote` says town buildings among its `hits` may still go. A refusal for a collision (a build, or a dry run's engine
  check) names what is in the way in `hits`, as `build` does.
- `--ignore-errors` (**for test saves only: skips the engine's checks**): the build is sent with
  `makeWorldBuildProposalCmd`'s `ignoreErrors` on, so the engine builds past its errors. The game's API
  (`api/tealdef/api/cmd.d.tl`) says it passes non-critical errors only, so a `critical` one may still refuse it.
  Before sending, the same proposal is asked of the engine (`makeProposalData`, as `--dry-run --engine-check`):
  the answer's `unforced` holds what a build without it would be refused for (`refused`, `verdict`, `critical`, `errors`,
  `warnings`, `infos`, `collisions`, `collisionEntities`, `hits`), `unforcedContexts` both contexts, and
  `unforcedCritical` a note when the check says critical. The answer also has `ignoreErrors: true`,
  `ignoredErrors: true` (it was sent forced, whether or not there was an error to pass: `unforced.refused` says
  that), `testSave` and `ignoreErrorsNote`; built, it has `edge`, `edges` and `nodes` as any road.
  tf3ctl refuses it (exit 4, `"refused": "ignore-errors"`, nothing sent) unless the loaded save (read from the
  game's log) has a test save's name (`testSavePrefixes` in the configuration file, `probe-*` by default; never a `userSaves` name),
  except on a shared game (no role occupies it, see "Shared games"), where it goes on any save, the person's too
  (tf3ctl sends `_coop`, the client's `--owner` or `shared`, and the mod takes it in place of a test save's name).
  A new game has no save name
  yet: save it under a test save's name and load that save first. The mod checks the save's name again (tf3ctl
  sends it), and refuses `ignoreErrors` on every command but `road`. The probe's own checks are not skipped: an end
  at a node without a junction set-up, with traffic lights, or whose set-up does not read is refused as before
  (a road joined at a node without one once ended the game), and an end at a construction's node (its set-up remade; not checked in a game with
  errors ignored) is not forced at all. With `--dry-run` the engine is asked
  (`--engine-check` is implied) and nothing is built: the answer is the unforced verdict, with `ignoredErrors:
  false`. **Not checked in a game yet** (written 2026-11-24): whether the engine builds a colliding piece, whether
  vehicles take it, and whether it survives a save and a load.
  **Saving after a forced build**: once a forced build (not `--dry-run`) went to the running game, its launch
  record (`launched.json`) carries `"forced": true` and `"forcedCount"`, and `save` then goes only to names starting
  with `probe-force-` (for example `save probe-force-junction`). Any other name is refused (exit 4,
  `"refused": "forced-save"`, nothing sent), with `--other-owner-ok` and `--user-asked` too, so a state built past
  the engine's checks never lands in a test base or a user's save. `status` says so in `forced` (`text`, `textJa`).
  The mark goes with that run of the game: the next `launch` / `restart` writes a new record without it. A forced
  build is refused when there is no launch record of the running game to keep the mark in (a game started from
  Steam). A loaded `probe-force-*` save (saved forced in an earlier run) saves only to `probe-force-*` names too.
Not covered: the game's own autosave (every 10 minutes) still writes the forced state to its autosave slot, and an
autosave loaded again saves under any name.
- `--batch FILE` (several pieces in **one** proposal, written 2026-11-24, **not checked in a game yet**): the pieces
  go in one SimpleProposal, so the engine judges and builds them together (one piece sent after another may be
  refused where the two together are not: two one-way roads out of one end of a four-lane street). FILE is a JSON
  list of at most 16 pieces; each is an object with this command's own values by their flags' names (`from`, `to`,
  `type`, `bridge`, `snap`, `tangent-from`, `tangent-to`, `align-to-edge`, `align-edge`, `edge-decoration` (a text
  or a list of them); the mod's names
  `tangentFrom`, ... are read too; points as `"x,y[,z]"` or `[x, y, z]`) and, for sharing a node, `from-node` /
  `to-node`: an existing road node's entity id (joined as it is, no snap; with `from` / `to` at the same end as well, the end sits at that point beside the
  node, within 12 m, as `--from-node` with `--from` above: one such end per node was built in a game), or a
  name `"@a"` for a new node the pieces share (never snapped; its point given at one of its ends at least and the
  same, within 0.01 m, at each end that gives one; a name used at one end only is refused). `--dry-run`,
  `--engine-check`, `--remove-fields`, `--remove-buildings`, `--ignore-errors` and `--collision-detail` go on the
  command line for the whole proposal, with the same meaning and the same fences as for one piece (it goes as the command `road`:
  `--ignore-errors` on test saves only or on a shared game, the force mark, the probe's own set-up checks). `--from`,
  `--to` and the other per-piece flags are refused beside `--batch`. An empty list, more than 16 pieces, a file that
  is not JSON, an unknown key or a bad value is refused with nothing sent; so are two new ends on one point left
  unnamed (give them one name), two pieces between the same two nodes, a named node on an old node, and an end
  given by an id that is no road node. Pieces of one batch that cross or overlap (two ways out of one node at
  about 0 degrees) are not checked here: try such a batch with `--dry-run --engine-check` first.
  New entities are numbered as for one piece: the new nodes -1, -2, ... in the order the ends name them (piece 1
  from, piece 1 to, piece 2 from, ...), then the pieces; a batch of one piece sends the very proposal `road` sends.
  A node several pieces share gets one junction set-up: a joined node its old connections plus the new pieces'
  (to its pieces and to each other), a new node those among the new pieces (two: lane for lane; more: a
  junction's). The answer: `batch: true`, the one proposal's `errors`, `critical`, `warnings`, `collisions` and
  `hits`, `pieces` (each piece's `from` / `to`, `template`, `length`, tangents and kinks, and, built, its `edge`,
  `node0`, `node1`; a shared end has `sharedBy`), `proposal` (its `nodes` by id, with `name` and the `ends` that
  name each, and its `edges`), `edges` / `nodes` as built, `pieceEdges` (each piece's edge, in order) and
  `namedNodes` (each name's node as built). With `--collision-detail`, `collisionDetail` is the one proposal's
  (as for one piece), and its `overlaps` meet each piece's box from its ends: `mine` is the piece's number.
- `--inspect-node ID` (read only, alone): the node's position, `streetSegments` (each piece's `edge`, `node0` /
  `node1`, `street`, `construction`), `constructionForNode` (getConstructionEntityForNode), `construction`
  (the construction found, `frozen`, `by`) with its `constructionFrozenNodes` / `constructionFrozenEdges`,
  `nodeConfig` (`false` when none; else its `laneConnections`, `crosswalks`, `trafficLightStates`,
  `doubleSlipSwitch`, `trafficLightPreference` (`YES` / `NO` / `AUTO`, by the game's enum; its number in
  `trafficLightPreferenceValue`) and `trafficLightType`), `octree` (the pieces `findEntitiesInCircle` meets within 1, 5 and 20 m, whether each ends
  at the node, at most 40 listed) and `road`: what the road command would do with the node as an end.
- road does not join a node with traffic lights (their phases name lanes, and would not be remade). `lights --node
  ID --off` takes a junction's traffic light off first, with the node's window's two buttons in one proposal: "None"
  (`trafficLightPreference` NO) and "Reset to Default" (the phases, `states`, emptied; road refuses a node by its
  phases, and None alone keeps them). The set-up's traffic light config is copied (`clone`), its type kept, and sent
  with `createTrafficLightProposal` as `makeWorldBuildProposalCmd(proposal, nil, false, true)`.
  - **For test saves only, or on a shared game**: tf3ctl refuses it (exit 4, `"refused": "lights"`, nothing
    sent) by the same rule as `road --ignore-errors`, and the mod checks the save name again. It goes through the owner
    check, `--dry-run` too.
  - Refused before anything is sent: a node with two street pieces or fewer (the node's window offers traffic
    lights only where more than two meet), a construction's node, a node without a junction set-up. A node whose
    preference is NO already and that has no phases: nothing is sent (`changed: false`).
  - The answer: `before` and `after` (read back: `trafficLightPreference`, `trafficLightStates`,
    `trafficLightType`), `off` (NO and no phases read back), `changed`. `--dry-run`: the proposal made and asked of the engine
    (makeProposalData, with no Context, as the window sends none): `verdict`, nothing sent. makeProposalData takes
    only a SimpleProposal (handed the Proposal itself it said "SimpleProposal expected, got Proposal", in a game
    2026-11-26), so the node set-ups the Proposal carries (`proposal.nodeConfigsToAdd` / `nodeConfigsToRemove`) are
    asked in a SimpleProposal's `streetProposal`; whether the engine judges the light's change from them is not
    checked in a game yet (`engineCheckNote`). When they do not read, `checked: false` and `engineCheck` says why.
  - **Not checked in game yet** (written 2026-11-24): whether the engine keeps NO and the emptied phases (or makes
    phases again), and whether road then joins the node. Look at it with `road --inspect-node` before trusting it.
- Between 1 m and 2000 m long. A piece across water or a valley needs a bridge, which this does not build (the
  engine refuses or follows the terrain: not known).
- Use: a harbour's pedestrian link alone does not join it to the road network; a road along it, from the
  harbour's free road end to the town's road, does (as players build it).
- **Not checked in game yet** (written 2026-11-22): in particular whether `api.type.NodeAndEntity` /
  `SegmentAndEntity` / `PlayerOwned` are reachable under those names (the probe also tries `api.type.Proposal.*`),
  whether the default `streetEdge` is enough, whether the engine takes a construction's node as an end with its
  set-up remade with the new piece's lane connections at an industry's mouth, and vehicles then pass it (checked
  at bus terminals' and a road depot's mouths on 2026-11-26: taken, and a bus ran a line through the terminals; with the set-up left
  alone, as before, a terminal's mouth kept no connections; a forest's inner end is refused), whether makeProposalData answers in the guiUpdate as in Overpass Builder's tool,
  what the callback's entities hold, whether nodes are indeed not in the octree, and what becomes of a town road
  the new piece crosses (the proposal adds no crossing node: does the engine add one, refuse, or lay one over
  the other).

### A road stop off its street (`stop --remove`: test saves only)

```
python3 tools/tf3ctl.py stop --remove 31660 --dry-run                  # read only: what it would take off
python3 tools/tf3ctl.py stop --remove 31660 --dry-run --engine-check   # asks the engine (changes the game)
python3 tools/tf3ctl.py stop --remove 28303                            # one station of a two-sided stop
```

- Takes a road stop (a bus or tram stop: a station standing on a street piece as its edge object, `STOP_LEFT` /
  `STOP_RIGHT`) off its street. `ID` is a station's entity, or a station group's (every station of the group goes; a
  two-sided stop is a group of two). A station asked alone whose group has others: only it goes, the rest and the
  group stay (`groupKept: true`).
- Why not `edgeObjectsToRemove` alone: the engine takes it and nothing goes (the stations and their group stood after
  it, in a game 2026-11-29). `SimpleStreetProposal` (type.d.tl) changes a street by removing it and adding it again,
  and its added edges' objects must match what `edgeObjectsToRemove` names. So the piece is removed and laid again
  as it was (its `BASE_EDGE` cloned: lanes, a tram track, template and shape kept; `BASE_EDGE_STREET` and
  `PLAYER_OWNED` carried), its objects without the stops (a signal on it stays), the stations in
  `edgeObjectsToRemove`, and the junction set-ups at its ends that name the piece remade with the new piece (-1) in
  its place. Sent as `makeWorldBuildProposalCmd(proposal, Context (nothing knocked down, errors not ignored), false, true)`.
- **For test saves only, or on a shared game**: tf3ctl refuses it (exit 4, `"refused": "stop"`, nothing sent)
  by the same rule as `lights --off`, its dry runs too (what it would take off is the loaded save's), and the mod
  checks the save name again. A plain `--dry-run` only reads (no owner check); `--engine-check` (only with
  `--dry-run`) asks the engine (`makeProposalData`) and goes through the owner check like `road --engine-check`.
- Refused before anything is sent: no such entity; an entity that is neither a stop (`getEdgeForEdgeObject` gives
  no piece) nor a station group (a node, a piece, a vehicle); a signal or another edge object that is not a stop;
  a station group without stations; a station of a station construction (`build --remove` takes those); stops on
  more than one piece (take them one by one); a construction's piece; a station a line still stops at (take the
  stop off the line, or the line away, first); a list (the piece's objects, a set-up's connections) that does not
  read back as written.
- The answer: `entity`, `stations` (each `id`, `name`, `side` `left` / `right`), `group` (`id`, `name`, `stations`;
  none when the station has no group), `groupKept`, `edge` (`id`, `node0`, `node1`, `objectsBefore`,
  `objectsAfter`), `nodeConfigs` (the nodes whose set-ups are remade; not on a plain dry run), `testSave` / `shared`,
  `note`. `--dry-run`: `dryRun`, `sent: false`, `checked`; with `--engine-check` also `verdict` (`buildable`,
  `buildable with warnings`, `refused`: then `ok: false`), the engine's errors and warnings. Sent: `sent`, then
  `removed` (the engine said done and every station is gone, read back with `entityExists`), `standing` (the
  stations still there), `edgeAfter` (the piece between the old nodes now: `id`, `objects`). Done with a station
  standing is an error.
- **Not checked in game yet** (written 2026-11-29): whether the engine takes the piece laid again (its id changes)
  and the stops go, and whether the piece stays joined at its ends. Look at it with `road --inspect-node` on
  `edge.node0` / `node1`.

### Track pieces by coordinates (`track`)

```
python3 tools/tf3ctl.py track --from 0,0 --to 200,0 --type simple [--dry-run [--engine-check]]
python3 tools/tf3ctl.py track --from 0,0,-15 --to 200,0,-15 --type simple --tunnel tunnel_a   # underground
python3 tools/tf3ctl.py track --from-node 8202 --to 160,100 --type standard [--tangent-to 1,0.2]
python3 tools/tf3ctl.py track --batch pieces.json [--dry-run [--engine-check]] [--collision-detail]
```

- Written 2026-11-26. **Not checked in a game yet** [guess]: only the unit tests (the fake engine) have run it.
  Look at the result (`frame`) before trusting an answer, and try `--dry-run --engine-check` first.
- Builds track pieces the way `road` builds road pieces, with no click: a `SimpleStreetProposal` sent as
  `api.cmd.makeWorldBuildProposalCmd`, each piece a `SegmentAndEntity` of type 1 (track; `road` sends 0) with
  `roadType` TRACK, the template's `laneConfigs`, and `distance` the template's `trackDistance` when it reads (else
  none sent, said in `trackDistanceNote`). No junction set-ups (`BaseNodeConfig`) are sent for track nodes. The
  same context as `road` (nothing knocked down, errors not ignored). Changes the game: meant for test saves (not
  checked).
- `--type` is required: a track's street template, its resName or a base track's file name (`simple`,
  `standard`, `high_speed`, looked for under `::/infrastructure/track/<name>/`). A template whose `roadType` is
  not TRACK (a road) is refused, and one not to be had in the game's year; nothing is sent.
- `--tunnel RES` builds the piece underground: a tunnel type's resName as `api.res.tunnelTypeRep` knows it, or a
  base tunnel's file name (`tunnel_a` is `::/infrastructure/tunnel/tunnel_a.tunnel`; when that does not read, the
  base's other path `::/infrastructure/tunnel/tunnel/tunnel_a.tunnel` is tried). The piece goes with its edge
  type `TUNNEL` and `typeIndex` the type's id. An unknown type is refused with the names there; one whose
  carriers read without `RAIL` (`tunnel_a_car`) is refused; carriers that do not read are said
  (`carriersNote`), not refused. Both ends' z are required with `--tunnel` (the terrain's height is no tunnel's);
  an end on an existing node takes the node's height. The answer's `tunnel`: `name`, `id`, `carriesRail`, and
  after a build `built` (the new piece's edge type and `typeIndex` read back, `asSent`). [guess] whether the
  engine takes a piece wholly under the ground with no portal, and how deep it must lie, are not checked.
- Ends: `--from` / `--to` as x,y[,z] (no z: the terrain's height), or `--from-node` / `--to-node` with an existing
  node that has a track piece (the end is the node's own point; a road's node is refused). There is no snap: a
  point on an existing node is refused (give the node). `road`'s shifted end (a node and a point together) is not
  there. `--tangent-from` / `--tangent-to` as `road`'s: the answer gives `turnDeg`, `curved` and `radiusApprox`
  (the chord over 2 sin(turn / 2), a circle's arc [guess]: the engine's own curve is a cubic), with
  `radiusWarning` below the template's `minCurveRadiusBuild` (said, not refused).
- `--batch FILE`: at most 16 pieces in one proposal, judged and built together. A JSON list, each piece an object
  of `from`, `to`, `from-node` / `to-node` (an existing track node's id, or `"@name"` for a new node the pieces
  share), `type` (required in each piece), `tunnel`, `tangent-from`, `tangent-to` (the flags' names or the mod's:
  `fromNode`, `tangentTo`, ...). `--dry-run`, `--engine-check` and `--collision-detail` go for the whole proposal.
  A node where three pieces meet is a switch: the answer's end says `meeting` 3 and `switchNote` (no set-up is
  sent; the engine is left to make the switch [guess], not checked). At an existing node the end also says
  `existingSwitchWarning` (road crashed the game joining a node with no junction set-up; whether track does is not
  checked: try `--dry-run --engine-check` first). A named node used with a tunnel needs its z. On a shared game `track`
  goes as `road` does.
- The answer: `ok`, `track` true, `edge` and `edges` (one piece), or `pieces` (each piece's ends, turn, radius)
  with `pieceEdges` (each piece's new edge id, in the file's order) and `namedNodes` (each `@name`'s node id).
  Refused by the engine: `ok` false and `error` "the engine refused it: " with the engine's own words, the hits
  in the way (`hits`, and `collisionDetail` when asked); with `--dry-run --engine-check`, "the engine would refuse
  it: ... (dry run: nothing sent)". A dry run alone (`checked` false) asks the engine nothing.
- Example: two tracks 5 m apart 15 m under flat ground at 0, and a branch off the first at `@sw` turning 30
  degrees over a chord of about 36 m (a radius of about 70 m):

```json
[
  {"from": [0, 0, -15], "toNode": "@sw", "to": [100, 0, -15], "type": "simple", "tunnel": "tunnel_a"},
  {"fromNode": "@sw", "to": [200, 0, -15], "type": "simple", "tunnel": "tunnel_a"},
  {"from": [0, 5, -15], "to": [200, 5, -15], "type": "simple", "tunnel": "tunnel_a"},
  {"fromNode": "@sw", "tangentFrom": [1, 0], "to": [135, -9.378, -15], "tangentTo": [0.866, -0.5],
   "type": "simple", "tunnel": "tunnel_a"}
]
```

### The ground in a rectangle (`terrain`)

```
python3 tools/tf3ctl.py terrain --probe-api                         # read only: which functions each Lua state has
python3 tools/tf3ctl.py terrain --rect 0,0,500,300 --flat 40 --dry-run
python3 tools/tf3ctl.py terrain --rect 0,0,500,300 --flat 40 [--blend 16]
python3 tools/tf3ctl.py terrain --rect=-500,0,500,300 --slope-x 5 --base 40     # 40 m at x0, 5 % up toward x1
python3 tools/tf3ctl.py terrain --rect 0,0,300,800 --slope-y -10 --base 120 [--via auto|update|gui] [--in-game]
```

- Replaces the ground heights inside the rectangle (metres, at most 1024 a side): flat at a height, or a uniform
  slope along x or y (`--base` is the height at the x0 / y0 edge). Everything outside it stays as it is. Only in the
  map editor (`api.gui.game.isMapEditor()`); outside it the probe refuses unless `--in-game` is given, for a new
  test game (whether a replacement works in a game is not known). A dry run sends nothing and works anywhere. It
  warns other clients as a game-changing command (its dry run too).
- The map's size: the whole heightmap is copied into a Lua table, so a map with more than 4.5 M points (counted
  from the terrain's bounding box before anything is copied: a small map, 32 x 32 tiles, has 4.2 M) is refused.
- How: the whole map in one command, as the map editor's generate and import do. `makeMapFromGame(true, false,
  false, false)` copies the map without towns (a map that lists towns asserts in `terrain_util::ReplaceTerrain`),
  the grid points inside the rectangle (every 4 m, index `j * w + i + 1` from the map's min corner) are changed in
  the copied table, the whole table is assigned back (`GameMap.heightmap` hands out a copy on each read: an element
  written into it is lost) of a copy made with `api.type.Map.new` (as UTG does), then, in the map editor only,
  `setMapSeedText` and `reloadMaterialIndexManagerPipeline` as the base editor calls them, and
  `makeWorldReplaceTerrainCmd(map, baseConfig.terrain, "", world, keepAssets = true)`. Trees and rocks are
  kept (what they do on the new ground is not known).
- The edge: by default the new heights blend into the old over 16 m inside the rectangle (a quarter of the shorter
  side on a small one): a point on the edge keeps its height, one 16 m in has the full new height, so the land
  round it meets it without a step. `--blend 0` makes a sharp step at the edge.
- Refused, nothing sent: a road or track piece, a node, a construction, a town building or an industry in the
  rectangle or within 8 m of it (the octree), or a town whose bounding box comes within 200 m. The answer's
  `blockers` lists them. The heights asked for must stay within -99 .. 3170 m.
- Two ways (`via`): `gui` runs in the speed control's recipe (its join, where the base editor and the terrain mods
  call these functions: from react only); `auto`, the default, is `gui`. `update` runs in the guiUpdate state, only
  when given. `terrain --probe-api` answers which of `makeMapFromGame`,
  `Map.new`, `makeWorldReplaceTerrainCmd`, `mapgen.createTowns`, `setMapSeedText`,
  `reloadMaterialIndexManagerPipeline` and others each state has, calling none (read only).
- The answer: `via`, `functionsUpdate` / `functionsGui`, `rect`, `grid` (the first and last grid points, `nx`,
  `ny`, `points`), `mapPoints`, `inGame`, `target` (the heights asked for, min and max), `before` / `written` (min and max in the
  rectangle), `changed`, `waterLevel`, `sent`, `success` (the callback), and after a replacement `samples` (the
  middle and the corners of the full part, read back with `getHeightAt`) with `readBackOk`; `mapEditor`; on a
  refusal `error`.
- **Not checked in game yet** (written 2026-11-22): whether the guiUpdate state has these functions, whether the
  replacement works outside the map editor (every use seen is in the editor), what happens to trees and to the
  town mod's land in the rectangle, the read-back values.

### One town (`town`)

```
python3 tools/tf3ctl.py town --at 1200,-300 --name "Harbourside" --dry-run
python3 tools/tf3ctl.py town --at 1200,-300 --name "Harbourside" [--size 1.5] [--capacity 300]
python3 tools/tf3ctl.py town --at=-800,400 --name "Quayside" --needs com:fish,ind:planks [--via auto|update|gui] [--in-game]
python3 tools/tf3ctl.py town --at 0,0 --name "Plain" --no-needs
```

- Puts one town on the map at a point, as the map editor's towns window and import do (`map_editor.tl`
  `makeTowns`): one `GameMap.Town` (`api.type.Map.Town.new()`: `pos`, `name`, `sizeFactors`, `landUse2CargoNeeds`,
  `existing = -1`) goes to `api.engine.mapgen.createTowns("remote_probe", { town })`, and the one `TownInfo` it
  gives back (`toAdd`) is sent as `api.cmd.makeTownCreateCmd({ info })`. Only in the map editor
  (`api.gui.game.isMapEditor()`); outside it the probe refuses unless `--in-game` is given, for a new test game
  (every use seen, the base editor and the town mods, is in the editor). It warns other clients as a game-changing
  command (its dry run too).
- `--size` is each district's size factor (`sizeFactors = { f, f, f }`, 0.1 .. 2.5, default 1 as the base import;
  Real World Map Importer uses 0.5 for 500 inhabitants and 1 for 5000). `--capacity N` scales the engine's
  `initialLandUseCapacities` to an average of N per district (1 .. 1000), its proportions kept, as Advanced Town
  Placement does (its towns reach about 500); without it the engine's own values for the place are sent.
- First cargo needs: a town made by a script gets no first demand from the game, and without one it never asks for
  goods (Real World Map Importer's changelog). By default one category for the shops and one for the industry, the
  first by name of the economy's lowest tier (tier 0) that has a cargo type; `--needs com:fish,ind:planks` names
  them (land use `res`, `com` or `ind`, at most 3 each, the economy's category names); `--no-needs` gives none.
  They go twice: as `landUse2CargoNeeds` (category names with weight 1 per `LandUseType`, as the base import and
  Advanced Town Placement pass them), and, when the new town's `TOWN` component does not show them a few frames
  after the create callback, as `api.cmd.makeTownUpdateCargoNeedsCmd(town, { {res ids}, {com ids}, {ind ids} },
  true)` with the cargo type ids (as Real World Map Importer does), read back once more.
- Where the place cannot take a town (roads, buildings, water, rough ground), the engine decides: an error that
  `createTowns` raises comes back as it is; a proposal with no initial capacity (0, 0, 0) is refused, as Advanced
  Town Placement leaves such places out; a create the engine refuses (the callback) is an error. Towns that
  `createTowns` lists to remove (`toRemove`; the editor destroys them first) are only counted
  (`toRemoveIgnored`): this command never destroys a town. `createTowns` seems to take the list it gets as all the
  map's towns (the base import adds the towns it keeps), so `toRemoveIgnored` may well be the number of towns
  already there, and the engine's proposal may not leave room for them: put a town well away from the others. A
  point off the map (`isValidCoordinate`) is refused; one that cannot be checked is a warning.
- `--dry-run` sends nothing: in the editor or with `--in-game` it asks `createTowns` for the proposal (no command;
  the answer's `proposal`), elsewhere only the arguments and the needs are checked.
- Two ways (`via`), as `terrain`: `gui` (and `auto`, the default) runs in the speed control's recipe (its join),
  `update` in the guiUpdate state, only when given. The needs command is sent from the guiUpdate state: where that
  state lacks `makeTownUpdateCargoNeedsCmd` the town is still made, without it, and the answer says so
  (`needsSet`, `warnings`; `functionsUpdate` lists it). A success with no new town found is an error.
- The answer: `via`, `mapEditor`, `inGame`, `at`, `name`, `size`, `capacity`, `needs` (names per land use),
  `needIds` (cargo type ids per district), `proposal` (the TownInfo's `name`, `position`,
  `initialLandUseCapacities`, `scaledCapacities`, `capacityScalingFactor`, `majorStreetAngle`), `sent`, `success`,
  `entity` (the one town id new since the command, by name when there are several), `townName`, `position` (the
  middle of its bounding box), `population` (from `getTown2personCapacitiesMap`, as `industry-workers`; it starts
  low, the buildings come over the next game days), `personCapacities`, `needsRead` (cargo type ids per district,
  read back), `needsSet`, `needsMet`, `warnings`; on a refusal `error`.
- **Not checked in game yet** (written 2026-11-22): whether the guiUpdate state or the recipe has these functions,
  whether it works outside the map editor, whether `landUse2CargoNeeds` takes, the needs command, how the engine
  answers a place with roads or buildings on it, the population right after.

### Town connections (`town connections`, `town connect`: meant for test saves)

```
python3 tools/tf3ctl.py town connections [--entity 801] [--index-base 0|1]   # read only
python3 tools/tf3ctl.py town connect --auto [--entity 801,802] [--dry-run]
python3 tools/tf3ctl.py town connect --build [--entity 801,802] [--pairs 801:802] [--default] [--no-keep] [--dry-run]
```

- What the engine has (api types and the base map editor's Connections tab, read 2026-11-23): connections are
  between towns, not between a town and an industry. A map's `townConnections` (from
  `api.engine.terrain.makeMapFromGame(false, true, false, false)`, as the editor reads them) are pairs of indices
  into the map's towns. An industry's town is the closest one (`streetConnectorSystem.getConstructionClosestTown`
  of its construction).
- `town connections` answers each town (`id`, `name`, `mapIndex`, `connectedTowns`, `industries`: those whose
  closest town it is), `industriesWithoutTown`, the raw `connections` with the towns they resolve to, and
  `indexBase` (0 or 1: how the engine numbers the towns, when the map's own pairs tell it).
- `town connect --auto` sends `api.cmd.makeTownAutoDetectConnectionsCmd(towns)` (the editor's "Auto-detect
  connections": connections over the roads there are; it builds nothing).
- `town connect --build` sends `api.cmd.makeTownConnectWithIndustriesCmd(towns, connections, keep)` (the editor's
  "Generate"): streets between the connected towns and to **all** industries; no list of industries goes in.
  The connections are the map's, plus the engine's default ones with `--default` (the editor's "Propose Default
  Connections"), plus `--pairs` (town ids), re-numbered for the towns sent. Keep is on; `--no-keep` removes the
  street connections there are. With none of `--entity`, `--default` and `--pairs` the map's towns and pairs go as
  they are (`asMap`, as the editor sends them); otherwise, when the map does not tell the numbering,
  `--index-base 0|1` is needed (also taken by `town connections` and `--auto`, for the pairs in the answer).
- Both answer `before` / `after` (as `town connections`) and wait at most 120 s for the engine's callback.
- **Not checked in game yet** (written 2026-11-23): whether these work in a game outside the map editor, the
  numbering, and what `--build` does to the roads there are.

### Growing a town at a point (`town develop`, `town size`: meant for test saves)

```sh
python3 tools/tf3ctl.py town develop --at 120,-40 --count 30 [--streets] [--upgrade] [--radius 250] [--dry-run]
python3 tools/tf3ctl.py town size --entity 801 --factors 2,1.5,1 [--update-all] [--dry-run]
```

- **Use these on test saves.** tf3ctl does not check which save is loaded; the answers carry `saveNote`. They add
  buildings no player could place, to give a harbour's or station's
  circle its houses and shops without running years of `steps`. They warn other clients as game-changing commands
  (their dry runs too). Options go after the word (`town develop --dry-run ...`): one of the plain `town`'s given
  before it is refused, so a `--dry-run` there is never dropped.
- `town develop` sends `api.cmd.makeTownDevelopAtCmd(api.type.Vec2f.new(x, y), streets, upgrade)` `--count` times
  (1-200, default 1), one after another: the next goes a frame after the last one's callback. The type's words:
  "new buildings or street segments are added at the given position"; `--streets` develops streets, `--upgrade`
  upgrades buildings (both false by default).
- `town size` sends `api.cmd.makeTownUpdateSizeCmd(town, { residential, commercial, industrial }, updateAll)`: the
  town's size factors (each 0-25; a new town has 1. Measured 2026-11-26: 20,20,20 with `--update-all` was taken,
  40 steps took a town from 384 to 719 buildings, a year later the factors were still 20, no error), as the base's town growth script sends them. `--update-all`
  takes every building to its target capacity. The town must be one the engine has, with a `TOWN` component. The
  base's town growth script resends the size from the town's own factors as it grows (raising only), so factors
  set lower than its own may be raised again.
- The counts: the town buildings of every town (`townBuildingSystem.getTown2BuildingMap`), each one's kind from its
  `PERSON_CAPACITY` type (`LandUseType`), as `stations --catchment` counts them: `buildings`, `residential`,
  `commercial`, `industrial`, `unknownKind`, `capacity` per kind. `town develop` answers `before` / `after` /
  `delta` for all towns together (`total`) and for the buildings whose bounding box centre is within `--radius`
  (default 250 m, a harbour's circle) of the point (`near`), and `towns`: the towns whose counts changed, by id and
  name. `town size` answers the town's `before` / `after` / `delta`, and `townBefore` / `townAfter`
  (`sizeFactors`, `initialLandUseCapacities`, `developmentActive`, `personCapacities`). The counts are read 5
  frames after the last callback: buildings that come later are not in them.
- Also in the answer: `sent`, `succeeded`, `failed`, `failures` (index, success, engineResult; the first 20),
  `engineResult` (what the first callback handed back), `waitedSec`, `functions` (which of the functions are
  there). `--dry-run` sends nothing and answers the counts (a develop's: every town). A function the game does not
  have (nil) is not called; an error raised while making or sending, no callback in 30 s, and every command refused
  (`success` false) are errors. One `town develop` or `town size` at a time: another is refused while one runs.
- **Not checked in game yet** (written 2026-11-22): whether the guiUpdate state has these functions and the engine
  takes them in a game, what a develop builds where and how fast, whether `--update-all` builds at once.

### Stocks and simulation steps (`stock`, `steps`: debug commands, meant for test saves)

```sh
python3 tools/tf3ctl.py stock list --entity 51                       # read only
python3 tools/tf3ctl.py stock set --entity 51 --stock 0 --amount 100 [--cargo COAL] [--dry-run]
python3 tools/tf3ctl.py stock set --entity 601 --stock -1 --amount 30 --cargo <cargo>   # a vehicle's load
python3 tools/tf3ctl.py speed 0                                      # pause first
python3 tools/tf3ctl.py steps 500 [--dry-run] [--allow-running]
```

- **Use these on test saves.** tf3ctl does not check which save is loaded; the answers carry `saveNote`. They
  send the game's debug commands (`api.cmd.debug`), which change the game
  as no player can: cargo appears from nowhere, the simulation runs on without the clock. They are meant to cut the
  waiting on maps made for tests (a harbour's stock filling up, a vehicle arriving full, a town growing). They warn
  other clients as game-changing commands (their dry runs too).
- `stock list` reads a stock list as the base's debug panel does: the entity's `STOCK_LIST` component, stock ids
  0-based (the ids `stock set --stock` takes), each stock's `type`, `cargoType` and `cargo` (the cargo type's
  name), `capacity`, `count` (`getStockCount`) and `cargoTypes` (per cargo type the stock takes: its name and
  `count`). An industry, town building or warehouse whose own entity has no `STOCK_LIST` is followed to its
  `stockList` entity (`via`), which may be the owner itself (a warehouse's WAREHOUSE entity is its own stock list in
  a game, measured 2026-11-23). A construction (the id `build` answers, e.g. a warehouse's) is followed to the one
  warehouse, industry or town building with a stock list among its subconstructions (`via`
  `CONSTRUCTION>WAREHOUSE`, `owner`, `construction`), through the subconstructions as the base finds a
  warehouse's window from its construction (the base takes the first; here two or more are refused, naming them,
  so that nothing is guessed); with none there, a warehouse whose `WAREHOUSE.construction` is that construction
  (in a game, a warehouse's construction did not list its warehouse among its subconstructions, 2026-11-23); and
  none is an error. A warehouse (`warehouse.con`) keeps all its stocks
  in one stock list: one mixed stock for its universal modules (500 each, summed) and one stock per specialized
  module (bulk, liquid, flatbed, goods). A stock of capacity 0 is left out, so stock 0 is the mixed one only when
  there is a universal module: read the ids with `stock list`. A warehouse without modules has no stocks. A vehicle has no stock list: `kind` is `vehicle`, with `cargo` per cargo type it has
  room for (`capacity`, `count`; passengers left out and refused, as the base panel does), set with
  `--stock -1 --cargo NAME`. **A vehicle must be on a line**: a load set into a vehicle with no line crashed the game
  (engine assertion `transportVehicle.line.GetId() >= 0`, two ships, 2026-11-24), so `stock set` refuses it, dry run
  too, before anything is sent (`stock list` shows the vehicle's `line`). Ships on a line have not crashed so far; other
  carriers are not measured. `--cargo` takes the `cargo` field exactly as `stock list` shows it. Ids come from `industry-stocks`, `stations`,
  `entities --kind warehouse` (or `build`'s answer) and `vehicles`; `window --warehouse NAME` opens a warehouse's
  window by the name `entities --kind warehouse` shows. **Not checked in game yet**: a warehouse's stock list
  (read from the base's sources, not measured), and whether its WAREHOUSE entity has a name to pick it by.
- `stock set` sends `api.cmd.debug.makeStockSetCargoAmountCmd(stock list entity, stock, amount[, cargo])` (the cargo
  only when given, as the base panel leaves it out for a stock list's stock). A cargo for a **mixed stock**
  (`cargoType` -1, e.g. a warehouse's universal one) is sent with stock **-1** and the cargo's name, as the base
  panel sets a vehicle's load per cargo type (`sentStock` -1, `form`): sent with the stock's own id, the engine did
  not take the name (grain asked, bricks set, 2026-11-23). A stock of one cargo type, and a mixed stock without
  `--cargo`, go with their stock id, as before. **Measured** (2026-11-23, a warehouse's mixed stock): the stock -1
  form took nothing either (grain asked, grain 0 and every other cargo 0, also after `steps 5`), while the engine
  said success: the debug command has no way to put a chosen cargo into a mixed stock. Such a set is still sent
  (an industry's or a station's mixed stock is not measured); its answer carries a `warning`, and when the stock
  reads as before it is an error (below). Without `--cargo` a mixed stock's own id fills its default cargo. Every count of the stock list is read before and after; the others that moved are in
  `elsewhere`. When one of them now reads the very amount asked while the asked one did not get it, the engine put
  it there: an error, not ok. When the asked count reads just as before (and the amount was another) while the
  engine said success, nothing went in: an error too ("nothing went in"; at a mixed stock it says that no chosen
  cargo goes in so). A vehicle's load is left to the warning ("reads back"): how soon it reads back is not
  measured. Other moves (a running game's production and deliveries) are a warning. Refused before anything is sent: a
  stock id the list does not have, an amount over the stock's capacity (or the vehicle's for that cargo, or
  100000; in a mixed stock with the other cargo there counted), passengers, a cargo the stock or vehicle does not
  take, an entity the engine does not have. The answer: `before`,
  `after` (read a couple of frames after the callback), `success`, `engineResult` (what the callback handed back),
  `stockList` (the entity it went to); `--dry-run` sends nothing and answers `before` and `functionPresent`.
- `steps N` (1-10000) sends `api.cmd.debug.makeGamePerformSimulationStepsCmd(N)`. One step is 200 of game time,
  so 20 steps make a game day; 1000 steps took about 15 s (measured 2026-11-22, paused, on a small test save). The engine's callback
  comes before the steps have all run (they run on over many frames), so the answer waits until `updateCount`
  is up by N or `gameTime` by N x 200 (`doneBy` says which), at most `waitSec` (N / 10000 x 200 s, at least
  30 s; tf3ctl waits 30 s more). The answer: `before` and `after` (`gameTime`, `updateCount`, `tickCount`,
  `date`), `gameTimeDelta`, `updateCountDelta`, `gameTimePerStep`, `callbackSec`, `waitedSec`, `timedOut`,
  `stepsPerSec`, `speedup`, `success`, `engineResult`. A wait that runs out is an error (`timedOut` true) with
  what ran by then; the engine runs the rest on all the same, so a `steps` sent while they may still run (or while
  another `steps` waits) is refused until they are done.
- **Pause first** (`speed 0`): while the game runs, its own running moves the same counts, so the wait would end
  early and the deltas would not be the steps'. `steps` is refused while the game runs (its `--dry-run` answers
  with a `warning` instead); `--allow-running` sends anyway and the answer carries a `warning`.
- A debug function the game does not have (nil) is not called: the answer says so (`functionPresent` false,
  `sent` false). The engine's refusal (`success` false), an error raised while making or sending the command, and
  no callback in 30 s (`steps`: its `waitSec`) are errors with the engine's own words where it gives any.
- **Checked in game** (2026-11-22, paused): the release build runs `steps`; one step is 200 of game time
  (`steps 1` / `10`: 200 / 2000, update count 1 / 10); 1000 steps ran on for about 15 s after an early callback.
  **Not checked in game yet**: the waiting answer itself, `stock set`, whether a station holds a stock list of its
  own.

### A vehicle model's running costs (`running-costs`) and the finance rows (`finance`)

```sh
python3 tools/tf3ctl.py running-costs --model bus_1900                 # read only
python3 tools/tf3ctl.py running-costs --model bus_1900 --scale-running 2 [--set-maintenance 1.5] [--where gui]
python3 tools/tf3ctl.py running-costs --model 101 --set runningCostScale=2 --scale maintenanceScale=3
python3 tools/tf3ctl.py finance [--since GAMETIME] [--vehicles 601,602] [--columns 4]   # read only
```

Made to measure whether the engine bills a running cost rewritten during a game (the purchase price written this
way is paid, the shop shows it and the sale price follows it: measured 2026-11-16 with a test mod).

- `running-costs` without a write reads the model's `metadata.cost` (`price`, `priceScale`) and
  `metadata.maintenance` (`lifespan`, `runningCosts`, `runningCostScale`, `maintenanceScale`,
  `topSpeedMaintenanceFactorPenaltyPerLevel`), as the GUI's Lua state sees them (`view`), and the company's vehicles
  with a part of that model (`vehicles`, at most `--limit`, default 20; `vehicleCount` counts them all) with the
  running cost per year the engine gives each (`getRunningCost`, as the vehicle window shows it). `--model` is an
  id or a part of the file name (`models --grep` lists them). It goes anywhere, as every reading command.
- **A write (`--set-running X`, `--scale-running K`, `--set-maintenance Y`, `--scale-maintenance K`, `--set
  FIELD=X`, `--scale FIELD=K` for `runningCosts`, `runningCostScale`, `maintenanceScale`) is for test saves only**,
  by the same rule as `road --ignore-errors`: the loaded save must have a test save's name (a new game with no name
  yet: `save probe-NAME`, then `load probe-NAME`) or the game be shared (then any save), and the owner check
  applies (a game-changing command). The mod checks the save's name again. A model has no maintenance amount of its
  own, only `maintenanceScale`, so the `--*-maintenance` flags write that.
- The fields are written in place (`modelRep.get(id).metadata.maintenance.<field> = value`) and read back. `--where
  script` (the default) writes in the game script, as the test mod wrote prices; it needs the mod setting **Game
  script commands** on: `launch` / `load` with `--param hummer_remote_probe:gameScript=2`. Off (the default), the
  mod's game script subscribes to nothing and keeps no state. `--where gui`
  writes in the GUI's Lua state, and (with the setting on) the game script reads the model back (a way not tried in
  a game yet: whether writing there while the simulation reads the model is safe is not known).
- `load` (and `launch` / `restart --load`) refuses `--param hummer_remote_probe:gameScript=2` on a save that is
  not a test save's, so a person's save is not loaded with the game script listening (a new game may take it).
- The answer has `before` (`gui`, and `script` for a game-script write), `writes` (per field: `from`, `to`, `ok`,
  the engine's `error` word for word, `readBack`, `stuck`), `after` (`script`, `gui`), `vehiclesBefore` and
  `vehiclesAfter` (`runningCostPerYear` per vehicle), `wroteIn`, `testSave` and `gameTime`. `ok` is false when a
  field did not take the value. The game script answers through its state within 15 s, or the answer says it did
  not (with a game-script write, look at the log: `log --grep "game script"`).
- A write lasts for the session only: each load reads the models anew.
- `finance` reads the finance table as the base's finance window does (`computeFinanceTable`, `--columns` columns,
  the years in `header`): per carrier its rows (`type`, `maintenance`, `construction`, `values`), and
  `vehicleRunning` (the `MAINTENANCE` / `VEHICLE` rows: the vehicles' running costs) and `vehicleMaintenance`
  (`MAINTENANCE` / `VEHICLE_MAINTENANCE`) summed per column. `sameAs` marks a carrier whose rows are an earlier
  carrier's (TRAM gave ROAD's rows in a game); rows that are all 0 never get it. `fleet` is `calculateBalance` of
  all the company's vehicles over
  `[since, gameTime]` (maintenance and income entries; `running`: `Maintenance.VEHICLE` only; `maintenance`:
  `VEHICLE_MAINTENANCE`; `all`); `--vehicles` gives the same per vehicle. Without `--since`, a twelfth of a year
  back. Amounts are as the engine books them (costs negative). Not checked in a game yet.

### Town building parcels along a road (`parcels`, read only)

```
python3 tools/tf3ctl.py parcels --edge 9010 [--no-list]          # one road piece: its parcels on each side
python3 tools/tf3ctl.py parcels --rect=-100,0,400,300 [--list]    # every street piece in a box (at most 2000 m a side)
```

- Reads only (no warning to others, nothing sent). Towns put their buildings on parcels, which the engine keeps
  per road piece (edge), on its left and right. `parcels` asks the parcel system for them:
  `api.engine.system.parcelSystem.getSegment2ParcelData()` once (piece -> `ParcelData`, the two lists of parcel
  entities). A piece the map does not have has no parcels: `inParcelMap` false, 0 and 0. Only when that map cannot
  be read is `getParcelData(edge)` asked, and then only for a street piece (`source` says which).
- Per piece: `street` (it has `BASE_EDGE_STREET`), `node0` / `node1`, `from` / `to` and `length` (m, seen from
  above), `inConstruction` and `construction` (`streetConnectorSystem.getConstructionEntityForEdge`), `fields`
  (the `ParcelData` field names that were there: the tealdef has `leftEntities` and `rightParcels`; `leftParcels`
  and `rightEntities` are read too), and `left` / `right`: `count`, `built` (parcels with a town building, from
  `townBuildingSystem.getParcel2BuildingMap`), `area` (m²) and, unless `--no-list`, `parcels`: each one's `id`,
  `building`, `left`, `streetSegment`, `curveParam`, `offset`, and `x` / `y` / `z` (the mean of its faces' points)
  and `area` (its faces seen from above). Those come from the parcel's `PARCEL` component, read only when
  `api.type.ComponentType.PARCEL` is there (`parcelComponent`); `sideMismatch` counts parcels whose own `left`
  disagrees with the list they are in (0 when the field names are right).
- `--rect x0,y0,x1,y1`: the street pieces the octree finds round the box with an end or their middle in it (a
  piece that only crosses the box is left out; tracks are left out), sorted, counts only unless `--list`, at most
  400 listed (`truncated`), and `totals` (`edges`, `withParcels`, `left`, `right`, `built`, `inConstruction`).
  It also gives the edge ids for `--edge`. With `--list` in a town's centre the answer can be large.
- A piece whose `ParcelData` has none of the field names above has `unreadParcelData` (its keys, or what it
  prints as) instead of passing for 0 and 0; `totals.unreadParcelData` counts them. Both maps are read whole for
  each command, also for one `--edge`.
- An id that is no entity, or no road piece, is refused; every engine call is in pcall and asked only about
  entities the engine says exist.
- **Not checked in game yet** (written 2026-11-23): whether the map and the `PARCEL` component read in the GUI
  script, the field names, and the values.

### What stands near a point (`around`, read only)

```
python3 tools/tf3ctl.py around --at 1200,800 [--radius 100] [--kinds town_building,street,field] [--limit 200]
```

- Reads only (no warning to others, nothing sent). One walk of the octree
  (`octreeSystem.findIntersectingEntities`) over the square round the circle; each entity it gives, with the box
  the octree hands over, is looked at once and kept when it is within `--radius` (to its box, or to a road or
  track piece's line less half its width; `--radius` at most 2000 m). Nearest first, at most `--limit` (default 200, at most 2000:
  `truncated`, `total`); `counts` per kind; `scanned` (what the octree gave, at most 10000: `scanTruncated`, and
  `dropped`); `ms` (`octree`, `classify`, `total`: how long it took in the game, on `api.type.Clock`: the
  application time stays the same all through a frame, so it read 0 every time). The look at the entities stops
  after 2 s (it runs in one frame of the game's GUI): `timeTruncated`, and `looked` says how many were looked at.
- Per entry: `id`, `kind`, `name`, `x` / `y` / `z` (the box's centre), `box` (`x0`, `y0`, `z0`, `x1`, `y1`, `z1`),
  `sizeX` / `sizeY` / `height`, `dist`. Kinds, the first component found deciding: `street` / `track` (`BASE_EDGE`
  by its roadType; `template`, `from` / `to`, `construction` it belongs to, `halfWidth`), `node`,
  `town_building` (`TOWN_BUILDING`: `town`, `townName`, `construction`; its construction too, with `building`; a
  construction of a `building/...` file), `station` / `depot` / `industry` / `construction` (`CONSTRUCTION` by its
  stations, depots, industries; `fileName`; for each, up to 50 per answer: `place`, `ends` and `mouths` as `build`
  answers them, with `local`), `field` (`FIELD`), `town` (`TOWN`: its box covers the town), `asset` (`ASSET_GROUP`:
  trees, rocks), `model`, `moving` (vehicles, persons, animals), `map` (any box of 2000 m or more both
  ways but a road's, a track's or a town's, by its size only: what it was read as in `mapOf`; a game's entity 2,
  kind `other`, was a 14,336 m square, 2026-11-23) and `other`. `--kinds` takes some of them, or `all`; the default
  is all but `node`, `moving` and `map`. With `ms` on a clock that moves within the frame, the 2 s stop now takes
  effect.
- The boxes are the octree's bounding volumes: **axis aligned**, so a turned station or a slanting road reads
  larger than it is. Road and track widths (`halfWidth`, 6 m and 3 m) are **a guess**. What the octree does not
  hold is not listed (trees, if their asset groups are not in it).
- **Not checked in game yet** (written 2026-11-23): which entities the octree has, whether a town building's box
  is on its `TOWN_BUILDING` entity or its construction, the time it takes on a large map.
- `--lanes`: each `street` and `track` listed also gets `lanes`, as `lanes --edge` answers a piece (without the
  transport network), for the nearest 100 of them and within 2 s (the rest: `lanesSkipped`, and
  `lanesTimeTruncated`); the answer's `lanesRead` (pieces read), `lanesNote` and `ms.lanes`.

### A road's lanes (`lanes`, read only)

```
python3 tools/tf3ctl.py lanes --edge 9010[,9011,...] [--no-network]
```

- Reads only (no warning to others, nothing sent). Up to 20 road or track pieces by id (`around --kinds street`,
  `road --inspect-node` give them); each in the order asked, or an `error` (no such entity, no `BASE_EDGE`); `ok`
  when at least one was read, `read` / `asked`.
- Per piece: `edge`, `roadType` (`STREET` / `TRACK`), `edgeType` (`NORMAL` / `BRIDGE` / `TUNNEL`), `streetType`
  (the street template, `BASE_EDGE`'s roadTemplate), `roadStyle`, `node0` / `node1`, `from` / `to`, `chord`
  (straight metres between the ends), `distance` (`BASE_EDGE`'s own, as read), `width` (all lanes), `laneCount`,
  `tramTrackType` (from the lanes: `ELECTRIC` when a lane has `ELECTRIC_TRAM`, else `YES` when one has `TRAM`,
  else `NO`; `unknown` when a lane's modes did not all read as names), `tramLanes`, `busLanes` (`BUS` without
  `CAR`) and `hasBusLane`, `roadLanes`, `vehicleLanes`, `sidewalks` (lane numbers); `street`: what
  `BASE_EDGE_STREET` has of `streetType`, `tramTrackType`, `hasBus` (TF2's fields; the TF3 tealdef does not list
  them), and `tramMismatch` when its `tramTrackType` differs from the lanes'.
- Also per piece (written 2026-11-26): `tangent0` / `tangent1` (`BASE_EDGE`'s, both pointing `node0` to `node1`),
  `node0Position` / `node1Position` (the nodes' own points, `BASE_NODE`; left out for a node that does not read),
  and `endOffset0` / `endOffset1`: `from` (`position0`) and `to` (`position1`) less the node's point (`x`, `y`, `z`,
  `flat` on the map, `length`). A piece's end may sit beside its node (a narrow road joined beside a wide one's
  lanes: 4.5 m); `road --from-node ID --from x,y` builds such an end. Which way an offset runs against the lanes is
  not checked in a game yet.
- Per lane (`lanes`, `laneConfigs` of `BASE_EDGE`, at most 32): `index` (1 = the leftmost looking from `node0` to
  `node1`, as type.d.tl says they run), `atNode0` / `atNode1` (the 0-based numbers `road --inspect-node`'s
  `laneConnections` use at each end: `index - 1` and `laneCount - index`), `vehicleIndex` (among the lanes with a
  vehicle mode, 1 = leftmost) and `outer` (the first or last of them), `side` (`left` / `middle` / `right`, by
  the widths alone: a lane within a quarter of its width of the middle is `middle`), `centre`, `left`, `right`
  (metres from the piece's middle with the offset, + to the right), `forward` and `direction` (`node0->node1` or
  `node1->node0`), `modes`
  (transport modes by name: `PERSON`, `CARGO`, `CAR`, `BUS`, `TRUCK`, `TRAM`, `ELECTRIC_TRAM`, `TRAIN`, ...),
  `modeKeys` (the keys as read; names by `enum[name]` for type.d.tl's sixteen, `unnamed` when one has none,
  `modesTruncated` past 64 keys), `speed` (m/s) and `speedKmh`, `width`, `offset`, `height`.
- `network` (unless `--no-network`): the piece's `TRANSPORT_NETWORK` edges in the engine's order (at most 64;
  `networkCount`): `index` (0-based), `modes`, `speedLimit`, `length`, `width`, `geometry`, `offset` (a cubic
  offset spline's). They are not matched to the lanes here.
- `centre` is **worked out**: the widths laid side by side left to right, plus the lane's `offset`. The base's
  templates give offset as a small nudge (town_new_medium_tram_electrified: sidewalks 0.15 / -0.15, the tram
  lanes -0.5 / 0.5), so + to the right is a guess from those numbers; `side` does not use it. Without every
  width, `side` comes from the lane's number alone and there are no metres. Two pieces that meet end to end
  (node1 to node0) keep left and right; meeting node1 to node1, one's left is the other's right.
- **Not checked in game yet** (written 2026-11-23): whether the game's `laneConfigs` keep the template's order
  and offsets, whether `transportModes`' keys are the enum's values (`modeKeys`: a sidewalk should read
  `CARGO,PERSON`), what the transport network's edges are per lane.

### Parallel strips (`strips`, read only)

```
python3 tools/tf3ctl.py strips --edge 9010[,9011,...] [--limit N] [--gs]
python3 tools/tf3ctl.py strips --at X,Y [--radius R] [--limit N] [--gs]
```

Written 2026-11-26 from the API's type definitions (`baseParallelStripSystem.getStrips`,
`parallelStrip.getStripInfo` / `isTunnel` / `isBridge`, the `BASE_PARALLEL_STRIP` and `BRIDGE` components).
**Seen in a game** (2026-11-26, a flat test map): three tunnel tracks, 2669 (0,0 to 100,0), 2671 (100,0 to
200,0) and 2673 (0,5 to 200,5), are one strip (TUNNEL, RAIL), and its `rangeGroups` are
`[[2669 0-1, 2673 0-0.5], [2671 0-1, 2673 0.5-1]]`: **a range group is one section of the strip cut across**
(the tracks side by side in that section, each with the part of its piece it uses), not one track. A piece
longer than a section is split between groups (2673). A branch leaving at 100,0 is a strip of its own.

- Reads only (no warning to others, nothing sent to the game). The engine joins tracks laid side by side into a
  "parallel strip" (the base's tunnel and bridge walls are built per strip). `--edge`: up to 20 piece ids
  (`around --kinds track` gives them); `--at x,y`: the track pieces whose curve passes within `--radius` metres
  (initially 30, at most 500) of the point. Each strip met is read once; at most `--limit` strips (initially 20,
  at most 40; more: `stripsTruncated`), within 2 s (`timeUp`; with `--gs` the game script's clock counts whole
  seconds, so up to about 3 s).
- `asked`: per piece asked or found, `strips` (the strip ids `getStrips` gave) or an `error`; `missing`: ids
  the engine does not have. `ok` is false only when every `--edge` is missing ("no such piece"). `scan` (with
  `--at`): the point, the radius, how many pieces and tracks were met;
  `dropped` when the octree gave more than the list holds (then "no track" may mean "not all looked at"),
  `timeTruncated` and `looked` when the 2 s ran out during the scan.
- Per strip (`strips`): `strip`, `stripInfo` (`carrier` RAIL / TRAM / ..., `edgeType` NORMAL / BRIDGE / TUNNEL,
  `edgeTypeIndex`), `isTunnel`, `isBridge`, `groupCount`, `groupsTruncated` (true past 64 groups: only the first 64 are read, and `length`,
  `groupsInOrder`, `edgeShares` and the ends' `joinsGroup` cover those only; `groupsTruncatedWhy` says so), `length` (the sections' lengths added up, metres;
  missing when a curve did not read), `curvatureMean` (signed, 1/m, + turns left), `groupsInOrder` (2 groups or
  more: true when each group joins the next, so the list's order is the order along the strip; false otherwise,
  a guess either way), `edgeShares` (per piece: `edge`, `groups` it is in, `share` = the part of it used, 1 =
  all), `deadEnds` (`group`, `at`, `node`, `edge`), `laneType` (always `"unread"`), `bridge` (the
  `BRIDGE` component's intervals: `splines`, `railingModels`, at most 8 `models` with `name` and `at`),
  `rangeGroups` (as read: `edge` and `bounds` only) and `unread` (what this strip lacked).
- Per group (`groups`, one section cut across): `edges` (the tracks' pieces side by side), `ranges` (per
  track: `edge`, `bounds`, `share` (the part of the piece, 0 to 1), `length`, `from`, `to`, `across` and `ends`),
  `length` (the section's length: the mean of its ranges', with `lengthMin` / `lengthMax`; `lengthWhy` when a
  curve did not read), `curvature` (`mean`, `maxAbs`, `turnDeg`), `width` (metres between the outermost tracks;
  5 for the two tracks above) and `joins` (the groups this one touches).
- A range's `across`: metres from the group's first range, measured between the ranges' middles, + to the right
  looking along the first range (the example's 2673 is -5); nil when a middle could not be worked out (the
  group's `acrossWhy` says why, and its `width` is nil). A range's `ends` (`begin` and `end`): `at`, `edge`, `bound`, `node`, `trackPieces` and `kind`:
  `joinsGroup` (the same piece's same bound, or the same node, is in another group: `joins` lists them;
  `junction: true` beside it when that node has 3 or more track pieces, a fork as well; a `junction` end has it
  too, so `junction` alone finds every fork),
  `deadEnd` (1 track piece at the node), `continues` (2), `junction` (3 or more), `insidePiece` (the bound is not
  0 or 1 and no other group goes on from it), `unknown`.
- Length and curvature are **worked out** here: a piece's curve is taken as the Hermite of `BASE_EDGE`'s
  `position0/1` and `tangent0/1`, and a range's `bounds` as that curve's parameter (both guesses). `pieces`
  lists the pieces met (`from`, `to`, `tangent0/1`, `length`, `laneCount`).
- `unread` (the answer's): `lane.type`, the railing intervals, the dead-end intervals, `railingWidth` and the
  need-entry flags are given only to the tunnel's `updateFn`, so they are never read; then whatever did not read.
- `--gs` runs the same reader in the probe's game script (`where: "gs"`), through `eval --gs`: only with
  `"eval": true` in the configuration file and the mod setting `--param hummer_remote_probe:gameScript=2`.
  Without `--gs`, `where: "gui"`. The game script keeps eval's answer for about a minute, and a strips answer
  may be large (up to 1 MB): with `--gs`, use a small `--limit` and do not save just after.
- To check in a game: whether the GUI state has `baseParallelStripSystem`; how `rangeGroups` reads (or
  `rangeGroups_native`, `groupsFrom`); whether `getStripInfo` works in both states; whether a tunnel's strip has a
  `BRIDGE` component; the sign of `across`; whether `bounds` are the curve's parameter; whether the groups are
  listed in order along the strip; `--at` round a node where a street meets a track (`getNodeTrackSegments`
  given a street's node).

### Where a construction fits (`fit`)

```
python3 tools/tf3ctl.py fit --res depots/road/road_depot/road_depot.con --at 1200,800 [--radius 100] [--angle 1.5708]
python3 tools/tf3ctl.py fit --res road_depot --at 1200,800 --mouth 0,-35 [--link 8,40] [--link-edge] [--houses 5]   # + a link road
python3 tools/tf3ctl.py fit --res <station .con> --at 1200,800 --mouth 0,-12 --track --houses 5 [--catchment 150]
python3 tools/tf3ctl.py fit --res x.con --at 1200,800 --size 20,30 --check 0      # read only: no engine check
```

- Builds nothing. Its box: `--size W,D[,X,Y]` (in its own frame), else the engine's box for it at the point,
  unturned (one `build --dry-run --engine-check`). Then one `around` over the circle and what may reach into it,
  and the search here (tools/tf3ctl.py `fit_search`, plain functions tested without the game): places from the
  point outwards (a grid every `--step`, default 4 m), each turn (`--angle`, else four quarter turns), kept when its
  turned box keeps 0.5 m from every box around lists (not towns, trees, nodes, what moves or map, nor
  any box of 2000 m or more both ways: the map's own, which stood in the way of every place before, 2026-11-23) and from each road
  and track piece's line by its half width. `--mouth DX,DY` (a road end in its own frame: the `local` of a
  `connectable` mouth in `build`'s answer, or of `around`'s `mouths`; a road depot's is 0,-35, measured
  2026-11-23) tries instead only places from which one short straight road joins that mouth to a road piece of no
  construction: the mouth is never put on the road's node (a road depot's mouth on a dead end's node, two nodes
  at one point, was refused as not buildable with and without `--join-streets`, 2026-11-23). The link runs
  straight out of the box face the mouth is on (a mouth outside the box: the side it is beyond), `--link MIN,MAX`
  metres (default 8,40) from the mouth to the road's centre line; it ends on a node of a free road piece, at 60
  degrees or more from every piece there (a dead end: straight on or up to 120 degrees off it; at 30 the two
  roads' widths overlapped some 16 m out), each turn every 15 degrees, the places nearest the point first.
  `--link-edge` adds, after every node's, links ending on a piece's middle, 45 degrees or more across it and 4 m
  or more from its ends (off by default: `road` joins nodes only, so a piece ending on another's middle makes a
  new node there, not checked in a game; with `--angle`, only a piece whose way gives that very turn). The link keeps its half width (the road's
  it joins, at least 3 m) and 0.5 m from every other box and piece. With `--track` the mouth goes right on the end
  of a track piece, as before (the pieces at that end may meet the box there). Without `--mouth` nothing of this,
  as before; `mouthHint` gives the mouth of the same construction standing near, when around lists one.
  `--houses N`: at least N town buildings within `--catchment` (default 150 m) of the box's centre.
- Then the best `--check` places (default 3, 0: none) are asked of the engine in turn (`build --dry-run
  --engine-check`: this counts as changing the game, ask for it first); the first it would build is the answer:
  `place` (`x`, `y`, `angle`, `offset` from the point, `centre`, `houses`, `roadDist`, `link` with `--mouth`,
  `joinAt` with `--mouth --track`), `build` (the command to build it), with `--mouth` `link` (`from`: the mouth,
  `to`, `length`, `on` node or edge, `pieces`) and `road` (`road --from=... --to=... --snap 3`, to give after the
  build: its from snaps to the mouth's new node; the road piece is not asked of the engine), `refusedFirst` (the places the engine refused, with their `hits`). A place the
  engine calls buildable only with warnings, or with town buildings it would take, is not taken: that verdict is
  in the engine's own context, and the build gathers no fields or buildings (a road refused so, 2026-11-23). A
  place with `errorState.infos` only is refused too (see `build`: such a build is refused, 2026-11-23), and so is
  one with `errorState.messages` and `critical` not set (see `build`: refused `衝突`, 2026-11-26). An
  engine that cannot be asked stops it (`checked: false`), not counted as a refusal. None free: `ok: false`, "no
  free place", and `blockers` (what stood in the way of most places: id, kind, name, place, count);
  `tooFewHouses` counts free places with too few houses. At most 200000 places are tried (each against the
  obstacles near it only; about 2 s for 85000 in a 1600-house town): `complete` false and `searched` (how far
  out it went) when it stopped short, and the error names that distance. The grid has at most a million points
  (`--radius` / `--step`). `--check 0` answers the search's best place unchecked (`checked: false`).
- The boxes are the octree's (axis aligned: a turned thing reads larger) and the widths a guess, so the search
  only narrows the places; the engine's check decides. Water (a harbour) is not looked at.
- **Checked in game** (2026-11-23): a road depot's fit without `--mouth` near a town, its `build` built at once.
  **Not checked in game yet**: `--mouth` with its link and `road` (written 2026-11-23 after the node was refused).

### Whether a place can be got to (`reach`, read only)

```
python3 tools/tf3ctl.py reach --api                       # which engine functions are there (calls none)
python3 tools/tf3ctl.py reach --target 51                 # an industry / town building / station / construction
python3 tools/tf3ctl.py reach --town 11 [--limit 20]      # a town's targets counted, its problems
python3 tools/tf3ctl.py reach --problems                  # every town's problems (Disconnected, Overlength)
python3 tools/tf3ctl.py reach --from 4100 --to 51 [--mode walk|drive|lines|all] [--radius 40]
python3 tools/tf3ctl.py reach --from=-120,880 --to 51 --mode walk   # a point x,y as an end
python3 tools/tf3ctl.py persons --town 11 [--limit 2000]  # a town's residents, with what they reach
python3 tools/tf3ctl.py persons --destination 51          # those with the industry as a destination (its workers)
```

- Reads only (no warning to others, nothing sent). Made to find out why a town's people do not go to a workplace.
- `--target E`: the engine's destinations, `api.engine.util.pathfinding.getTargetsByLandUse()` (read once per
  command; every target of the map is in it, only the entries asked about are read in full). The answer has
  `entries`: one per list the entity is in, with `isReachableWalk`, `isReachableDrive`, `isReachableLines`,
  `capacity`, `freeCapacity`, `destinationWeight`, `edgeWalk` / `edgeDrive` (`entity`, `index`: the network edge
  the target is reached by), `landUseKey` (the list's own key) and `landUseGuess`; `counts`; `landUse` (the
  entity's own `PERSON_CAPACITY` type, to check the guess by); `found` false with `why` when it is no target (a
  home, an industry without workplaces). The answer is read by pairs as well as by index (a table from 0, or keyed
  by name, reads too); when it reads as no targets at all, `targetsRead` is false, `found` is null (not "no
  target") and `raw` describes what came (type, `#`, first keys, a few levels down); `reach --town` says so in
  `targetsWhy` and gives no `notTarget`. `read` says how it was read (`targets` or `top`, then `index`, `pairs`,
  `index1` / `index0` for a `targets` pair that only reads by number, and `flat` for entries without a list round
  them; `targets` is read by name, else as a getter, else from the metatable, and `raw.probe` / `raw.fieldProbe`
  say what each read gave: a type (with what a userdata prints as), nil, or the error; `targets/values` when its
  `__index` gives the pair as two values (`probe.indexCall` lists them); when nothing comes, `probe.other_*` has
  other names and the object read by number, for the next look); `targetLists[].read` how each list was; one that would not read
  makes a missing entity's `found` null too. A construction stands for its industries, town buildings and stations, a
  town building also for its PersonCapacity entity (`candidates`). With the building's town (or the closest town
  of an industry's construction) come `townProblems` (`api.engine.util.town.getTownProblems`: `problem` and the
  towns it is `with`).
- `--town T`: its buildings (`townBuildingSystem.getTown2BuildingMap`, at most 5000 read) by kind (`byKind`), the
  target entries of its shops and workplaces counted (`counts`: `walk`, `drive`, `lines`, `none`) and the first
  `--limit` listed, those out of reach first; `notTarget` counts the non-residential buildings that are no target;
  `problems` as above.
- `--from A --to B`: whether there is a path, by `api.engine.util.pathfinding.findPathNodeToNode` with
  `TransportMode.PERSON` (`walk`) and `CAR` (`drive`), one search per mode. An end is an entity or a point: the
  building's own `PERSON_CAPACITY` `personNodes` (walking) / `vehicleNodes` (driving), a target's `edgeWalk` /
  `edgeDrive` nodes, a station's terminals (`personNodes` walking, `vehicleNodeId` driving), a road or track
  piece's (`BASE_EDGE`) own transport network edges that carry the mode (their `conns`; `from.edge` gives its
  `node0` / `node1`), a junction's (`BASE_NODE`) the same (a junction with no network edges of its own: its
  network's nodes, modes not checked: `modesUnread`), else the network nodes within `--radius` m (default 40, at most
  500) of its position or the point (`findTransportNetworkNodesInCircle`); at most 32 nodes an end. A piece or a
  junction never takes the circle, so `--radius` does not change its answer (a piece without a lane for the
  mode: `found` null and `why`, which also tells a piece whose lanes for the mode give no node). A node both
  ends have from their circles, or that one end has from a circle wider than 40 m, says only that the circles
  overlap: it is left out of each end that had it from a circle (of both, when both are circles;
  `sharedNode`, `droppedFrom` / `droppedTo`) and the rest searched (`fromNodes` / `toNodes` are the nodes
  searched); only when an end has nothing left: no search, `found` null, `trivial: true`, `why` (try a smaller
  `--radius`). A path found so with a circle wider than 40 m may start at a node of the circle next to the
  other end (a piece joined to it), not where the point is (`wideNote`). A node both ends have of their own (a
  piece, a station, a target), at any radius, or that one end has of its own and the other from a circle of
  at most 40 m, is `found: true`, `sameNode: true`, with `sameNodeFrom` / `sameNodeTo` saying where each end
  had it (`circle`, `edge`, `node`, `terminal`, `target`, `personCapacity`). A circle is flat (a point and a
  radius, no height): round a point by a bridge, or under one, it holds the nodes above and below at any
  radius, 40 m too, so an end from a circle may start on the wrong level (`circleNote` says so on each search
  with a circle); give the road piece's id as the end to be sure. In versions that still took a road piece's
  id as a circle (before a change on 2026-11-24), 200-300 m circles made an unconnected pair (a ground road and a
  piece on a pier) `found: true`, `edges: 0`, `sameNode: true`, like connected ones. After that change (a piece's
  id ends at the piece's own nodes) and the rule that leaves out a wide circle's shared node, with piece ids as
  the ends that pair was `found: false` and connected pairs (a highway's two carriageways, an upper road joined by
  a bridge) were `found: true` with 3 `edges` (2026-11-24). Whether a point and a wide circle tell that pair apart
  is not measured. Per mode in `paths`: `found` (null when an end
  has no nodes: `why`), `edges`, `pieces` (network entities on the path; the first 50 in `pieceIds`), `ms`, and
  where the nodes came from (`fromFrom` / `toFrom`); a miss has `unverified: true` until a game shows the search
  finds such paths at all (first try two places known to connect); a search of 100 ms or more is logged. The
  engine gives no cost. There is no line path search to
  call: `lines` gives the target's `isReachableLines` only (`--mode lines` does no search).
- `persons --town T` lists the people whose home is one of the town's residential buildings
  (`getSimPersonsForDestination` of each); `persons --destination E` those with E as a destination (E must have
  a `PERSON_CAPACITY`). Every person of `persons` now has `reachable` (`walkDrive`, `lines`: the engine's
  `landUse2ReachableWalkDrive` / `landUse2ReachableLines`, how many destinations of each land use the person
  reaches), and `summary.reach` counts, per place of those lists, how many listed persons reach at least one
  (`none`: nothing either way).
- **Not checked in game yet** (written 2026-11-23): whether `getTargetsByLandUse` and `getTownProblems` are there
  in the GUI script (`reach --api` tells), the shape of `getTargetsByLandUse`'s answer, which land use each of its
  lists is (two lists: guessed commercial, industrial) and the same for the two numbers of `reachable`, whether
  `findPathNodeToNode` finds walking paths between these nodes (another mod's notes say it gave nothing between
  station terminal nodes), how long a search takes on a large map; for a piece or a junction (written
  2026-11-24), what its network's edges and their `conns` are in a game (whether a piece's lanes end in its
  junctions' networks, so two joined pieces share a node, or only meet through the search) and whether
  `transportModes` reads by `pairs`.

### My Mods from the main menu (`modhub`)

```
python3 tools/tf3ctl.py modhub status [--folder my_mod_1] [--wait 30]   # read only
python3 tools/tf3ctl.py modhub validate my_mod_1 [--timeout 300] [--messages 50]
python3 tools/tf3ctl.py modhub publish my_mod_1 --public yes|no --changelog "..." --first-upload [--version X.Y.Z] [--dry-run] [--timeout 900]
python3 tools/tf3ctl.py modhub publish my_mod_1 --public yes|no --changelog "..." [--previous-revision N] [--version X.Y.Z] [--update-metadata] [--dry-run]   # update
python3 tools/tf3ctl.py modhub publish-clear --yes
```

The base's MOD hub > My Mods page lists the mods in `<user data>/staging_area/<folder>/` and validates and uploads
them through one C++ object, `api.type.modhub.ModPublishHelper` (its buttons call its methods; no event is fired).
In the main menu (a game launched by `launch` / `restart`, before a save is loaded) the probe makes its own one.
`status` and `validate` use only its reading part; `publish` (below) is the one upload, held in narrow bounds. No
other method that changes a staging mod (`setRemoteModId`, `refreshMod`, the image setters, ...) and none of
`api.modhub`'s writes (subscribe, rate, report, log in or out, ...) are called anywhere, and the tests check that,
along with `publish`, `abortPublish` and `PublishSettings` appearing only in the one marked block of
`content/remote_modhub.lua`. Inside a save all three commands are refused.

- `status` answers whether `ModPublishHelper.new` worked (or the game's error message as it is), `hasPrivilegedApis()`,
  the backends, mod.io's state (initialized, start-up check done, busy / uploading, logged in as true / false; no
  names), and for each staging mod: the folder, its id's value, the title, `state` (Sync, Ready, Publishing,
  HasResult), `modhubId` (valid, value: the mod.io id of an earlier upload), `modhubDetails` (what mod.io holds:
  found, `visible`, title, version) and whether the page would upload it as new, update it, or warn that the mod.io
  mod is gone (`upload`: new / update / remoteMissing). It waits up to `--wait` seconds for mod.io to be ready and
  for the staging mods to leave Sync (with `--folder`, only that folder's mod), then answers what it has
  (`timedOut` says what it was waiting for).
- `validate FOLDER` runs the helper's `validate`, as the page's Re-Validate button, calls `update()` every frame
  until it is done, and answers the result as the page counts it (`text`, counts of Critical / Error / Warning,
  the first messages) with `criticalPc`, `criticalConsole`, `levelPc` and `levelConsole`. Progress goes to stderr
  every 15 s. It waits up to 30 s for mod.io to be ready and up to 60 s for the mod to leave Sync; a mod in
  Publishing or HasResult (an upload has it) is not touched. A mod the helper does not know yet counts as in Sync,
  as on the page. `--timeout` covers the whole command, these waits included; past it a running validation is
  aborted (`abortValidation`, as the page does when it closes). Only the folders listed in `modhub.validateFolders`
  of the configuration file are taken (none by default).
- Making the helper makes the game sync the staging mods with mod.io: read requests to mod.io, no writes.
- The helper is made once, by the first modhub command that finds mod.io ready. If `ModPublishHelper.new` fails, the
  probe keeps that error and does not try again while the game stays in the main menu: every later modhub command
  answers the same error. Restart the game to try again.
- `validate` counts as changing the game (`--owner` warnings): it runs the validator for minutes and aborts a
  validation already running for that mod, e.g. one a person started on the My Mods page. Do not open My Mods while
  it runs: the page makes a helper of its own.
- `status` and `validate` worked in game (2026-11-22): the menu probe made `ModPublishHelper` although it is marked
  "privileged api, not available to mods", a staging mod's id reads `StagingArea,<folder>`, and a new mod read
  Ready with no valid `modhubId`. Other staging mods may stay in Sync for minutes; `status` without `--folder` waits
  for all of them.

#### Uploading a mod (`modhub publish`)

`publish FOLDER` uploads a staging mod to mod.io as the page's Upload / Update button does: either a **first
upload** (a new mod page, with `--first-upload`) or an **update** of the mod.io page the folder was uploaded to
before (without `--first-upload`). The page uses the same call for both (`ModPublishHelper.publish`) and only names
the button "Update" when mod.io holds the mod; this tool never guesses which one is meant. A new mod page or a
public mod cannot be undone from the game, so every one of these must hold, or nothing is sent:

- The folder is in `modhub.publishFolders` of the configuration file (separate from validate's list; none by
  default, and tf3ctl sends the list with the command, so the mod checks it too). A folder already on mod.io
  is also held to its mod.io id in `modhub.publishedIds`: `--first-upload` is refused for it, and an
  update only goes when its fileid file holds that id (a lost fileid file would otherwise make it look new).
- `--public yes|no` (no default) and a non-empty `--changelog` are given.
- `_metadata/mod.io_fileid.txt` in the staging folder (the game writes it after the first upload, with the mod.io
  id; it is what makes the next upload update the same page): with `--first-upload` it must **not** be there (else
  a second page would be made); without `--first-upload` it **must** be there and hold one id (else the update
  would make a new page). The two mix-ups are refused before anything is sent.
- A `_metadata/0.png` that is a PNG of at least 512x288 and at most 8 MB (mod.io's limits; the page refuses without
  it, "No valid cover image found").
- `_metadata/modinfo.json` is there and its fields fit, counted in characters (not bytes): `name` (the mod.io name)
  at most 50 and `summary` at most 250 (mod.io's limits; mod.io refuses a longer name only after the upload began,
  "code 13009"), `description` and `--changelog` at most 50000 (this tool's guard: mod.io writes no limit for them).
  name, summary and description are not empty; `tags`, if given, is a list of strings. `--dry-run` answers each
  length with its limit (`local.metadata`).
- No publish mark (below) is there.
- An update only: `mod.json`'s `revision` is a whole number above the last one uploaded to that mod.io page. The last
  one is the highest `revision` that `publish_history.jsonl` (below) records for that folder and mod.io id (uploads
  mod.io took: success, partial errors, a late fileid). When the history has none (an upload from before the history
  kept the revision), give `--previous-revision N`, the revision now on mod.io; it is refused for a first upload,
  and when the history has a revision it must agree with it.
- `--version X.Y.Z` (optional, first upload or update): whole numbers without leading zeros, Y and Z 0-99, and the
  same number as `mod.json`'s `revision` written X*10000 + Y*100 + Z (revision 10003 takes only 1.0.3; revision 1
  only 0.0.1). The mod checks it again against the revision the tool sends, and the tool refuses the upload when
  the mod's dry run would not send it (an older remote_probe in the game ignores it).
- `--update-metadata` (optional, an update only; refused with `--first-upload`): see `updateMetadata` below. The
  tool refuses the upload when the mod's dry run would send another `updateMetadata` than asked (an older
  remote_probe in the game always sends true).
- In the game, a first upload: the mod is Ready, its `modhubId` is not valid and mod.io holds no details for it
  (new). An update: the mod is Ready, its `modhubId` is the id of the fileid file, mod.io holds details of that mod
  (without them the page warns the mod got deleted on mod.io and would make a new one: refused), and `--public no`
  is refused for a mod public on mod.io (the page's "Set Public" box is disabled then; a hidden one may stay hidden
  or turn public). Both: mod.io is initialized, allows uploads and is neither busy nor uploading; someone is logged in (otherwise the answer names
  `requiredUserAction: "login"` and stops: the page would show its login window); the local cover is set.
- A fresh validation (run first, as the page does before it enables the button) has no critical issue and neither
  `levelPc` nor `levelConsole` at Error or Critical: there the page asks a person to "Proceed Anyway", which this
  does not answer.
- One upload per launch of the game.

`--dry-run` goes through all of the above, including the validation, and answers the settings it would send; it
never calls `publish`. For an update the answer also has `update`: the mod.io id (`modioId`), the name that goes up
(`name`, from modinfo.json) and the name, visibility and version mod.io shows now (`modioTitle`, `modioVisible`,
`modioVersion`), the new and the last revision (`revision`, `previousRevision`, `previousFrom`: the history or
`--previous-revision`) and the changelog. Every answer has `updateMetadata` (true / false: whether modinfo.json's
name, summary and description are sent) and `updateMetadataNote` or, for an update with `--update-metadata`,
`updateMetadataWarning`: the mod.io page's description will be overwritten and has to be put back afterwards.
Without `--update-metadata` the note also names a modinfo.json name that differs from mod.io's title (it stays).
With `--version` the answer has `additionalMetadata`, what the mod
sends (`{"version": "X.Y.Z"}`). Without `--dry-run` the tool runs the same dry run first (a refusal there leaves nothing
behind), then writes a **publish mark**, `$XDG_STATE_HOME/tf3ctl/publish_pending.json` (`~/.local/state/tf3ctl/`
without it; folder, owner, time, visibility, first upload or update, mod.io id, updateMetadata, revision, version), and only then sends the
upload. While a mark is there, every publish
is refused. The mark goes only (1) when the upload succeeded without partial errors and the fileid file appeared
(within 60 s) holding the mod.io id the game answered (for an update the file is there from before, so this only
compares the game's answer with its id; an update the game answers with another mod.io id is not a success, and
the mark stays), or (2) by `modhub publish-clear --yes`, which a person runs
after looking at the account's mods on mod.io (refused while the running game says the upload is still
Publishing). Any other end (a failure, partial errors, a refusal after the mark, a timeout, a lost game) leaves it.
Every upload sent also adds one line to `publish_history.jsonl` next to the mark (time, owner, folder, visibility,
first upload or update, updateMetadata, revision, version (`--version`, else null), outcome, mod.io id, fileid), success or not; the next update compares its
revision with it. While a mark is there, or while the mod refuses a quit because the
upload is Publishing, `quit --kill` and `restart` do not kill the game, not even with `--force`. **Do not load a
save or quit the game by hand from the menu while an upload runs.**

The settings are built as the page builds them for a mod of the My Mods tab (`mod_manager_react_util.tl`): a new
`PublishSettings` with `setPublic` from `--public` (the page's "Set Public" box, false by default for a new mod and
mod.io's visibility for an update), `updateMetadata` (one boolean for the name, summary and description together;
the API has no field for each), `changeLog` from `--changelog`,
`isSavegame = false` and `issuesConfirmed = false` (no "Proceed Anyway" was asked). With `--version`,
`additionalMetadata = {version = "X.Y.Z"}` too (the API: "Free-form extra metadata merged into the upload's
metadata"; the page sets it only for savegames); without it, additionalMetadata is not set. The answer has them all.

`updateMetadata` differs from the page in one case. The page sends true for both (its default; the box is disabled
for a new mod). This tool sends true for a first upload (the new page needs them), but **false for an update unless
`--update-metadata` is given**: with true, the game replaces the mod.io page's name, summary and description with
modinfo.json's, and a description written on mod.io by other means (e.g. a longer HTML one through mod.io's API)
is lost. Give `--update-metadata` only when the name or the summary has to change, and put the description back
afterwards.

After `publish` the command answers its progress every 15 s and waits for HasResult up to `--timeout` (default 900
s, the whole command). The result is answered as the game gives it: success with the mod.io id and any partial
errors (the page's "Upload Failed" list), or the error's code, debug message and localized message. Then, as the
page does (at once after a failure, at its Ok button after a success), the probe calls `abortPublish` to clear the
result; it never calls it before HasResult. Past `--timeout` the upload is **not aborted** (the page never aborts
one in progress, and what would be left on mod.io is unknown): the answer says the outcome is unknown, the mark
stays, and `quit`, `load` and `newgame` are refused while the mod is still Publishing, so the game can finish it.
`modhub status` then shows the result and `publishedThisLaunch`.

- **Checked in game:** a first upload (2026-11-22): mod.io took the mod, and the fileid file held its id. An update
  sent with `updateMetadata = true` (2026-11-23): the mod.io page's description (HTML put there through the API)
  was replaced with modinfo.json's plain text.
- **Not checked in game:** an update with `updateMetadata = false` (whether the page's name, summary and
  description then stay as they are); whether the game writes `mod.io_fileid.txt` at the result or only at the
  page's Ok (`abortPublish`); whether `setPublic = false` makes a hidden mod on mod.io; what mod.io's `version`
  holds after an upload (it is only shown, never compared); whether `--version` (additionalMetadata) reaches the
  version of the file on mod.io (without it the game sent "1.0" for revision 10003).

### Other mods' commands (`mod`)

```
python3 tools/tf3ctl.py mod --list                       # read only: the mods with commands, and their commands
python3 tools/tf3ctl.py mod my_mod                       # read only: that mod's commands (or why it has none)
python3 tools/tf3ctl.py mod my_mod hello '{"who": "me"}' [--timeout 30]   # run one: its JSON answer
python3 tools/tf3ctl.py mod my_mod hello '{"who": "me"}' --read-only      # run it only if tagged reads
```

`--timeout` is 6-125 s for a command (default 30) and 5-600 s for a list (default 60); a value outside is refused.
`--list` stands alone: with a mod's id, a command or JSON after it the tool stops with an error (exit 2) and sends
nothing (one mod's commands: `mod my_mod`). `--read-only` takes no value and goes with a command only.

The probe relays the base game; a mod can add commands of its own on top of it. A mod does so by shipping one file,
`content/remote_probe_ext.lua` (required as `<modId>::/remote_probe_ext.lua`), that returns a table of commands:

```lua
return {
	api = 1, -- the form of this file (this probe reads 1; a newer one is refused)
	commands = {
		hello = {
			tag = "reads", -- "reads": only reads the game. "changes", none or anything else: changes the game
			description = "the game's date, and the arguments back",
			run = function(args, ctx) -- args: the JSON arguments as a Lua table ({} when none were given)
				return { date = ctx.now().date, args = args } -- the answer: a table or a value JSON can hold
			end,
		},
	},
}
```

`examples/remote_probe_ext_sample/` is a whole mod with two commands, `hello` (reads) and `speed` (changes the
game: 0-4, answered from the engine's callback). Copy the folder into the game's mod folder as
`remote_probe_ext_sample_1`, enable it for the save with the probe, and `mod --list` shows it.

- **Where it runs.** The probe requires the file in the game's GUI Lua state, in its `guiUpdate`, and calls `run`
  there, one command at a time. What only works in the speed control's recipe (opening windows, the base's vehicle
  modules) is not reachable from it yet. A file is required once per load: a changed file needs a new load, and a
  new file a restart of the game (the game caches mod files at start).
- **`mod --list` runs every such mod's file.** To list the commands, the probe requires the `remote_probe_ext.lua`
  of every mod it looks in (below), so each one's top-level code runs in the game's GUI Lua state, whether or not
  you meant to use that mod. Asking one mod (`mod my_mod`, `mod my_mod hello`) requires only that mod's file.
- **The tag is the mod's own claim.** `tag = "reads"` is what the mod's author says the command does; the probe does
  not check it. A command tagged `reads` that changes the game is sent like `status`, without the owner check.
- **Which mods are looked in.** Those the user profile lists as installed and those with settings in the running
  game, not the official ones (`ug_*`). The GUI cannot tell which mods are enabled for the save. A mod that is not
  enabled is expected to have no file to require, and then is left out like a mod without the file (not checked in
  game yet: if the game resolved such a file, its top-level code would run there). `broken` lists the files that are there but do
  not work (they do not compile, raise, return no table, or ask for a newer `api`).
- **The answer.** `run` returns the answer, or `nil, "message"` for an error. The tool prints
  `{ "ok": true, "mod", "command", "tag", "result": <the answer>, "seconds" }`. To answer later (from an engine
  callback), call `local finish = ctx.defer()` and then `finish(result)` or `finish(nil, "message")` once; without it
  within `--timeout` less 5 seconds the answer is a timeout error, and a later `finish` is ignored.
- **Errors are answers.** A Lua error in `run`, a `nil` answer, an answer JSON cannot hold (a function, a
  userdata, a table that holds itself, NaN, more than 20 deep, more than 1,000,000 characters), a missing command or
  mod: each comes back as `{ "ok": false, "error", "kind" }` (`kind`: `noExt`, `broken`, `noCommand`, `error`,
  `noAnswer`, `badResult`, `timeout`), and the probe goes on. What `pcall` cannot catch is the mod's own: an engine
  assertion in an api call it makes, or a loop that never ends.
- **The owner check.** A command tagged `reads` is sent like `status`. Any other is sent first as a read (`modRead`),
  which the mod refuses without running anything (`needsChange`), and then again as `modChange`, which counts as
  changing the game: with `"ownerCheck": true` it goes only to the game this `--owner` started ("Only the owner who
  started the game changes it"), on a shared game it goes as `event` does, and `status` shows it as `lastAction`.
- **`--read-only`.** Only a command its mod tags `reads` runs. Any other is answered `needsChange` by the mod
  without running, and the tool does not send it again: exit 4, `"refused": "not-read-only"`. It goes without the
  owner check, as `mod --list` does. The tag is still the mod's own claim (above): `--read-only` holds a mod to what
  it says, not to what its command does.
- **For a guard outside.** A guard that decides by a command's shape alone (not by its answer) may let these two
  forms through as not changing the game: `mod --list` (alone), and `mod <modId> <command> [JSON] --read-only`
  (the flag spelled exactly, anywhere after `mod`). `mod <modId>` (one mod's list) also only reads, but is not one
  of these forms: a guard holds it like any other `mod` command.
- **`ctx`.** `mod`, `command`, `id`, `tag`, `owner` (the `--owner`), `timeout`; `log(msg[, level])` (a line in the
  game's log with the mod's name); `try(fn)` (fn's value, or nil when it raised); `call(fn, ...)` (pcall);
  `array(t)` (an empty table written as `[]`); `now()` (game time, date, speed, as `status`); `appTime()`, `clock()`;
  `exists(e)`, `component(e, "NAME")`, `name(e)` (only for entities that exist, so no lookup on a wrong id);
  `sendCommand(cmd, onDone)` (`api.cmd.sendCommand` with `onDone` under pcall); `defer()`.
- No new globals in the file: the game logs a global made by a mod's file as an error.
- **Not checked in game:** whether a require of a mod's missing file, or of a mod not enabled for the save, fails
  quietly and with which words (the probe compares it with its own missing file, and also takes "not found" and
  similar words); whether the profile's installed mods are listed by modId in a game (not only in the menu); the
  sample mod as a whole.

### Test scenarios (`test`)

`tf3ctl.py test FILE` runs a scenario: a JSON file of tf3ctl commands, each with checks of its answer, plus checks
of the game's log. It prints one JSON result and exits `0` when every step passed, `5` when a step failed, `2` when
the scenario is broken (nothing is sent then) or a step got no answer. A mod's author can keep such files beside
the mod and run them again after every change, without anyone reading the answers.

```
python3 tools/tf3ctl.py --owner my-tests test examples/test_scenario_sample.json
python3 tools/tf3ctl.py test my_scenario.json --dry-run     # only check the file: every command parsed, nothing sent
python3 tools/tf3ctl.py test my_scenario.json --excerpt 500 # characters of each answer kept (default 2000)
```

```json
{
  "name": "my_mod builds its depot",
  "continueOnFail": false,
  "steps": [
    {"name": "new game", "cmd": ["launch", "--new", "--size", "tiny", "--year", "1900", "--add", "my_mod"]},
    {"cmd": "speed 0"},
    {"cmd": ["build", "--res", "my_mod::/my_depot.con", "--at", "600,600", "--dry-run"],
     "expect": [{"path": "dryRun", "op": "eq", "value": true}]},
    {"cmd": "steps 20"},
    {"cmd": "status", "expect": {"path": "state.date.year", "op": "ge", "value": 1900}},
    {"cmd": "info no-such-save", "exit": 1, "expect": {"path": "error", "op": "contains", "value": "no save"}},
    {"name": "no errors in the log", "log": {}}
  ]
}
```

- **A step** is one command (`cmd`) or one look at the log (`log`). `cmd` is the words after `tf3ctl.py`: a list
  (numbers become words) or one string split as a shell would. It runs through tf3ctl's own `main`, so every check
  applies as on the command line: the owner check, test saves only, shared games, the configuration file. The scenario adds
  no check and skips none. Other keys: `name`, `comment`, `exit` (the exit code the command should give, default
  `0`), `expect` (one check or a list), `continueOnFail`.
- **Refused in a scenario**, before anything is sent: the flags that skip a check (`--force`, `--user-asked`,
  `--other-owner-ok`, `--ignore-errors`, also as `--flag=...`); a first word that is an option (`--owner` goes on
  the `test` command line, and is given to every step); `test`; `log` (use a log step); `pointer`; `modhub publish`
  and `modhub publish-clear`; `launch --coop` (it starts a shared game, which every client may change: a person
  starts it beside the user; `coop start` only prints a note, `coop end`
  puts the shared game's change count back to 0; both are allowed); `quit --kill`; `restart` without `--no-kill`; `window --close-all`; `--every`
  without `--count`. Every step is parsed by tf3ctl's parser first, so a wrong
  name or option breaks the scenario before its first step runs. Unknown keys break it too (a misspelt `expect`
  would otherwise check nothing), and so does an empty `steps`.
- **`expect`**: `{"path": ..., "op": ..., "value": ...}`. `path` goes into the answer: `lines[0].vehicles`,
  `saves[-1].saveName`, `["a key.with dots"]`; `""` is the whole answer (for `--every`, the list of its lines).
  `op`: `eq`, `ne` (JSON equality: `1` equals `1.0`, `true` does not equal `1`), `gt`, `ge`, `lt`, `le` (two numbers
  or two strings, else the check fails), `exists` (`value` true, the default, or false: must not be there),
  `contains` (an element of a list, a part of a string, a key of an object), `len` (of a list, a string or an
  object; compared with `value` by `cmp`, `eq` by default). A path that is not in the answer fails the check
  (`why`: "no such path in the answer"); it does not break the scenario.
- **A step passes** when its exit code is `exit` and every check passed. Exit `2` or `3` when not expected is an
  error (no answer: the tool or the game could not give one); any other mismatch, `1` and `4` among them, is a
  failure. The first failure or error stops the scenario (the rest are listed as `skipped`) unless
  `continueOnFail` is true in the step or, for every step, in the scenario.
- **A log step** looks at what the game wrote to its log since the scenario started (lines from before are not
  looked at): `{"log": {}}` (or `true`) with optional `patterns` (regular expressions searched in each entry, a
  `[time - LEVEL - ...]` line with the indented lines under it; by default an `ERROR` line, `Exception type:`,
  `Lua error`, and Lua's `attempt to index / call / perform arithmetic / compare / concatenate`), `ignore` (entries
  that match one are not counted), `require` (expressions that must be found in some entry) and `max` (entries
  allowed, default `0`). It answers `matches`, the first 10 entries (600 characters each) and `entriesRead`. A
  `launch` or `restart` in the scenario starts a new log: it is read from its start. The log is read before every
  step, so what the old game wrote after that last read, while it was quitting, is not seen. Every log step looks
  at all of it since the start, so an entry that one log step counted is counted again by the next. No log found is an
  error. The log is found as `log` finds it (`TF3_LOG`, else the game's `crash_dump/stdout.txt`).
- **The result**: `ok`, `result` (`pass`, `fail`, `error`, `interrupted`; `broken` with `error` for a broken file;
  `checked` for `--dry-run`), `exitCode`, `passed` / `failed` / `errors` / `skipped`, `durationSec`, and `steps`:
  each with `index`, `name`, `status`, `cmd`, `exit`, `expectedExit`, `durationSec`, `checks` (each with `pass`,
  `actual` and `why` when it failed), `answer` (cut to `--excerpt` characters: then it is a string ending in
  `...`), `stderr` (its last 1000 characters) and `why` when it did not pass.
- The scenario has no time limit of its own: each command's own waits and `--timeout` end it. Ctrl+C stops it
  (exit `130`).
- Start from a new game (`launch --new ...` with the game closed, or `restart --new ... --no-kill`) or a test
  save, so that what the steps build or change is thrown away. [`examples/test_scenario_sample.json`](../examples/test_scenario_sample.json)
  is a tiny new game, a road depot checked with `build --dry-run`, 20 steps, the date and the log.
### Running Lua in the game (`eval`)

With `"eval": true` in the configuration file (off by default: `eval` is refused, exit 4, `"refused": "config"`,
nothing sent).

```
python3 tools/tf3ctl.py eval 'api.engine.getComponent(12345, api.type.ComponentType.NAME)'   # read only, any save
python3 tools/tf3ctl.py eval --file probe.lua [--depth 6] [--max-chars 200000]               # the code from a file
python3 tools/tf3ctl.py eval --gs 'api.engine.getComponent(12345, api.type.ComponentType.NAME)'   # in the game script
python3 tools/tf3ctl.py eval --write 'CODE' [--gs] [--user-asked]    # every global: test saves only (shared game: a person's with --user-asked)
```

The code is compiled as an expression first (`return CODE`), else as statements (then `return x` gives a value).
It runs once, in the game's GUI Lua state (in the probe's `guiUpdate`), or with `--gs` in the game script's state.
It may be up to 100,000 characters long.

- **Read only (`eval` alone).** The code runs in an environment without the game's writers, on any save, and is
  not counted as changing the game (no owner check, like `status`). What it does not have:
  - the globals `app`, `game`, `io`, `package`, `debug`, `dofile`, `loadfile`, `loadstring`, `setfenv`,
    `getfenv`, `collectgarbage`, `module`, `rawset`, `rawget`, `rawequal`;
  - `api.cmd` and `api.gui`, and under `api` every function whose name starts with `set`, `save`, `send`, `add`,
    `remove`, `delete`, `write`, `clear`, `reset`, `apply`, `register`, `unregister`, `subscribe`,
    `unsubscribe`, `execute` or `enqueue` (`api.util.setAppConfig`, say);
  - of `os` only `time`, `date`, `clock` and `difftime`;
  - `require` of `_G`, `debug`, `io`, `os`, `package`, `ffi`, `jit`.

  Tables (`api`, `string`, `math`, a required module, a metatable from `getmetatable`) are read-only views:
  a write raises. The engine's functions (`api.engine.getComponent`, `api.engine.forEachEntityWithComponent`,
  ...) are tables that can be called, not Lua functions (`type()` gives `"table"`), and a view of one calls it.
  Such a callable table under `api` gets the real tables for the views among its arguments (one level: a view
  inside a table the code made stays a view), and a callback it calls gets a view again for a real table it is
  handed that the code saw through a view; a Lua function (a library's, a module's, one under `api`) gets the
  views as they are. Under `api` the writer
  names above drop such callable tables too (a table with a metatable; a plain table, a namespace, stays). `load` takes text only and runs it in the same environment. `game` (and so `game.interface`,
  which builds and sets as well as reads) is only in `--write`: read with `api.engine` here.
  Before the code, the probe checks that the state's `load` takes the environment; if it does not, nothing runs
  (`kind: compile`), since the code would otherwise run with the real globals.
- **What read only cannot hold.** Lua cannot fully fence code in, so read only keeps honest code from writing by
  mistake. It does not stop code meant to get out:
  - A userdata (an engine object: a component, a vector) is the real object: its methods are not checked, and
    one that changes the game runs.
  - A function's return value is the real value (except that a table the code sees only through a view comes back
    as that view; a part of an argument the engine handed back, never seen through a view, comes back real), and a module's functions run with the module's own (full) globals. So does the top-level code of a module that `require` loads for the first time.
  - A writer whose name is not on the list above is not dropped.
  - A Lua callable table that hides its metatable (`__metatable` set) looks like the engine's and gets the real
    tables for its arguments.
- **`--write`.** The code runs with every global (`game.interface`, `api.cmd`, ...).
  - It goes only when a test save is loaded (`testSavePrefixes`, not `userSaves`: tf3ctl names the loaded save from the game's log
    and the mod checks the name again): exit 4, `"refused": "eval"`.
  - On a shared game it goes from any client on any save. On the person's save (a name not of a test save's
    kind, a new game, or unknown) only with `--user-asked`, when the user asked for it: the code runs with every
    global, so it could reach the real save and delete (their replacement below is best effort) and write over
    the person's save. Without it tf3ctl refuses it (exit 4, `"refused": "coop"`, nothing sent); with it tf3ctl
    sends `_userAsked` and the mod checks it again. On a game another role occupies it is refused as any
    game-changing command.
  - It counts as changing the game (the owner check), and its answer carries `saveNote`: what the code did is not
    known to the tool, and saving keeps it.
  - In the GUI it runs in the probe's `guiUpdate`, not in the speed control's recipe: some `api.gui` calls that
    only work there (opening windows) may crash the game from here.
- **`--write` does not save.** `app.saveGame` and `app.deleteSavegame` raise `eval does not save: use tf3ctl save`
  (a runtime error). This is best effort: the real `app` is still reachable (`require("_G")`, `package.loaded`,
  `debug`), and so is any other way the game has to save. Use `tf3ctl save` to save. The game script has no `app`,
  so nothing is replaced there.
- **`--gs`.** The code goes to the probe's game script as a script event and runs in that state.
  - This needs the mod setting gameScript on: load with `--param hummer_remote_probe:gameScript=2`, which tf3ctl
    allows on test saves only (`testSavePrefixes`, not `userSaves`). Without it: an error, nothing run.
  - The answer is written into the probe's script state and read back by the GUI. It stays there for about a
    minute, so a save made then holds it. The answer says so in `gsNote`.
  - The mod waits 15 s for the answer; one `--gs` request at a time. A request sent again is never run twice.
  - The game script checks the request again (a test save's name for `--write`), since a script event can be sent
    by hand. `script-event` still refuses the probe's own event id.
- **The answer.** `{ "ok": true, "value", "n", "truncated", "print", "printTruncated", "where", "ms" }`:
  - `value`: the first value the code returned. With more than one, all of them are in `values` and `n` is how
    many. A `nil` inside `values` is `"<nil>"`.
  - `where`: `gui` or `script`. `ms`: the run's time (GUI only).
  - `print`: the lines `print` wrote (up to 200 lines and 20,000 characters, then `printTruncated`). `debugPrint`
    writes a value as JSON there.
  - An error is `{ "ok": false, "kind": "compile" | "runtime", "error", "traceback" }` (exit 1, `traceback`
    when the state has `debug.traceback`).
- **How a value is written.**
  - A table more than `--depth` levels deep (default 6, 1-16) becomes `"<depth limit: table>"`.
  - The JSON is cut at `--max-chars` (default 200,000, 1,000-1,000,000). A long string ends in
    `<truncated: N more chars>`, the rest of a list or of an object's keys in a `<truncated>` mark. A value still
    too large is `"<too large: N chars>"`. Each of these sets `truncated`.
  - A table met again inside itself is `"<cycle>"`. Functions and threads are `"<function>"` / `"<thread>"`.
    NaN and the infinities are `"nan"`, `"inf"`, `"-inf"`.
  - A userdata is walked with `pairs` when it can be, else as a list (`#`, `[i]`), else written as its
    `tostring`. An engine component cannot be walked (`pairs` raises on it; checked in the game), so it comes back
    as `"userdata: 0x..."`: read the fields you want by name into a table and return that, say
    `local c = api.engine.getComponent(id, api.type.ComponentType.NAME); return { name = c.name }`.
  - An object's keys are strings, sorted. Two keys with the same text (`1` and `"1"`) get `"1"` and `"1 (2)"`.
  - The whole answer stays within 1,000,000 characters of JSON: past that, `values` and then `value` become
    `"<too large: ...>"`, and then `print` is dropped.
  - With `--gs` an empty list may come back as `{}` (the mark that makes it a list stays in the game script).
  - A table is walked whole (up to 100,000 entries each) before the limits cut it: a very large table costs time
    in the game's frame even when little of it is written.
- **No timeout.** The game's Lua has no `debug.sethook`, so a loop that never ends freezes the game. Nothing
  stops it, and plain `eval` goes to any save, a person's too: send only code that ends quickly. The tool gives up after 45 s (exit 2), but the game stays frozen. An engine assertion in an api call
  is not caught either.
- **Checked in a game (2026-11-26):** plain `eval` (so the game's `load` takes the environment), `--gs` with
  gameScript on, `--write`'s refusal of `app.saveGame`, and that a component cannot be walked with `pairs`. The
  engine's functions are callable tables there (`getmetatable` gives `false`), which plain `eval` could not call
  before this was fixed; with the fix, `api.engine.forEachEntityWithComponent` and `getComponent` answer from plain
  `eval`, a write is refused and `api.cmd` is not there (checked in the same game).

### Several clients at once

Several tool processes may run at once (a long `run` plus `status` calls, say): a lock makes them write the single
command file one after another. When more than one person or script shares a game, give each a name with
`--owner NAME` (or `TF3CTL_OWNER`). It is shown in `status` (`run.owner`, `lastAction`), and a client gets a
warning on stderr before any command that changes the game (`load`, `run`, `speed`, `save`, `buy`, `line`, ...)
when another owner changed the game in the last 10 minutes. `quit --kill` will not SIGKILL a game another owner
used in the last 10 minutes unless `--force` is given. The forms that only read (`camera` without arguments, a
`--dry-run` / `--list`, as for the owner check below) neither leave that record nor get the warning.

### Only the owner who started the game changes it

With `"ownerCheck": true` in the configuration file (off by default: then nothing here is refused).
While the game runs, a command that changes the game (everything counted as such: `save`, `quit`, `load`,
`newgame`, `speed`, `run`, `build`, `line`, `event`, `window`, `modhub validate` / `publish`, ...; also the quit
inside `restart`) goes without this check when `launched.json` (below) names this `--owner` (not one of
`humanOwners`; such a name only sends the load or new game of its own `launch --load` / `--new`) and its pid is the
running game. A game another role occupies refuses it before anything is written for the game, with exit code 4
and `"refused": "owner"`: `launched.json` names another owner, not one of `humanOwners`, and its pid is the running
game (or the command has no `--owner`); or such an owner's launch still waits for the main menu (`launching.json`,
below), so that no client's command comes in before its record is written.

A game no role occupies is shared (since 2026-11-30; "Shared games" below): no record, or its pid is not the
running game (a person started it from Steam), a record without owner (`launch --coop`), or one whose owner is one
of `humanOwners`. Every client may change it, with or without `--owner`, under the shared rules.

`quit --kill` and `restart` never go on to SIGKILL a game they were refused, and SIGKILL only the processes the
quit was sent to (not a game started meanwhile). `launch` / `restart` with `--load` / `--new` need `--owner`: without
one they are refused before anything is quit or started, and when the record cannot be written the game is left
in the main menu and the load is not sent. Commands that only read, a
`--dry-run` / `--list` (except `modhub validate` / `publish`, whose dry run still runs the validator), and `camera`
without arguments always go. When the game is not running at all, nothing is checked (`launch` and `restart`
start one, also with `--load` / `--new`, and the new record names the owner who started it). A script left running after a crash
therefore cannot change a game somebody else started meanwhile.

`--other-owner-ok` (before the command) sends anyway, for a client the others agreed may use that game: stderr
gets a warning, the answer an `otherOwnerOk` field (`launchedBy`: the record's owner, or `none` without a usable
record; `why`; `owner`), and the game's log line for the command says `(--other-owner-ok: the game of ...)`, even at log level 1. With it,
`quit --kill` may also kill that game. It does not widen the shared rules: on a shared game its refusals stay.

### Who launched the game (`launched.json`)

`launch` and `restart` with an owner (`--owner` or `TF3CTL_OWNER`) leave a small record of which owner started the
running game and its process id. tf3ctl itself reads it before game-changing commands (above), and other tools
on the same machine may too: a guard that holds back game-changing commands while the game runs can read it and
still let the owner who started the game quit it (its `launchedBy`; tf3ctl lets that client quit the game even
when it is shared, since 2026-11-30, but nothing else). A game started by hand from Steam has no record.

- Where: `$XDG_RUNTIME_DIR/tf3ctl/launched.json`, or `/tmp/tf3ctl-<uid>/launched.json` without `XDG_RUNTIME_DIR`.
  The folder is 0700 and the file 0600; it is written to a temporary file in the same folder and renamed over the
  old one, so a reader never sees half of it.
- What: one JSON object, `{"v": 1, "owner": "<owner>", "pid": <the game's pid>, "started_at": <epoch seconds>,
  "cmd": "launch", "purpose": "<text>", "launchedBy": "<owner>"}` (`cmd` is `launch` for `restart` too;
  `started_at` is when the probe answered; `purpose` is `--purpose`, `""` without it, and `load` / `newgame
  --purpose` replace it while the owner stays; `launchedBy` is the launching `--owner` on every launch since
  since 2026-11-30, also one of `humanOwners`, and stays when the owner goes: who may quit the game while it is
  shared). A record written from a launch stopped midway (below) also has `"adopted": true` (and `launchedBy`, the
  mark's owner). A record of an older tf3ctl has no `launchedBy`: its `owner` stands for it.
- A game no role occupies: `launch --coop` writes `"owner": null` and keeps `"launchedBy": "<owner>"` (who ran it:
  that client may quit it, since 2026-11-30; also for logs and `status`). On a shared game the change count is `"sharedChanges": <count>`; a game a person started gets
  a record without `owner` once a client changes it: `{"v": 1, "pid": ..., "started_at": ..., "cmd": "shared",
  "sharedChanges": <count>}`. A reader takes a record without `owner`, or with an owner it knows is a person, as no
  role's game. `coop end` from the `launchedBy` client writes `"owner"` back (the game is that client's again). An old
  coop mark (`"coop": {...}`, `"coopChanges"`) is ignored; `coop end` removes it.
- Written: after `launch` / `restart` once the probe answered in the main menu (before `--load` / `--new`). The pid
  is the running `TransportFever3` process (the newest one if there are several). Without an owner nothing is
  written, and an older record is removed.
- Removed: whenever tf3ctl saw the game stopped: `quit` (also `--kill`, and when the game was not running), the quit
  of `restart`, a `launch` that finds no game running, and a game that ended during the launch or during the
  `--load` / `--new` that followed it (also with `load` / `newgame` on their own).
- The answers of `launch` / `restart` / `quit` say what was done in `launchedFile`. Not being able to write or
  remove the record is only a warning on stderr. A record left behind (a crash, a quit by hand) is not to be
  trusted alone: readers should check that the pid is alive and is the game, and, under `/tmp`, that the folder
  and the file belong to them and are 0700 / 0600 (anybody may have made `/tmp/tf3ctl-<uid>` first).

### What the game is used for (`--purpose`, `sessions.jsonl`, `launching.json`)

`launch`, `restart`, `load` and `newgame` take `--purpose TEXT`, free text such as `e2e:SR3-1`, `shot`, `measure`
or `publish`. Nothing is refused without it. It goes into `launched.json` (above) and into the session log.

- The session log: `$XDG_STATE_HOME/tf3ctl/sessions.jsonl` (`~/.local/state/tf3ctl/`, next to
  `publish_history.jsonl`), written only when the configuration file exists. It is append-only, one JSON object
  a line, with `v` 1, `event`, `at` (epoch seconds), `atIso` (UTC), `pid`, `owner` (`""` without one) and
  `purpose`:
  - `start`: `launch` / `restart` started the game's process. `cmd` is `launch` or `restart`, and `save` is the
    save asked for with `--load`, or `null`. It is written before the load is sent, so a load that then fails still
    leaves the asked save here (the command's answer says the load failed). `at` is just before the process was
    created.
  - `switch`: a `load` / `newgame` went through in the running game. It has `cmd` and `save`, and `owner` is
    the owner of the switching command. A game started outside tf3ctl (from Steam) has no `start`, so its pid
    may have only `switch` lines (and no `end`).
  - `end`: `how` is `quit` (also `--kill`, then with `"killed": true`), `restart` (the old pid, written before the
    new pid's `start`; a `restart` that stops after its quit and before it starts the game again, such as on a
    `--lang` error or Ctrl-C, writes `quit`, also when another call found the old process gone meanwhile), or `gone`: any later tf3ctl call found the process ended outside tf3ctl (a crash, closed
    by hand). A `gone` end carries `"seenGone": true`, and its `at` is when tf3ctl noticed, not when the process ended.
    Each pid gets one `end` at most. A process that another call finds ended while a `quit` / `restart` waits for it
    is ended with that `how`. A pid whose process started more than 600 s after its `start` belongs to another
    process and is ended as `gone`.

  The processes started and not yet ended are kept in `sessions_open.json` beside the log, together with their
  owner and purpose, so a launch without an owner is logged too. A failure to write is a warning on stderr, and
  the command goes on.
- The launching mark: `launching.json` beside `launched.json`, `{"v": 1, "owner", "purpose", "cmd": "launch" |
  "restart", "at": <epoch seconds>, "deadline": <epoch seconds>, "id"}`. It is written just before the game's
  process is created by a launch with an owner, only when the configuration file exists (like the session log;
  `status` shows it only then), and removed once `launched.json` is written or the launch failed. A launch removes
  only the mark it wrote (its `id`), not one written meanwhile by another owner's launch. `deadline` is `at` plus
  that launch's timeout (`--launch-timeout`, 240 s by default, a day at most) plus 60 s. A reader (tf3ctl's `status` shows it
  as `launching`) ignores it after `deadline`, or one from the future; a mark without `deadline` (an older
  tf3ctl) is stale 180 s after `at`. It also holds `"toolPid"`, the process of the tf3ctl that waits, and, once
  that tf3ctl sees the game's process, `"gamePid"` and `"gameStart"` (its start time, epoch seconds).
- A launch stopped midway (its tf3ctl killed while it waited for the main menu) leaves the mark but no
  `launched.json`. The next tf3ctl call (any command, before the owner check) then writes `launched.json` for the
  mark's owner and purpose, with `"adopted": true`, logs the `start` (with `"adopted": true`) and removes the mark,
  when all of these hold: the mark is still there (also after `deadline`), its `toolPid` is no running process
  started before the mark (a mark without `toolPid` counts as stopped only 180 s after `at`), no record of the
  running game is there, and its `gamePid` is a running game process with the same start time (`gameStart`, within
  1 s) whose command line has `--script hummer_remote_probe::/startup.lua`. So the owner of that launch can send
  `quit` and the rest without `--other-owner-ok`; another owner is refused as for any launch of someone else. A mark
  without `gamePid` (the tf3ctl was killed before it saw the game), a reused pid, a game without that script (one
  started from Steam) or a mark replaced meanwhile give no record, and the command is refused as before. There is no
  adoption on Windows.

### Shared games (no role occupies the game)

With `"ownerCheck": true` in the configuration file. Since 2026-11-30 a game no role occupies is shared by every
client, with or without `--owner`, with no start and no time limit: a game a person started from Steam, a game
launched with `--coop`, or one launched with an `--owner` listed in `humanOwners` (a person's name: launch with it
before handing the game over). An `--owner` listed in `humanOwners` has no more rights than any other client, even
on a game launched with that name: any client can name itself so, so it gets the shared rules below (no `load`
or saving over the person's save; only the launcher's `quit` while a test save is loaded, below). A game a client launched with its own `--owner` stays that client's
(above), and so does a launch of it still under way.

- Every client may send every command but the few below: reading commands, `camera`, `window` (`--close-all`
  too), `event`, `build`, `road`, `tool`, `buy`, `line`, `terrain`, `town`, `speed`, `run`, `pause`,
  `calendar-speed`, other mods' commands (`mod`, sent as `modChange`), ... without `--user-asked`. The commands
  meant for test saves only (`road --ignore-errors`, `lights --off`, `stop --remove`, `running-costs` writes,
  `eval --write`) go on the user's own saves too (`eval --write` only with `--user-asked`, see `eval`): tf3ctl
  sends `_coop` (the client's `--owner`, or `shared` without one) and the mod takes it in place of a test save's
  name. The mod takes any non-blank `_coop` as it comes (it cannot read the launch record): tf3ctl drops a `_coop`
  written by hand and names it only after its own check, so the check is tf3ctl's. The game-script forms
  (`running-costs --where script`, `eval --gs`) still reach a test save only: they need the probe's `gameScript`
  setting, which `launch` / `load` give a test save only. What a mod's command (or an `event`) does is up to that
  mod: tf3ctl's refusals below cover tf3ctl's own commands, not a mod command that saves.
- `save` only to a test save's name (`testSavePrefixes`, and with `testSaveDigitFirst` one digit first,
  `3-probe`; never a name in `userSaves`); never another name, not even with `--user-asked`. With a person's save
  loaded (a name not of that kind, a new game, or unknown), a save to a new test name needs `--user-asked` too.
- Refused, the user's to do: `quit` (also `--kill`) but for the two below, `load`, `newgame`, `restart`; and
  `modhub validate` / `publish` (main menu only, and not the shared game's business). Exit 4, `"refused": "coop"`
  (the rules are the ones coop had), nothing sent; the message says why. `launch` stops at "already running"
  (exit 2), as on any running game.
- `quit` goes on a shared game in two cases (since 2026-11-30; `restart`'s quit never, it would start a game of its
  own). The answer has `"sharedQuit"`, and the change count is not counted for it.
  - `"launcher"`: the client that launched the game (`--owner` equal to the record's `launchedBy`, or its `owner`
    in an older record; the record's pid the running game, not a launch still under way), also after `launch
    --coop`. With a `humanOwners` name, only while a test save is loaded: any client can name itself so, and a
    person's save in that game is the person's to close. Only quit: `load`, `newgame`, saves over the person's save stay refused.
  - `"mainMenu"`: any client, with or without `--owner`, when the game is surely in the main menu with no save
    loaded: the log says so (`Main menu is ready`, no `Loading game from file` / `Start new game` since the start,
    or since the menu took back a load the game refused), the newest hello is this run's menu probe, and the game
    process is seen. Anything else (a save or a new game loaded, back in the menu after a save, still starting, no
    log, no menu hello, no process) refuses it. tf3ctl sends `_menuOnly` with it, and the probe refuses the quit
    again when it is not the menu probe or a game is running (`"quit refused: it was sent for a game in the main
    menu with no save loaded, and a game is running"`).
  - `--kill` on a shared game kills only when nothing of a person's can be lost: in the main menu with no save, or
    the launcher's game with a test save loaded. Otherwise a quit the game did not finish leaves the game running
    (an error, nothing killed).
- A client that launched with `--coop` takes the game back with
  `coop end` from that client (the record's `launchedBy`, not one of `humanOwners`) makes the record's owner that
  client again (`launchedBy` kept, `"reoccupied": "<owner>"` in the answer): from then on it is that client's game
  with all its rights (quit, load, saves under any name not in `userSaves`), not only quit. Its plain `quit` goes
  without it too (above). `coop end` from any other client takes nothing back.
- The loaded save is read from the game's log (the last `Loading game from file` / `Start new game` since the
  start).
- On a person's save, each game-changing command the mod took (not `camera`, `window`, `speed`, `calendar-speed`,
  `save`, nor a dry run) counts `"sharedChanges"` in the launch record. `status` shows the shared game in `shared`
  (`occupied: false`, `launchedBy`, `changes`, `modified`, `save`, `testSave`, `text`, `textJa`): once it was
  changed, that saving keeps the changes, that the autosave has the changed game, and that to go back the user
  loads a named save without saving. `coop end` gives the same line, then puts the count back to 0 (the game has
  one count, so other clients' changes go to 0 too).
- `coop start` and `launch --coop` are kept for old scripts: exit 0 and a note on stderr and in `coopNote` /
  `coopNoteJa`: "no longer needed (since 2026-11-30)" for `coop start`; for `launch --coop` that the game started
  shared and that its launcher (`launchedBy`) may also quit it (since 2026-11-30). `--reason` and `--minutes` are taken and do nothing. `coop start`
  changes nothing; `launch --coop` starts the game as above. `coop end` exits 0 with its own note there, that the
  change count is back to 0 (other clients' changes too) and that a game no role occupies is always shared; from
  the client that ran `launch --coop` it also takes that game back (above). An old coop mark in the record
  (`"coop": {...}`) is ignored, and the configuration key `coop` does nothing.

### Environment

- `TF3_REMOTE_DIR`: the exchange folder (default: the one with the newest hello file under Steam's userdata,
  looked for in `~/.local/share/Steam`, `~/.steam/steam` and the Flatpak Steam).
- `TF3_LOG`: the game log (default: `crash_dump/stdout.txt` next to the exchange folder).
- `TF3_STEAM`: the command that starts Steam (default `steam`).
- `LUAJIT`: the luajit binary.
- `TF3CTL_OWNER`: the default for `--owner`.
- `TF3_PROFILE`: the game's `profile.lua` for `--lang` (default: next to the exchange folder, else the newest under
  Steam's userdata). Its backup is the same path plus `.tf3ctl-backup`.
- `TF3_GAME_DIR`: the game's install folder, for the languages `--lang` may pick (default: `steamapps/common/Transport
  Fever 3` of the Steam that has the userdata).
- `TF3CTL_OTHER_BACKUPS`: other tools' backups of `profile.lua` (files or folders), separated by `os.pathsep`
  (`:`; `;` on Windows) (see `--lang`).
- `TF3_ASSUME_RUNNING`: any non-empty value makes the tool take the game as running without looking at the
  process list: `state` never reads closed or crashed (the log decides), and the main menu's hello is not checked
  against the game process's start. For tests and for setups where the process list does not show the game (a
  container, another machine). The owner check and the shared game's refusals still look for the game's process:
  when the process list does not show it, they pass every command (nothing is refused for `ownerCheck`).
  The forced mark after `road --ignore-errors` (saving only to `probe-force-*` names) is the same: it does not
  hold when the process cannot be seen.
- `TF3CTL_CONFIG`, `XDG_CONFIG_HOME`: the configuration file (see "Configuration file").
- `XDG_STATE_HOME`: where `modhub publish` keeps its mark (`tf3ctl/publish_pending.json`; default `~/.local/state`).

## Configuration file

`tools/tf3ctl.py` reads `$TF3CTL_CONFIG`, else `$XDG_CONFIG_HOME/tf3ctl/config.json`, else
`~/.config/tf3ctl/config.json`. Without the file every switch is off, which suits one person with one game; a
setup with several clients, mod uploads or test tooling turns on what it needs. `tools/config.example.json` lists
every key with its default and what it does; `tf3ctl.py config` shows what is in effect and where it came from,
and `status` carries `"config": {"path", "state"}` (`"file"`, or `"none"`: no file, the defaults).

| Key | Default | On / set |
|---|---|---|
| `ownerCheck` | `false` | game-changing commands go only to the game this `--owner` started; a game no role occupies is shared under the shared rules (below) |
| `humanOwners` | `[]` | `--owner` names that are people, not clients: a game launched with one of them is shared, and such an `--owner` gets only the shared rules |
| `coop` | `false` | no effect (since 2026-11-30); still read, so an old file stays readable |
| `testSavePrefixes` | `["probe-"]` | the save names that count as test saves: the checks of `road --ignore-errors`, `lights --off`, `stop --remove`, `running-costs` writes and `eval --write`, where `save` may write on a shared game, which loads may take `--param hummer_remote_probe:gameScript=2`, and which commands on a shared game count as changes to a person's game |
| `testSaveDigitFirst` | `false` | a name with one digit first (`3-probe`) is a test save too |
| `userSaves` | `[]` | a person's own saves, named whole (ASCII case ignored, `.sav` optional), that never count as test saves, even when a `testSavePrefixes` entry or the digit rule fits their names (`["ops-hard-2-unlock"]` under `ops-`): every check above takes them as a person's save. tf3ctl sends the list to the mod with the rules, and the mod checks it too (an older tf3ctl sends none: the mod then has none). `save` never writes them, on a shared game or not: a `save` to one of these names, or a `save` with no name while one of them (or a save not known) is loaded, is refused (exit 4, `"refused": "user-save"`, nothing sent; `--other-owner-ok` and `--user-asked` do not change it), and the mod refuses it again |
| `pointer` | `false` | the `pointer` command |
| `eval` | `false` | the `eval` command (Lua code sent into the running game; see "Running Lua in the game") |
| `officialModsByDefault` | `false` | a new game (`newgame`, `launch` / `restart --new`) starts with the official mods installed (`ug_*`) too; `--remove` takes one out |
| `modhub.validateFolders` / `publishFolders` / `publishedIds` | empty | the staging folders `modhub validate` / `publish` take, and the folders already on mod.io with their ids |

Keys starting with `_` are comments. Any other unknown key, a value of the wrong kind, JSON that does not parse,
`humanOwners` that is not a list of names, or a file `TF3CTL_CONFIG` names that is not there makes the file unreadable: tf3ctl
then runs no command at all. It prints the reason on stderr and as JSON (`"ok": false`, `"refused":
"config-broken"`, `"config": {"path", "state": "broken", "error"}`), sends nothing and exits with 2, so a typo
neither loosens a check nor goes on unnoticed. Only `tf3ctl.py config` still answers (`"ok": false`,
`"file": {..., "state": "broken", "error"}`, exit 2), to show what to fix. The mod cannot read the file: tf3ctl
sends the test saves' names and the modhub lists with each command that needs them, and the mod checks by those
(without them: `probe-` only, no modhub folder).

**Debug commands** change the game as no player can: `stock set`, `steps`, `money`, `town develop` / `size` /
`connect`, `company init`, `running-costs` writes, `lights --off`, `stop --remove`, `road --ignore-errors` and `eval --write`. They
are meant for test saves, but only five check the loaded save's name (`testSavePrefixes`, not `userSaves`): `road --ignore-errors`,
`lights --off`, `stop --remove`, `running-costs` writes and `eval --write` (on a shared game they go on any save, the
person's too). The others go to any save, as a debug tool does, with the usual owner check. Their answers (not a
dry run's) carry `saveNote`: the save's contents changed, and saving keeps the change (`running-costs`: the model,
for the rest of the session; `eval --write`: whatever the code did).

`screenshot` and `newgame --unsafe` are gone: `screenshot` wrote no file outside photo mode (use `frame`), and
`--unsafe` only crashed the game (start new games from the main menu: `launch` / `restart --new`).

## Mod settings

| Setting | Values | |
|---|---|---|
| Idle check interval | 1 / **2** / 5 / 10 s | how often the command file is read when no command came for a while (one read takes a few ms) |
| Check interval after a command and during a run | 0.1 / **0.25** / 0.5 / 1 s | for two minutes after a command and during a `run` |
| Log amount | Minimal / **Per command** / Detailed | `[remote_probe]` lines in the game log |
| Label beside the speed buttons | **Show** / Hide | e.g. `×8 real ×3.2 →2045-07-03` for speeds the buttons do not have, and during a `run` |
| ×8 / ×16 speed buttons | **Show** / Hide | the extra buttons beside the base ones; hide them for screenshots. Only the buttons go: the speed control stays, so `window`, `event`, `tool` and `--via gui` keep working |
| Game script commands (test saves) | **Off** / On | on: the mod's game script takes `running-costs` writes (`--param hummer_remote_probe:gameScript=2`) |

The settings and the speed label are in English and Japanese (`strings.json`), in the game's language; other
languages get English. The name, summary, description and cover in the game's mod list come from
`_metadata/modinfo.json` and `_metadata/0.png`; the game shows one text there for every language, so it holds both.

## Tests

```
luajit tests/run.lua                                   # the mod: pure logic, and the real scripts on a fake game
python3 -m unittest discover -s tests -p 'test_*.py'   # tf3ctl.py, end to end against the fake game and real files
```

Neither needs the game. `tests/fake_tc.lua` is a stand-in for Track Connector written for these tests: it
imitates what `connect` relies on (its module functions, its game script's events and state), contains none of that
mod's code, and was checked against no running copy of it.

## Implementation notes

### Vehicles (`buy`, `duplicate`, `replace`, `sell`, `depots`, `vehicles`)

- `--via gui` (default) calls the base `vehicle_react_util.HandleVehicleChanges`, which the vehicle store and the
  clone button use: it stamps the current game time as `purchaseTime` on parts that have none, turns autoload on,
  then sends `makeVehicleBuyCmd` / `ReplaceCmd` / `SellCmd`. Parts come from the base `vehicle_util.makePart`. The
  module cannot load in the GUI script's Lua state (`react.RegisterRecipe` fails there with
  `react.lua:298: table index is nil`, 2026-11-16), so the request goes through the GUI save data to the speed
  buttons' recipe, which runs it in its join (`content/vehicle_configs.lua`, `performGui`) and reports under its
  own key (`hummer_remote_probe.vehicles`). Success is judged from the engine state (new, changed or removed
  vehicles), so an answer comes even without the report (`notes` says "no report"). If the module does not load,
  the command fails; it never falls back to cmd silently.
- The recipe is not the store window's react state, so it is not known whether it shares module instances. Mods
  that replace files or rewrite `metadata.cost` reach it; mods that patch module tables at run time may not.
- `--via cmd` sends the engine commands only, with `purchaseTime` 0 (see Safety).
- `--depot` and `--line` are checked before anything is sent (buy, its `.mu.lua` and `--parts` forms, and duplicate,
  both gui and cmd). The depot must be a vehicle depot (its entity as `depots` lists it). A construction whose
  `depots` hold exactly one depot is read as that depot: the answer gives `depotGiven` (the id asked for) and a
  note, and the buy names the depot. A construction with none or two (the note lists them), or any other id, is
  refused with the reason, and so is a `--line` that is not a line (`lines` lists them). The recipe checks the same
  again before it sends. Why: a buy whose depot was a construction's id (2026-12-02 05:53 JST, `build` answered
  with it) made the engine assert (`GetComponentDataIndex`, the entity has no `VEHICLE_DEPOT`) and the game died
  【計測】. That the construction's `depots` holds the one depot is read from the construction, not yet seen in a
  game for a rail depot【推測】.
- Answers: `via`, `balanceBefore` / `balanceAfter` (`getPlayersBalance`, read 3 frames after the result), `spent`
  (negative for a sale), `gameTimeBefore` / `gameTimeAfter`, `storeParts` (per part: model id, file name, price and
  price scale before sending and when answering), `storePriceTotal` (sum of the parts' price times count, as the
  store adds them up, even for a negative price, with a note), `sentParts`, `vehicles` (read back: parts, purchase
  time, maintenance state, `partPrice`, line, depot, `depreciatedValue`), `notes`; `model` for buy and replace,
  `before` for replace and sell, `source` for duplicate, `vehicleIds` for buy and duplicate. With `--line`, the
  answer waits until the vehicle is on the line and reports `setLine`.
- With `--line` via gui, the base store's `HandleVehicleChanges` buys as before (purchaseTime, autoload) but gets
  no line; the mod then sends each new vehicle with the same `makeVehicleSetLineCmd(vehicle, line, 0)`, with its
  own callback (the base's only logs a refusal, so a refused vehicle stayed in its depot and the answer timed out).
  A refusal answers at once with `ok: false` and, per vehicle in `setLine`, `ok: false`, `reason` (the
  `Failure.Reason` name from `getFailedPathReason(vehicle, line, true)`, as the line manager asks: `NoPath`,
  `NoSmallShip`, `NoElectric`, ...), `message` (the line manager's text for it, when it has one, e.g. "No path for
  big ships.") and `position` (where the path fails, when given). A vehicle with no answer yet stays
  `pending: true` until the 60 s timeout. `--via cmd` is unchanged (a failure, no reason). Not checked in game.
- Ships: a large ship (mode SHIP) needs a large pier at every stop; the engine may assign a small one (SMALL_SHIP
  only) and refuse the ship (`NoSmallShip`). Make ship lines with `line create --terminals`, picking large piers
  (`transportModes` with SHIP in `stations` platforms), and check them with `lines --problems`.
- Multiple units: a `--model` ending in `.mu.lua` (e.g. `shinkansen_0s.mu.lua`, or the official TGV mod's
  `tgv.mu.lua`) buys that multiple unit, as the store's multiple-unit row does: every car its file lists, in order,
  each turned round where the file says `forward = false`, its model found by `api.res.modelRep.find`, sent as one
  vehicle with `vehicleGroups = { n }` and `muFileNames = { <the file's name> }` (`vehicle_configs.muParts` /
  `newMuConfig`, after `vehicle_store_window.tl`). The name is matched against both names of each unit `api.res.multipleUnitRep.getAll()`
  lists (its value, and `getName(id)`): the whole name, then without case, folder and `.mu.lua` / `.mu`
  (`shinkansen_0s.mu` works too), then a unique part of that. `muFileNames` gets `getName`'s, as the store sends it;
  a unit without one is refused. When `getAll()` is empty, `getAll(true)` is counted in the error and listed by
  `models --mu` (`invisible: true`), never bought from (the store does not offer those). A miss says how many units
  there are, those whose names hold a piece of the query, and the first 5. `models --mu [FILTER]` (read only)
  lists them: `id`, `fileName`, `getName`, `value` (getAll's), `name` (shown), `cars`, `buyAs` (what `--model`
  takes: the whole name when two units share a file name); FILTER matches a name or the shown name. The whole file is checked before anything is sent: no cars, a car the game has no
  model for, or one that is no vehicle model, is an error. Via gui only (`--via cmd` is refused), and `replace` takes
  no multiple unit. The answer adds `multipleUnit` (`id`, `fileName`, `name`, `parts` with each car's `modelId`, `name`,
  `forward`); `storeParts` and `storePriceTotal` cover every car; `sentParts` and `vehicles[].parts` mark any
  turned-round part with `reversed: true` (for any vehicle, not only a multiple unit), and each vehicle bought this
  way carries the engine's `vehicleGroups` and `muFileNames`. A file name (the folder left out) that equals the
  query wins over names that only contain it. A train of single models put together by hand is `--parts` (below).
  Not checked in game yet.
- Trains of parts: `buy --parts A,B,C,...` (instead of `--model`; one of the two is required, not both) buys one
  vehicle made of the given parts in the order given, e.g. a locomotive and three wagons
  (`--parts 4240,4396,4396,4396`). Each element is a model id or a name `--model` takes (the whole file name, or a
  unique part of it); spaces around an element are dropped. It is sent as the store's cart sends single models
  [ソース `vehicle_store_window.tl`, build 40444]: every part forward, `vehicleGroups = { 1, 1, ... }`,
  `muFileNames = { "", "", ... }`, through the same `HandleVehicleChanges` (purchaseTime as the store's). The order is
  kept as given (the locomotive is not moved to the front). Refused before sending (exit 1, nothing bought): an
  empty `--parts` or an empty element, more than 100 parts, a `.mu.lua` element (buy a multiple unit with
  `--model`), a part that matches no vehicle model (a model that is no vehicle is never matched) or more than one
  (`part N: ...`), and,
  with two or more parts: a carrier that cannot be read, a part that is not RAIL or TRAM (the store's
  `acceptsMultiVehicle` takes only those), parts of different carriers, and no part with an engine of power > 0
  (the store greys out Buy for such a train, "Vehicles Are Not Valid") [ソース]. The recipe checks the same again
  before it sends. A single part is bought like `--model` (`muFileNames = {}`). Whether the depot takes the parts'
  carrier is not checked (as for `--model`). Via gui only: `--via cmd` with `--parts` is refused
  (tf3ctl refuses it before sending too). `--depot`, `--line` and `--count` work as for `--model`. The answer has
  `parts` (per part: `query`, `modelId`, `fileName`, `carrier`) and, per vehicle, the engine's `vehicleGroups`
  and `muFileNames`; `storeParts`, `storePriceTotal`, `vehicleIds` and `vehicles[].parts` (`modelId`,
  `purchaseTime`) are as for any buy. Not checked in game yet [推測]: whether the engine takes this config from
  outside the store, that purchaseTime is stamped, the metadata fields read for carrier and power
  (`transportVehicle.carrier`, `landVehicle.engines[].power`), and what a train the engine refuses does. The test
  engine treats mixed carriers as a crash, the worse case [推測].
- `buy` needs `--depot` (the store only picks a depot when opened from one); count 1-20; with `--line` the first
  stop is stop 0. `duplicate` copies the config with parts at `purchaseTime` 0 and maintenance 1, as the base
  clone does; depot and line default to `findBestLineAndDepotForVehicle`.
- `replace` and `sell` via gui get no callback from the base, so the mod watches the vehicle each frame. A replace
  is done when the parts match what was sent or differ from before (`matchesSent` tells which). When the new parts
  equal the old ones, it answers `ok: false, uncertain: true` rather than guess.
- `models` (read only) lists vehicle models (those with `metadata.transportVehicle`), sorted by file name,
  matched by `--grep` (a part of the file name or the shown name, any case; digits also match the id) and
  `--carrier`. Per model: `price` / `priceScale` (`metadata.cost`) and `runningCosts` / `runningCostScale` /
  `lifespan` (`metadata.maintenance`) as the vehicle store reads them (the base fills in a -1 from its formula at
  load, `model_metadata_util.addCostMetadata`, then scales them by the difficulty, `post_run_util`), `topSpeed`
  (m/s, of the land, air or water part as the store) and `topSpeedKmh`, `loadSpeed`, `arrivalDelay` /
  `departureDelay`, `carrier`, `transportModes` (SHIP / SMALL_SHIP ...), `yearFrom` / `yearTo`, `water` (the
  waterVehicle: speed, weights, power, and `small` = SMALL_SHIP in `transportModes`, which is what the .mdl's
  `waterVehicle.type = "SMALL"` becomes at load; `type` itself is not in the engine's record and stays empty), `compartments` (each load config's capacity and
  cargo set) and `capacities` (per cargo type) / `totalCapacity` summed as the store does (per compartment the
  largest of its configs). `total` counts every match; details only for the first `--limit` (200, at most 1000). The
  models are walked once per load of the mod's script (a log line when that takes over 0.5 s).
- `vehicles --state` adds, per vehicle, what the engine holds about its stop: `state` (IN_DEPOT, EN_ROUTE,
  AT_TERMINAL, GOING_TO_DEPOT), `loadState` (Arrived, Unloading, Loading, WaitForScheduledDeparture, Departing),
  `doorsOpen` / `doorsTime` (game time the doors opened or closed) and `sinceDoors`, `stopIndex` and `stop` (the
  line's stop, `stops[stopIndex + 1]`), `lineStopDepartures` (last departure per stop), `sectionTimes`,
  `timeUntilCloseDoors` / `timeUntilDeparture` / `timeUntilNextLoad` / `timeUntilNextUnload`, `loadSpeedModifiers`
  (per cargo type it has room for, with `totalPenalty`), `cargo` (capacity and count on board), `speed`,
  `runningCostPerYear` (`getRunningCost`, as the vehicle window), `balanceLastYear` (as the statistics' vehicle
  table) and, with `--since T`, `balanceSince`; the answer also has `gameTime`. `--entity` takes ids
  (comma-separated, at most 50); a vehicle that is gone or not the company's is listed under `missing`, one on
  another line than `--line` is left out. Without `--entity`, `--state` answers at most 50 vehicles (`total`
  counts all). Fields the
  engine does not give are left out. Without these options the answer is as before. To time a stay in port, poll
  every few seconds: while AT_TERMINAL note `stopIndex` and `doorsTime` (the doors opened); once it has left, the
  departure is `lastLineStopDeparture`, and also the entry for that stop in `lineStopDepartures` (the JSON list's
  element `stopIndex`, counting from 0). Units of the game time and of the timeUntil* fields are not checked in game.
- `gameTime` in a `vehicles --state` answer is the engine's `GAME_TIME.gameTime`, read once per answer before the
  vehicles, so every vehicle in it is of that one frame (and `sinceDoors` is counted from it). `--at-terminal` (with
  `--state`) lists only the vehicles whose `state` is AT_TERMINAL now (`total` counts those; one of `--entity` that
  is not in port is neither listed nor missing; one whose state cannot be read is left out and counted in
  `stateUnknown`, so an empty list with `stateUnknown` above 0 is not "nobody in port"). `--every SEC --count N`
  repeats the call as `persons --every` does (one compact JSON line per sample with `sample` and `unixTime`, the
  same rules for stalls and skipped slots), so the cargo on board while in port can be logged against the game
  time. **Not checked in game yet** (written 2026-11-22): in particular how far `gameTime` moves between two
  samples at a given speed.
- `persons` (read only) lists the sim persons aboard one of the company's vehicles (`--vehicle`; the vehicle
  window's passenger list, `getVehicle2Cargo2SimEntitesMap`), or riding and waiting for one of its lines
  (`--line`, `simPersonSystem.getSimPersonsForLine`; that it includes those waiting is not checked: its doc says
  "travelling with the given line"), listed by id. Per person: `happiness` (`SIM_PERSON`; the base calls
  below 0.5 "Unhappy"), `good` (`isGoodQuality`), `destinations` (home, shopping, work), `targetOrAtEntity`,
  `where` (vehicle / terminal / other); aboard `atVehicle` (`vehicle`, `part`, `place`, `expectedArrivalTime`)
  with `untilArrival` (expected arrival minus the game time) and `late` (the game time is past it: the base
  person window's test for a falling happiness, `sim_person.tl`), and `trip` (line, `lineStop0` / `lineStop1`);
  waiting `atTerminal` (line, stops, `arrivalTime`, `sinceArrival`, `late`: waiting over 2 minutes, the person
  window's test there). With `--vehicle`, `vehicleState` (state, stopIndex, speed) says at sea or in port. `summary`
  counts the listed ones (unhappy, late aboard, `lateWaiting`, mean / min / max happiness); `quality` has the engine's passenger counts (`total`, `bad`,
  `averageQuality`, `veryBad`) for the vehicle, its line and each stop of the line (`waiting` at the stop,
  `stationGroupWaiting` at its station group): what the base shows as waiting and unhappy passengers. The answer
  has `gameTime`. `total` counts everyone; details for the first `--limit` (200, at most 2000). A vehicle that is
  gone or not the company's answers `missing: true` (not an error); a line that is not the company's is an error.
  `--every SEC` (at least 0.5) repeats it and prints one compact JSON line per sample (JSON Lines) with `sample`
  and `unixTime` added, until `--count N` samples or Ctrl-C; an answer that is not ok ends the loop, a sample with
  no answer is a line with `noAnswer` and `reason` (timeout, notPickedUp, file, other) and the loop goes on (exit
  code 2 at the end). `sample` is the slot on the grid: after a sample that took longer than `--every`, the slots
  gone by are skipped (the next line's `skipped`), not sent in a burst. `summary` counts the listed ones only
  (`summary.of`; `summary.total` is everyone): to record everyone aboard, give `--limit 2000`. A negative
  `expectedArrivalTime` is taken as none (no `late`). Comfort is not in
  the answer: compare models with `vehicles` / `models`. "Below 0.5" follows the person window
  (`sim_person_eow.script.tl`); the HUD's happy icon takes above 0.5. The time a
  person boarded is not in the engine's records: take the first sample it appears in. **Not checked in game:**
  that these components and calls read in the GUI script as the base's windows read them, that
  `expectedArrivalTime` is in the same unit as `gameTime` (the base compares the two, and adds 1000 * 2 * 60 for
  two minutes: ms), and what the counts are for a ship at sea.
- `depots` lists the company's depots only (`requireOwnedByPlayer`, as the line manager). No position (no API to
  read it was found). The kind (road / tram / rail / water / air) comes from the transport modes; `carrier` was
  OTHER for all 49 depots in a test (the base also goes by transport modes), so `carrier` / `carrierRaw` are for
  reference. Maintenance buildings show up too (`maintenancePool`).
- Each depot also has its construction's ends (`streetConnectorSystem.getConstructionEntityForDepot`, then the
  nodes of its `frozenEdges`, its `frozenNodes` left out): `construction`, `freeEnds` (nodes only one piece
  reaches, a `connect` end: `node`, `x` / `y` / `z`, `edges`, `track` true for a track, false for a road) and
  `joinedEnds` (nodes that also have pieces not of the depot's, with `trackPieces` / `roadPieces`: its track
  already joined to a line). A depot whose construction cannot be found has `endsWhy` instead.
- Requests left in the GUI save data when the recipe first reads it are from the previous game and are not run;
  the GUI script also clears them on every load. Done requests and reports are kept in module variables, so a
  redrawn speed control does not lose them. Only the newest 10 reports are kept.
- Unchecked: whether `getPlayersBalance` / `getDepreciatedValue` / `getPartPrice` work in the GUI state; the first
  callback argument of `makeVehicleBuyCmd`; whether `getComponent` returns nil right after a sale; whether
  `transportModesToCarriers` works in the GUI state.

### Money

`money --set N` / `--add N` sends an `api.type.JournalEntry` (amount = the difference, time = -1, category OTHER)
with `makeJournalBookAssetCmd`, as the base sandbox money editor does. With infinite money
(`getPlayersBalance` nil) it fails. Amounts are rounded to integers and refused beyond 2^53-1. The answer has
`balanceBefore` / `balanceAfter`, `amount` and `callback`; with `--set`, `notes` says "set not reached" when fares
came in meanwhile (use it paused).

### Lines (`stations`, `lines`, `line`)

All unchecked in game. There is no command to build stations.

- `stations` lists the company's and nobody's station groups (`isOwnedByPlayerOrNotOwned`, as the base station
  statistics): `id`, `name`, `stations`, `terminals`, `carriers`, `owner`, `lines`, `position` (centre of the
  first station's bounding volume). `--name` matches a part of the name (any case); `--near <entity> --radius <m>`
  (default 1000 m) filters by horizontal distance from an entity with a bounding volume and adds `distance`.
  `platforms` lists every platform (read only), for `--terminals`: `station` and `terminal` (0-based, as a line
  stop holds them), `stationEntity`, `tag` (in a vanilla harbour the module's cell, `1000 * coordI + coordJ`, from
  modules.script.lua), `position` (where vehicles stop: the terminal's first vehicle edge through
  `transport.calcPosition`, as the base finds a waypoint), `cargoLoad` / `cargoUnload` / `passengersLoad` /
  `passengersUnload`, `cargoTransferSpeeds` (`length`, `loadSpeedModifier` each), `carriers`
  (`getCarriers(group, station, terminal)`), `transportModes` (the modes that are on, by name: a vanilla large
  pier has SHIP and SMALL_SHIP, a small one SMALL_SHIP only) and `capacity`. What cannot be read is left out
  (nil); `position` may well be missing at piers, whose terminals are made from a vehicle node (unverified).
- `stations --catchment <id>` (read only; a station group, or one station) lists what its catchment reaches, as
  the engine keeps it: `getStationCatchables(station, cargo)` of the catchment area system, which the base asks the
  same way (line_util.tl, cargo_util.tl). `passengers` (entities with a PersonCapacity) and `cargo` (entities
  with a StockList) each give `entities` (how many), `towns` (per town: `town`, `name`, `buildings`,
  `residential` / `commercial` / `industrial` counts and `capacity` per kind; the kind is the building's
  PERSON_CAPACITY type against the LandUseType enum, as the base town window compares it), `industries` (`id`,
  `name`; by the industry's own id or its INDUSTRY stockList) and `other` (ids it could not place). For a group,
  the union of its stations. Not checked in game: which entities the engine gives (a building itself, its
  PersonCapacity or its StockList entity; all three are looked up) and whether the kind's numbers match the enum.
  The answer also says why it catches what it does (content/remote_catchment.lua), for passengers:
  - `diagnosis`: one line, e.g. `0 town buildings in the circle (150 m); nearest residential 462 m (312 m outside
    the circle) in Emsworth, ...` (too far) or `3 town buildings in the circle (150 m: residential 2, commercial 1),
    2 not in the engine's catchment; on foot 1 of 2 checked have no path to the station` (in the circle, not reached).
  - `circles` (`station`, `x`, `y`, `radius`, `frame`) and `radiusSource`: the engine's `STATION.catchmentAreas`
    (one circle per module that has one). The base makes the centre in the construction's frame; whether the
    engine keeps it so is not known, so the centre as read (`frame: "world"`) and through the construction's
    `transf` (`"construction"`) are both worked out and the one nearer the station's box centre is used (the
    position read in `readX` / `readY`). Without a transf, a centre more than its radius and 1000 m from the
    station is taken round the station (`"station"`). When the engine gives none, `--radius M` gives the circle
    (`radiusSource` says so). The base's values (its station files): rail main buildings 150 / 175 /
    200 m (small / medium / large, passenger and cargo alike), side buildings 50 / 60 / 70, stairs 100; street
    station entrances 175; small street stops 160; harbour passenger docks 150 (25x25) and 250 (50x50, 100x50);
    the harbour's cargo docks have none in the base's files.
  - `near`: the town buildings of the `TOWNS_READ` (4) towns nearest the station (every town when one has no
    position: `townsUnplaced`), at most 1500 of them (`buildingsRead`, `truncated`, `townsTotal`, `towns` with
    their `distance`, `readMs` (on `api.type.Clock`, as `around`'s `ms`), `buildingsError`, `positionError`); `nearest` per kind (`building`, `town`, `townName`,
    `distance` to the circle's centre, `outside`: metres past its rim, negative inside); `inCircle` (`total`, per
    kind, `caught` / `notCaught`: in the engine's passenger catchables or not, `nearRim`: within 10 m of the rim);
    `notCaught` (the buildings, deepest in the circle first: `rim` metres inside, `walk`: `path`, `none` or
    `unknown`, `why`) and `walk` (`checked`, `found`, `noPath`, `unknown`, `unverified`, `limit`, `ms`, `maxMs`
    (the longest search), `truncated`, `control`: the same search for up to 3 caught buildings; when it finds none
    of those either, the search is not to be trusted, and with no caught building a missing path is unverified,
    which `diagnosis` says). A station with no passenger terminal (every terminal's flags read) is held against its
    cargo catchables instead (`cargoOnly`), with no walking search. The walking search is reach's (`reach --from
    <building> --to <station> --mode walk`), for at most `--paths N` buildings (default 20, 0: none), and stops
    after 300 ms. A building is in a circle by its box centre; the game counts a building whose box
    touches a circle (measured, below), so this tool shows fewer.
  - `catchmentAreas` reads (2026-12-01, GUI `eval` of `STATION.catchmentAreas[i].position` and `radius`, a game
    with about 85 mods, once each). Radius: 160 m at three on-street stops, two 175 m circles at one bus terminal,
    three circles of 50, 150 and 50 m at one rail station (all as in the base game's station files). Position is in
    world coordinates (read at two stops). At those two stops the game's `getStationCatchables` mostly counted the
    buildings whose boxes touch a circle (at one, 2 of the 8 touching buildings were left out). Whether the walking
    search finds paths between these nodes is not checked in a game yet.
- `lines` lists the company's lines: stops (station group, station and terminal, 0-based, and `loadMode`: 0
  available, 1 full load any, 2 full load all), vehicles, carriers, `customFilters`, `loads` (cargo some stop
  loads) and `vehicleCargo` (cargo the line's vehicles can carry). `--line N` lists that line only (an error when
  it is not the company's). Each stop also has its `stopConfig` flags as the line window's cargo filter reads them:
  `forceUnload` (unload at a matching input stock even when it is full), `destroyForConfigChange`,
  `destroyForRefresh`; `stopLoads` (the cargo types the stop loads, with `maxLoad`, the fraction of capacity 0..1);
  and the stop's `minWaitingTime` / `maxWaitingTime` / `maxAdditionalWaitingTime`. What the engine does not give is
  left out. **Not checked in game yet** (written 2026-11-22).
- `lines --problems` (read only) adds `problems` per line, as the line manager reads them: `segments` (from
  `getDetailedLineProblems`: per segment, per stop, `noPath`, `incompatibleStop`, `duplicateStop`, `empty`,
  `noPathLocation` with `edgeIndex`, `node`, `nodePosition` and the mode sets `okModes` / `relaxedModes` /
  `allowedModes` by name, `noPathToAlternative` / `noPathFromAlternative` as `terminal` and `location`, and
  `problem` when the base would count the stop), `count` (stops with a problem), `transportModesUnion`
  (`getLineTransportModesUnion`), and on each stop its platform's `transportModes`. A call that raises shows as
  `readError` / `unionError`. Not checked in game: in particular how the segments map to the line's stops (the
  base counts them in order) and what `node` holds.
- `line create --stops A,B,...` takes station groups in order, by id (a station entity means its group) or name
  (exact match first, then a unique part; several matches are an error with the candidates; names with commas need
  the id). Platforms are assigned automatically. The default name is the base `makeLineName` (gui) or "Line N"
  (cmd).
- `line update <line>` takes `--stops` (replaces the stop list), `--name` (`makeEntitySetNameCmd`) and / or
  `--cargo`. Stops of the same station group keep their settings, as in the base. When a new stop has no
  platform, every stop is reassigned (`allowTerminalChanges = true`) as the base does, so existing platforms may
  change; the loads are worked out anew, via gui by the base `autoLoadConfig`, via cmd by the same rules (except
  on lines with custom filters).
  Reordering alone keeps platforms. Waypoints are lost. Via gui without the recipe's report, an update counts as
  done when the stops are as asked and differ from before, so a `--cargo`-only change, or one that keeps the stops,
  times out after 60 s.
- `--terminals S:T,...` (create and update) gives every stop's platform, in order: `station:terminal`, or a bare
  terminal for station 0, 0-based as `stations` lists them in `platforms`. All stops or none: when one stop has no
  platform the base `autoAssignTerminals` takes the engine's assignment for every stop (allowing changes), so the
  others would not hold; a list shorter or longer than the stops is refused. With every stop given, no
  assignment is asked for. Without `--stops`, an update sets the platforms of the line's own stops (waypoints
  kept). Before anything is sent, each station and terminal must exist (checked before the engine is asked about
  it), its carriers must be readable, the platforms must share a carrier, and on an update of a line with
  vehicles that carrier must be one of the line's (the first stop's platform, as the base `getLineCarriers`). The
  Lua state that sends checks them again (via gui before the base `line_util` reads them), and that the built
  stops hold them. The check goes by carrier only: a ship of mode SHIP at a small pier (SMALL_SHIP) passes it
  (both WATER); see `transportModes` in `stations`. An update keeps the stops' `alternativeTerminals`, as the
  base's main-terminal change does. Without `--terminals` nothing changes: the engine assigns, as before.
- `--load-mode MODE[,...]` sets `Line.Stop.loadMode`: `available` (0, `LOAD_IF_AVAILABLE`), `any` (1,
  `FULL_LOAD_ANY`) or `all` (2, `FULL_LOAD_ALL`), the three the base line window offers; one for every stop, or
  one per stop. `LEGACY_UNLOAD_ONLY` is refused (the base does not offer it). Without `--stops` an update sets it
  on the line's own stops. `ok` is false when the platforms or load modes read back differ from those asked for.
  Via gui without the recipe's report, an update that changes only platforms or load modes times out, as a
  `--cargo`-only one.
- `--force-unload 0|1,...` sets `Line.Stop.stopConfig.forceUnload`: unload at a compatible input stock even when
  it is full, the cargo that does not fit being destroyed (engine.d.tl; the cargo filter window's "Unload Even if
  Stocks Are Full" against "Unload Only if Stocks Have Capacity"). Where no input stock in reach takes the cargo,
  nothing is unloaded either way. One 0 or 1 for every stop, in order. There is no "one for
  all": a count that does not match the stops (`--stops`, or the line's own) is refused before anything is sent.
  The stop's `StopConfig` is copied with only `forceUnload` changed (its loads, `maxLoad` and the destroy flags
  kept: `StopConfig.new(old)`, as the base copies one in `line_util` and the line manager); `customFilters` is left
  as it is. Via gui it goes through the base's `line_util` (the via's `passThroughStopData.stopConfig`, which
  `autoAssignTerminals` copies into the stop); via cmd the line's own stops are copied and sent with
  `makeLineUpdateCmd`, which is how the cargo filter window itself sends it. Neither moves money. `ok` is false
  when a stop read back has another `forceUnload` than asked for; `lines` shows it per stop. Via gui without the
  recipe's report, an update of `--force-unload` alone times out, as for `--load-mode`. **Not checked in game
  yet** (written 2026-11-22): in particular whether a ship then unloads into a full stock at a stop that loads
  nothing.
- `line delete <line>` sells the vehicles first (only with `--sell-vehicles`), and sends `makeLineDestroyCmd` once
  the sale succeeded.
- `--cargo <id or name>` loads only that cargo, at the stops where the base's `autoLoadConfig` rules (game build
  40456, `line_util.tl`) load it, then marks the line `customFilters = true` as the cargo filter window does (`load`
  true there, false elsewhere, `maxLoad` 1). The rules, applied by the probe itself because `line_util` cannot be
  read in the Lua state the cmd way runs in: a stop loads a cargo that an industry or town building in reach of its
  station group makes (an output stock, the stop's platform loading cargo) and another stop on the line takes (an input stock,
  the platform unloading cargo); from there every stop up to the next one that takes it, round the end of the line
  too, loads it as well, so it stays on board and comes off only where it is taken (a stop that loads a cargo does
  not unload it). A warehouse (a storage stock) gives a cargo only when nothing on the line makes it but something
  takes it, and takes one only when something makes it but nothing takes it. Not as the base, on purpose: when
  these rules load the cargo nowhere (nothing on the line takes it, e.g. it goes on from a transfer station; passengers when fewer than
  two stops are passenger stops), it loads at every stop that gives it (an output or storage stock in reach;
  passengers: every stop), with a note; a
  stop whose catchment cannot be read loads it too, with a note. No stop giving it is an error. A stop whose
  platform handles neither loading nor unloading of that kind (passengers or cargo) is an error before anything is
  sent. There is no `buy --cargo`: the base store does not pick cargo per vehicle; what a vehicle loads is set by
  the line's stops.
- `--via gui` (default) builds the line with the base `line_util.tl` as the line manager does (`makeNewStop`,
  `autoLoadConfig`, `autoAssignTerminals`, `makeLineColor`), in the speed buttons' recipe like the vehicle
  commands; report key `hummer_remote_probe.lines`. `--via cmd` builds `Line.Stop` itself with platforms from
  `lineSystem.getBestLineAssignment` (0/0 where it finds none, as the base, noted), waiting time 30 s for road or
  tram stations without rail and 60 s otherwise. When the stops change (create, or update with `--stops`) and the
  line has no custom filters, each stop's loads are worked out by the same rules as the base's `autoLoadConfig`
  (see `--cargo`; build 40456): cargo as above, passengers at passenger stations when at least two stops are
  passenger stops (people in reach, or another station they can walk to), and when a line of more than one stop with
  fewer than two passenger stops and something on it that takes a cargo has nothing matched, every cargo made in
  reach loads; `maxLoad` 1, the rest of each stop's config kept. When a stop's
  catchment cannot be read nothing is worked out (the stops keep their loads, new ones load passengers at
  passenger stations) and a note says so. New stops of a line with custom filters also load passengers at passenger
  stations, on purpose: the base's `makeNewStop` loads nothing and leaves it to `autoLoadConfig`, which skips such a
  line.
- Checked before sending, either way: at least 2 stops, no two neighbouring stops (last and first too) in the same
  group, every group the company's or nobody's with stations and platforms, a carrier common to all stops; after
  building, every stop's station and terminal exist. Otherwise nothing is sent: the base may send -1 for a group
  without stations, which could hit an engine assertion. `load` / `maxLoad` have one entry per cargo type, as the
  base builds them.
- Answers: `ok`, `action`, `via`, `line`, `name`, `stops`, `vehicles`, `carriers`, `loads`, `customFilters` (read
  back), `sentStops` / `sentName`, `notes`, `failures`; `before` for update; `removed`, `before`, `soldVehicles` for
  delete. `ok` is false when the stops or the name differ from what was asked.
- Unchecked, riskiest first: building `Line.Stop` via cmd (defaults of `api.type.Line.Stop.new()`, Lua tables in
  `stopConfig` / `alternativeTerminals` / `waypoints`, copying with `api.type.Line.new(line)`); copying a
  `StopConfig` with `StopConfig.new(stop.stopConfig)` for `--cargo`; platforms of another carrier assigned by the
  engine; the line entity in `makeLineCreateCmd`'s callback; deleting a line with vehicles (the mod keeps the base
  order: sell, then delete); whether a town entity has a bounding volume for `--near` (if not, use an industry or
  station); whether the station and line systems used work in the GUI state; whether the report key can be
  written ("line report not written" in the log if not). For `--terminals` / `--load-mode` and `platforms`:
  whether `getCarriers` with a station and terminal gives the platform's own carriers (the base asks it so in
  `getLineCarriers`), whether setting `loadMode` to a number holds (the base cargo filter does it), whether
  `vehicleEdges` / `TRANSPORT_NETWORK` / `calcPosition` read in the GUI state, and what the engine does with a
  platform of the wrong carrier (the probe refuses it before sending, so this was never tried).

### Connections (`connect`)

All unchecked in game. How it works: the GUI script requires Track Connector's planner and proposal modules
(`ethan_track_connector::/track_connector/tc_planner.script.tl`, `tc_proposal.script.tl`), builds a small map for
the planner (its `World`) from the engine, runs the planner a 15 ms slice per frame in `guiUpdate`, turns the result
into Track Connector's `Route`, and sends its game script the events its own tool sends
(`makeScriptingSendEventCmd("", "TrackConnector", ...)`: `tc_settings`, `tc_setFromEnd`, `tc_setToEnd`, `tc_route`,
`tc_estimate`, then `tc_build`). The dry run and the build are Track Connector's; the answer reads its game script
state (`preview`, `estimates[key]`, `builds`, `build`) from the `GAME_SCRIPT` component.

The map is the probe's own code; the idea is the one Track Connector's tool has too (read the land around the
way through the octree, buildings as blocked land, lines as crossings). Terrain height (asked every 4 m) and water (every 10 m; over water the planner sees the
water level plus 6.5 m, so it bridges), constructions and town buildings as blocked land, and road and track pieces
as crossings, on 5 m cells in 200 m blocks read through the octree. An industry's parts that the engine keeps apart
from its construction (entities with `INDUSTRY` or `SUBCONSTRUCTION` and no `CONSTRUCTION`) block too. The blocks of
the area the planner searches (the ends' box and 1.5 km round it, or 0.6 times their distance when that is more; inside
the map; at most 3000, nearest the straight line between the ends first) are read before planning, six per frame;
others when the planner first asks. The planner asks from inside its own coroutine, so after every three such reads
it waits for the next frame right there (a count, not a time: `os.clock` runs ahead of real time on Linux); a
planner without a coroutine cannot wait, and more than 8 in one of its slices are logged once. The two ends' own
pieces and those of the construction they belong to are no crossings; that construction still blocks. Only each
end's mouth is open: 10 m round the end node, and a wedge out the way the end points (6 m to each side at the node,
0.15 m more per metre out) that runs 20 m, or 10 m past every building the end node lies in (an end of a
construction's own road lies inside the construction's box), at most 150 m. `plan.map` has `endConstructions`,
`leftOutPieces` and `mouths` (`from` / `to`: `length`, and `inside`, how many buildings the end node lies in). Not
there, compared with Track Connector's own tool: level crossings, the heights of the roads and tracks crossed (the
planner then assumes 7.5 m over and 9.5 m under the ground), running alongside an existing line (it counts as a
crossing, so a route may keep away from one or bridge it), water areas learned from refused builds, branching off
the middle of a piece, double and more tracks, station platform layouts, route goals.

Unchecked, riskiest first (the first ones could take the game down):

- Requiring Track Connector's Teal modules from this Lua GUI script, and sending scripting events from `guiUpdate`
  (Track Connector does both from its own GUI script).
- Engine calls made inside the planner's coroutine from `guiUpdate`: the octree, `terrain.getHeightAt` /
  `isOnWater`, components of whatever the octree returns. Street-system calls are only made on entities that are
  nodes (asked about anything else, the engine dies on an assertion), and the ends are checked again before the
  route is sent.
- `streetConnectorSystem.getConstructionEntityForStation` (if missing, a construction around the station that lists
  it is looked for) and the `roadTemplate` field of a road piece (if unreadable, a country road of the game's year is
  used).
- `api.engine.util.getYear` (else the calendar date of the game time) and a street template's `availability`: when
  either cannot be read, no type is refused or replaced for its years (a note says so). Whether a road from an
  industry's entrance road, kept out of the industry's land, is accepted by the game there, and whether the mouth's
  wedge is wide enough for the new road's own width.
- An end deep inside a building's box: the planner's coarse map (100 m cells or more, each blocked when most of five
  points in it are) may not see the narrow mouth and find no way out. When no route is found, a note names such an
  end (`plan.map.mouths.*.inside` above 0).
- Whether the game script takes the events while the game is paused, and how fast (the wait is 30 s).
- The planner's time slice: Track Connector measures it with `os.clock`, which on Linux is the CPU time of the
  whole process, so a slice may be much shorter than 15 ms of real time and planning slower than in its own tool.
  The map read before it goes by blocks per frame, not by time; how long six blocks take on a dense map is unknown.
- Track types: a short `--track` name is turned into a template by Track Connector, which quietly uses the
  standard track when that template is missing; `connect` refuses then instead.
- A build's outcome: Track Connector writes it in the build command's callback. If the state still says "nothing
  happened" after 5 s, the build counts as done when new pieces join both ends (a note says so).
- `newEdges` / `newNodes` are whatever appeared along the route between before and after the build: a road a town
  built meanwhile would be in them.
