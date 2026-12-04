# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The version is `mod.json`'s `revision` written
X*10000 + Y*100 + Z (1.0.0 is revision 10000). The command protocol's own number (`version` in the mod's answers)
is separate and does not follow the release version.

## [Unreleased]

## [1.2.0] - 2026-12-04

### Added

- `buy --parts A,B,C,...`: one train of the given parts in the order given (e.g. a locomotive and its wagons), each a model id or a name `--model` takes, sent via gui as the store's cart sends single models (each part its own group of 1, `muFileNames` empty), so the purchase time and price are the store's. `--parts` and `--model` exclude each other; `--depot`, `--line` and `--count` work as before. Refused before anything is sent: an empty list or element, a missing or ambiguous part, a `.mu.lua` element, and, for two or more parts, a part that is not rail or tram, mixed carriers, or no part with power (the rules the store applies); `--via cmd` is refused. Not checked in a game yet.
- `stop --remove ID [--dry-run [--engine-check]]` (`stopRemove`, test saves only or a shared game: refused with exit 4, `"refused": "stop"`, dry runs too): a road stop (a bus or tram stop, a station that is a street piece's edge object) off its street, or every stop of a station group. The stations in `edgeObjectsToRemove` alone were taken by the engine and nothing went (2026-11-29), so the piece is removed and laid again as it was (its `BASE_EDGE` cloned) without the stops, and the junction set-ups at its ends are remade with the new piece. Refused before sending: no such entity, not a stop or group, a signal, a line still stopping there, stops on several pieces, a construction's piece. A plain dry run only reads (the stations, the piece, the group). Not checked in a game yet.
- `--purpose TEXT` for `launch`, `restart`, `load` and `newgame`: what the game is used for. It goes into `launched.json` (`"purpose"`, `""` without it) and is never required.
- The session log `~/.local/state/tf3ctl/sessions.jsonl` (with the configuration file only): `start`, `switch` and `end` lines (`how`: `quit`, `restart`, or `gone` when a later call found the game ended outside tf3ctl), so that who used the game, for what and when can be read afterwards.
- `gameState` in `state` and `status` (`running`, `stopped`, `crashed`) and `crash` (`since`, `pids`, `evidence`, `log`): a game that crashed and still shows its Fatal Error dialog keeps its process, so it looked running. Told from `/proc` and `stdout.txt` only (an `Ungraceful exit` line newer than the process's start); `status`, other commands and a load in progress end at once with exit 3 for such a game instead of waiting for the probe. `state --crashed` exits 0 only then, for watchers.
- `"userSaves"` in the configuration file (empty by default): a person's own saves, named whole (ASCII case ignored), that are never test saves even when their names start with a `testSavePrefixes` entry or fit the digit rule (a save the user plays under `ops-` counted as a test save, so `road --ignore-errors`, `lights --off`, `running-costs` writes, `eval --write` and `save` during coop could change or write over it). Every check `is_test_save` makes takes it; tf3ctl sends the list with the test-save rules (`_testSaveRules.userSaves`) and the mod checks it first too. Rules without the list (an older tf3ctl) work as before; a list that is not names makes the mod take no save as a test save. Refusals name it (`; not the userSaves names`). `save` outside coop is refused too (exit 4, `"refused": "user-save"`, nothing sent) when its name is one of them, or when it has no name and the loaded save is one of them or not known (a client loaded such a save and saved over it); the mod refuses a save to a listed name again.
- Two quits go to a shared game (since 1.2.0; `restart`'s quit, `load`, `newgame` stay refused), with `"sharedQuit"` in the answer: the client that launched the game (`--owner` equal to the record's new `"launchedBy"`, which every launch with an owner now writes, `humanOwners` names and adopted records included, and which `launch --coop` keeps; under a `humanOwners` name it lets the quit go only while a test save is loaded, since any client can give that name), and any client while the game is surely in the main menu with no save loaded (the log, this run's menu hello and the game process all say so; anything else refuses it). The main-menu quit carries `_menuOnly`, and the probe refuses it again when it is not the menu probe or a game is running. `quit --kill` on a shared game kills only in the main menu with no save, or the launcher's game with a test save loaded. A game a person started and loaded a save in keeps every refusal; a game a role occupies still refuses other roles.
- `launching.json` next to `launched.json` while a launch with an owner waits for the main menu (with the configuration file only; `status` shows it as `launching`; stale after its launch's timeout plus 60 s; it holds `"toolPid"`, and `"gamePid"` / `"gameStart"` once the launch saw the game's process).

### Changed

- `line create` / `line update` loads (to match game build 40456): `--cargo` (gui and cmd) and the `--via cmd` way without `--cargo` now decide each stop's load the way the base's `line_util.autoLoadConfig` (build 40456) does, worked out by the probe from the stocks in reach of each stop (the base's module needs the GUI's react state, so it cannot be called from the probe): a cargo loads where it is made and stays loaded at the stops between it and the next stop that takes it, going round the line (on a 3-stop line, an empty middle stop now loads it too); a warehouse counts as a source only for cargo nothing on the line makes and as a sink only for cargo nothing takes; passengers load only when 2 or more stops are passenger stops; the base's fallback (every made cargo loads when a single passenger stop and a consumer find no match) is followed. The cmd way sets `maxLoad` to 1 as the base does and leaves lines with custom filters as they are. Deliberate differences: with `--cargo`, when the plan loads the cargo nowhere it loads where it is given, with a note, and a stop that cannot be read loads it; the cmd way changes nothing when a stop cannot be read, with a note. Checked in a game (build 40456, 2026-12-04) for `line create --cargo` with `--via gui`: on a road map with a farm, an empty universal warehouse and a town, five lines (two and three stops, `--cargo` vegetables, grain or fertilizer) each loaded at the stops where the base's own loads for the same line (`--via gui` without `--cargo`) carry that cargo, and nowhere else. The two deliberate differences were not met there, and `line update` and the `--via cmd` way are not checked in a game yet.
- With `"ownerCheck": true`, a game no role occupies is shared by every client (since 1.2.0): a game a person started from Steam, one launched with `--coop`, or one launched with an `--owner` listed in the new configuration key `"humanOwners"` (empty by default). Every client, with or without `--owner`, may send `window`, `event`, `camera` and the other game-changing commands to it without `coop start` and without a time limit (before, a game a person started refused them all, and only one client at a time could share it through coop). The fences coop had stay: `save` only to a test save's name (never a `userSaves` name, and from a person's save with `--user-asked` only), `eval --write` on a person's save only with `--user-asked`, `quit` / `load` / `newgame` / `restart` and `modhub validate` / `publish` are refused (exit 4, `"refused": "coop"`), and the game-script forms reach test saves only. A game a client launched with its own `--owner` stays that client's, and `--other-owner-ok` still works there; it does not widen the shared rules. An `--owner` listed in `humanOwners` gets only the shared rules, even on a game launched with that name (any client can name itself so); only the load or new game of its own `launch --load` / `--new` goes.
- A launch still waiting for the main menu (`launching.json`) counts as its owner's game: another client's game-changing command is refused ("is being launched by ...") instead of finding no record.
- `coop start`, `coop end` and `launch --coop` no longer need `"coop": true`: they exit 0 with a note (`coopNote`, `coopNoteJa`), "no longer needed (since 1.2.0)" for `coop start`, for `launch --coop` that the game started shared and that its launcher may also quit it (since 1.2.0); `coop end`, which still resets the count, says that the change count is back to 0 (other clients' changes too) and that a game no role occupies is always shared. `launch --coop` starts a shared game (the record has `"owner": null` and `"launchedBy"`); its launcher may quit it, and `coop end` from that launcher takes it back (the record's owner becomes the launcher again, with all of an owner's rights, `"reoccupied"` in the answer; `coop end` from any other client takes nothing back); a scenario still refuses it, and now allows `coop start`. An old coop mark in the record is ignored; the configuration key `coop` has no effect and no longer needs `ownerCheck`.
- The change count of a shared game is `"sharedChanges"` in the launch record (a game a person started gets a record without owner, `"cmd": "shared"`, once a client changes it). `status` shows it in `shared` (was `coop`), with how to go back (do not save, load a named save; the autosave has the changed game) once it is above 0; `coop end` prints the same line and puts it back to 0. The answer key of a command sent to a shared game is `shared` (was `coop`).
- `road --ignore-errors` on a game without a launch record goes on a shared game and writes the forced mark into an owner-less record (it was refused for having no record).

### Fixed

- `buy` / `duplicate` with a `--depot` that is not a vehicle depot made the engine assert (`GetComponentDataIndex`, the entity has no `VEHICLE_DEPOT`) and the game die (2026-12-02 05:53 JST, a construction's id from `build`; measured). `--depot` is now checked before anything is sent, in the guiUpdate state and again in the speed control's recipe: a construction with exactly one depot is read as that depot (`depotGiven` in the answer, with a note); a construction with none or two, any other id, and a `--line` that is not a line are refused with the reason. The `--parts` and multiple-unit forms are checked the same way. Covered by unit tests (fake_game dies on a buy to a non-depot); not checked in a game yet.
- `finance` marked a carrier whose rows were all 0 with `sameAs` an earlier carrier whose rows were all 0 too (carriers the company never used match without saying anything). Only rows with a value in them are compared now.
- `camera` without arguments (and the other read-only forms the owner check lets go: a `--dry-run` / `--list`) wrote the "who used the game" record: for the next 10 minutes other clients got a warning before their commands, and their `quit --kill` refused to kill without `--force`. Only the forms that change the game are recorded now.
- A save the game cannot start (a mod it needs missing: the engine logs `Could not init game` and `errorMsg`, and the main menu comes back) left `launch --load` / `restart --load` / `load` waiting out `--timeout` (PROBE-E3, 2026-11-30). The wait now reads the game's log from where it stood at the send and ends at once with exit 1, `"loadError"`, `"error"` and, for a save, a `"hint"` to compare `info <save>`'s mods with the installed ones (or `--remove` the missing one); `newgame` gets the error without the hint.
- After such a load, the menu probe had stopped for the hand-over and never answered again: `status`, `quit` or another `load` timed out (PROBE-E2). The menu copy now goes on once the log shows the main menu back after its hand-over (tf3ctl marks the command `_menuBack` then; an older tf3ctl's commands still get no answer there); the fake game imitates the refused load (`menu-loadfails`).
- A launch whose tf3ctl was killed while it waited for the main menu left `launching.json` but no `launched.json`, so even its owner's `quit` was refused ("not started by tf3ctl with an --owner"). The next call now writes `launched.json` from that mark (its owner and purpose, `"adopted": true`) when the mark is still there, its tf3ctl (`"toolPid"`) is gone, and the game the launch saw (`"gamePid"` with the same `"gameStart"`) still runs with `--script hummer_remote_probe::/startup.lua` on its command line; another owner, a mark without `gamePid`, a reused pid or a game from Steam are refused as before (no adoption on Windows).
- A command sent while the game was still starting (for example `info` right after a launch) went to the last run's command file, which the new probe never reads, and failed after 30 s with "did not pick up ... although the log says the game is in the main menu". It now moves to the new probe's file once that probe greets (only from a hello older than a game process that already ran when the command was written, so a load in the same game never hands it to the next save's probe, a command written while no game ran stays, and nothing moves under `TF3_ASSUME_RUNNING`); a command not taken is withdrawn both where it was sent and where it went.
- A local/mods folder name given to `--add` / `--remove` / `--set-mods` / `--param` is sent as its modId (from its `mod.json`), not as the folder name: the game finds a mod by modId only, and a folder name made it assert in GetModDesc (ModRep.cpp:347) at the start (2026-11-27).

## [1.1.2] - 2026-11-26

### Added

- `"officialModsByDefault"` in the configuration file (off by default): a new game (`newgame`, `launch` / `restart
  --new`) starts with the official mods installed (`ug_*`) too, as players' games do; `--remove ug_x` takes one out,
  an `--add` of one already in is not added twice. The answer names them in `plan.officialMods` (the editor's answer
  too); a mod older than the key, which starts the game without them, gets a warning. Measured 2026-11-26: `launch
  --new` started a game with the probe alone.
- `track`: track pieces by coordinates as `road` builds roads (RoadType TRACK, SegmentAndEntity type 1), on the ground
  or underground with `--tunnel` (edge type TUNNEL, the tunnel type's id); `--from-node` / `--to-node`,
  `--tangent-from` / `--tangent-to`, `--batch` (at most 16, `"@name"` shared nodes), `--dry-run --engine-check`,
  `--collision-detail`. The answer gives the edges and the engine's words when it refuses. Measured 2026-11-26: four
  tunnel pieces and a fork were built with no error, on a test save and in coop on another save. A switch at an
  existing node gets a warning in its end, as `road` crashed the game joining a node with no junction set-up.
- `strips`: read the engine's parallel strips of tracks (read only). Tunnel and bridge walls are built per parallel
  strip, so the answer gives per strip the edge order, the worked-out length and curvature, the dead ends, the range
  groups, and a list of what could not be read. A group is one section of a strip with its tracks side by side (not
  one track); each range carries its share of the piece and its own `across` and `ends`; a group carries its length
  (the mean of its ranges), width and the groups it joins; a strip adds the sections' lengths, `edgeShares` and
  `groupsInOrder`. An end where another group goes on, or where a node has 3 or more track pieces, is marked
  `junction: true` beside its `kind`, so a fork can be read in one place. `--at` finds tracks by their curve, not
  their chord, and says how many entities the octree scan dropped; a long strip stops at 64 groups and says so
  (`groupsTruncatedWhy`). The scan checks the clock as `around` does, so a big area does not stall a frame. `--gs`
  runs the same reader in the game script through `eval --gs`. Measured 2026-11-26 on a tunnel with a fork and a
  parallel track 5 m to the left: two groups in order, length 200, `across` 0 and -5 (right is +), width 5, `junction:
  true` at the fork, 4 dead ends where they were. Hermite curves are not checked in a game yet.
- `camera --free on|off`: the base's free camera, pushed and popped on the game's tool stack as the eye button and ESC
  do; `--eye` and `--look` as a centre, distance, angle and pitch; `--mouse attach|detach`. Measured 2026-11-26: the
  free camera's eye does not go under the ground even with `--eye` below it, so it cannot frame the inside of a
  tunnel. The rest is not checked in a game yet.
- `camera --cockpit` / `--leave-cockpit`: a vehicle's driver's seat, as the vehicle window's Enter Cockpit button
  gives it, so a tunnel's walls can be seen from inside a vehicle. While in the cockpit, camera moves are refused
  until `--leave-cockpit`, and so is a second enter or `free on`. A vehicle in its depot did not give a driver's seat
  frame (tried once on 2026-11-26, not settled); a vehicle on the track is not checked in a game yet.

### Changed

- Coop is no longer guarded beyond the saves: in this `--owner`'s coop every command goes but `quit`, `load`,
  `newgame` (and so `restart`), which stay the user's, and `modhub validate` / `publish`. `tool`, `buy`, `line`,
  `sell`, `terrain`, `town`, `connect`, `script-event`, `window --close-all` and the rest now go, and `speed`, `run`,
  `pause` and `calendar-speed` no longer need `--user-asked` (still parsed, no effect). The commands for test saves
  only (`road --ignore-errors`, `lights --off`, `running-costs` writes, `eval --write`) go on the person's save too:
  tf3ctl sends `_coop` (the coop's owner; it drops one written by hand, so the mod takes it as it comes) and the mod
  takes it in place of a test save's name; their answers name it in `coop`. Kept: `save` only to a test save's name
  (and `--user-asked` for that on a person's save), `--user-asked` for `eval --write` on a person's save (its code
  runs with every global and could reach the real save and delete, whose replacement is best effort: tf3ctl refuses it
  without, exit 4 `"refused": "coop"`, and the mod checks `_userAsked` again), the force mark after a forced road, the
  change count and `saveNote`, the refusals of an expired or malformed mark and of another client's coop. Why: the
  player's save stays as it was, so changing the running game together needs no more fences than that.
- `town size --factors`: each factor may be 0-25 (was 0-5). Measured 2026-11-26: 20,20,20 sent with updateAll was
  taken, 40 steps took a town from 384 to 719 buildings, a year later the factors were still 20, with no error.

### Fixed

- `lights --off --dry-run`: the engine check asked `makeProposalData` with a `Proposal`, which this build takes only
  as a `SimpleProposal` (measured 2026-11-26: "bad argument #2 ... SimpleProposal expected, got Proposal"), so it
  never gave an answer. The proposal's node set-ups are now copied into a `SimpleProposal`'s `streetProposal`, as
  `road`'s joins send theirs; when the proposal has no node set-up, the answer says why instead of asking. Measured
  2026-11-26 at a T junction: the dry run gave `verdict` "buildable" from the engine and left the lights as they were.
  The dry run also reads both lists as vectors or tables, and stops with the reason when a list does not read, instead
  of checking half the proposal.

## [1.1.1] - 2026-11-26

### Fixed

- `build --dry-run --engine-check`, `road --dry-run --engine-check` and `fit`'s checks said `buildable` where the
  engine's check had messages (`errorState.messages`, its errors) with `critical` not set, and the build, sent
  without ignoreErrors, was refused for them (measured 2026-11-26: a road depot over a road's node and a piece just
  built, the check `critical false` with messages `衝突` and both in `collisionEntities`, the build refused `衝突`
  twice). Such a check is a refusal now: `buildable: false`, `verdict: "refused"`, `errorsRefusal: true` (new), and
  `error` gives the messages with `(errorState.messages, critical not set: ...)`; `critical` is left out as before.
  So the verdicts of `engineContexts`, `unforced` (`road --ignore-errors`) and `lights --dry-run` count them too.
  `fit` also skips a place whose check is buildable with messages (an older mod's answer). Nothing sent changes: a
  build or a road is sent as before, and a forced road is still built past such errors; but
  `road --ignore-errors --dry-run` over such errors now answers `ok: false` (its verdict is the unforced one). A
  refused build's answer keeps `errorsRefusal` too. As the stricter of the two contexts is still the verdict, a
  road's dry run with `--remove-buildings` may be refused where only the engine's own context (which takes no
  buildings) has such messages (`build` takes `--join-streets` and `--remove-buildings` only without `--dry-run`).
  Checked in a game (2026-11-26): the depot's place above is refused `衝突` with `errorsRefusal` in both contexts;
  `fit` passed it over and its next place was built; a road over a construction was refused in the dry run and in
  the real build alike, and built with `--ignore-errors`; a road through town houses with `--remove-buildings` was
  refused `衝突` in the dry run and in the real build alike (no over-refusal seen there).

## [1.1.0] - 2026-11-26

### Added

- `test FILE`: run a test scenario, a JSON file of tf3ctl commands with checks of their answers (`expect`: a path
  into the answer with `eq`, `ne`, `gt`, `ge`, `lt`, `le`, `exists`, `contains`, `len`) and of the game's log since
  the start (a `log` step: no `ERROR` or Lua error entries, patterns can be set). One JSON result; exit `0` all
  passed, `5` (new) a step failed, `2` a broken scenario (nothing sent) or no answer. Each step goes through
  tf3ctl's own checks; flags that skip one (`--force`, `--user-asked`, `--other-owner-ok`, `--ignore-errors`) are
  refused in a scenario, and so are starting coop, `quit --kill`, `restart` without `--no-kill`,
  `window --close-all` and `--every` without `--count`. `--dry-run` only checks the file. So a mod's author can run the same checks again after every change without reading the
  answers. Sample: `examples/test_scenario_sample.json`, which passed against a game (6 of 6 steps, 2026-11-26).
- `eval 'CODE'` (or `--file`): runs a piece of Lua in the game's GUI Lua state (`--gs`: in the game script, with the
  setting `gameScript` on) and returns its value as JSON, with `print`'s lines; depth and size limits mark what they
  cut, userdata are walked as tables, a cycle is `"<cycle>"`, errors are `{ "ok": false, "kind": "compile" |
  "runtime" }`. Plain `eval` runs in an environment without the game's writers (`app`, `game`, `io`, `debug`,
  `api.cmd`, `api.gui`, functions under `api` named as writers, ...) and goes to any save; Lua cannot fence code
  in fully (an engine object's methods are real), as the reference says. `eval --write` has every global, goes on
  test saves only (during coop with `--user-asked`), carries `saveNote`, and its `app.saveGame` /
  `app.deleteSavegame` raise (best effort: `tf3ctl save` saves). Off unless the configuration file has
  `"eval": true`. There is no timeout: a loop that never ends freezes the game. Asked for to read values no command
  gives yet, without a new probe release for each. The engine's functions are callable tables in the game
  (`type()` `"table"`, `getmetatable` `false`): the read-only views call them. Such a table under `api` gets the
  real tables for the views among its arguments; a Lua function gets the views, a callback gets a view back, and a
  table seen only through a view comes back as that view (a Lua callable table that hides its metatable cannot be
  told apart from the engine's: see the reference). The writer names drop such tables too. Checked in a game
  (2026-11-26): plain `eval` (`api.engine.forEachEntityWithComponent` and `getComponent` answer, a write is
  refused, `api.cmd` is not there), `--gs`, `--write`'s refusal of `app.saveGame`, and that a component (userdata)
  cannot be walked with `pairs` (it comes back as `"userdata: 0x..."`; read its fields by name into a table).
- `road --from-node ID` / `--to-node ID`: join an end to an existing road node by its id (before, only `--batch`
  pieces could). With `--from` / `--to` as well, the end sits at that point beside the node (the edge's `node0`
  the node, `position0` the point), up to 12 m off on the map; further is refused with nothing sent. The answer's
  ends give `position` and `endOffset`, and `offsetNote` says it. `--batch` pieces take `from` with `from-node`
  (and `to` with `to-node`) the same way, which was refused before. A player's narrow road joined beside a wide
  one's lanes was read with its end 4.5 m off its node, and there was no way to build that. Checked in a game
  (2026-11-26): one piece with its end 4.5 to 6.25 m beside a four-lane road's end node was built, but a second
  such piece at the same node was refused ("cannot be built", critical, no `collisionEntities`; also as a dry run
  with `--ignore-errors`), in one proposal or after the first; a second piece out of the node's own point was built
  beside it. How far the engine takes, and which way an offset should run against the lanes, are not checked yet
  (more in `docs/KNOWN_BEHAVIOR.md`).
- `status` answers `luaLoad`: whether `load`, `loadstring` and `setfenv` exist in the GUI's Lua state and in the game
  script's (`gui` / `gs`, each `type()` of the three, or `"raised"` when reading it raised; `gs` is `"unread"` unless
  the setting `gameScript` is on now, as the script writes it into its state). Asked before building anything that
  evaluates Lua text on them.
- `lanes`: each piece also gives `tangent0` / `tangent1`, `node0Position` / `node1Position` and `endOffset0` /
  `endOffset1` (each end's point less its node's), so an end beside its node can be seen before building one.
- `tools/tf3ctl_mcp.py`: an MCP server (stdio, standard library only) that offers tf3ctl's commands as tools, so
  clients that take MCP servers can use the tool, and people looking for an MCP server find it. A thin wrapper: the
  tool list comes from tf3ctl's own parser and every call runs `tf3ctl.py` with its checks; `pointer` and
  `modhub publish` / `publish-clear` are left out. README: "MCP server". Checked so far by hand with `initialize`
  and `tools/list` only (no game).
- `tools/config.example.json`: the `eval` key (off).
- `docs/KNOWN_BEHAVIOR.md`: what was seen in a game on 2026-11-26 with proposals sent from a game script (a mod's
  script event: an on-road stop placed, a native crash with a stock in an edge object's construction, a refused
  vehicle at a `build --no-owner` construction's mouth), with `eval`, and with `test` and `road`'s end offsets.

### Fixed

- The `fit` example in the reference named the base road depot as `::/depots/road/road_depot.con`; it is
  `depots/road/road_depot/road_depot.con`.
- `road` to a construction's node that is not frozen (a station's, depot's or industry's mouth) remakes its
  junction set-up as at a town node: the old connections kept, the new piece's road and tram lanes joined to the
  construction's pieces (and, where the old list was empty and two or more pieces met there, those pieces to each
  other). It used to leave that set-up as it was, and in a game a bus terminal's mouth joined so kept no lane
  connections: a no-entry sign, `lines --problems` noPath, and `buy --line` refused with "Unkown". The end's
  answer now has `construction`, `constructionFile`, `pieces` and `laneRules`; `nodeConfigKept` is no longer
  answered, and `road --inspect-node` says the set-up is remade. A frozen node, and a node of a construction whose
  `CONSTRUCTION` does not read, are refused; `--ignore-errors` still does not join a construction's node.
  Checked in a game (2026-11-26) at two bus terminals' mouths and a road depot's: built with no errors, a mouth
  then had four lane connections, a line between the terminals had no noPath and a bus ran it; an industry's
  mouth, `--ignore-errors`, a construction upgraded or replaced afterwards, and whether pedestrians walk there
  are not checked yet.

## [1.0.2] - 2026-11-25

### Added

- `calendar-speed`: reads the base's calendar speed slider (`GAME_SPEED.millisPerDay`, 0.25x-4x or paused) without
  a value, and sets it with one (a slider step, or `--millis-per-day`), answering the value before and after. Tests
  that need the date to move slower or faster than the simulation could only get there by a click in the calendar
  window before. Setting it is checked as `speed` is (owner, coop with `--user-asked`).

## [1.0.1] - 2026-11-25

### Changed

- The mod.io download holds only the mod: mod.io does not take `.py` files, so `tools/` is left out there. README,
  AGENTS.md and the mod.io description now say to get the tool from GitHub (a clone or the release zip) and keep it
  outside the game's mods folder. The GitHub release zip still holds the tool. No code changed.

## [1.0.0] - 2026-11-25

First public release: a Transport Fever 3 mod (`hummer_remote_probe`) and a command-line tool (`tools/tf3ctl.py`)
that let a script outside the game drive a running game through small files in the game's userdata folder.

### Added

- Game control: `launch`, `quit`, `restart` (also into the main menu or a new game), `load` with other mods and mod
  settings, `save`, `saves` / `info`, and `newgame` from the main menu.
- Time: `speed` beyond the UI's 4x (capped at the game's own estimate), `run` until a date and stop, `pause`, and
  ×8 / ×16 buttons beside the speed buttons with a label for speeds the base buttons do not show.
- Reading commands: `status`, `state`, `entities`, `stations`, `lines`, `depots`, `vehicles`, `models`, `persons`,
  `company`, `finance`, `around`, `lanes`, `parcels`, `water` and `stock list`.
- `log` and `keep-log` for the game log, and `frame` for a still from Steam's background game recording.
- Building on test maps: `build` (constructions, modular harbours, industries), `road` (one piece, bridges, and
  `--batch` for several pieces in one proposal), `terrain`, `town`, `connect` (with the Track Connector mod), with
  `--dry-run --engine-check` and `--collision-detail` to ask the engine first.
- `fit` to find where a construction stands, and `reach` to read whether a place can be got to on foot, by road or
  by the lines.
- Vehicles, money and lines: `buy`, `duplicate`, `replace`, `sell`, `money`, `line create` / `update` / `delete`
  and `rename`.
- Debug commands for test saves: `stock set`, `steps`, `town develop` / `size` / `connect`, `company init`,
  `running-costs`, `lights --off` and `road --ignore-errors`.
- `window`, `tool` and `event` to open windows and send test events through the GUI.
- `mod`: commands that other mods register in their own `remote_probe_ext.lua`, listed with `mod --list`.
- `modhub status` / `validate` / `publish` for My Mods and mod.io uploads from the main menu.
- A configuration file (`~/.config/tf3ctl/config.json`, or `$TF3CTL_CONFIG`) for what only some setups need:
  without it there is no owner check and no coop, test saves are `probe-*` only, `pointer` is refused and
  `modhub validate` / `publish` take no folder; a broken file stops every command but `config`.
  `tools/config.example.json` lists every key.
- Several clients on one game: a lock per command, the launching `--owner` recorded in `launched.json`, and
  `coop` for a person and one client sharing the running game.
- Mod settings for the check intervals, the log amount, the speed label, the ×8 / ×16 buttons and the game-script commands, in English and
  Japanese.

[Unreleased]: https://github.com/hummer98/tpf3-remote-probe/compare/v1.2.0...HEAD
[1.2.0]: https://github.com/hummer98/tpf3-remote-probe/releases/tag/v1.2.0
[1.1.2]: https://github.com/hummer98/tpf3-remote-probe/releases/tag/v1.1.2
[1.1.1]: https://github.com/hummer98/tpf3-remote-probe/releases/tag/v1.1.1
[1.1.0]: https://github.com/hummer98/tpf3-remote-probe/releases/tag/v1.1.0
[1.0.2]: https://github.com/hummer98/tpf3-remote-probe/releases/tag/v1.0.2
[1.0.1]: https://github.com/hummer98/tpf3-remote-probe/releases/tag/v1.0.1
[1.0.0]: https://github.com/hummer98/tpf3-remote-probe/releases/tag/v1.0.0
