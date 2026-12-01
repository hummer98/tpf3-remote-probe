-- Pure logic of the remote probe: no game API here, so tests/run.lua can drive all of it with luajit.
local M = {}

M.VERSION = 7 -- 2: speed and run follow the game's estimate of what it can sustain (args.force overrides)
-- 3: quit, event, tool; runs in the main menu too when the game is launched with --script (startup.lua)
-- 4: buy, duplicate, replace, sell, depots, vehicles
-- 5: money; vehicle commands via gui run in the speed control's react state (guiUpdate cannot require the base
--    module: react.RegisterRecipe fails there, 2026-11-16 12:24 JST)
-- 6: stations, lines, line (create, update, delete)
-- 7: connect (a track or road between two ends, planned and built through the Track Connector mod)
M.MOD_ID = "hummer_remote_probe"
M.RUNCOST_EVENT_ID = "hummer_remote_probe.runningCosts" -- (running costs, at the end of this file)
M.PREFIX = "remote_probe__"
M.LOG = "[remote_probe] "

-- cmd -> true; anything else is answered with an error instead of being guessed at
M.COMMANDS = { status = true, speed = true, run = true, saves = true, info = true, load = true, save = true, poll = true,
	newgame = true, entities = true, window = true, quit = true, event = true, tool = true,
	buy = true, duplicate = true, replace = true, sell = true, depots = true, vehicles = true, money = true,
	stations = true, lines = true, line = true, connect = true, camera = true, buildTool = true, scriptEvent = true, rename = true,
	build = true, industryWorkers = true, industryStocks = true, models = true, persons = true, modhubStatus = true,
	modhubValidate = true, modhubPublish = true, water = true, road = true, roadInspect = true, terrain = true, terrainApi = true,
	town = true, stockList = true, stockSet = true, steps = true, townDevelop = true, townSize = true, parcels = true,
	company = true, companyInit = true, townConnections = true, townConnect = true }
-- poll only changes how often the mod reads files, not the game: no "who used the game" entry for it
M.CHANGES_GAME = { speed = true, run = true, load = true, save = true, newgame = true, window = true, quit = true,
	event = true, tool = true, buy = true, duplicate = true, replace = true, sell = true, money = true,
	line = true, connect = true, camera = true, buildTool = true, scriptEvent = true, rename = true, -- camera, as window: what the player sees
	build = true, road = true, -- (road too) also its dry run: it is how a test save gets changed, so it warns others the same way
	-- modhubValidate changes no save and writes nothing to mod.io, but it runs the game's validator on a staging
	-- mod for minutes, and starting one aborts a validation already running for that mod (the type's own words),
	-- e.g. one a person started on the My Mods page: so others are warned. modhubStatus only reads.
	-- modhubPublish uploads to mod.io (its dry run validates, as modhubValidate)
	modhubValidate = true, modhubPublish = true,
	terrain = true, -- also its dry run, as build's (terrainApi only looks whether functions exist)
	town = true, -- also its dry run (it asks the engine for a town proposal, as the editor's preview)
	-- the debug commands (remote_debug.lua): test saves only; their dry runs too, as build's (stockList only reads)
	stockSet = true, steps = true,
	-- town develop / town size (remote_town_grow.lua): test saves only; their dry runs too, as build's
	townDevelop = true, townSize = true,
	-- company init (remote_company.lua): test saves only, the base's new-game event sent by hand (company only reads)
	companyInit = true,
	-- town connect (remote_town_connect.lua): test saves only; its dry run too (it copies the map from the game, as
	-- town's dry run asks for a proposal). town connections only reads
	townConnect = true }
-- what works in the main menu (startup.lua): no world and no GUI of a game there, so nothing that reads or
-- shows one. newgame is safe only there (inside a save app.startGame hits the base's StartGame assertion).
M.MENU_COMMANDS = { status = true, saves = true, info = true, load = true, newgame = true, poll = true, quit = true,
	modhubStatus = true, modhubValidate = true, modhubPublish = true }
-- what works only in the main menu: My Mods' publish helper is a privileged API (the base makes it in the menu's
-- own privileged Lua state, main_menu.tl); inside a save the probe runs in the game's GUI state, which is not
-- expected to have it, and the base has no My Mods page there either
M.MENU_ONLY = { modhubStatus = true, modhubValidate = true, modhubPublish = true }

-- reach (remote_reach.lua): read only, in a game (kept apart from the table above, which other branches change)
M.COMMANDS.reach = true
-- around (remote_around.lua): read only, in a game
M.COMMANDS.around = true
-- lanes (remote_lanes.lua): read only, in a game
M.COMMANDS.edgeLanes = true
-- strips (remote_strips.lua): read only, in a game
M.COMMANDS.strips = true

---------------------------------------------------------------------------------------------------------------------
-- mod settings (mod.json params): each arrives as a 1-based index into these lists

M.OPTION_VALUES = {
	pollIdle = { 1, 2, 5, 10 }, -- seconds between checks of the command file when nobody asked for a while
	pollActive = { 0.1, 0.25, 0.5, 1 }, -- the same for ACTIVE_SEC after a command and during a run
	logLevel = { 1, 2, 3 }, -- 1 minimal (ready, loads, errors), 2 each command, 3 also progress and receipts
	speedLabel = { true, false }, -- the label beside the speed buttons (gui/remote_speed.script.lua)
	-- our ×8 / ×16 buttons: off for screenshots, where they are another mod's UI in the bottom bar (05, 2026-11-19)
	speedButtons = { true, false },
	-- the game script (remote_gs.script.lua) listens for runningCostsSet only when on: off, it subscribes to nothing,
	-- so a person's save never gets the probe's subscription or state
	gameScript = { false, true },
}
M.OPTION_DEFAULT = { pollIdle = 2, pollActive = 2, logLevel = 2, speedLabel = 1, speedButtons = 1, gameScript = 1 }

function M.options(raw)
	local out = {}
	for k, values in pairs(M.OPTION_VALUES) do
		local idx = tonumber(M.field(raw, k))
		-- by index, not "values[idx] or default": a false value (speedLabel off) is a real choice
		if idx == nil or values[idx] == nil then idx = M.OPTION_DEFAULT[k] end
		out[k] = values[idx]
	end
	return out
end

-- poll command: { idle = s, active = s }, either may be missing. The tool gives up on a pickup after 30 s, so the
-- idle interval stays well under that.
M.POLL_LIMITS = { idle = { 0.1, 20 }, active = { 0.05, 5 } }

function M.pollArgs(args)
	local out = {}
	for k, lim in pairs(M.POLL_LIMITS) do
		if args[k] ~= nil then
			local n = tonumber(args[k])
			if n == nil or n ~= n or n < lim[1] or n > lim[2] then
				return nil, string.format("%s must be between %g and %g seconds", k, lim[1], lim[2])
			end
			out[k] = n
		end
	end
	if next(out) == nil then return nil, "give idle and/or active seconds" end
	return out
end

-- who sent a command (tf3ctl --owner): only for showing who is using the game, never for refusing
function M.owner(args)
	local o = args and args._owner
	if type(o) ~= "string" or o == "" then return nil end
	return o:sub(1, 64)
end

-- tf3ctl --other-owner-ok: the client sent a game-changing command to a game another owner started (or one started
-- outside tf3ctl). The tool refuses that without the option; with it, the log line says so, for whoever reads it later
function M.otherOwnerOk(args)
	local o = args and args._otherOwnerOk
	if type(o) ~= "string" or o == "" then return nil end
	return o:sub(1, 64)
end

---------------------------------------------------------------------------------------------------------------------
-- engine values: lists come back as userdata vectors or Lua tables depending on the call, so read both

function M.size(v)
	if v == nil then return 0 end
	local ok, n = pcall(function() return #v end)
	if ok and type(n) == "number" then return n end
	return 0
end

-- 1-based like the base GUI's ipairs over engine vectors
function M.at(v, i)
	local ok, x = pcall(function() return v[i] end)
	if ok then return x end
	return nil
end

function M.field(t, key)
	local ok, v = pcall(function() return t[key] end)
	if ok then return v end
	return nil
end

function M.toList(v)
	local out = {}
	for i = 1, M.size(v) do out[#out + 1] = M.at(v, i) end
	return out
end

-- a nested key/value structure (modParams: Lua tables or engine maps) as plain tables of strings and numbers
function M.plain(v, depth)
	depth = depth or 0
	local t = type(v)
	if t == "number" or t == "string" or t == "boolean" or t == "nil" then return v end
	if depth > 4 then return tostring(v) end
	local out = {}
	local ok = pcall(function()
		for k, x in pairs(v) do out[k] = M.plain(x, depth + 1) end
	end)
	if not ok or (next(out) == nil and t ~= "table") then return tostring(v) end
	return out
end

---------------------------------------------------------------------------------------------------------------------
-- JSON: the answers carry one JSON string, so the tool needs no reader for the game's own Lua table format

-- An empty Lua table has no shape: the encoder writes it as {} unless it was marked a list here. Answers mark
-- their lists, so "no lines" reads as [] and a tool can always iterate it (2026-11-17: lines, vehicleIds and
-- vehicleCargo came back as {} when empty). Weak keys: marking keeps nothing alive.
local arrays = setmetatable({}, { __mode = "k" })

function M.array(t)
	if type(t) == "table" then arrays[t] = true end
	return t
end

local function isArray(t)
	local n = 0
	for k in pairs(t) do
		if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
		n = n + 1
	end
	for i = 1, n do if t[i] == nil then return false end end
	return true, n
end

local ESC = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function str(s)
	return '"' .. s:gsub('[%c"\\]', function(c) return ESC[c] or string.format("\\u%04x", c:byte()) end) .. '"'
end

local function enc(v, depth, seen)
	local t = type(v)
	if t == "nil" then return "null" end
	if t == "boolean" then return v and "true" or "false" end
	if t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then return "null" end
		if v % 1 == 0 and v > -1e15 and v < 1e15 then return string.format("%d", v) end
		return string.format("%.14g", v)
	end
	if t == "string" then return str(v) end
	if t ~= "table" then return str(tostring(v)) end
	if depth > 20 or seen[v] then return '"<cycle>"' end
	seen[v] = true
	local out
	local arr, n = isArray(v)
	if arr and n == 0 and arrays[v] then
		out = "[]"
	elseif arr and n > 0 then
		local parts = {}
		for i = 1, n do parts[i] = enc(v[i], depth + 1, seen) end
		out = "[" .. table.concat(parts, ",") .. "]"
	else
		local keys = {}
		for k in pairs(v) do keys[#keys + 1] = k end
		table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
		local parts = {}
		for _, k in ipairs(keys) do parts[#parts + 1] = str(tostring(k)) .. ":" .. enc(v[k], depth + 1, seen) end
		out = "{" .. table.concat(parts, ",") .. "}"
	end
	seen[v] = nil
	return out
end

function M.json(v) return enc(v, 0, {}) end

---------------------------------------------------------------------------------------------------------------------
-- commands

-- raw: the table loadUserdata returned. Returns the command, or nil when there is nothing new to do.
function M.readCommand(raw, lastId)
	if raw == nil then return nil end
	local id = tonumber(M.field(raw, "id"))
	if id == nil or id == 0 or id == lastId then return nil end
	local cmd = M.field(raw, "cmd")
	local args = M.field(raw, "args")
	if type(args) ~= "table" then args = {} end
	if not M.COMMANDS[cmd] then
		return { id = id, cmd = tostring(cmd), args = args, error = "unknown command: " .. tostring(cmd) }
	end
	return { id = id, cmd = cmd, args = args }
end

-- speedup for GameSetSpeed: a whole number >= 0. Nothing caps it here on purpose: finding the real limit is the
-- point of the probe, and the base UI's cap (getEstimatedMaximumGameSpeed) is only a GUI choice.
function M.speedArg(v)
	local n = tonumber(v)
	if n == nil or n ~= n or n < 0 or n > 100000 then return nil end
	return math.floor(n + 0.5)
end

-- Above the game's own estimate (getEstimatedMaximumGameSpeed) the simulation cannot keep up: frames grow long
-- and sound breaks up (x8 on a save estimated at x5-6, 2026-11-15). The base UI caps at the estimate; so does the
-- probe unless forced. Without an estimate yet (0), the base buttons' 4x.
M.BUTTON_MAX_SPEED = 4

function M.capSpeed(requested, estimatedMax, force)
	if force or requested <= 1 then return requested end
	local cap = (estimatedMax and estimatedMax > 0) and estimatedMax or M.BUTTON_MAX_SPEED
	return math.min(requested, cap)
end

---------------------------------------------------------------------------------------------------------------------
-- dates and run targets

local MONTH_DAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

function M.dateKey(d)
	if type(d) ~= "table" or d.year == nil then return nil end
	return (tonumber(d.year) or 0) * 10000 + (tonumber(d.month) or 1) * 100 + (tonumber(d.day) or 1)
end

-- "1934-09-01" / "1934-09" / "1934" -> { year, month, day }
function M.parseDate(s)
	if type(s) == "table" then return M.dateKey(s) and s or nil end
	if type(s) ~= "string" then return nil end
	local y, m, d = s:match("^(%d%d%d%d)%-?(%d?%d?)%-?(%d?%d?)$")
	if not y then return nil end
	local out = { year = tonumber(y), month = tonumber(m) or 1, day = tonumber(d) or 1 }
	if out.month < 1 or out.month > 12 or out.day < 1 then return nil end
	if out.day > (out.month == 2 and 29 or MONTH_DAYS[out.month]) then return nil end
	return out
end

function M.addMonths(d, n)
	local idx = d.year * 12 + (d.month - 1) + n
	local y, m = math.floor(idx / 12), idx % 12 + 1
	return { year = y, month = m, day = math.min(d.day, MONTH_DAYS[m]) }
end

-- calendar days without leap years; off by a day at worst, which a months-long check does not notice
function M.addDays(d, n)
	local y, m, day = d.year, d.month, d.day + n
	while day > MONTH_DAYS[m] do
		day = day - MONTH_DAYS[m]
		m = m + 1
		if m > 12 then m, y = 1, y + 1 end
	end
	return { year = y, month = m, day = day }
end

-- args: { days = n } or { months = n } or { untilDate = "YYYY-MM-DD" }; now.date: the current calendar date.
-- Every target is a calendar date: game ticks per day follow the calendar speed (millisPerDay, which is 0 while
-- the calendar is paused), so a tick count would drift whenever a mod or the player changes it.
function M.runTarget(args, now)
	if not now.date or not M.dateKey(now.date) then return nil, "current date unknown" end
	local d
	if args.untilDate ~= nil then
		d = M.parseDate(args.untilDate)
		if not d then return nil, "untilDate must be YYYY-MM-DD" end
	elseif args.months ~= nil then
		local n = tonumber(args.months)
		if not n or n < 1 or n % 1 ~= 0 then return nil, "months must be a whole number >= 1" end
		d = M.addMonths(now.date, n)
	elseif args.days ~= nil then
		local n = tonumber(args.days)
		if not n or n < 1 or n % 1 ~= 0 then return nil, "days must be a whole number >= 1" end
		d = M.addDays(now.date, n)
	else
		return nil, "give days, months or untilDate"
	end
	if M.dateKey(d) <= M.dateKey(now.date) then return nil, "the target date is not after the current date" end
	return { date = d, key = M.dateKey(d) }
end

function M.reached(target, now)
	return now.date ~= nil and M.dateKey(now.date) ~= nil and M.dateKey(now.date) >= target.key
end

---------------------------------------------------------------------------------------------------------------------
-- measured speed: game milliseconds per real second, sampled about once a second

function M.newMeter(gameTime, appTime)
	return { t0 = appTime, g0 = gameTime, lastT = appTime, lastG = gameTime, samples = {}, est = {} }
end

-- returns the new sample (x real time) when a second has passed
function M.meterStep(m, gameTime, appTime, estimatedMax)
	if appTime - m.lastT < 1 then return nil end
	local rate = (gameTime - m.lastG) / 1000 / (appTime - m.lastT)
	m.samples[#m.samples + 1] = rate
	if estimatedMax ~= nil then m.est[#m.est + 1] = estimatedMax end
	m.lastT, m.lastG = appTime, gameTime
	return rate
end

local function stats(list)
	if #list == 0 then return nil end
	local lo, hi, sum = math.huge, -math.huge, 0
	for _, v in ipairs(list) do
		lo, hi, sum = math.min(lo, v), math.max(hi, v), sum + v
	end
	return { min = lo, max = hi, mean = sum / #list, n = #list }
end

function M.meterSummary(m, gameTime, appTime)
	local real = appTime - m.t0
	return {
		realSec = real,
		gameSec = (gameTime - m.g0) / 1000,
		overall = real > 0 and (gameTime - m.g0) / 1000 / real or nil,
		perSecond = stats(m.samples),
		estimatedMax = stats(m.est),
	}
end

---------------------------------------------------------------------------------------------------------------------
-- the label next to the speed buttons

-- The base buttons are 0/1/2/4 and show nothing for any other speed; a remote run may also be going at 4x.
-- Shared between the guiUpdate script (writes run) and the speed control (reads it) when both run in the same
-- Lua state; when they do not, the label simply has no run part.
-- Kept in a global rather than this module: a load may run the module again, and the label must still see the
-- run the guiUpdate script publishes.
-- In TF3's GUI Lua _G is not a plain table (rawget(_G, ...) raised at load, 2026-11-15, and the failed
-- module load then repeated every frame), so every step is guarded and falls back to this module's own table.
local SHARED_KEY = "__hummer_remote_probe_shared"
local function sharedTable()
	local ok, t = pcall(function()
		local g = _G
		if type(g) ~= "table" then return nil end
		local s = rawget(g, SHARED_KEY)
		if type(s) ~= "table" then
			s = {}
			rawset(g, SHARED_KEY, s)
		end
		return s
	end)
	if ok and type(t) == "table" then return t end
	return nil
end
M.shared = sharedTable() or {}

local BUTTON_SPEEDS = { [0] = true, [1] = true, [2] = true, [4] = true }

local function fmt(x)
	if x == nil then return "?" end
	if x >= 10 then return string.format("%.0f", x) end
	return string.format("%.1f", x)
end

-- The game's translation of key (strings.json), or fallback when there is none: translate is the game's _
-- (nil outside a GUI state, or in tests), and an unknown key comes back as the key itself.
function M.label(translate, key, fallback)
	if type(translate) ~= "function" then return fallback end
	local ok, v = pcall(translate, key)
	if not ok or type(v) ~= "string" or v == "" or v == key then return fallback end
	return v
end

-- a translated pattern with one %s; a translation that lost or doubled the %s falls back to the English one
local function fill(translate, key, fallback, value)
	local ok, text = pcall(string.format, M.label(translate, key, fallback), value)
	if ok and text:find(value, 1, true) then return text end
	return string.format(fallback, value)
end
M.fill = fill

-- speedup: requested; measured: game seconds per real second over the last second(s), nil when unknown;
-- run: { target = {year, month, day}, owner } or nil; translate: the game's _ (English without it).
-- Returns label, tooltip ("" label = show nothing).
function M.speedLabel(speedup, measured, run, estimatedMax, translate)
	if speedup == nil then return "", "" end
	local unusual = not BUTTON_SPEEDS[speedup]
	if not unusual and not run then return "", "" end
	-- short: the speed row is widened by a fixed amount (gui/remote_speed.css.lua)
	local parts = {}
	if unusual or (run and speedup > 0) then
		parts[#parts + 1] = "×" .. tostring(speedup)
		if speedup > 0 and measured then
			parts[#parts + 1] = fill(translate, "hummer_remote_probe_label_measured", "real ×%s", fmt(measured))
		end
	end
	if run and run.target then
		parts[#parts + 1] = string.format("→%d-%02d-%02d", run.target.year, run.target.month, run.target.day)
	end
	local tip = { fill(translate, "hummer_remote_probe_tip_requested", "Requested ×%s", tostring(speedup)) }
	if measured then
		tip[#tip + 1] = fill(translate, "hummer_remote_probe_tip_measured", "Measured ×%s (last few seconds)", fmt(measured))
	end
	if estimatedMax and estimatedMax > 0 then
		tip[#tip + 1] = fill(translate, "hummer_remote_probe_tip_estimate", "Game's estimated maximum ×%s", tostring(estimatedMax))
	end
	if run then
		tip[#tip + 1] = M.label(translate, "hummer_remote_probe_tip_run", "remote probe run in progress")
			.. (run.owner and (" (" .. run.owner .. ")") or "")
	end
	return table.concat(parts, " "), table.concat(tip, "\n")
end

-- measured speed for the label: a sliding estimate updated about once a second
function M.newRate() return { t = nil, g = nil, rate = nil } end

function M.rateStep(r, gameTime, appTime)
	if r.t == nil or appTime < r.t or gameTime < r.g then
		r.t, r.g = appTime, gameTime -- first sample, or a load reset the clocks
		return r.rate
	end
	local dt = appTime - r.t
	if dt >= 1 then
		local x = (gameTime - r.g) / 1000 / dt
		r.rate = r.rate and (r.rate * 0.5 + x * 0.5) or x
		r.t, r.g = appTime, gameTime
	end
	return r.rate
end

---------------------------------------------------------------------------------------------------------------------
-- loading with other mods or mod settings

-- current: mod id strings of the save. spec: { set = {...} } replaces the list, { add = {...}, remove = {...} }
-- edits it. The probe itself always stays in: without it nobody would answer after the load.
function M.mergeMods(current, spec, selfId)
	spec = spec or {}
	local out, seen = {}, {}
	local function push(id)
		if type(id) == "string" and id ~= "" and not seen[id] then
			seen[id] = true
			out[#out + 1] = id
		end
	end
	local removed = {}
	for _, id in ipairs(spec.remove or {}) do removed[id] = true end
	removed[selfId] = nil
	for _, id in ipairs(spec.set or current or {}) do
		if not removed[id] then push(id) end
	end
	for _, id in ipairs(spec.add or {}) do push(id) end
	push(selfId)
	return out
end

-- params set for mods that will not be active: a --param without --add would be dropped without a word
-- (reported 2026-11-15). Returns the mod ids, sorted; "" (the base game) always counts as active.
function M.paramsWithoutMods(params, mods)
	local active, out = { [""] = true }, {}
	for _, m in ipairs(mods or {}) do active[m] = true end
	for m in pairs(params or {}) do if not active[m] then out[#out + 1] = m end end
	table.sort(out)
	return out
end

function M.paramsWithoutModsError(params, mods)
	local missing = M.paramsWithoutMods(params, mods)
	if #missing == 0 then return nil end
	return "params for mods not in the mod list: " .. table.concat(missing, ", ")
		.. " (add them with --add, or they would be ignored)"
end

-- current: { [modId] = { [key] = index } } (index 1-based, "" = base game). overrides: same shape. Returns a copy:
-- the save's own table is left alone. Values are 1-based indices into the param's values list, as in mod.json.
function M.mergeParams(current, overrides)
	if current ~= nil and type(current) ~= "table" then
		-- an engine map plain() could not walk: merging would drop the base game's settings without a word
		return nil, "the save's modParams are not readable here (" .. tostring(current) .. "); load without --param"
	end
	local out = {}
	for mod, kv in pairs(current or {}) do
		local copy = {}
		if type(kv) == "table" then for k, v in pairs(kv) do copy[k] = v end end
		out[mod] = copy
	end
	for mod, kv in pairs(overrides or {}) do
		out[mod] = out[mod] or {}
		for k, v in pairs(kv) do
			local n = tonumber(v)
			if n == nil or n < 1 or n % 1 ~= 0 then
				return nil, string.format("param %s.%s must be a 1-based index, got %s", mod, k, tostring(v))
			end
			out[mod][k] = n
		end
	end
	return out
end

---------------------------------------------------------------------------------------------------------------------
-- a new game (app.startGame with api.type.StartGameParams)

-- square maps in tiles, as the base new-game page makes them for format 1 (new_game_or_map_settings_page.tl)
M.MAP_SIZES = { tiny = { 16, 16 }, small = { 32, 32 }, medium = { 44, 44 }, large = { 56, 56 }, veryLarge = { 64, 64 } }

function M.parseSize(v)
	if v == nil then v = "small" end
	if M.MAP_SIZES[v] then return M.MAP_SIZES[v][1], M.MAP_SIZES[v][2] end
	local x, y = tostring(v):match("^(%d+)[xX](%d+)$")
	x, y = tonumber(x), tonumber(y)
	if x and y and x >= 4 and y >= 4 and x <= 200 and y <= 200 then return x, y end
	return nil, "size must be tiny, small, medium, large, veryLarge or WxH tiles (4-200)"
end

-- StartGameParams.modParams is {string: {string: integer}}; the running game's params also hold other values
-- (the base game's "isMapEditor" = false)
function M.numericParams(params)
	local out = {}
	for mod, kv in pairs(params or {}) do
		if type(kv) == "table" then
			local copy = {}
			for k, v in pairs(kv) do if type(v) == "number" then copy[k] = v end end
			out[mod] = copy
		end
	end
	return out
end

-- a resource name given loosely: "temperate" matches "temperate", "climates/temperate/temperate.clima", ...
local function baseName(n) return (tostring(n):match("([^/]+)$") or n):gsub("%.[%w_]+$", "") end

function M.matchName(names, wanted)
	if wanted == nil then return nil end
	for _, n in ipairs(names) do if n == wanted then return n end end
	local hits = {}
	for _, n in ipairs(names) do
		if baseName(n) == wanted or baseName(n) == baseName(wanted) then hits[#hits + 1] = n end
	end
	if #hits == 1 then return hits[1] end
	return nil, #hits
end

-- args: climate, generator, size, year, seed, towns, industries, mods { set | add | remove }, params.
-- ctx: climates = { name = { economy = ..., generators = { names in the base page's order } } }, mods (active
-- mod ids), modParams (active), selfId. Returns the plan, or nil and why.
function M.newGamePlan(args, ctx)
	local names = {}
	for n in pairs(ctx.climates or {}) do names[#names + 1] = n end
	table.sort(names)
	if #names == 0 then return nil, "no climate resources found" end
	local climate, n = M.matchName(names, args.climate or "temperate")
	if not climate then
		return nil, string.format("climate %q %s; known: %s", tostring(args.climate or "temperate"),
			(n or 0) > 1 and "is ambiguous" or "not found", table.concat(names, ", "))
	end
	local c = ctx.climates[climate]
	local generator = c.generators[1]
	if args.generator ~= nil then
		local g, gn = M.matchName(c.generators, args.generator)
		if not g then
			return nil, string.format("generator %q %s for %s; known: %s", tostring(args.generator),
				(gn or 0) > 1 and "is ambiguous" or "not found", climate, table.concat(c.generators, ", "))
		end
		generator = g
	end
	if not generator then return nil, "no terrain generator for climate " .. climate end
	local x, y = M.parseSize(args.size)
	if not x then return nil, y end
	local year = tonumber(args.year or 1900)
	if not year or year % 1 ~= 0 or year < 1800 or year > 2100 then return nil, "year must be a whole year 1800-2100" end
	local params, err = M.mergeParams(M.numericParams(ctx.modParams), args.params)
	if not params then return nil, err end
	local mods = M.mergeMods(ctx.mods, args.mods, ctx.selfId)
	local orphan = M.paramsWithoutModsError(args.params, mods)
	if orphan then return nil, orphan end
	return {
		climate = climate, generator = generator, economy = c.economy, numTiles = { x, y }, year = year,
		seed = tostring(args.seed or ("remote_probe_" .. tostring(ctx.time or 0))),
		towns = args.towns ~= false, industries = args.industries ~= false,
		mods = mods, modParams = params, editor = args.editor == true or nil,
	}
end

-- What the base new-game page derives from the base params (new_game_or_map_settings_page.tl makeMapPreviewInputs
-- and startGame2): the town and industry densities through difficulty_util.getScale, the start time and clouds
-- from new_game_react_util's tables. Copies of those tables (base build 40444), used when difficulty_util cannot
-- be loaded: StartGameParams left without them keeps BaseConfig.Locations.new()'s values, which are not the menu's.
M.DIFFICULTY_UTIL = "/base/difficulty_util.tl"
M.DENSITY_SCALES = {
	["locations.towns.frequency"] = { 0.2, 0.3, 0.4, 0.65, 1.0 }, -- level2TownFrequencyFactor
	["locations.towns.populationDensity"] = { 0.5, 0.75, 1.0, 1.5, 2.0 }, -- level2IndustryProductivityFactor
	["locations.industry.initialIndustryDensity"] = { 2 / 3, 5 / 6, 1.0, 6 / 5, 3 / 2 }, -- level2IndustryDensityFactor
}
-- the base mod.json's default for all three (defaultIndex 2, so 3 in the game's 1-based form), for a missing param
M.DENSITY_DEFAULT_LEVEL = 3
M.START_HOURS = { 14, 14, 14, 7, 14, 18, 23 } -- by gameTimeConfig.timeOfDayMode (getInitialTimeOfDayValues)
M.START_CLOUDS = { 0.0, 0.0, 0.25, 0.5 } -- by weatherConfig.dynamicWeather (getInitialCloudCoverageValues)

-- a base param's 1-based level; a missing one is taken as the menu's default (the menu always has one), one
-- outside the range is nil (the base's getScale then gives 1.0)
local function startLevel(base, key, default, count, warnings)
	local v = type(base) == "table" and base[key] or nil
	if v == nil then
		warnings[#warnings + 1] = string.format("base param %s missing: taken as the menu default %d", key, default)
		return default
	end
	if type(v) ~= "number" or v % 1 ~= 0 or v < 1 or v > count then
		warnings[#warnings + 1] = string.format("base param %s = %s is outside 1-%d", key, tostring(v), count)
		return nil
	end
	return v
end

-- base: the plan's modParams[""]; du: the loaded difficulty_util or nil, duError: why it did not load.
-- Returns { locations = { values for BaseConfig.Locations }, timeOfDaySeconds, cloudCoverage, levels, source },
-- and the warnings (a list, empty when everything came out as in the menu).
function M.newGameStart(base, du, duError)
	local warnings = {}
	local source = "difficulty_util"
	if type(du) ~= "table" or type(du.getScale) ~= "function" then
		du = nil
		source = "copy"
		warnings[#warnings + 1] = "difficulty_util not available (" .. tostring(duError or "no getScale")
			.. "): town and industry densities from remote_probe's copy of its tables"
	end
	local levels, scales = {}, {}
	-- a fixed order, so the warnings come in the same order each time (the load failure first)
	for _, key in ipairs({ "locations.towns.frequency", "locations.towns.populationDensity",
		"locations.industry.initialIndustryDensity" }) do
		local list = M.DENSITY_SCALES[key]
		local l = startLevel(base, key, M.DENSITY_DEFAULT_LEVEL, #list, warnings)
		levels[key] = l
		local s
		if du and l then
			local ok, v = pcall(du.getScale, key, l)
			if ok and type(v) == "number" then s = v else
				source = "copy"
				warnings[#warnings + 1] = string.format("difficulty_util.getScale(%s, %d) failed (%s): the copy used",
					key, l, tostring(ok and type(v) or v))
			end
		end
		scales[key] = s or (l and list[l]) or 1.0
	end
	local hours = startLevel(base, "gameTimeConfig.timeOfDayMode", 1, #M.START_HOURS, warnings)
	local clouds = startLevel(base, "weatherConfig.dynamicWeather", 1, #M.START_CLOUDS, warnings)
	levels["gameTimeConfig.timeOfDayMode"], levels["weatherConfig.dynamicWeather"] = hours, clouds
	return {
		locations = {
			townFrequency = scales["locations.towns.frequency"],
			populationDensity = scales["locations.towns.populationDensity"],
			-- the base page's initialIndustryDensityFactor (1.0) times the scale
			industryDensity = 1.0 * scales["locations.industry.initialIndustryDensity"],
			maxNumberPerArea = 0.2, allowInRoughTerrain = false, absoluteMinimum = 24, industryProductivity = 1,
			makeInitialStreets = true,
		},
		-- an out-of-range mode: the first entry (the menu would pass nil)
		timeOfDaySeconds = M.START_HOURS[hours or 1] * 3600,
		cloudCoverage = M.START_CLOUDS[clouds or 1],
		levels = levels, source = source,
	}, warnings
end

---------------------------------------------------------------------------------------------------------------------
-- towns, lines, vehicles, stations, industries and warehouses by name (for the window command)

M.ENTITY_KINDS = { town = true, line = true, vehicle = true, station = true, industry = true, warehouse = true }

-- list: { { id = n, name = s } }. An exact name (any case) wins; otherwise a unique substring match.
-- Returns the entry, or nil and why (with up to 10 candidates).
function M.matchEntity(list, query)
	if type(query) ~= "string" or query == "" then return nil, "give a name" end
	local q = query:lower()
	local exact, partial = {}, {}
	for _, e in ipairs(list or {}) do
		local n = tostring(e.name or ""):lower()
		if n == q then exact[#exact + 1] = e
		elseif n:find(q, 1, true) then partial[#partial + 1] = e end
	end
	local hits = #exact > 0 and exact or partial
	if #hits == 1 then return hits[1] end
	local names = {}
	for i = 1, math.min(#hits, 10) do names[#names + 1] = string.format("%s (%s)", tostring(hits[i].name), tostring(hits[i].id)) end
	if #hits == 0 then return nil, string.format("no match for %q", query) end
	return nil, string.format("%d matches for %q: %s%s", #hits, query, table.concat(names, ", "), #hits > 10 and ", ..." or "")
end

-- one window, event or tool request (an entry of opens): { seq, entity, manager, event, tool }, plain values only;
-- nil for one without a request number
function M.openRequest(o)
	if type(o) ~= "table" or not tonumber(o.seq) then return nil end
	local out = { seq = tonumber(o.seq), entity = tonumber(o.entity) }
	-- manager: a line to open in the line manager (an entity id, so a whole positive number or nothing)
	local m = tonumber(o.manager)
	if m and m > 0 and m < 2 ^ 53 and m == math.floor(m) then out.manager = m end
	local ev = o.event
	if type(ev) == "table" and type(ev.name) == "string" and ev.name ~= "" then
		out.event = { name = ev.name, param = ev.param }
	end
	local tool = o.tool
	if type(tool) == "table" and type(tool.module) == "string" and tool.module ~= "" then
		out.tool = { module = tool.module, field = type(tool.field) == "string" and tool.field or nil,
			close = tool.close == true }
	end
	-- freeCam: on (true / false) and via (tool / toggle); the speed control pushes, pops or toggles
	local fc = o.freeCam
	if type(fc) == "table" and type(fc.on) == "boolean" and M.FREECAM_VIAS[fc.via] then
		out.freeCam = { on = fc.on, via = fc.via }
	end
	-- cockpit: enter one vehicle's (entity, a whole number) or leave (leave = true); entered: whether the guiUpdate
	-- script thinks it entered one (what the speed control goes by when the tool stack cannot be read)
	local cp = o.cockpit
	if type(cp) == "table" then
		local e = type(cp.entity) == "number" and cp.entity or nil -- a number only, as the guiUpdate script sends
		if cp.leave == true then
			out.cockpit = { leave = true, entered = cp.entered == true }
		elseif e and e >= 0 and e < 2 ^ 53 and e == math.floor(e) then
			out.cockpit = { entity = e, entered = cp.entered == true }
		end
	end
	return out
end

-- the window, event and tool requests still waiting, oldest (lowest seq) first. A list, not one slot: two
-- requests within one read of the speed control (every 0.5 s) both go, in order, where a single slot kept only
-- the newer (2026-11-22: of two events sent in the same second, only the second reached the other mod)
function M.openRequests(list)
	local out = {}
	if type(list) ~= "table" then return out end
	for _, o in ipairs(list) do
		local r = M.openRequest(o)
		if r then out[#out + 1] = r end
	end
	table.sort(out, function(a, b) return a.seq < b.seq end)
	return out
end

M.OPEN_RELAY_SEC = 10 -- a request the speed control has not taken by then is dropped and answered as not relayed
M.OPEN_REPORTS_KEPT = 20 -- what the speed control did with the last requests, under MOD .. ".open"

-- what the speed control did with a free camera request: action (pushed, popped, toggled, none), and whether the
-- free camera tool was the active one on the tool stack before and after (nil: not read). Plain values only.
M.FREECAM_ACTIONS = { pushed = true, popped = true, toggled = true, none = true }
function M.freeCamReport(f)
	if type(f) ~= "table" then return nil end
	local function bool(v) if v == true or v == false then return v end return nil end
	return { action = M.FREECAM_ACTIONS[f.action] and f.action or nil, activeBefore = bool(f.activeBefore),
		activeAfter = bool(f.activeAfter) }
end

-- the speed control's reports (getGuiSaveData(MOD .. ".open")): seq -> { error = text or nil, skipped = bool }.
-- skipped: in the list at the speed control's first read, so taken as left over from the last game, not run
function M.openReports(d)
	local out = {}
	if type(d) ~= "table" or type(d.done) ~= "table" then return out end
	for _, r in ipairs(d.done) do
		local seq = type(r) == "table" and tonumber(r.seq) or nil
		if seq then
			-- the first word on a request stands: a later "skipped" for one already run must not undo it
			out[seq] = out[seq] or { error = r.error ~= nil and tostring(r.error) or nil, skipped = r.skipped == true,
				freeCam = M.freeCamReport(r.freeCam), cockpit = M.freeCamReport(r.cockpit) }
		end
	end
	return out
end

-- what the speed control's join reads from the GUI save data (api.gui.game.getGuiSaveData): plain values only
function M.uiRequest(d)
	if type(d) ~= "table" then return { label = "", tip = "", buttons = true, opens = {} } end
	-- buttons: only an explicit false hides them (no word from the guiUpdate script yet: shown, as before)
	local out = { label = tostring(d.label or ""), tip = tostring(d.tip or ""), buttons = d.buttons ~= false }
	out.opens = M.openRequests(d.opens)
	out.vehicles = M.vehicleRequests(d.vehicles)
	out.lines = M.lineRequests(d.lines)
	out.terrain = M.terrainRequests(d.terrain)
	out.town = M.townRequests(d.town)
	return out
end

-- the vehicle requests (gui way) the guiUpdate script hands the speed control: { { id, kind, modelId, count,
-- depot, line, vehicle, mu, parts } } (mu: a multiple unit's id in multipleUnitRep, bought instead of modelId;
-- parts: the model ids of a train put together part by part, in order), plain numbers only; anything else is left
-- out rather than guessed at (a parts list that is empty or has an entry that is no number drops the whole
-- request: a train missing a part would be bought as another train, and without its parts the request would be a
-- buy of no model)
M.VEHICLE_KINDS = { buy = true, duplicate = true, replace = true, sell = true }
function M.vehicleRequests(list)
	local out = {}
	if type(list) ~= "table" then return out end
	for _, r in ipairs(list) do
		if type(r) == "table" and tonumber(r.id) and M.VEHICLE_KINDS[r.kind] then
			local parts, bad
			if r.parts ~= nil then
				parts, bad = {}, type(r.parts) ~= "table" or #r.parts == 0
				if not bad then
					for i, id in ipairs(r.parts) do
						if tonumber(id) == nil then bad = true break end
						parts[i] = tonumber(id)
					end
				end
			end
			if not bad then out[#out + 1] = { id = tonumber(r.id), kind = r.kind, modelId = tonumber(r.modelId), count = tonumber(r.count),
				depot = tonumber(r.depot), line = tonumber(r.line), vehicle = tonumber(r.vehicle), mu = tonumber(r.mu),
				parts = parts } end
		end
	end
	return out
end

---------------------------------------------------------------------------------------------------------------------
-- base windows that open as tools (the music player button: getToolStackApi(gameCtx).push(MusicPlayerTool, nil,
-- { gameCtx = gameCtx }), game_bar_widgets.tl). Only tools a module hands out can be reached: the statistics
-- tool, for one, is local to statistics.tl.

M.TOOLS = {
	music = { module = "/gui/music_player/music_player.tl" }, -- the module returns the tool
	calendar = { module = "/gui/game_bar/game_bar_widgets.tl", field = "CalendarEditorTool" },
}

-- args: name (a key of TOOLS) or module (+ field); close. Returns { module, field, close } or nil and why.
function M.toolRequest(args)
	args = type(args) == "table" and args or {}
	local t
	if type(args.module) == "string" and args.module ~= "" then
		t = { module = args.module, field = type(args.field) == "string" and args.field ~= "" and args.field or nil }
	elseif args.name ~= nil then
		local known = M.TOOLS[args.name]
		if not known then
			local names = {}
			for k in pairs(M.TOOLS) do names[#names + 1] = k end
			table.sort(names)
			return nil, string.format("unknown tool %q; known: %s (or give module and field)", tostring(args.name),
				table.concat(names, ", "))
		end
		t = { module = known.module, field = known.field }
	else
		return nil, "give a tool name or a module"
	end
	t.close = args.close == true
	return t
end

-- camera: the API takes any float, and a NaN or a far-off centre would leave the player looking at nothing.
-- Limits from getCameraData read in game: angle is a heading in radians (kept within one turn either way),
-- pitch within a quarter turn, distance a few metres to a whole map away.
M.CAMERA_LIMITS = { xy = 1e6, distance = { 1, 1e5 }, angle = 2 * math.pi, pitch = math.pi / 2 }

local function finite(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge end

-- "x,y[,distance[,angle[,pitch]]]" or a list -> numbers; missing ones nil
function M.numberList(v, most)
	local list = {}
	if type(v) == "string" then
		for part in (v .. ","):gmatch("([^,]*),") do list[#list + 1] = part end
	elseif type(v) == "table" then
		for i = 1, #v do list[i] = v[i] end
	else
		return nil, "give numbers separated by commas"
	end
	if #list > most then return nil, "at most " .. most .. " numbers" end
	local out = {}
	for i, x in ipairs(list) do
		local n = tonumber(x)
		if not finite(n) then return nil, "not a finite number: " .. tostring(x) end
		out[i] = n
	end
	return out
end

-- cur: { x, y, distance, angle, pitch } now; set: numbers in that order (nil = keep). -> the new five or nil, err
function M.cameraTarget(cur, set)
	local L, keys, out = M.CAMERA_LIMITS, { "x", "y", "distance", "angle", "pitch" }, {}
	if #set < 2 then return nil, "set needs at least x,y" end
	for i, k in ipairs(keys) do
		local v = set[i]
		if v == nil then v = cur[k] end
		if not finite(v) then return nil, k .. " is not a finite number" end
		out[k] = v
	end
	if math.abs(out.x) > L.xy or math.abs(out.y) > L.xy then return nil, "x and y must be within " .. L.xy end
	if out.distance < L.distance[1] or out.distance > L.distance[2] then
		return nil, string.format("distance must be %g-%g", L.distance[1], L.distance[2])
	end
	if math.abs(out.angle) > L.angle then return nil, "angle must be within +-2 pi" end
	if math.abs(out.pitch) > L.pitch then return nil, "pitch must be within +-pi/2" end
	return out
end

-- free camera (camera free / eye / look / mouse). The base enters it by pushing free_cam_options.FreeCamTool on
-- the game's tool stack (its push calls api.gui.camera.toggleFreeCamera, its pop leaveFollowCameraCockpit:
-- game_bar_widgets.tl, free_cam_options.tl); via "toggle" calls toggleFreeCamera alone, in case the tool's way
-- does not take. method: how the eye is moved, as no API sets an eye: "data" setCameraData (a centre without a
-- height), "focus" focusPosition (a point with its height), "both" the one then the other.
M.FREECAM_MODULE = "/gui/main/free_cam_options.tl"
M.FREECAM_FIELD = "FreeCamTool"
M.FREECAM_TOOL_NAME = "FreeCam" -- its react.RegisterTool name
M.FREECAM_VIAS = { tool = true, toggle = true }
M.FREECAM_METHODS = { data = true, focus = true, both = true }
M.FREECAM_READ_SEC = 0.3 -- the camera is read again this long after a move (a move may show a frame later)

-- "x,y,z" (or a list of three) within the camera's limits -> { x, y, z } or nil, why
local function point3(v, what)
	local p, err = M.numberList(v, 3)
	if not p then return nil, what .. ": " .. err end
	if #p ~= 3 then return nil, what .. ": give x,y,z" end
	local L = M.CAMERA_LIMITS.xy
	for _, n in ipairs(p) do
		if math.abs(n) > L then return nil, what .. ": within " .. L end
	end
	return { x = p[1], y = p[2], z = p[3] }
end

-- args: free ("on" / "off"), via, eye + look (both or neither), method, mouse ("attach" / "detach").
-- -> nil (none of them given: an ordinary camera command), or the request, or false and why
function M.freeCamRequest(args)
	args = type(args) == "table" and args or {}
	if args.free == nil and args.eye == nil and args.look == nil and args.mouse == nil
		and args.via == nil and args.method == nil then
		return nil
	end
	local r = {}
	if args.free ~= nil then
		if args.free ~= "on" and args.free ~= "off" then return false, "free must be on or off" end
		r.free = args.free
	end
	if args.via ~= nil then
		if r.free == nil then return false, "via goes with free" end
		if not M.FREECAM_VIAS[args.via] then return false, "via must be tool or toggle" end
	end
	r.via = args.via or (r.free and "tool" or nil)
	if (args.eye == nil) ~= (args.look == nil) then return false, "give eye and look together" end
	if args.eye ~= nil then
		if r.free == "off" then return false, "eye and look do not go with free off" end
		local err
		r.eye, err = point3(args.eye, "eye")
		if not r.eye then return false, err end
		r.look, err = point3(args.look, "look")
		if not r.look then return false, err end
		local t, errT = M.eyeLookTarget(r.eye, r.look)
		if not t then return false, errT end
		r.target = t
	end
	if args.method ~= nil then
		if r.eye == nil then return false, "method goes with eye and look" end
		if not M.FREECAM_METHODS[args.method] then return false, "method must be data, focus or both" end
	end
	r.method = r.eye and (args.method or "both") or nil
	if args.mouse ~= nil then
		if args.mouse ~= "attach" and args.mouse ~= "detach" then return false, "mouse must be attach or detach" end
		r.mouse = args.mouse
	end
	return r
end

-- cockpit (camera cockpit / leaveCockpit): the base's "Enter Cockpit" button pushes the same
-- free_cam_options.FreeCamTool with cockpitCameraForEntity (its push calls api.gui.camera.enterFollowCameraCockpit,
-- its pop leaveFollowCameraCockpit: entity_window_util.tl, free_cam_options.tl), so the speed control does that.
-- args: cockpit (a vehicle's entity id) or leaveCockpit (true); neither goes with any other camera argument.
-- -> nil (neither given), or { entity = id } / { leave = true }, or false and why. Whether the id is a vehicle is
-- for the caller (the engine).
M.COCKPIT_ARGS = { "set", "entity", "focus", "distance", "free", "via", "eye", "look", "method", "mouse" }
function M.cockpitRequest(args)
	args = type(args) == "table" and args or {}
	if args.cockpit == nil and args.leaveCockpit == nil then return nil end
	if args.cockpit ~= nil and args.leaveCockpit ~= nil then return false, "give cockpit or leaveCockpit, not both" end
	for _, k in ipairs(M.COCKPIT_ARGS) do
		if args[k] ~= nil then return false, "cockpit and leaveCockpit go alone (not with " .. k .. ")" end
	end
	if args.leaveCockpit ~= nil then
		if args.leaveCockpit ~= true then return false, "leaveCockpit must be true" end
		return { leave = true }
	end
	local e = args.cockpit
	if type(e) ~= "number" or e ~= e or e < 0 or e >= 2 ^ 53 or e ~= math.floor(e) then
		return false, "cockpit: give a vehicle's entity id (a whole number), not " .. tostring(e)
	end
	return { entity = e }
end

-- an eye and the point it looks at -> what setCameraData / focusPosition take: the centre (the look point),
-- distance (eye to look), angle (heading of the eye seen from the centre, atan2 of y over x) and pitch (up from
-- the centre's level, asin). Which way the game turns its angle is not known: the answer reads the eye back.
function M.eyeLookTarget(eye, look)
	local dx, dy, dz = eye.x - look.x, eye.y - look.y, eye.z - look.z
	local d = math.sqrt(dx * dx + dy * dy + dz * dz)
	local L = M.CAMERA_LIMITS
	if not (d >= L.distance[1] and d <= L.distance[2]) then
		return nil, string.format("eye and look must be %g-%g apart", L.distance[1], L.distance[2])
	end
	local pitch = math.asin(math.max(-1, math.min(1, dz / d)))
	-- math.atan2 is gone from Lua 5.3 on, where math.atan takes y, x
	local atan2 = math.atan2 or math.atan
	local angle = (dx == 0 and dy == 0) and 0 or atan2(dy, dx)
	return { x = look.x, y = look.y, z = look.z, distance = d, angle = angle, pitch = pitch }
end

-- build tool: the menu filter tag of a construction (construction.tl: resName, or resName@N with a template)
M.BUILD_TOOL_SEC = { default = 60, max = 600 }
M.BUILD_TOOL_GAP = 1.5 -- s between the events: time for the menu to open and draw before the next one (each goes in turn)
-- the toolbar's own events (game_bar.tl eventName): each opens one construction menu tab and picks its first item,
-- which is how the placing tool comes up without a click; the filter alone left the menu closed (2026-11-18)
M.BUILD_MENUS = { road = "openRoad", rail = "openRail", water = "openWater", air = "openAir",
	landscaping = "openLandscaping", town = "openTown", industry = "openIndustry", roads = "openRoads",
	tracks = "openTracks", warehouses = "openWarehouses" }
function M.buildToolRequest(args)
	args = type(args) == "table" and args or {}
	local menu
	if args.menu ~= nil then
		menu = type(args.menu) == "string" and M.BUILD_MENUS[args.menu]
		if not menu then
			local names = {}
			for k in pairs(M.BUILD_MENUS) do names[#names + 1] = k end
			table.sort(names)
			return nil, "menu must be one of " .. table.concat(names, ", ")
		end
	end
	local res = args.res
	if res == nil and menu then
		if args.template ~= nil then return nil, "template needs res" end
		return { menu = menu } -- the menu alone: its first item, no filter to clear
	end
	if type(res) ~= "string" or res == "" or res:find("@", 1, true) then return nil, "give res (the construction's resName)" end
	local tag = res
	if args.template ~= nil then
		local n = tonumber(args.template)
		if not n or n ~= math.floor(n) or n < 0 or n > 1000 then return nil, "template must be a whole number 0-1000" end
		tag = res .. "@" .. string.format("%d", n)
	end
	local sec = args.seconds == nil and M.BUILD_TOOL_SEC.default or tonumber(args.seconds)
	if not finite(sec) or sec < 5 or sec > M.BUILD_TOOL_SEC.max then
		return nil, "seconds must be 5-" .. M.BUILD_TOOL_SEC.max
	end
	return { res = res, tag = tag, seconds = sec, menu = menu }
end

function M.menuFilter(tag)
	return { enabledItems = tag and { tag } or {}, disabledItems = {}, disabledParams = {} }
end

-- args: name (a react event, e.g. "example_window.show"), param (a table, or nothing). The param goes through the
-- GUI save data, so only plain values: no functions or userdata, no cycles.
function M.eventRequest(args)
	args = type(args) == "table" and args or {}
	if type(args.name) ~= "string" or args.name == "" then return nil, "give the event's name" end
	local seen = {}
	local function plainValue(v, depth)
		local t = type(v)
		if t == "string" or t == "number" or t == "boolean" or v == nil then return true end
		if t ~= "table" then return false, "a " .. t end
		if seen[v] then return false, "a cycle" end
		if depth > 8 then return false, "nesting deeper than 8" end
		seen[v] = true
		for k, x in pairs(v) do
			if type(k) ~= "string" and type(k) ~= "number" then return false, "a " .. type(k) .. " key" end
			local ok, why = plainValue(x, depth + 1)
			if not ok then return false, why end
		end
		seen[v] = nil
		return true
	end
	if args.param ~= nil and type(args.param) ~= "table" then return nil, "param must be a table" end
	local ok, why = plainValue(args.param, 0)
	if not ok then return nil, "param holds " .. why .. ": only plain values go through" end
	return { name = args.name, param = args.param }
end

-- args: id (the script event's id, e.g. a mod's UI id), name, param: a game script event as a GUI component sends
-- it (api.cmd.makeScriptingSendEventCmd), for a mod's game script that only listens to its own buttons. The same
-- checks as eventRequest on the name and the param.
function M.scriptEventRequest(args)
	args = type(args) == "table" and args or {}
	if type(args.id) ~= "string" or args.id == "" then return nil, "give the script event's id (e.g. the mod's UI id)" end
	-- the probe's own game script event goes only through runningCostsSet and eval --gs, whose test-save checks
	-- script-event lacks
	if args.id == M.RUNCOST_EVENT_ID then
		return nil, "the id " .. args.id .. " is the probe's own: use running-costs --set-* (test saves only) or eval --gs"
	end
	local ev, err = M.eventRequest(args)
	if not ev then return nil, err end
	return { id = args.id, name = ev.name, param = ev.param or {} }
end

-- args: entity (id), name: a rename as the base's windows send it (api.cmd.makeEntitySetNameCmd). A station's
-- name is its group's, and the engine renames the group when given a station. Names are fixed when a thing is
-- built, in the game's language at the time, so a station built in Japanese stays "… 駅" in an English shot.
M.MAX_NAME_LEN = 200
function M.renameRequest(args)
	args = type(args) == "table" and args or {}
	local e = tonumber(args.entity)
	if e == nil or e ~= math.floor(e) or e < 0 then return nil, "give the entity (an id, e.g. from stations or entities)" end
	local name = args.name
	if type(name) ~= "string" or not name:find("%S") then return nil, "give the new name (not empty)" end
	if #name > M.MAX_NAME_LEN then return nil, "the name is longer than " .. M.MAX_NAME_LEN .. " bytes" end
	return { entity = e, name = name }
end

-- build (remote_build.lua does the game side): one construction put on the map, or ones the probe put there taken
-- away. args: res (the construction's resName), at = "x,y[,z]" or a list (no z: the terrain's height there), angle
-- (radians about the vertical, 0 by default), params (a table, over the construction's defaults), name, seed,
-- dryRun; or remove = an id or a list of ids, or removeAll. The probe names what it builds NAME_PREFIX.. unless a
-- name is given.
M.BUILD_NAME_PREFIX = "probe-build"
M.BUILD_LIMITS = { xy = 100000, z = { -1000, 5000 }, remove = 50 }
-- collisionDetail (build / road --collision-detail): the engine's ProposalData copied out whole (collisionDetail,
-- below). Only where the engine is asked: a build, or a dry run with engineCheck (a plain dry run asks it nothing,
-- so there would be nothing to copy). -> true or nil, or nil and why
function M.collisionDetailArg(args)
	local v = args.collisionDetail
	if v == nil or v == false then return nil end
	if v ~= true then return nil, "collisionDetail must be true or false" end
	if args.dryRun == true and args.engineCheck ~= true then
		return nil, "collisionDetail goes with a build or with dryRun and engineCheck (a dry run alone asks the engine nothing)"
	end
	return true
end

function M.buildRequest(args)
	args = type(args) == "table" and args or {}
	if args.remove ~= nil or args.removeAll then
		if args.res ~= nil or args.at ~= nil then return nil, "remove goes alone: no res or at with it" end
		if args.removeAll then
			if args.remove ~= nil then return nil, "give remove or removeAll, not both" end
			return { removeAll = true }
		end
		local list = type(args.remove) == "table" and args.remove or { args.remove }
		local ids, seen = {}, {}
		for _, v in ipairs(list) do
			local e = tonumber(v)
			if e == nil or e ~= math.floor(e) or e < 0 then return nil, "remove: not an entity id: " .. tostring(v) end
			if not seen[e] then seen[e] = true; ids[#ids + 1] = e end
		end
		if #ids == 0 then return nil, "remove: give at least one id" end
		if #ids > M.BUILD_LIMITS.remove then return nil, "remove: at most " .. M.BUILD_LIMITS.remove .. " ids at once" end
		return { remove = ids }
	end
	local res = args.res
	if type(res) ~= "string" or not res:find("%S") or res:find("[%c@]") or #res > 512 then
		return nil, "give res (the construction's resName, e.g. some_mod::/path/thing.con)"
	end
	res = res:match("^%s*(.-)%s*$")
	if args.at == nil then return nil, "give at: x,y[,z] in metres (no z: the terrain's height there)" end
	local at, err = M.numberList(args.at, 3)
	if not at then return nil, "at: " .. err end
	if #at < 2 then return nil, "at needs at least x,y" end
	local L = M.BUILD_LIMITS
	if math.abs(at[1]) > L.xy or math.abs(at[2]) > L.xy then return nil, "x and y must be within " .. L.xy end
	if at[3] ~= nil and (at[3] < L.z[1] or at[3] > L.z[2]) then
		return nil, string.format("z must be %g-%g", L.z[1], L.z[2])
	end
	local angle = args.angle == nil and 0 or tonumber(args.angle)
	if not finite(angle) or math.abs(angle) > 2 * math.pi + 1e-9 then return nil, "angle must be radians within +-2 pi" end
	local params
	if args.params ~= nil then
		if type(args.params) ~= "table" then return nil, "params must be a table (a JSON object)" end
		for k in pairs(args.params) do
			if type(k) ~= "string" then return nil, "params: keys must be names (a JSON object, not a list)" end
		end
		-- the same plain-values check as a react event's param (no userdata, functions or cycles)
		local ev, perr = M.eventRequest({ name = "params", param = args.params })
		if not ev then return nil, "params: " .. tostring(perr):gsub("^param ", "") end
		params = args.params
	end
	local seed = args.seed == nil and 1 or tonumber(args.seed)
	if not finite(seed) or seed ~= math.floor(seed) or seed < 0 or seed > 2147483647 then
		return nil, "seed must be a whole number 0-2147483647"
	end
	local name = args.name
	if name ~= nil then
		if type(name) ~= "string" or not name:find("%S") then return nil, "name must not be empty" end
		if #name > M.MAX_NAME_LEN then return nil, "the name is longer than " .. M.MAX_NAME_LEN .. " bytes" end
	end
	local modules
	if params and params.modules ~= nil then
		local mods, merr = M.buildModules(params.modules)
		if not mods then return nil, "params.modules: " .. merr end
		local p = {}
		for k, v in pairs(params) do p[k] = v end
		p.modules, params, modules = mods, p, true
	end
	for _, k in ipairs({ "fillModules", "noOwner", "removeBuildings", "joinStreets" }) do
		if args[k] ~= nil and type(args[k]) ~= "boolean" then return nil, k .. " must be true or false" end
	end
	if args.engineCheck ~= nil and type(args.engineCheck) ~= "boolean" then return nil, "engineCheck must be true or false" end
	if args.engineCheck == true and args.dryRun ~= true then
		return nil, "engineCheck goes with dryRun only (--engine-check with --dry-run)"
	end
	if args.dryRun == true and (args.removeBuildings == true or args.joinStreets == true) then
		return nil, "removeBuildings and joinStreets go with a build, not with dryRun (a dry run asks the engine nothing)"
	end
	local detail, derr = M.collisionDetailArg(args)
	if derr then return nil, derr end
	return { res = res, x = at[1], y = at[2], z = at[3], angle = angle, params = params, seed = seed, name = name,
		dryRun = args.dryRun == true, modules = modules, fillModules = args.fillModules ~= false,
		noOwner = args.noOwner == true, removeBuildings = args.removeBuildings == true,
		joinStreets = args.joinStreets == true, engineCheck = args.engineCheck == true, collisionDetail = detail }
end

-- A modular construction's params.modules (a harbour's, a station's): { [slot id] = { name, variant, metadata,
-- updateScript } }, keyed by whole numbers (construction_util_serialized.d.tl ModuleUpdateFnParams.modules is
-- {integer : Module}). A JSON object can only have text keys, and the tool writes them as text, so "12" is made
-- 12 here: a module under a text key would sit on no slot. name is the module's resName; variant defaults to 0 (a
-- mod's toll station sends name and variant only, pyt_toll.script.tl); metadata and updateScript, when given, go
-- as they are (remote_build fills those left out from moduleRep). -> the modules, or nil and why.
M.BUILD_MODULE_LIMIT = 500
function M.buildModules(mods)
	if type(mods) ~= "table" then return nil, "a JSON object of slot id -> module" end
	local out, n = {}, 0
	for k, m in pairs(mods) do
		local slot = k
		if type(k) == "string" and k:match("^%d+$") then slot = tonumber(k) end
		if type(slot) ~= "number" or slot ~= math.floor(slot) or slot < 0 or slot > 2 ^ 53 then
			return nil, "slot ids are whole numbers 0 or more, not " .. tostring(k)
		end
		if out[slot] ~= nil then return nil, "slot " .. string.format("%d", slot) .. " is given twice" end
		if type(m) ~= "table" or type(m.name) ~= "string" or not m.name:find("%S") or m.name:find("%c") then
			return nil, string.format("slot %d: give the module's name (its resName, e.g. ...module)", slot)
		end
		local variant = m.variant == nil and 0 or tonumber(m.variant)
		if variant == nil or variant ~= math.floor(variant) or variant < 0 then
			return nil, string.format("slot %d: variant must be a whole number 0 or more", slot)
		end
		if m.metadata ~= nil and type(m.metadata) ~= "table" then
			return nil, string.format("slot %d: metadata must be a table", slot)
		end
		local us = m.updateScript
		if us ~= nil and (type(us) ~= "table" or type(us.fileName) ~= "string"
			or (us.params ~= nil and type(us.params) ~= "table")) then
			return nil, string.format("slot %d: updateScript must be { fileName, params }", slot)
		end
		out[slot] = { name = m.name:match("^%s*(.-)%s*$"), variant = variant, metadata = m.metadata, updateScript = us }
		n = n + 1
		if n > M.BUILD_MODULE_LIMIT then return nil, "at most " .. M.BUILD_MODULE_LIMIT .. " modules" end
	end
	if n == 0 then return nil, "give at least one module (no modules: leave modules out)" end
	return out
end

-- a module's metadata and updateScript left out, filled from the module's own desc (moduleRep.get): the rep's
-- values themselves, so a construction that fills them on its own gets the same. desc: { metadata, updateScript }.
-- -> the names of the fields filled, in order
function M.fillModule(mod, desc)
	local filled = {}
	if type(desc) ~= "table" then return filled end
	for _, k in ipairs({ "metadata", "updateScript" }) do
		if mod[k] == nil and desc[k] ~= nil then
			mod[k] = desc[k]
			filled[#filled + 1] = k
		end
	end
	return filled
end

-- the modules as the answer shows them: slot, name, variant and what was filled (metadata and scripts can be
-- large and hold engine values the answer's JSON need not carry). Sorted by slot.
function M.moduleSummary(mods, filled)
	local slots = {}
	for k in pairs(mods or {}) do slots[#slots + 1] = k end
	table.sort(slots)
	local out = {}
	for _, k in ipairs(slots) do
		local m = mods[k]
		out[#out + 1] = { slot = k, name = m.name, variant = m.variant, metadata = m.metadata ~= nil,
			updateScript = m.updateScript ~= nil, filled = filled and filled[k] and #filled[k] > 0 and M.array(filled[k]) or nil }
	end
	return M.array(out)
end

-- water (read only): the water level and, at a point or on a grid, whether it is water and the terrain's height
-- there, to find a shore for a harbour. args: at = "x,y" or grid = "x0,y0,x1,y1,step" (x0 <= x1, y0 <= y1; at most
-- WATER_MAX_POINTS points). -> { points = { { x, y } }, grid = { x0, y0, x1, y1, step, nx, ny } or nil }
M.WATER_MAX_POINTS = 400
M.WATER_MIN_STEP = 0.1 -- metres: a smaller step makes the point count overflow before the limit is checked
-- a way on the map made one long: { x, y } or nil when it has no length (or is not finite). Scaled by its larger part first, so
-- that a huge dx,dy (1e300) does not overflow into a way of length 0
local function unitWay(x, y)
	-- (NaN checked first: math.max(nan, 1) is 1 in LuaJIT)
	if not (finite(x) and finite(y)) then return nil end
	local m = math.max(math.abs(x), math.abs(y))
	if not (m >= M.ROAD_MIN_DIR) then return nil end
	x, y = x / m, y / m
	local l = math.sqrt(x * x + y * y)
	return { x = x / l, y = y / l }
end
M.unitWay = unitWay

-- road: one straight road piece from one point to another (remote_build.lua B.road). snap: an end within this
-- many metres of a road node joins it (0: never)
M.ROAD_LIMITS = { snap = 20, defaultSnap = 5, minLength = 1, maxLength = 2000 }
-- the names of test saves, which tools may change freely; every other name is a person's own save. Which names count
-- is tf3ctl's configuration (the mod cannot read it): tf3ctl sends its rules with the name, as _testSaveRules =
-- { prefixes = { "probe-", ... }, digitFirst = true / false, userSaves = { "aom-ops-hard-2-unlock", ... } } (digitFirst:
-- one digit first, then no digit, "3-probe"; userSaves: a person's saves that are never test saves, whatever their
-- names start with, matched whole with ASCII case ignored). Without rules, or with prefixes that are not of that form,
-- only TEST_SAVE_DEFAULT's prefixes count (the userSaves sent still do). Rules without userSaves (an older tf3ctl's) have none; a userSaves that is not
-- a list of names makes no name a test save (the names it meant to keep are not known). A path counts by its file name
M.TEST_SAVE_DEFAULT = { prefixes = { "probe-" }, digitFirst = false, userSaves = {} }
local TEST_SAVE_NONE = { prefixes = {}, digitFirst = false, userSaves = {} }
function M.testSaveRules(rules)
	if type(rules) ~= "table" then return M.TEST_SAVE_DEFAULT end
	-- userSaves first: the names a person keeps out still count when the prefixes are not of the form
	local userSaves = {}
	if rules.userSaves ~= nil then
		if type(rules.userSaves) ~= "table" then return TEST_SAVE_NONE end
		for _, u in ipairs(rules.userSaves) do
			if type(u) ~= "string" or u == "" then return TEST_SAVE_NONE end
			userSaves[#userSaves + 1] = u
		end
	end
	local function default()
		return { prefixes = M.TEST_SAVE_DEFAULT.prefixes, digitFirst = M.TEST_SAVE_DEFAULT.digitFirst, userSaves = userSaves }
	end
	if type(rules.prefixes) ~= "table" then return default() end
	local prefixes = {}
	for _, p in ipairs(rules.prefixes) do
		if type(p) ~= "string" or p == "" then return default() end
		prefixes[#prefixes + 1] = p
	end
	return { prefixes = prefixes, digitFirst = rules.digitFirst == true, userSaves = userSaves }
end
-- a save's name as userSaves compares it (tf3ctl's _save_key): blanks around and ".sav" off, ASCII letters lowered
-- (by hand, as string.lower follows the C locale); case is ignored as a case-insensitive file system (Windows) writes
-- a name in another case over the same file
local function saveKey(name)
	name = name:match("^%s*(.-)%s*$"):gsub("%.sav$", "")
	name = name:match("^(.-)%s*$")
	return (name:gsub("[A-Z]", function(c) return string.char(c:byte() + 32) end))
end
-- the rules as plain lists for the game script's requests (the game script checks again by them; userSaves too, or a
-- person's save named like a test save would pass there)
local function testSaveRulesCopy(rules)
	rules = rules or M.TEST_SAVE_DEFAULT
	local prefixes, userSaves = {}, {}
	for i, x in ipairs(rules.prefixes) do prefixes[i] = x end
	for i, x in ipairs(rules.userSaves or {}) do userSaves[i] = x end
	return { prefixes = prefixes, digitFirst = rules.digitFirst == true, userSaves = userSaves }
end
-- the test-save-only commands' second fence (road ignoreErrors, lightsOff, stopRemove, runningCostsSet, evalWrite): a test save's
-- name, or coop: the --owner whose coop is on the running game (tf3ctl's _coop, 2026-11-26: in coop these go to the
-- person's save too; tf3ctl keeps the person's saves by refusing a save to their names). Both are tf3ctl's word:
-- any non-blank _coop is taken as it comes, since tf3ctl's send drops a _coop written by hand and names it again
-- only when its own coop check passed (the mod cannot read the launch record to check it)
function M.testSaveOrCoop(name, rules, coop)
	if type(coop) == "string" and coop:match("%S") then return true end
	return M.isTestSaveName(name, rules)
end
-- the coop owner a request carries on (plain string or nil)
local function coopOwner(coop)
	if type(coop) == "string" and coop:match("%S") then return coop end
	return nil
end
function M.isTestSaveName(name, rules)
	if type(name) ~= "string" then return false end
	rules = M.testSaveRules(rules)
	name = name:match("^%s*(.-)%s*$")
	name = name:match("([^/\\]*)$") or ""
	name = name:gsub("%.sav$", "")
	if name == "" then return false end
	-- userSaves first: a person's save keeps its fences even when its name fits a prefix or the digit rule
	local key = saveKey(name)
	for _, u in ipairs(rules.userSaves or {}) do
		if saveKey(u) == key then return false end
	end
	for _, p in ipairs(rules.prefixes) do
		if name:sub(1, #p) == p then return true end
	end
	return rules.digitFirst and name:match("^%d") ~= nil and name:match("^%d%d") == nil
end

-- save: refused (an error text) when its name is one of the userSaves tf3ctl sends in _testSaveRules (a person's
-- play save; tf3ctl refuses it first, so this is a second fence), or when that list is not a list of names (which
-- saves it meant to keep is not known). Without rules (an older tf3ctl) or without the list: nil, as before
function M.saveRefusal(args)
	if type(args) ~= "table" or type(args._testSaveRules) ~= "table" or args._testSaveRules.userSaves == nil then
		return nil
	end
	local list = args._testSaveRules.userSaves
	if type(list) ~= "table" then return "userSaves is not a list of names: nothing saved" end
	for _, u in ipairs(list) do
		if type(u) ~= "string" or u == "" then return "userSaves is not a list of names: nothing saved" end
	end
	if type(args.name) ~= "string" then return nil end
	local name = args.name:match("^%s*(.-)%s*$")
	name = (name:match("([^/\\]*)$") or ""):gsub("%.sav$", "")
	if name == "" then return nil end
	local key = saveKey(name)
	for _, u in ipairs(list) do
		if saveKey(u) == key then
			return tostring(args.name) .. " is one of userSaves (a person's save): nothing saved"
		end
	end
	return nil
end

-- ignoreErrors is the road command's only: a command of any other name that carries it is refused before its
-- handler runs (build, connect and the rest send their proposals with ignoreErrors off, whatever they are given)
function M.ignoreErrorsMisplaced(cmd, args)
	if type(args) == "table" and args.ignoreErrors ~= nil and cmd ~= "road" then
		return "ignoreErrors goes with road only, not with " .. tostring(cmd) .. ": nothing sent"
	end
	return nil
end

-- one piece's own values (road's, and each element of road --batch): from and to, snap, type, bridge, the ways at
-- its ends. An end may name a node instead of a point (fromNode / toNode): an existing road node's entity id
-- (joined as it is, no snap; road and road --batch), or, in a batch only (nodes), a name "@a" for a new node the
-- pieces of the batch share (no snap; its point given at one end at least, the same at every end that gives one:
-- roadBatchRequest checks that). An existing node's id with a point beside it (fromNode 36074 and from x,y[,z]):
-- the piece's end (BASE_EDGE position0 / position1) at that point, its node that node: an end moved off its node
-- sideways, as a player's narrow road put beside a wide one's lanes (a town_new_small piece whose position0 was
-- 4.5 m from its node0, read in a game 2026-11-26). How far it may be is checked where the node's position is
-- known (remote_build.lua, ROAD_END_OFFSET_MAX). Whether the engine takes such a proposal is not checked in a game yet
M.ROAD_NODE_NAME_MAX = 32
-- the most an end may be off its existing node on the map (metres): about two lanes and a sidewalk, past the
-- measured 4.5 m; further is taken for a wrong node or a wrong point
M.ROAD_END_OFFSET_MAX = 12
-- an end's point against its node's ({ x, y, z } each, z may be nil): the difference (point - node) and its
-- lengths, on the map (flat) and in 3 d (length; z left out where either z is missing); nil without both x, y
function M.endOffset(at, node)
	if type(at) ~= "table" or type(node) ~= "table" then return nil end
	local ax, ay, nx, ny = tonumber(at.x), tonumber(at.y), tonumber(node.x), tonumber(node.y)
	if not (finite(ax) and finite(ay) and finite(nx) and finite(ny)) then return nil end
	local az, nz = tonumber(at.z), tonumber(node.z)
	local dz = (finite(az) and finite(nz)) and az - nz or nil
	local dx, dy = ax - nx, ay - ny
	local flat = math.sqrt(dx * dx + dy * dy)
	local function r3(v) return math.floor(v * 1000 + 0.5) / 1000 end
	return { x = r3(dx), y = r3(dy), z = dz and r3(dz) or nil, flat = r3(flat),
		length = r3(math.sqrt(flat * flat + (dz or 0) ^ 2)) }
end
-- edgeDecorations (road --edge-decoration): the piece's edge decorations (BaseEdge.edgeDecorations, engine.d.tl
-- {{integer, boolean}}: an edgeDecorationRep id and a side), as a list of "RES[:left|right|both]" (no side: both)
-- or the one word "none" (an empty list: no decoration). RES: an edge decoration's resName, or a base one's file
-- name (alley: ::/infrastructure/edge_addons/alley.edge; remote_build.lua looks it up). The side is the text after
-- the last ':' when it is left, right or both (a resName's own "::/" is never one). nil (not given): the field is
-- not set, the piece as before. -> nil (not given), or a list of { res, side = "left" | "right" } (both: two
-- entries, left first; none: empty), or nil and why
M.EDGE_DECORATIONS_MAX = 8
local EDGE_SIDES = { left = { "left" }, right = { "right" }, both = { "left", "right" } }
function M.edgeDecorationsRequest(v)
	if v == nil then return nil end
	local function bad(why)
		return nil, "edgeDecorations " .. why .. ": give a list of RES[:left|right|both] (an edge decoration's resName " ..
			"or a base one's file name, e.g. alley:left), or none"
	end
	if type(v) == "string" then v = { v } end
	if type(v) ~= "table" then return bad("must be a list") end
	local n = 0
	for _ in pairs(v) do n = n + 1 end
	if n ~= #v then return bad("must be a list (1, 2, ... in order)") end
	if n == 0 then return bad("is empty") end
	if n > M.EDGE_DECORATIONS_MAX then return bad("has " .. n .. " entries: at most " .. M.EDGE_DECORATIONS_MAX) end
	local out, seen = {}, {}
	for i, spec in ipairs(v) do
		if type(spec) ~= "string" or not spec:find("%S") or spec:find("[%c@]") or #spec > 512 then
			return bad("entry " .. i .. " must be a text")
		end
		spec = spec:match("^%s*(.-)%s*$")
		if spec:lower() == "none" then
			if n > 1 then return bad("has none beside other entries") end
			return {}
		end
		local res, side = spec, "both"
		local head, tail = spec:match("^(.*):([^:]*)$")
		tail = tail and tail:match("^%s*(.-)%s*$")
		if head and EDGE_SIDES[tail:lower()] then
			res, side = head:match("^%s*(.-)%s*$"), tail:lower()
		elseif head and not tail:find("/", 1, true) and tail ~= "" and head:sub(-1) ~= ":" then
			-- (a last part that is no path and no side: a side misspelt, not a resName)
			return bad("entry " .. i .. ": side " .. tail .. " is none of left, right, both")
		end
		if res == "" or res:sub(-1) == ":" then return bad("entry " .. i .. " names no decoration") end
		for _, sd in ipairs(EDGE_SIDES[side]) do
			local key = res .. "\0" .. sd
			if seen[key] then return bad("entry " .. i .. ": " .. res .. " on the " .. sd .. " side twice") end
			seen[key] = true
			out[#out + 1] = { res = res, side = sd }
		end
	end
	return out
end
local function roadPiece(args, nodes)
	local L = M.BUILD_LIMITS
	local ends, named = {}, {}
	for _, k in ipairs({ "from", "to" }) do
		local nk = k .. "Node"
		local nv = args[nk]
		if type(nv) == "number" then
			if nv ~= math.floor(nv) or nv < 0 or nv > 2 ^ 31 then
				return nil, nk .. " must be a node's entity id (0 or more)" .. (nodes and " or a name @a for a new node" or "")
			end
			-- (with a point too: the end there, beside its node; remote_build.lua checks how far)
			named[k] = nv
		elseif nv ~= nil and not nodes then
			return nil, nk .. " must be a node's entity id (0 or more); a name @a goes with batch only (road --batch)"
		elseif nv ~= nil then
			local name = type(nv) == "string" and nv:match("^%s*(.-)%s*$") or nil
			if not name or #name > M.ROAD_NODE_NAME_MAX + 1 or not name:match("^@[%w_%-]+$") then
				return nil, nk .. " must be a node's entity id (0 or more) or a name for a new node: @ and up to " ..
					M.ROAD_NODE_NAME_MAX .. " letters, digits, _ or - (@a)"
			end
			named[k] = name
		end
		if args[k] == nil then
			if named[k] == nil then
				return nil, "give " .. k .. ": x,y[,z] in metres (no z: the terrain's height there) (or " .. nk .. ")"
			end
		else
			local p, err = M.numberList(args[k], 3)
			if not p then return nil, k .. ": " .. err end
			if #p < 2 then return nil, k .. " needs at least x,y" end
			if math.abs(p[1]) > L.xy or math.abs(p[2]) > L.xy then return nil, k .. ": x and y must be within " .. L.xy end
			if p[3] ~= nil and (p[3] < L.z[1] or p[3] > L.z[2]) then
				return nil, string.format("%s: z must be %g-%g", k, L.z[1], L.z[2])
			end
			ends[k] = p
		end
	end
	local R = M.ROAD_LIMITS
	if ends.from and ends.to then
		local flat = math.sqrt((ends.to[1] - ends.from[1]) ^ 2 + (ends.to[2] - ends.from[2]) ^ 2)
		if flat > R.maxLength then
			return nil, string.format("from and to are %.0f m apart: at most %g m for one straight piece", flat, R.maxLength)
		end
	end
	local snap = args.snap == nil and R.defaultSnap or tonumber(args.snap)
	if not finite(snap) or snap < 0 or snap > R.snap then return nil, "snap must be 0-" .. R.snap .. " metres" end
	local t = args.type
	if t ~= nil then
		if type(t) ~= "string" or not t:find("%S") or t:find("[%c@]") or #t > 512 then
			return nil, "type must be a street template's resName (or a base road's file name, e.g. town_new_small)"
		end
		t = t:match("^%s*(.-)%s*$")
	end
	-- bridge (road --bridge): a bridge type's resName (bridgeTypeRep), or a base bridge's file name (concrete): the
	-- piece is sent as a bridge of that type; nil: a plain piece, as before
	local bridge = args.bridge
	if bridge ~= nil then
		if type(bridge) ~= "string" or not bridge:find("%S") or bridge:find("[%c@]") or #bridge > 512 then
			return nil, "bridge must be a bridge type's resName (or a base bridge's file name, e.g. concrete)"
		end
		bridge = bridge:match("^%s*(.-)%s*$")
	end
	local decos, derr = M.edgeDecorationsRequest(args.edgeDecorations)
	if derr then return nil, derr end
	if decos and bridge then
		return nil, "edgeDecorations goes with a plain piece only, not with bridge (not looked at on a bridge)"
	end
	return { from = ends.from, to = ends.to, fromNode = named.from, toNode = named.to, snap = snap, type = t, bridge = bridge,
		edgeDecorations = decos }
end

-- the ways at a piece's ends (tangentFrom / tangentTo, alignToEdge, alignEdge) into p, or nil and why
local function roadWays(args, p)
	-- a curved piece: the way the road goes at either end (tangentFrom / tangentTo: dx,dy, a direction only, both
	-- pointing the way from -> to), or the way of the road already at a joined end (alignToEdge: from, to or both;
	-- alignEdge: the piece to follow where a node has more than one)
	local dirs = {}
	for _, k in ipairs({ "tangentFrom", "tangentTo" }) do
		if args[k] ~= nil then
			local v, verr = M.numberList(args[k], 2)
			if not v then return nil, k .. ": " .. verr end
			if #v ~= 2 then return nil, k .. " needs dx,dy" end
			if not unitWay(v[1], v[2]) then
				return nil, k .. ": a direction of length 0 (dx,dy both about 0) gives no way"
			end
			dirs[k] = v
		end
	end
	local align = args.alignToEdge
	if align ~= nil and align ~= "from" and align ~= "to" and align ~= "both" then
		return nil, "alignToEdge must be from, to or both"
	end
	local alignFrom, alignTo = align == "from" or align == "both", align == "to" or align == "both"
	if alignFrom and dirs.tangentFrom then return nil, "tangentFrom and alignToEdge " .. align .. " both set the from end's way: give one" end
	if alignTo and dirs.tangentTo then return nil, "tangentTo and alignToEdge " .. align .. " both set the to end's way: give one" end
	local alignEdge
	if args.alignEdge ~= nil then
		if align == nil then return nil, "alignEdge goes with alignToEdge only" end
		local v, verr = M.numberList(type(args.alignEdge) == "number" and { args.alignEdge } or args.alignEdge, 2)
		if not v then return nil, "alignEdge: " .. verr end
		if #v == 0 then return nil, "alignEdge: give a piece's entity id" end
		for _, id in ipairs(v) do
			if id ~= math.floor(id) or id < 0 or id > 2 ^ 31 then return nil, "alignEdge must be pieces' entity ids (0 or more)" end
		end
		if v[2] == v[1] then return nil, "alignEdge names piece " .. v[1] .. " twice: give it once" end
		alignEdge = v
	end
	p.tangentFrom, p.tangentTo, p.alignFrom, p.alignTo, p.alignEdge = dirs.tangentFrom, dirs.tangentTo, alignFrom, alignTo, alignEdge
	return p
end

-- what goes for the whole proposal (one piece's, or a batch's): the dry run, the engine's check, the Context's
-- gathering, ignoreErrors and its fences, into p; or nil and why
local function roadOptions(args, p)
	-- engineCheck: the dry run asks the engine (makeProposalData); only with a dry run (a build is the engine's own)
	if args.engineCheck == true and args.dryRun ~= true then
		return nil, "engineCheck goes with dryRun only (--engine-check with --dry-run)"
	end
	for _, k in ipairs({ "removeFields", "removeBuildings", "ignoreErrors" }) do
		if args[k] ~= nil and type(args[k]) ~= "boolean" then return nil, k .. " must be true or false" end
	end
	-- ignoreErrors (road --ignore-errors): the build sent with the engine's ignoreErrors on, for test saves only.
	-- tf3ctl decides whether the loaded save is a test save (the mod cannot read the save's name) and names it in
	-- _testSave; without one that reads as a test save's name it is refused here too, so an older tf3ctl (or a
	-- command written without it) does not force a build. The name is tf3ctl's word: a command written by hand can
	-- name any save, so this is a second fence, not a check of the save itself
	if args.ignoreErrors == true then
		if not M.testSaveOrCoop(args._testSave, args._testSaveRules, args._coop) then
			return nil, "ignoreErrors is for test saves only (tf3ctl names the loaded save; " ..
				tostring(args._testSave) .. " is no test save's name): nothing sent"
		end
		if args.dryRun == true and args.engineCheck ~= true then
			return nil, "ignoreErrors with dryRun goes with engineCheck (the dry run asks the engine; nothing is built)"
		end
	end
	p.dryRun, p.engineCheck = args.dryRun == true, args.engineCheck == true
	p.removeFields, p.removeBuildings = args.removeFields == true, args.removeBuildings == true
	p.ignoreErrors = args.ignoreErrors == true
	p.testSave = args.ignoreErrors == true and args._testSave or nil
	p.coop = args.ignoreErrors == true and coopOwner(args._coop) or nil
	-- collisionDetail (--collision-detail): the engine's ProposalData copied out whole, for one piece or the batch's
	-- one proposal; only where the engine is asked (collisionDetailArg's fence)
	local detail, derr = M.collisionDetailArg(args)
	if derr then return nil, derr end
	p.collisionDetail = detail
	return p
end

function M.roadRequest(args)
	args = type(args) == "table" and args or {}
	local p, err = roadPiece(args, false)
	if not p then return nil, err end
	p, err = roadOptions(args, p)
	if not p then return nil, err end
	return roadWays(args, p)
end

-- road --batch: several pieces in one SimpleProposal, so that the engine judges them together (one piece sent
-- after another was refused where the two together may not be: two one-way roads out of one end of a four-lane
-- street, 2026-11-24). batch: a list of pieces, each with road's own values (from, to, type, bridge, edgeDecorations,
-- snap, tangentFrom, tangentTo, alignToEdge, alignEdge) and fromNode / toNode (roadPiece); the dry run,
-- engineCheck, removeFields, removeBuildings, ignoreErrors and collisionDetail (with their fences) go for the whole batch, beside it.
-- -> { batch = true, pieces, named = { [name] = { x, y, z (nil: the terrain's), at } }, and the options }
M.ROAD_BATCH_MAX = 16
M.ROAD_NAMED_SAME_M = 0.01 -- the ends that give a named node's point: this near each other (on the map, and in z)
local PIECE_KEYS = { from = true, to = true, fromNode = true, toNode = true, type = true, bridge = true, snap = true,
	tangentFrom = true, tangentTo = true, alignToEdge = true, alignEdge = true, edgeDecorations = true }
local BATCH_KEYS = { dryRun = true, engineCheck = true, removeFields = true, removeBuildings = true, ignoreErrors = true,
	collisionDetail = true, _testSave = true, _testSaveRules = true, _coop = true }
function M.roadBatchRequest(args)
	args = type(args) == "table" and args or {}
	local list = args.batch
	if type(list) ~= "table" then return nil, "batch must be a list of pieces (each as road's from, to, ...): nothing sent" end
	local n = 0
	for _ in pairs(list) do n = n + 1 end
	if n ~= #list then return nil, "batch must be a list of pieces (1, 2, ... in order), not a table with other keys: nothing sent" end
	if n == 0 then return nil, "batch is empty: give at least one piece: nothing sent" end
	if n > M.ROAD_BATCH_MAX then
		return nil, string.format("batch has %d pieces: at most %d in one proposal: nothing sent", n, M.ROAD_BATCH_MAX)
	end
	for k in pairs(args) do
		if PIECE_KEYS[k] then return nil, tostring(k) .. " goes in each piece of batch, not beside it: nothing sent" end
	end
	local out, err = roadOptions(args, { batch = true })
	if not out then return nil, err end
	local pieces, named, order = {}, {}, {}
	for i, el in ipairs(list) do
		local head = "piece " .. i .. ": "
		if type(el) ~= "table" then return nil, head .. "not a table of from, to, ...: nothing sent" end
		for k in pairs(el) do
			if BATCH_KEYS[k] then return nil, head .. tostring(k) .. " goes for the whole batch, beside it: nothing sent" end
			if not PIECE_KEYS[k] then
				return nil, head .. "unknown key " .. tostring(k) .. " (from, to, fromNode, toNode, type, bridge, snap, " ..
					"tangentFrom, tangentTo, alignToEdge, alignEdge, edgeDecorations): nothing sent"
			end
		end
		local p, perr = roadPiece(el, true)
		if p then p, perr = roadWays(el, p) end
		if not p then return nil, head .. perr .. ": nothing sent" end
		if p.fromNode ~= nil and p.fromNode == p.toNode then
			return nil, head .. "both ends are node " .. tostring(p.fromNode) .. ": nothing sent"
		end
		-- a named node: one point, wherever its ends give it (z: the one given, else the terrain's)
		for _, k in ipairs({ "from", "to" }) do
			local name = p[k .. "Node"]
			if type(name) == "string" then
				local q = named[name]
				if not q then
					q = { mentions = 0 }
					named[name] = q
					order[#order + 1] = name
				end
				q.mentions = q.mentions + 1
				local pt, at = p[k], "piece " .. i .. " " .. k
				if pt then
					if q.x == nil then
						q.x, q.y, q.at = pt[1], pt[2], at
					else
						local d = math.sqrt((pt[1] - q.x) ^ 2 + (pt[2] - q.y) ^ 2)
						if d > M.ROAD_NAMED_SAME_M then
							return nil, string.format("node %s: %s (%g,%g) is %.3f m from %s (%g,%g): a named node is one " ..
								"point (at most %g m apart): nothing sent", name, at, pt[1], pt[2], d, q.at, q.x, q.y,
								M.ROAD_NAMED_SAME_M)
						end
					end
					if pt[3] ~= nil then
						if q.z == nil then
							q.z, q.zAt = pt[3], at
						elseif math.abs(pt[3] - q.z) > M.ROAD_NAMED_SAME_M then
							return nil, string.format("node %s: %s gives z %g, %s z %g: a named node is one point: nothing sent",
								name, at, pt[3], q.zAt, q.z)
						end
					end
				end
			end
		end
		pieces[i] = p
	end
	for _, name in ipairs(order) do
		local q = named[name]
		if q.x == nil then
			return nil, "node " .. name .. ": no end gives its point: give from / to x,y[,z] at one of its ends at least: nothing sent"
		end
		if q.mentions < 2 then
			-- (a name is for sharing: one end alone is a new node anyway, and a name used once may be a typo)
			return nil, "node " .. name .. " is named at one end only (" .. q.at .. "): a name is for a node pieces " ..
				"share; give the other end too, or leave the name out: nothing sent"
		end
		q.mentions = nil
	end
	-- the lengths where an end was a name without its point
	local R = M.ROAD_LIMITS
	for i, p in ipairs(pieces) do
		local function pointOf(k)
			if p[k] then return p[k] end
			local q = type(p[k .. "Node"]) == "string" and named[p[k .. "Node"]]
			return q and { q.x, q.y } or nil
		end
		local a, b = pointOf("from"), pointOf("to")
		if a and b then
			local flat = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2)
			if flat > R.maxLength then
				return nil, string.format("piece %d: from and to are %.0f m apart: at most %g m for one straight piece: " ..
					"nothing sent", i, flat, R.maxLength)
			end
		end
	end
	out.pieces, out.named = pieces, named
	return out
end

-- track (remote_build.lua B.track): track pieces put by coordinates, as road puts road pieces: one piece (from / to,
-- fromNode / toNode, tangentFrom / tangentTo), or several in one proposal (batch, with "@a" names for the new nodes
-- they share: roadBatchRequest's rules). type is required: a track's street template (standard, high_speed, ... or
-- its resName). tunnel: a tunnel type (tunnelTypeRep: tunnel_a, ... or its resName): the piece is sent as a tunnel
-- of that type, and then every end needs its height given (a point's z, an existing node's or a named node's), since
-- a tunnel's height is its own, not the terrain's. No snap (an end joins a node only when named), no bridge, no
-- alignToEdge, no removeFields / removeBuildings / ignoreErrors: road's options that have not been looked at for
-- track. dryRun, engineCheck and collisionDetail as road's (roadOptions' fences).
M.COMMANDS.track = true
M.CHANGES_GAME.track = true -- (its dry run too, as road's)
M.TRACK_BATCH_MAX = M.ROAD_BATCH_MAX
do -- (track's helpers kept out of the file's locals)
	local TRACK_ROAD_ONLY = { "snap", "bridge", "edgeDecorations", "alignToEdge", "alignEdge", "removeFields", "removeBuildings", "ignoreErrors" }
	local TRACK_PIECE_KEYS = { from = true, to = true, fromNode = true, toNode = true, type = true, tunnel = true,
		tangentFrom = true, tangentTo = true }
	-- a piece's road-only keys: why it is refused, or nil
	local function trackRoadOnly(args, head)
		for _, k in ipairs(TRACK_ROAD_ONLY) do
			if args[k] ~= nil then return head .. k .. " goes with road only, not with track: nothing sent" end
		end
		return nil
	end
	-- one track piece's own values: roadPiece's ends (snap 0: no joining by distance), then type and tunnel
	local function trackPiece(args, nodes)
		local ends = {}
		for k in pairs(TRACK_PIECE_KEYS) do
			if k ~= "type" and k ~= "tunnel" then ends[k] = args[k] end
		end
		ends.snap = 0
		local p, err = roadPiece(ends, nodes)
		if not p then return nil, err end
		p, err = roadWays(ends, p)
		if not p then return nil, err end
		local t = args.type
		if t == nil then
			return nil, "give type: a track's street template (standard, high_speed, standard_catenary, ... or its resName)"
		end
		if type(t) ~= "string" or not t:find("%S") or t:find("[%c@]") or #t > 512 then
			return nil, "type must be a track's street template resName (or a base track's file name, e.g. standard)"
		end
		p.type = t:match("^%s*(.-)%s*$")
		local tunnel = args.tunnel
		if tunnel ~= nil then
			if type(tunnel) ~= "string" or not tunnel:find("%S") or tunnel:find("[%c@]") or #tunnel > 512 then
				return nil, "tunnel must be a tunnel type's resName (or a base tunnel's file name, e.g. tunnel_a)"
			end
			p.tunnel = tunnel:match("^%s*(.-)%s*$")
			-- a point end of a tunnel needs its z (an existing node's height is the node's; a named node's: checked below)
			for _, k in ipairs({ "from", "to" }) do
				if p[k] and p[k][3] == nil then
					return nil, k .. " needs z with tunnel: a tunnel's height is given, not the terrain's (x,y,z)"
				end
			end
		end
		p.track = true
		return p
	end
	function M.trackRequest(args)
		args = type(args) == "table" and args or {}
		if args.batch ~= nil then return nil, "batch goes with trackBatchRequest (track --batch)" end
		local why = trackRoadOnly(args, "")
		if why then return nil, why end
		local p, err = trackPiece(args, false)
		if not p then return nil, err end
		return roadOptions(args, p)
	end
	function M.trackBatchRequest(args)
		args = type(args) == "table" and args or {}
		local why = trackRoadOnly(args, "")
		if why then return nil, why end
		local list = args.batch
		if type(list) ~= "table" then return nil, "batch must be a list of pieces (each as track's from, to, type, ...): nothing sent" end
		local n = 0
		for _ in pairs(list) do n = n + 1 end
		if n ~= #list then return nil, "batch must be a list of pieces (1, 2, ... in order), not a table with other keys: nothing sent" end
		if n == 0 then return nil, "batch is empty: give at least one piece: nothing sent" end
		if n > M.TRACK_BATCH_MAX then
			return nil, string.format("batch has %d pieces: at most %d in one proposal: nothing sent", n, M.TRACK_BATCH_MAX)
		end
		for k in pairs(args) do
			if TRACK_PIECE_KEYS[k] then return nil, tostring(k) .. " goes in each piece of batch, not beside it: nothing sent" end
		end
		-- each piece checked as track's own, then the whole as road's batch (the named nodes, the lengths)
		local plain = {}
		for i, el in ipairs(list) do
			local head = "piece " .. i .. ": "
			if type(el) ~= "table" then return nil, head .. "not a table of from, to, type, ...: nothing sent" end
			for k in pairs(el) do
				if not TRACK_PIECE_KEYS[k] then
					return nil, head .. "unknown key " .. tostring(k) .. " (from, to, fromNode, toNode, type, tunnel, " ..
						"tangentFrom, tangentTo): nothing sent"
				end
			end
			local p, perr = trackPiece(el, true)
			if not p then return nil, head .. perr .. ": nothing sent" end
			local copy = {}
			for k, v in pairs(el) do
				if k ~= "type" and k ~= "tunnel" then copy[k] = v end
			end
			copy.snap = 0
			plain[i] = copy
		end
		local opts = {}
		for k, v in pairs(args) do
			if k ~= "batch" then opts[k] = v end
		end
		opts.batch = plain
		local out, err = M.roadBatchRequest(opts)
		if not out then return nil, err end
		for i, p in ipairs(out.pieces) do
			local own = trackPiece(list[i], true)
			p.type, p.tunnel, p.track = own.type, own.tunnel, true
			-- a named end of a tunnel: its node's z must be given at one of its ends
			if p.tunnel then
				for _, k in ipairs({ "from", "to" }) do
					local name = p[k .. "Node"]
					if type(name) == "string" and out.named[name].z == nil then
						return nil, "piece " .. i .. ": node " .. name .. " needs z with tunnel (give it at one of its ends): nothing sent"
					end
				end
			end
		end
		out.track = true
		return out
	end
end

-- a direction shorter than this is no direction (a tangent given as 0,0, or a piece's tangent that reads as 0)
M.ROAD_MIN_DIR = 1e-6
-- the most a curved piece's end may turn off its chord (degrees): past a right angle the curve runs back behind
-- its own end (a loop or an S folded on itself), which nothing here has seen the engine take
M.ROAD_MAX_TURN = 90

-- the tangents of one road piece from a to b ({ x, y, z } each), as a cubic Hermite curve (BASE_EDGE tangent0 at
-- node0, tangent1 at node1, both the way a -> b). dir0 / dir1: the way at each end on the map ({ dx, dy }, any
-- length) or nil (the chord's). Each tangent is as long on the map as the chord is (the usual length for a
-- Hermite piece; a straight piece's tangents are its chord), and climbs the chord's whole rise (dz): the height
-- runs evenly from a to b as before. -> t0, t1, { turn0, turn1 } (degrees off the chord on the map), or nil and
-- why: no chord on the map to measure a curve by, or an end turned more than ROAD_MAX_TURN.
function M.roadTangents(a, b, dir0, dir1)
	local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
	local flat = math.sqrt(dx * dx + dy * dy)
	if dir0 == nil and dir1 == nil then
		return { x = dx, y = dy, z = dz }, { x = dx, y = dy, z = dz }, { 0, 0 }
	end
	if flat < 1 then return nil, string.format("the ends are %.2f m apart on the map: a curved piece needs at least 1 m", flat) end
	local out, turns = {}, {}
	for i, d in ipairs({ dir0 or false, dir1 or false }) do
		if not d then
			out[i], turns[i] = { x = dx, y = dy, z = dz }, 0
		else
			local u = unitWay(d[1], d[2])
			if not u then return nil, (i == 1 and "from" or "to") .. ": a direction of length 0 (or not finite) gives no way" end
			local ux, uy = u.x, u.y
			local cos = math.max(-1, math.min(1, (ux * dx + uy * dy) / flat))
			local turn = math.deg(math.acos(cos))
			if turn > M.ROAD_MAX_TURN + 1e-9 then
				return nil, string.format("%s: the way there (%.3f,%.3f) turns %.1f degrees off the line from -> to: at most %g " ..
					"(further the curve runs back behind its end); %s", i == 1 and "from" or "to", ux, uy, turn,
					M.ROAD_MAX_TURN, "tangents point the way from -> to at both ends")
			end
			out[i], turns[i] = { x = ux * flat, y = uy * flat, z = dz }, turn
		end
	end
	return out[1], out[2], turns
end

-- the angle in degrees between two ways on the map ({ x, y } each, any length), or nil when one has no length
function M.angleDeg(u, v)
	u, v = unitWay(u.x, u.y), unitWay(v.x, v.y)
	if not (u and v) then return nil end
	return math.deg(math.acos(math.max(-1, math.min(1, u.x * v.x + u.y * v.y))))
end

-- the radius of a circle's arc that leaves one end of a chord chordLen metres long turned thetaDeg degrees from
-- the way it comes in at the other (the angle between a piece's two tangents on the map): chord / (2 sin(theta/2)),
-- or nil when it does not turn (a straight piece) or the values are no numbers. A Hermite piece is near such an arc
-- when its ends turn alike off the chord; when they do not, this is only a rough measure
function M.arcRadius(chordLen, thetaDeg)
	if type(chordLen) ~= "number" or type(thetaDeg) ~= "number" or chordLen ~= chordLen or thetaDeg ~= thetaDeg then return nil end
	if thetaDeg < 1e-6 or chordLen <= 0 then return nil end
	return chordLen / (2 * math.sin(math.rad(thetaDeg) / 2))
end

-- road --inspect-node (read only): one node's id
function M.roadInspectRequest(args)
	args = type(args) == "table" and args or {}
	local n = tonumber(args.node)
	if n == nil or n ~= math.floor(n) or n < 0 or n > 2 ^ 31 then return nil, "node must be a node's entity id (0 or more)" end
	return { node = n }
end

-- lights --node ID --off (lightsOff, remote_build.lua B.lightsOff): one junction's traffic light taken off, the
-- way the node's window does it (gui/entity_window/double_slip_switch.tl, its "None" button: the set-up's
-- trafficLightConfig kept, trafficLightPreference NO, createTrafficLightProposal sent with
-- makeWorldBuildProposalCmd(proposal, nil, false, true)). It changes the game: test saves only, as road
-- --ignore-errors (tf3ctl names the loaded save in _testSave; without a test save's name it is refused here too,
-- so an older tf3ctl or a command written by hand does not send it: a second fence, not a check of the save
-- itself). dryRun: the proposal made and asked of the engine (makeProposalData), never sent; the same fence.
M.COMMANDS.lightsOff = true
M.CHANGES_GAME.lightsOff = true -- (its dry run too: it asks the engine, as road --dry-run --engine-check)
function M.lightsOffRequest(args)
	args = type(args) == "table" and args or {}
	local n = tonumber(args.node)
	if n == nil or n ~= math.floor(n) or n < 0 or n > 2 ^ 31 then return nil, "node must be a node's entity id (0 or more)" end
	if args.dryRun ~= nil and type(args.dryRun) ~= "boolean" then return nil, "dryRun must be true or false" end
	if not M.testSaveOrCoop(args._testSave, args._testSaveRules, args._coop) then
		return nil, "lightsOff is for test saves only (tf3ctl names the loaded save; " .. tostring(args._testSave) ..
			" is no test save's name): nothing sent"
	end
	return { node = n, dryRun = args.dryRun == true, testSave = args._testSave, coop = coopOwner(args._coop) }
end

-- stop --remove ID (stopRemove, remote_build.lua B.stopRemove): a road stop (bus or tram stop, a station that is
-- an edge object of a street) taken off its street, or every stop of a station group. Putting the stops in
-- edgeObjectsToRemove alone is taken by the engine and does nothing (mod-keeper, probe-bhp19-1, 2026-11-29): the
-- street piece has to be removed and laid again without them (type.d.tl SimpleStreetProposal: edgesToAdd's edge
-- object references "must match the content of edgeObjectsToRemove"), so the mod builds that proposal. It changes
-- the game: test saves only, the same second fence as lightsOff. dryRun: what would go (stops, edge, group), not
-- asked of the engine and not sent; engineCheck: the proposal asked of the engine too (makeProposalData), so it
-- counts as changing the game, as road --dry-run --engine-check.
M.COMMANDS.stopRemove = true
M.CHANGES_GAME.stopRemove = true
function M.stopRemoveRequest(args)
	args = type(args) == "table" and args or {}
	local n = tonumber(args.entity)
	if n == nil or n ~= math.floor(n) or n < 0 or n > 2 ^ 31 then
		return nil, "entity must be a stop's or station group's entity id (0 or more)"
	end
	if args.dryRun ~= nil and type(args.dryRun) ~= "boolean" then return nil, "dryRun must be true or false" end
	if args.engineCheck ~= nil and type(args.engineCheck) ~= "boolean" then
		return nil, "engineCheck must be true or false"
	end
	if args.engineCheck == true and args.dryRun ~= true then return nil, "engineCheck goes with dryRun" end
	if not M.testSaveOrCoop(args._testSave, args._testSaveRules, args._coop) then
		return nil, "stopRemove is for test saves only (tf3ctl names the loaded save; " .. tostring(args._testSave) ..
			" is no test save's name): nothing sent"
	end
	return { entity = n, dryRun = args.dryRun == true, engineCheck = args.engineCheck == true,
		testSave = args._testSave, coop = coopOwner(args._coop) }
end

function M.waterRequest(args)
	args = type(args) == "table" and args or {}
	if (args.at == nil) == (args.grid == nil) then return nil, "give at (x,y) or grid (x0,y0,x1,y1,step)" end
	local L = M.BUILD_LIMITS.xy
	if args.at ~= nil then
		local at, err = M.numberList(args.at, 2)
		if not at then return nil, "at: " .. err end
		if #at ~= 2 then return nil, "at needs x,y" end
		if math.abs(at[1]) > L or math.abs(at[2]) > L then return nil, "x and y must be within " .. L end
		return { points = { { x = at[1], y = at[2] } } }
	end
	local g, err = M.numberList(args.grid, 5)
	if not g then return nil, "grid: " .. err end
	if #g ~= 5 then return nil, "grid needs x0,y0,x1,y1,step" end
	local x0, y0, x1, y1, step = g[1], g[2], g[3], g[4], g[5]
	for i = 1, 4 do if math.abs(g[i]) > L then return nil, "grid: x and y must be within " .. L end end
	if x1 < x0 or y1 < y0 then return nil, "grid: x0 <= x1 and y0 <= y1" end
	if step < M.WATER_MIN_STEP then return nil, "grid: step must be at least " .. M.WATER_MIN_STEP .. " m" end
	local nx, ny = math.floor((x1 - x0) / step + 1e-9) + 1, math.floor((y1 - y0) / step + 1e-9) + 1
	if nx * ny > M.WATER_MAX_POINTS then
		return nil, string.format("grid: %d x %d = %d points, at most %d (a larger step or a smaller box)",
			nx, ny, nx * ny, M.WATER_MAX_POINTS)
	end
	local pts = {}
	for j = 0, ny - 1 do
		for i = 0, nx - 1 do pts[#pts + 1] = { x = x0 + i * step, y = y0 + j * step } end
	end
	return { points = pts, grid = { x0 = x0, y0 = y0, x1 = x1, y1 = y1, step = step, nx = nx, ny = ny } }
end

-- a grid's points (row by row, y0 first) as text rows: "~" water, "." land, "?" not read. -> a list of strings
function M.waterRows(points, nx)
	local rows, row = {}, {}
	for _, p in ipairs(points) do
		row[#row + 1] = p.onWater == true and "~" or p.onWater == false and "." or "?"
		if #row == nx then rows[#rows + 1] = table.concat(row); row = {} end
	end
	if #row > 0 then rows[#rows + 1] = table.concat(row) end
	return M.array(rows)
end

---------------------------------------------------------------------------------------------------------------------
-- terrain: a rectangle's ground heights replaced (flat, or a uniform slope along x or y), the rest of the map as it
-- is. The engine's way is one command with a whole map (api.cmd.makeWorldReplaceTerrainCmd, as the map editor's
-- generate and import): the map is copied from the game (makeMapFromGame without towns: a map listing towns asserts
-- in terrain_util::ReplaceTerrain), the heights inside the rectangle changed in the copied table, and the whole
-- table assigned back (GameMap.heightmap hands out a copy on each read: an element written into it is lost).
-- The heightmap: (numTiles * 256 / step + 1) points per row, point (i, j) at index j * w + i + 1, i along x from the
-- map's min corner, heights in metres.

M.TERRAIN_MAX_SIDE = 1024 -- metres per side: at most 257 x 257 points of 4 m
M.TERRAIN_BLEND = 16 -- metres inside the rectangle's edge over which the new heights blend into the old (4 points)
M.TERRAIN_MAX_PCT = 100
-- the whole map's heightmap is copied into a Lua table: at most this many points (a small map, 32 x 32 tiles, has
-- 2049^2 = 4.2 M; a medium one 7.9 M), counted from the terrain's bounding box before anything is copied
M.TERRAIN_MAX_MAP_POINTS = 4500000
M.TERRAIN_STEP = 4 -- metres between heightmap points (GameMap.resolution.x in the base maps)
-- inside the engine's range (-100 .. 3176.75 m: offsetZ -100 plus 65535 steps of 0.05 m), as UTG keeps its heights
M.TERRAIN_HEIGHTS = { -99, 3170 }
-- what the guiUpdate script or the recipe needs for a replacement (looked at with type(), never called to look)
M.TERRAIN_NEEDS = { "api.engine.terrain.makeMapFromGame", "api.engine.terrain.getBoundingBox", "api.type.Map.new",
	"api.cmd.makeWorldReplaceTerrainCmd", "api.cmd.sendCommand", "api.res.getBaseConfig", "api.engine.util.getWorld" }
-- also reported by terrainApi: what the base map editor calls round it, and what later steps (towns) would need
M.TERRAIN_LOOKS = { "api.gui.map.setMapSeedText", "api.gui.map.reloadMaterialIndexManagerPipeline",
	"api.engine.mapgen.createTowns", "api.engine.mapgen.createIndustries", "api.cmd.makeTownCreateCmd",
	"api.gui.game.isMapEditor", "api.engine.terrain.getHeightAt",
	"api.type.Map.Town.new", "api.cmd.makeTownUpdateCargoNeedsCmd" } -- (the town command's: remote_town.lua)

-- "a.b.c" under the global table: the value there, nil where a step is missing; nothing called
local function valueAt(path, root)
	local v = root or _G
	for part in path:gmatch("[^%.]+") do
		if type(v) ~= "table" and type(v) ~= "userdata" then return nil end
		local ok, nv = pcall(function() return v[part] end)
		if not ok then return nil end
		v = nv
	end
	return v
end

-- "a.b.c": its type() ("nil" where a step is missing), nothing called
function M.typeAt(path, root)
	return type(valueAt(path, root))
end

-- can it be called: a function, or a table / userdata with a __call (the engine's api entries are such tables, so
-- type() says "table" for them). Looked at, never called. Without getmetatable, a table or userdata counts as callable.
function M.isCallable(v)
	local t = type(v)
	if t == "function" then return true end
	if t ~= "table" and t ~= "userdata" then return false end
	if type(getmetatable) ~= "function" then return true end
	local ok, mt = pcall(getmetatable, v)
	if not ok then return true end
	if type(mt) ~= "table" then return false end
	local okC, c = pcall(function() return mt.__call end)
	return okC and c ~= nil
end

-- { [path] = type } and { [path] = callable } for the needs and the looks; third value: the needs missing (a list,
-- empty when all are there). Missing means nil: the engine's api entries are callable tables whose metatable cannot
-- be read from outside (isCallable is false for them), so a callable check here would wrongly report them missing.
function M.terrainFunctions(root)
	local out, callable, missing = {}, {}, {}
	for _, list in ipairs({ M.TERRAIN_NEEDS, M.TERRAIN_LOOKS }) do
		for _, p in ipairs(list) do
			local v = valueAt(p, root)
			out[p], callable[p] = type(v), M.isCallable(v)
		end
	end
	for _, p in ipairs(M.TERRAIN_NEEDS) do
		if out[p] == "nil" then missing[#missing + 1] = p end
	end
	return out, callable, missing
end

M.TERRAIN_VIAS = { auto = true, update = true, gui = true }

-- args: rect = "x0,y0,x1,y1" (x0 < x1, y0 < y1, metres), and one of flat = z, slopeX = pct, slopeY = pct (with
-- base = the height at x0 / y0, the rectangle's west / south edge; pct > 0 rises toward x1 / y1); blend (metres,
-- default TERRAIN_BLEND, 0 = a sharp edge), dryRun, via (auto = gui, update, gui), inGame (outside the map editor:
-- only when asked for). -> the request, or nil and why
function M.terrainRequest(args)
	args = type(args) == "table" and args or {}
	if args.rect == nil then return nil, "give rect (x0,y0,x1,y1)" end
	local rc, err = M.numberList(args.rect, 4)
	if not rc then return nil, "rect: " .. err end
	if #rc ~= 4 then return nil, "rect needs x0,y0,x1,y1" end
	local L = M.BUILD_LIMITS.xy
	for i = 1, 4 do if math.abs(rc[i]) > L then return nil, "rect: x and y must be within " .. L end end
	local x0, y0, x1, y1 = rc[1], rc[2], rc[3], rc[4]
	if not (x1 > x0 and y1 > y0) then return nil, "rect: x0 < x1 and y0 < y1" end
	local S = M.TERRAIN_MAX_SIDE
	if x1 - x0 > S or y1 - y0 > S then
		return nil, string.format("rect: %g x %g m, at most %d m per side", x1 - x0, y1 - y0, S)
	end
	local given = {}
	for _, k in ipairs({ "flat", "slopeX", "slopeY" }) do if args[k] ~= nil then given[#given + 1] = k end end
	if #given ~= 1 then return nil, "give one of flat (a height), slopeX or slopeY (a percentage, with base)" end
	local r = { rect = { x0 = x0, y0 = y0, x1 = x1, y1 = y1 }, mode = given[1], dryRun = args.dryRun == true }
	local v = tonumber(args[r.mode])
	if not finite(v) then return nil, r.mode .. " must be a finite number" end
	if r.mode == "flat" then
		if args.base ~= nil then return nil, "flat is the height itself: no base" end
		r.z = v
	else
		if math.abs(v) > M.TERRAIN_MAX_PCT then return nil, r.mode .. ": at most " .. M.TERRAIN_MAX_PCT .. " %" end
		local b = tonumber(args.base)
		if not finite(b) then return nil, "give base (the height at the rectangle's " .. (r.mode == "slopeX" and "x0" or "y0") .. " edge)" end
		r.pct, r.base = v, b
	end
	local blend = args.blend
	-- not given: TERRAIN_BLEND, or a quarter of the shorter side on a small rectangle
	if blend == nil then blend = math.min(M.TERRAIN_BLEND, math.min(x1 - x0, y1 - y0) / 4) end
	blend = tonumber(blend)
	if not finite(blend) or blend < 0 then return nil, "blend must be a number of metres >= 0" end
	if 2 * blend > math.min(x1 - x0, y1 - y0) then
		return nil, string.format("blend %g m is more than half the rectangle's shorter side", blend)
	end
	r.blend = blend
	local via = args.via == nil and "auto" or args.via
	if not M.TERRAIN_VIAS[via] then return nil, "via must be auto, update or gui" end
	r.via = via
	if args.inGame ~= nil and type(args.inGame) ~= "boolean" then return nil, "inGame must be true or false" end
	r.inGame = args.inGame == true
	local lo, hi = M.terrainRange(r)
	local H = M.TERRAIN_HEIGHTS
	if lo < H[1] or hi > H[2] then
		return nil, string.format("the heights asked for run %g .. %g m; the engine's range is kept to %g .. %g m",
			lo, hi, H[1], H[2])
	end
	return r
end

-- the height asked for at x, y (before the blend)
function M.terrainTarget(r, x, y)
	if r.mode == "flat" then return r.z end
	if r.mode == "slopeX" then return r.base + r.pct / 100 * (x - r.rect.x0) end
	return r.base + r.pct / 100 * (y - r.rect.y0)
end

-- the lowest and highest height asked for in the rectangle (a plane: at its corners)
function M.terrainRange(r)
	local c = r.rect
	local lo, hi = math.huge, -math.huge
	for _, p in ipairs({ { c.x0, c.y0 }, { c.x1, c.y0 }, { c.x0, c.y1 }, { c.x1, c.y1 } }) do
		local h = M.terrainTarget(r, p[1], p[2])
		if h < lo then lo = h end
		if h > hi then hi = h end
	end
	return lo, hi
end

-- how much of the new height a point takes: 0 on the rectangle's edge (so the edge stays as it is, and the land
-- outside meets it without a step), 1 from blend metres inside it on; a sharp edge (blend 0) is 1 everywhere
function M.terrainWeight(r, x, y)
	if r.blend <= 0 then return 1 end
	local c = r.rect
	local d = math.min(x - c.x0, c.x1 - x, y - c.y0, c.y1 - y)
	if d <= 0 then return 0 end
	return math.min(1, d / r.blend)
end

-- the map's grid: info = { minX, minY, maxX, maxY (the terrain's bounding box), step, w, h (points per row and
-- column) }. -> the grid points inside the rectangle { i0, i1, j0, j1, nx, ny, points, x0, y0, x1, y1 (the first
-- and last points' positions) }, or nil and why (the rectangle off the map, no point in it)
function M.terrainGrid(r, info)
	local c = r.rect
	local eps = 1e-6
	if c.x0 < info.minX - eps or c.y0 < info.minY - eps or c.x1 > info.maxX + eps or c.y1 > info.maxY + eps then
		return nil, string.format("rect is not inside the map (%g,%g .. %g,%g)", info.minX, info.minY, info.maxX, info.maxY)
	end
	local s = info.step
	local i0, i1 = math.ceil((c.x0 - info.minX) / s - eps), math.floor((c.x1 - info.minX) / s + eps)
	local j0, j1 = math.ceil((c.y0 - info.minY) / s - eps), math.floor((c.y1 - info.minY) / s + eps)
	i0, j0 = math.max(i0, 0), math.max(j0, 0)
	i1, j1 = math.min(i1, info.w - 1), math.min(j1, info.h - 1)
	if i1 < i0 or j1 < j0 then return nil, "no grid point of the map (every " .. s .. " m) lies in rect" end
	local nx, ny = i1 - i0 + 1, j1 - j0 + 1
	return { i0 = i0, i1 = i1, j0 = j0, j1 = j1, nx = nx, ny = ny, points = nx * ny, step = s,
		x0 = info.minX + i0 * s, y0 = info.minY + j0 * s, x1 = info.minX + i1 * s, y1 = info.minY + j1 * s }
end

-- the new heights written into heights (the copied table, in place) at the grid's points. -> { changed (points
-- that moved more than 1 mm), before = { min, max }, written = { min, max } }
function M.terrainFill(heights, grid, r, info)
	local s, w = info.step, info.w
	local changed = 0
	local bLo, bHi, wLo, wHi = math.huge, -math.huge, math.huge, -math.huge
	for j = grid.j0, grid.j1 do
		local y = info.minY + j * s
		local row = j * w + 1
		for i = grid.i0, grid.i1 do
			local x = info.minX + i * s
			local k = row + i
			local old = heights[k]
			local t = M.terrainWeight(r, x, y)
			local new = old + (M.terrainTarget(r, x, y) - old) * t
			heights[k] = new
			if math.abs(new - old) > 0.001 then changed = changed + 1 end
			if old < bLo then bLo = old end
			if old > bHi then bHi = old end
			if new < wLo then wLo = new end
			if new > wHi then wHi = new end
		end
	end
	return { changed = changed, before = { min = bLo, max = bHi }, written = { min = wLo, max = wHi } }
end

-- points to read back after the replacement (getHeightAt): the middle and the corners of the part that takes the
-- full new height (blend metres in from the edge), each on a grid point; expected = what the table holds there.
-- -> a list of { x, y, expected }
function M.terrainSamples(heights, grid, r, info)
	local s, c = info.step, r.rect
	local function snapI(x) return math.max(grid.i0, math.min(grid.i1, math.floor((x - info.minX) / s + 0.5))) end
	local function snapJ(y) return math.max(grid.j0, math.min(grid.j1, math.floor((y - info.minY) / s + 0.5))) end
	local b = r.blend
	local xs = { (c.x0 + c.x1) / 2, c.x0 + b, c.x1 - b, c.x0 + b, c.x1 - b }
	local ys = { (c.y0 + c.y1) / 2, c.y0 + b, c.y0 + b, c.y1 - b, c.y1 - b }
	local out, seen = {}, {}
	for n = 1, #xs do
		local i, j = snapI(xs[n]), snapJ(ys[n])
		local k = j * info.w + i + 1
		if not seen[k] then
			seen[k] = true
			out[#out + 1] = { x = info.minX + i * s, y = info.minY + j * s, expected = heights[k] }
		end
	end
	return out
end

-- the terrain requests the guiUpdate script hands the speed control (the gui way): { { id, kind = "probe" } } to look
-- at the functions there, or { { id, kind = "apply", args = <terrainRequest's args> } }; checked again here,
-- malformed ones left out
function M.terrainRequests(list)
	local out = {}
	if type(list) ~= "table" then return out end
	for _, r in ipairs(list) do
		local id = type(r) == "table" and tonumber(r.id)
		if id and r.kind == "probe" then
			out[#out + 1] = { id = id, kind = "probe" }
		elseif id and r.kind == "apply" and type(r.args) == "table" and M.terrainRequest(r.args) then
			out[#out + 1] = { id = id, kind = "apply", args = r.args }
		end
	end
	return out
end

-- the number of heightmap points of a map whose terrain's bounding box is box ({ min = { x, y }, max = { x, y } }).
-- -> n, or nil when the box cannot be read
function M.terrainMapPoints(box)
	local lo, hi = type(box) == "table" and box.min, type(box) == "table" and box.max
	local x0, y0 = tonumber(lo and lo.x), tonumber(lo and lo.y)
	local x1, y1 = tonumber(hi and hi.x), tonumber(hi and hi.y)
	if not (x0 and y0 and x1 and y1) or x1 < x0 or y1 < y0 then return nil end
	local s = M.TERRAIN_STEP
	return (math.floor((x1 - x0) / s + 0.5) + 1) * (math.floor((y1 - y0) / s + 0.5) + 1)
end

---------------------------------------------------------------------------------------------------------------------
-- town: one town put on the map, as the map editor's towns window and import do (map_editor.tl makeTowns):
-- api.engine.mapgen.createTowns(seed, { GameMap.Town }) makes the proposal (TownInfo: initialLandUseCapacities and
-- the streets' angle the engine picks for the place), api.cmd.makeTownCreateCmd(result.toAdd) builds it. The
-- town's first cargo needs are handed over twice: as GameMap.Town.landUse2CargoNeeds (category names per land
-- use, as the base import and Advanced Town Placement pass them) and, when the new town does not show them,
-- api.cmd.makeTownUpdateCargoNeedsCmd with cargo type ids per district (as Real World Map Importer does: a town
-- made by a script gets no first demand from the game, and without one it never asks for goods).

M.TOWN_SIZE = { 0.1, 2.5 } -- sizeFactors (each district): the import's default is 1; ATP uses 0.34 .. 2.3, RWMI 0.4 .. 2.2
M.TOWN_MAX_CAPACITY = 1000 -- the average initial capacity per district, when given (ATP: 220 * its size factor, up to ~500)
M.TOWN_NAME_MAX = 64
M.TOWN_MAX_NEEDS = 3 -- categories per land use
M.TOWN_LAND_USES = { "res", "com", "ind" } -- in the engine's district order (residential, commercial, industrial)
M.TOWN_LAND_USE_TYPE = { res = "RESIDENTIAL", com = "COMMERCIAL", ind = "INDUSTRIAL" }
-- what the work needs where it runs (nil is missing; see terrainFunctions on callable tables)
M.TOWN_NEEDS = { "api.engine.mapgen.createTowns", "api.type.Map.Town.new", "api.cmd.makeTownCreateCmd",
	"api.cmd.sendCommand", "api.type.Vec2f.new" }
-- also reported: the needs command, sent from the guiUpdate state after the town is made (without it the town may
-- have no first needs), and the map check
M.TOWN_LOOKS = { "api.cmd.makeTownUpdateCargoNeedsCmd", "api.engine.terrain.isValidCoordinate" }
M.TOWN_VIAS = M.TERRAIN_VIAS

-- the needs as given: nil = auto (the economy's lowest tier, one for the shops and one for the industry, as ATP),
-- false or "none" = none, a table { res = { "fish" }, com = ..., ind = ... } or a text "com:fish,ind:planks"
-- (land use : category, comma separated). -> "auto" | "none" | { res = {...}, com = {...}, ind = {...} }, or nil
-- and why
function M.townNeedsArg(v)
	if v == nil or v == "auto" then return "auto" end
	if v == false or v == "none" then return "none" end
	local out, n = { res = {}, com = {}, ind = {} }, 0
	local function add(lu, cat)
		lu = tostring(lu):lower()
		if out[lu] == nil then return "needs: the land use must be res, com or ind (not " .. lu .. ")" end
		if type(cat) ~= "string" or not cat:match("^[%w_]+$") then
			return "needs: a category is a name such as fish or planks (not " .. tostring(cat) .. ")"
		end
		for _, c in ipairs(out[lu]) do if c == cat then return nil end end
		if #out[lu] >= M.TOWN_MAX_NEEDS then return "needs: at most " .. M.TOWN_MAX_NEEDS .. " per land use" end
		table.insert(out[lu], cat)
		n = n + 1
	end
	if type(v) == "string" then
		for part in (v .. ","):gmatch("([^,]*),") do
			local lu, cat = part:match("^%s*(%a+)%s*:%s*([^%s]+)%s*$")
			if not lu then return nil, "needs: give land use:category, comma separated (com:fish,ind:planks)" end
			local err = add(lu, cat)
			if err then return nil, err end
		end
	elseif type(v) == "table" then
		for k, list in pairs(v) do
			if type(list) ~= "table" then return nil, "needs." .. tostring(k) .. ": a list of category names" end
			for _, cat in ipairs(list) do
				local err = add(k, cat)
				if err then return nil, err end
			end
		end
	else
		return nil, "needs: auto, none, a text com:fish,ind:planks or a table"
	end
	if n == 0 then return nil, "needs: none given (for none write none)" end
	return out
end

-- args: at = "x,y" or a list (metres), name, size (each district's size factor, default 1), capacity (the
-- average initial capacity per district; none: the engine's for the place), needs (townNeedsArg), dryRun, via (auto
-- = gui, update, gui), inGame (outside the map editor: only when asked for). -> the request, or nil and why
function M.townRequest(args)
	args = type(args) == "table" and args or {}
	if args.at == nil then return nil, "give at (x,y in metres)" end
	local p, err = M.numberList(args.at, 2)
	if not p then return nil, "at: " .. err end
	if #p ~= 2 or not finite(p[1]) or not finite(p[2]) then return nil, "at needs x,y (finite numbers)" end
	local L = M.BUILD_LIMITS.xy
	if math.abs(p[1]) > L or math.abs(p[2]) > L then return nil, "at: x and y must be within " .. L end
	local name = type(args.name) == "string" and args.name:match("^%s*(.-)%s*$") or ""
	if name == "" then return nil, "give name (the town's name)" end
	if #name > M.TOWN_NAME_MAX then return nil, "name: at most " .. M.TOWN_NAME_MAX .. " bytes" end
	local r = { at = { x = p[1], y = p[2] }, name = name, dryRun = args.dryRun == true }
	local size = args.size == nil and 1 or tonumber(args.size)
	if not finite(size) or size < M.TOWN_SIZE[1] or size > M.TOWN_SIZE[2] then
		return nil, string.format("size must be a number from %g to %g (the size factor; 1 as the base import)", M.TOWN_SIZE[1], M.TOWN_SIZE[2])
	end
	r.size = size
	if args.capacity ~= nil then
		local c = tonumber(args.capacity)
		if not finite(c) or c < 1 or c > M.TOWN_MAX_CAPACITY or c ~= math.floor(c) then
			return nil, "capacity must be a whole number from 1 to " .. M.TOWN_MAX_CAPACITY
		end
		r.capacity = c
	end
	local needs, nerr = M.townNeedsArg(args.needs)
	if not needs then return nil, nerr end
	r.needs = needs
	local via = args.via == nil and "auto" or args.via
	if not M.TOWN_VIAS[via] then return nil, "via must be auto, update or gui" end
	r.via = via
	if args.inGame ~= nil and type(args.inGame) ~= "boolean" then return nil, "inGame must be true or false" end
	r.inGame = args.inGame == true
	return r
end

-- the economy's cargo categories ({ [name] = { tier, landUses } }, landUses as LandUseType values or names) and the
-- cargo types ({ [id] = category }) -> the needs per land use: { res, com, ind = { names } } and the cargo type
-- ids per district { { res ids }, { com ids }, { ind ids } } (makeTownUpdateCargoNeedsCmd's form), or nil and why.
-- want: townNeedsArg's. landUseType: { RESIDENTIAL = 0, ... } (the engine's enum).
function M.townNeedsPlan(want, categories, cargoCategory, landUseType)
	local names = { res = {}, com = {}, ind = {} }
	local ids = { {}, {}, {} }
	if want == "none" then return names, ids end
	local idOf = {}
	for id, cat in pairs(cargoCategory or {}) do
		id = tonumber(id)
		if id and type(cat) == "string" and cat ~= "" and (idOf[cat] == nil or id < idOf[cat]) then idOf[cat] = id end
	end
	local luOf = {}
	for _, k in ipairs(M.TOWN_LAND_USES) do
		local v = landUseType and landUseType[M.TOWN_LAND_USE_TYPE[k]]
		if v ~= nil then luOf[tostring(v)] = k end
		luOf[M.TOWN_LAND_USE_TYPE[k]] = k
	end
	-- a category's land uses (as keys of names)
	local function usesOf(c)
		local out = {}
		for _, v in ipairs(type(c) == "table" and type(c.landUses) == "table" and c.landUses or {}) do
			local k = luOf[tostring(v)] or luOf[tostring(v):upper()]
			if k then out[k] = true end
		end
		return out
	end
	if want == "auto" then
		-- one for the shops and one for the industry, the first of the lowest tier by name (ATP picks one of each at
		-- random; here the same every time)
		local pools = { com = {}, ind = {} }
		for cat, c in pairs(categories or {}) do
			if type(c) == "table" and tonumber(c.tier) == 0 and idOf[cat] then
				for k in pairs(usesOf(c)) do if pools[k] then table.insert(pools[k], cat) end end
			end
		end
		for k, list in pairs(pools) do
			table.sort(list)
			if list[1] then names[k] = { list[1] } end
		end
	else
		for _, k in ipairs(M.TOWN_LAND_USES) do
			for _, cat in ipairs(want[k] or {}) do
				local c = categories and categories[cat]
				if c == nil then
					local known = {}
					for name in pairs(categories or {}) do known[#known + 1] = name end
					table.sort(known)
					return nil, string.format("needs: no cargo category %q in this game's economy (%s)", cat, table.concat(known, ", "))
				end
				if not idOf[cat] then return nil, string.format("needs: no cargo type of category %q", cat) end
				table.insert(names[k], cat)
			end
		end
	end
	for i, k in ipairs(M.TOWN_LAND_USES) do
		for _, cat in ipairs(names[k]) do table.insert(ids[i], idOf[cat]) end
	end
	return names, ids
end

-- a town's cargo needs as the TOWN component holds them (per district a list of { id, weight } pairs, or ids)
-- -> { { ids }, { ids }, { ids } }
function M.townNeedIds(cargoNeeds)
	local out = { {}, {}, {} }
	for k = 1, 3 do
		local list = M.at(cargoNeeds, k)
		local n = M.size(list) or 0
		for i = 1, n do
			local v = M.at(list, i)
			local id = tonumber(v) or tonumber(M.at(v, 1))
			if id then table.insert(out[k], id) end
		end
	end
	return out
end

-- the ids as whole numbers where the Lua has them (the GUI save data may hand them back as floats; the command takes
-- CargoTypeIds) -> { { ids }, { ids }, { ids } }
function M.townIntIds(ids)
	local out = {}
	for k = 1, 3 do
		out[k] = {}
		for _, id in ipairs((ids or {})[k] or {}) do
			out[k][#out[k] + 1] = math.tointeger and math.tointeger(id) or id
		end
	end
	return out
end

-- does have hold every id of want, per district
function M.townNeedsMet(have, want)
	for k = 1, 3 do
		local set = {}
		for _, id in ipairs((have or {})[k] or {}) do set[id] = true end
		for _, id in ipairs((want or {})[k] or {}) do if not set[id] then return false end end
	end
	return true
end

-- the engine's initial capacities scaled to an average of capacity per district, its districts' proportions kept
-- (as ATP rescales createTowns' proposal). -> the list, or nil when the engine's add up to nothing
function M.townScaledCapacities(caps, capacity)
	local total = 0
	for k = 1, 3 do total = total + (tonumber(caps[k]) or 0) end
	if total <= 0 then return nil end
	local avg = total / 3
	local out = {}
	for k = 1, 3 do out[k] = math.floor(capacity * (tonumber(caps[k]) or 0) / avg + 0.5) end
	return out
end

-- the town requests the guiUpdate script hands the speed control (the gui way): { { id, kind = "apply", args,
-- propose } }; checked again here, malformed ones left out
function M.townRequests(list)
	local out = {}
	if type(list) ~= "table" then return out end
	for _, r in ipairs(list) do
		local id = type(r) == "table" and tonumber(r.id)
		if id and r.kind == "apply" and type(r.args) == "table" and M.townRequest(r.args) then
			out[#out + 1] = { id = id, kind = "apply", args = r.args, propose = r.propose == true }
		end
	end
	return out
end

-- the official mods (Urban Games' vehicle packs on mod.io, ug_*): a map editor started by newgame --editor takes
-- these and the probe, not the running game's (a map keeps its mods)
M.OFFICIAL_PREFIX = "ug_"
function M.officialMods(installed)
	local out = {}
	for _, n in ipairs(installed or {}) do
		if type(n) == "string" and n:sub(1, #M.OFFICIAL_PREFIX) == M.OFFICIAL_PREFIX then out[#out + 1] = n end
	end
	table.sort(out)
	return out
end
-- the official mods that are in the game's list (after --remove): what newgame's answer names (plan.officialMods)
function M.officialIn(official, mods)
	local inList, out = {}, {}
	for _, m in ipairs(mods or {}) do inList[m] = true end
	for _, m in ipairs(official or {}) do if inList[m] then out[#out + 1] = m end end
	return out
end

-- the values a construction's own params start with, as the base's construction menu picks them
-- (construction.tl getParamDefaultValue: numbers[defaultIndex], or defaultIndex when there are no numbers).
-- descParams: the desc's params as plain tables { key, numbers, defaultIndex }.
function M.buildDefaults(descParams)
	local out = {}
	for _, p in ipairs(descParams or {}) do
		local key = type(p) == "table" and p.key
		if type(key) == "string" and key ~= "" then
			local di = tonumber(p.defaultIndex) or 0
			local numbers = type(p.numbers) == "table" and p.numbers or {}
			local v = tonumber(numbers[di])
			if v == nil then v = di end
			out[key] = v
		end
	end
	return out
end

-- the params sent: the defaults, then the request's own on top, the seed when the request has none
-- (constructions that use randomness ask for one: a mod's pier asserts it, nova auto_piers batch.lua), and the
-- probe's mark, which stays in the construction's params (a key its updateFn does not know: nova's piers carry one
-- of their own the same way, batch.lua nova_sert_vss_auto) and tells build remove, after a load, that the probe
-- built it
M.BUILD_MARK = "remote_probe_build"
function M.buildParams(defaults, given, seed)
	local out = {}
	for k, v in pairs(defaults or {}) do out[k] = v end
	for k, v in pairs(given or {}) do out[k] = v end
	if out.seed == nil then out.seed = seed end
	out[M.BUILD_MARK] = 1
	return out
end

-- the resName as given, and the spellings it may also go by: without the file's ".lua", and a base game name
-- with the "::/" the base's own names carry (street templates: "::/infrastructure/...")
function M.buildResCandidates(res)
	local out, seen = {}, {}
	local function add(s) if s and s ~= "" and not seen[s] then seen[s] = true; out[#out + 1] = s end end
	add(res)
	local bare = res:gsub("%.lua$", "")
	add(bare)
	if not bare:find("::", 1, true) then
		local rel = bare:gsub("^/+", "")
		add("::/" .. rel)
	end
	return out
end

-- May build remove take this construction away? Only what the probe built:
--   rec (what this load of the probe built under that id: { res, x, y }): the same file at the same place (an id
--   the engine gave again to something else after ours went, by hand or unseen, is not ours);
--   or, after a load, its name starts with BUILD_NAME_PREFIX and its params carry the probe's mark.
-- con: what the engine has under the id now: { fileName, x, y, name, marked }. -> true, or false and why
M.BUILD_SAME_PLACE_M = 1
function M.buildRemovable(rec, con)
	if type(con) ~= "table" or type(con.fileName) ~= "string" then return false, "no construction" end
	if type(rec) == "table" and rec.res == con.fileName and tonumber(con.x) and tonumber(con.y)
		and math.abs(con.x - rec.x) <= M.BUILD_SAME_PLACE_M and math.abs(con.y - rec.y) <= M.BUILD_SAME_PLACE_M then
		return true
	end
	if con.marked and type(con.name) == "string" and con.name:sub(1, #M.BUILD_NAME_PREFIX) == M.BUILD_NAME_PREFIX then
		return true
	end
	if type(rec) == "table" then
		return false, "not what the probe built under this id (another file or place now: the id may have been given again)"
	end
	return false, "not built by the probe (no " .. M.BUILD_NAME_PREFIX .. " name with the probe's mark in its params)"
end

---------------------------------------------------------------------------------------------------------------------
-- vehicles: buy, duplicate, replace, sell (remote_vehicles.lua does the game side)

-- gui: through the base's vehicle_react_util.HandleVehicleChanges, as the vehicle store and the clone button do
-- (it stamps purchaseTime on new parts); cmd: the engine commands alone, to see what the engine does without it
M.VEHICLE_VIAS = { gui = true, cmd = true }
M.MAX_BUY_COUNT = 20

local function entityArg(v)
	local n = tonumber(v)
	if n == nil or n ~= math.floor(n) or n < 0 then return nil end
	return n
end

-- a model argument that names a multiple unit (a .mu.lua file, as the store's "multiple unit" rows; .mu also, as
-- the game may name them without .lua): bought as the train it lists, not as one model
M.MU_SUFFIX = ".mu.lua"
function M.isMuName(q)
	if type(q) ~= "string" then return false end
	local l = q:lower()
	return (#l > #M.MU_SUFFIX and l:sub(-#M.MU_SUFFIX) == M.MU_SUFFIX) or (#l > 3 and l:sub(-3) == ".mu")
end

-- a multiple unit's name as compared: any case, the folder left out, and .mu.lua or .mu off the end
-- ("vehicle/train/shinkansen_0s/Shinkansen_0s.MU.lua" -> "shinkansen_0s")
function M.muKey(name)
	local n = tostring(name or ""):lower():gsub("\\", "/")
	n = n:match("([^/]*)$") or n
	n = n:gsub("%.mu%.lua$", ""):gsub("%.mu$", "")
	return n
end

-- the multiple units from api.res.multipleUnitRep.getAll() ({ [id] = name }, type.d.tl): { id, value (getAll's
-- value, when a name), getName (getName(id), when a name), name (getName's, else the value: the store goes by
-- getName, vehicle_store_window.tl), names (both, to match against) }, sorted by id. A unit with neither is left
-- out. Second result: why the walk stopped, when pairs could not go through (the list is then what came before).
-- 2026-11-23 in game a lookup by getName's name alone matched nothing: it is not known which form either has.
function M.muListFrom(all, getName)
	local list = {}
	if all == nil then return list end
	local ok, err = pcall(function()
		for id, v in pairs(all) do
			local value = type(v) == "string" and v ~= "" and v or nil
			local byName
			if getName then
				local okN, n = pcall(getName, id)
				if okN and type(n) == "string" and n ~= "" then byName = n end
			end
			local names = {}
			if byName then names[#names + 1] = byName end
			if value and value ~= byName then names[#names + 1] = value end
			if #names > 0 and tonumber(id) then
				list[#list + 1] = { id = tonumber(id), value = value, getName = byName, name = names[1], names = names }
			end
		end
	end)
	table.sort(list, function(x, y) return x.id < y.id end)
	if not ok then return list, string.format("the walk of getAll() stopped after %d: %s", #list, tostring(err)) end
	return list
end

-- list (muListFrom) against query: the whole name (any case), then the key (muKey: file name without .mu.lua /
-- .mu), then a unique part of the key. No hit: why, with what was there to match, so the next try can do better:
-- how many there are (and notes, e.g. that the visible list was empty), the names holding a piece of the query
-- (its parts between _ - . and spaces, 3 letters or more), and the first 5.
function M.matchMu(list, query, notes)
	if type(query) ~= "string" or query == "" then return nil, "give the multiple unit" end
	local q, k = query:lower(), M.muKey(query)
	local exact, key, partial = {}, {}, {}
	for _, m in ipairs(list or {}) do
		-- the best of its names counts (getName's and getAll's value may differ in form)
		local best = 0
		for _, name in ipairs(m.names or { m.name }) do
			local n = tostring(name):lower():gsub("\\", "/")
			local mk = M.muKey(name)
			if n == q then best = math.max(best, 3)
			elseif k ~= "" and mk == k then best = math.max(best, 2)
			elseif k ~= "" and mk:find(k, 1, true) then best = math.max(best, 1) end
		end
		if best == 3 then exact[#exact + 1] = m
		elseif best == 2 then key[#key + 1] = m
		elseif best == 1 then partial[#partial + 1] = m end
	end
	local hits = #exact > 0 and exact or (#key > 0 and key or partial)
	if #hits == 1 then return hits[1] end
	local function names(t, n)
		local out = {}
		for i = 1, math.min(#t, n) do out[#out + 1] = string.format("%s (%s)", tostring(t[i].name), tostring(t[i].id)) end
		return table.concat(out, ", ") .. (#t > n and ", ..." or "")
	end
	if #hits > 1 then
		table.sort(hits, function(a, b) return tostring(a.name) < tostring(b.name) end)
		return nil, string.format("%d multiple units match %q: %s", #hits, query, names(hits, 10))
	end
	list = list or {}
	local near, seen = {}, {}
	for piece in k:gmatch("[^_%-%.%s]+") do
		if #piece >= 3 then
			for _, m in ipairs(list) do
				for _, name in ipairs(m.names or { m.name }) do
					if not seen[m] and tostring(name):lower():find(piece, 1, true) then
						seen[m] = true
						near[#near + 1] = m
					end
				end
			end
		end
	end
	local msg = string.format("no multiple unit matches %q (%d multiple units listed%s)", query, #list,
		(notes and notes ~= "") and ("; " .. notes) or "")
	if #near > 0 then msg = msg .. "; names with a piece of it: " .. names(near, 10) end
	if #list > 0 then msg = msg .. "; the first ones: " .. names(list, 5) end
	return nil, msg
end

M.MAX_PARTS = 100 -- parts in one --parts train at most (a long freight train is some 40; more is a typo)

-- the --parts text ("4240,4396,4396" or a list of ids and names) as a list of queries, or nil and why. Spaces
-- around an element go; an empty element is refused rather than skipped ("A,,B" is a slip, not a 2-part train).
function M.partsList(parts)
	local items = {}
	if type(parts) == "string" then
		if parts:match("^%s*$") then return nil, "parts is empty: give the parts in order, A,B,C (ids or parts of file names)" end
		for piece in (parts .. ","):gmatch("([^,]*),") do items[#items + 1] = piece end
	elseif type(parts) == "table" then
		for _, p in ipairs(parts) do items[#items + 1] = p end
		if #items == 0 then return nil, "parts is empty: give the parts in order, A,B,C (ids or parts of file names)" end
	else
		return nil, "parts must be a list (A,B,C)"
	end
	if #items > M.MAX_PARTS then return nil, string.format("%d parts; at most %d in one train", #items, M.MAX_PARTS) end
	local out = {}
	for i, p in ipairs(items) do
		if type(p) == "number" then p = string.format("%d", p) end
		p = type(p) == "string" and p:match("^%s*(.-)%s*$") or nil
		if p == nil or p == "" then return nil, string.format("part %d of the parts is empty", i) end
		if M.isMuName(p) then
			return nil, string.format("part %d (%s) is a multiple unit (.mu.lua): buy it with --model, not inside --parts", i, p)
		end
		out[i] = p
	end
	return out
end

-- cmd: buy, duplicate, replace or sell. Returns { via, count, depot, line, vehicle, model, mu, parts } (model: the
-- query as given, matched later against the model list, or the multiple unit list when mu is true; parts, for buy
-- instead of model: the queries of a train's parts in order) or nil and why.
function M.vehicleArgs(cmd, args)
	args = type(args) == "table" and args or {}
	local out = { via = args.via == nil and "gui" or args.via }
	if not M.VEHICLE_VIAS[out.via] then return nil, "via must be gui or cmd" end
	for _, k in ipairs({ "depot", "line", "vehicle" }) do
		if args[k] ~= nil then
			out[k] = entityArg(args[k])
			if out[k] == nil then return nil, k .. " must be an entity id (a whole number >= 0)" end
		end
	end
	if cmd == "buy" and args.parts ~= nil then
		-- a train put together part by part, as the store's cart does it
		if args.model ~= nil then return nil, "give the model or the parts, not both" end
		-- the cmd way sends purchaseTime 0 (wrong prices), and a train of parts by hand has never been sent through it
		if out.via ~= "gui" then return nil, "a train of parts is bought via gui only" end
		local parts, why = M.partsList(args.parts)
		if not parts then return nil, why end
		out.parts = parts
	elseif cmd == "buy" or cmd == "replace" then
		local m = args.model
		if type(m) == "number" then m = string.format("%d", m) end
		if type(m) ~= "string" or m == "" then
			return nil, "give the model (its id, or a part of its file name)" .. (cmd == "buy" and ", or the parts" or "")
		end
		out.model = m
		if M.isMuName(m) then
			-- only the store's way is built for a multiple unit: the cmd way sends purchaseTime 0 (wrong prices) and
			-- a train of parts by hand has never been sent through it
			if cmd == "replace" then return nil, "replace takes one model; a multiple unit (.mu.lua) can only be bought" end
			if out.via ~= "gui" then return nil, "a multiple unit (.mu.lua) is bought via gui only" end
			out.mu = true
		end
	end
	if cmd == "buy" then
		local n = args.count == nil and 1 or tonumber(args.count)
		if n == nil or n ~= math.floor(n) or n < 1 or n > M.MAX_BUY_COUNT then
			return nil, "count must be a whole number from 1 to " .. M.MAX_BUY_COUNT
		end
		out.count = n
		-- the store finds a depot for a new vehicle only when opened from a depot or a line; the probe has
		-- neither, so it asks (the depots command lists them)
		if out.depot == nil then return nil, "give the depot (the depots command lists them)" end
	elseif cmd == "duplicate" or cmd == "replace" or cmd == "sell" then
		if out.vehicle == nil then return nil, "give the vehicle (the vehicles command lists them)" end
	else
		return nil, "unknown vehicle command " .. tostring(cmd)
	end
	return out
end

-- list: { { id = n, name = "vehicle/bus/xx.mdl" } } of vehicle models. An id (as a number or digits) or an exact
-- name wins, then the exact file name without folder and extension, then a unique substring (any case).
-- what: the kind of thing in the messages (default "vehicle model"; "multiple unit" for the .mu.lua list)
function M.matchModel(list, query, what)
	what = what or "vehicle model"
	if type(query) == "number" then query = string.format("%d", query) end
	if type(query) ~= "string" or query == "" then return nil, "give the model" end
	local id = query:match("^%d+$") and tonumber(query)
	local q = query:lower()
	local exact, base, partial = {}, {}, {}
	for _, m in ipairs(list or {}) do
		local n = tostring(m.name or ""):lower()
		if (id and m.id == id) or n == q then exact[#exact + 1] = m
		elseif baseName(n) == q then base[#base + 1] = m
		elseif n:find(q, 1, true) then partial[#partial + 1] = m end
	end
	local hits = #exact > 0 and exact or (#base > 0 and base or partial)
	if #hits == 1 then return hits[1] end
	if #hits == 0 then return nil, string.format("no %s matches %q", what, query) end
	table.sort(hits, function(a, b) return tostring(a.name) < tostring(b.name) end)
	local names = {}
	for i = 1, math.min(#hits, 10) do names[#names + 1] = string.format("%s (%s)", tostring(hits[i].name), tostring(hits[i].id)) end
	return nil, string.format("%d %ss match %q: %s%s", #hits, what == "vehicle model" and "model" or what, query, table.concat(names, ", "), #hits > 10 and ", ..." or "")
end

-- what the operation cost: positive = paid, negative = earned (a sale). nil when a balance is unknown (the
-- engine returns nil for infinite money).
function M.spent(before, after)
	if type(before) ~= "number" or type(after) ~= "number" then return nil end
	return before - after
end

---------------------------------------------------------------------------------------------------------------------
-- models and vehicles --state (read only): the numbers a vehicle rebalance is measured by (ships, 2026-11-21:
-- price and running costs as the store reads them, speed, capacity per cargo type, loadSpeed; and, of a running
-- vehicle, what the engine holds about its stop, so a poll every few seconds can time how long it stays in port)

M.MODELS_LIMIT = 200
M.MODELS_MAX = 1000 -- details per answer at most: each reads a model's metadata and walks its cargo sets
M.MAX_VEHICLE_ENTITIES = 50

-- args: grep (a part of the file name or the shown name, any case; digits also match the id), carrier (ROAD, RAIL,
-- TRAM, AIR, WATER; any case), limit. Returns them or nil and why.
function M.modelsArgs(args)
	args = type(args) == "table" and args or {}
	local out = { limit = M.MODELS_LIMIT }
	if args.grep ~= nil then
		if type(args.grep) == "number" then args.grep = string.format("%d", args.grep) end
		if type(args.grep) ~= "string" or args.grep == "" then return nil, "grep must be a part of the name" end
		out.grep = args.grep:lower()
	end
	if args.carrier ~= nil then
		if type(args.carrier) ~= "string" or args.carrier == "" then return nil, "carrier must be a name (ROAD, RAIL, TRAM, AIR, WATER)" end
		out.carrier = args.carrier:upper()
	end
	-- mu: the multiple units instead (true, or a part of the name to keep)
	if args.mu ~= nil and args.mu ~= false then
		if args.mu ~= true and (type(args.mu) ~= "string" or args.mu == "") then
			return nil, "mu must be true or a part of the name"
		end
		out.mu = args.mu
		if out.carrier then return nil, "carrier does not go with mu (multiple units are trains)" end
		if out.grep then return nil, "grep does not go with mu (give the filter as mu)" end
	end
	if args.limit ~= nil then
		local n = tonumber(args.limit)
		if n == nil or n ~= math.floor(n) or n < 1 or n > M.MODELS_MAX then
			return nil, "limit must be a whole number from 1 to " .. M.MODELS_MAX
		end
		out.limit = n
	end
	return out
end

-- the vehicles command: line and limit as before (a limit that is no number is the default, as it always was),
-- and the new ones: entities (only these vehicles; one that is gone is listed under missing, not an error, so a
-- poll can see a ship sold or replaced), state (what the engine holds about the vehicle's stop and its money),
-- since (a game time: the vehicle's balance from then, with state), atTerminal (with state: only the vehicles
-- whose state is AT_TERMINAL). With line and entities both, a vehicle of the company on another line is left out
-- (neither listed nor missing). Returns them or nil and why.
function M.vehicleListArgs(args)
	args = type(args) == "table" and args or {}
	local out = { limit = tonumber(args.limit) or 200 }
	if args.line ~= nil then
		out.line = tonumber(args.line)
		if out.line == nil then return nil, "line must be an entity id" end
	end
	if args.entities ~= nil then
		if type(args.entities) ~= "table" then return nil, "entities must be a list of entity ids" end
		local list, seen = {}, {}
		for _, e in ipairs(args.entities) do
			local n = entityArg(e)
			if n == nil then return nil, "entities must be a list of entity ids (whole numbers >= 0)" end
			if not seen[n] then seen[n] = true; list[#list + 1] = n end -- one answer per vehicle
		end
		if #list == 0 then return nil, "entities must name at least one vehicle" end
		if #list > M.MAX_VEHICLE_ENTITIES then return nil, "at most " .. M.MAX_VEHICLE_ENTITIES .. " entities at once" end
		out.entities = list
	end
	if args.state ~= nil and type(args.state) ~= "boolean" then return nil, "state must be true or false" end
	out.state = args.state == true
	if args.since ~= nil then
		local n = tonumber(args.since)
		if n == nil or n < 0 then return nil, "since must be a game time (a number >= 0)" end
		if not out.state then return nil, "since goes with state" end
		out.since = math.floor(n) -- calculateBalance takes an integer game time
	end
	if args.atTerminal ~= nil and type(args.atTerminal) ~= "boolean" then return nil, "atTerminal must be true or false" end
	if args.atTerminal == true then
		if not out.state then return nil, "atTerminal goes with state" end
		out.atTerminal = true
	end
	return out
end

-- the capacity per cargo type as the vehicle store adds it up (vehicle_store_util.tl getVehicleCargoCapacities):
-- in each compartment the largest capacity a load config gives each cargo type (a compartment carries one of its
-- configs at a time), summed over the compartments; the total is the sum of each compartment's largest.
-- compartments: { { { capacity = n, cargoTypes = { id, ... } }, ... }, ... }. Returns { [id] = n }, total.
function M.storeCapacities(compartments)
	local per, total = {}, 0
	for _, comp in ipairs(compartments or {}) do
		local max = {}
		for _, lc in ipairs(comp or {}) do
			local cap = tonumber(lc.capacity) or 0
			for _, id in ipairs(lc.cargoTypes or {}) do max[id] = math.max(max[id] or 0, cap) end
		end
		local biggest = 0
		for id, cap in pairs(max) do
			per[id] = (per[id] or 0) + cap
			biggest = math.max(biggest, cap)
		end
		total = total + biggest
	end
	return per, total
end

-- the cargo ids of a cargo name map ({ [id] = name }), in order. Engine vectors per cargo type are read by these
-- (vector[id + 1], as the base reads loadSpeedModifiers and config.capacities, cargo_util.tl), never walked: an
-- id the engine does not know is its assertion.
function M.cargoIds(names)
	local ids = {}
	for id in pairs(names or {}) do if type(id) == "number" then ids[#ids + 1] = id end end
	table.sort(ids)
	return ids
end

-- the name of an engine enum value: names is the list to try, enum the table of values (api.type.enum.X).
-- Unknown: the value as text, so a new value shows up instead of vanishing.
function M.enumName(enum, names, v)
	if v == nil then return nil end
	for _, n in ipairs(names) do
		local ok, x = pcall(function() return enum[n] end)
		if ok and x ~= nil and x == v then return n end
	end
	return tostring(v)
end

-- money: args set (the balance to have) or add (to the balance). The amount is a whole number within what a
-- double holds exactly (the engine's llong is wider, but a Lua number past 2^53 is no longer exact).
M.MONEY_LIMIT = 2 ^ 53 - 1

local function moneyValue(v, name)
	local n = type(v) == "number" and v or (type(v) == "string" and tonumber(v) or nil)
	if n == nil or n ~= n then return nil, name .. " must be a number" end
	n = math.floor(n + 0.5) -- the base rounds the amount (game_bar.tl, math_util.round)
	if n > M.MONEY_LIMIT or n < -M.MONEY_LIMIT then return nil, name .. " is out of range (|n| <= 2^53-1)" end
	return n
end

-- Returns { set = n } or { add = n }, or nil and why.
function M.moneyArgs(args)
	args = type(args) == "table" and args or {}
	if (args.set ~= nil) == (args.add ~= nil) then return nil, "give exactly one of set and add" end
	local key = args.set ~= nil and "set" or "add"
	local n, err = moneyValue(args[key], key)
	if not n then return nil, err end
	return { [key] = n }
end

-- the journal amount that takes balance to the target: target - balance (set) or add, within the limit
function M.moneyAmount(a, balance)
	if type(balance) ~= "number" then return nil, "the balance is unknown or infinite (getPlayersBalance gave nil): nothing to change" end
	local amount = a.set ~= nil and (a.set - balance) or a.add
	if amount > M.MONEY_LIMIT or amount < -M.MONEY_LIMIT or balance + amount > M.MONEY_LIMIT or balance + amount < -M.MONEY_LIMIT then
		return nil, "the new balance would be out of range (|n| <= 2^53-1)"
	end
	return amount
end

---------------------------------------------------------------------------------------------------------------------
-- lines: create, update, delete (remote_lines.lua does the game side, line_configs.lua builds the Line)

M.LINE_ACTIONS = { create = true, update = true, delete = true }
M.MAX_LINE_STOPS = 50
M.MAX_NAME_LENGTH = 100

-- one stop as given: a station group or station entity id (a whole number, or digits), or a part of a station
-- group's name. Returns the number or the trimmed string, or nil and why.
local function stopToken(v, i)
	if type(v) == "number" then
		if v ~= math.floor(v) or v < 0 then return nil, string.format("stop %d must be an entity id or a name", i) end
		return v
	end
	if type(v) ~= "string" then return nil, string.format("stop %d must be an entity id or a name (got a %s)", i, type(v)) end
	local s = v:match("^%s*(.-)%s*$")
	if s == "" then return nil, string.format("stop %d is empty", i) end
	if s:match("^%d+$") then return tonumber(s) end
	return s
end

-- a whole number >= 0 (or digits): an index as the engine counts it (0-based), else nil
local function indexArg(v)
	if type(v) == "string" and v:match("^%s*%d+%s*$") then v = tonumber(v) end
	if type(v) ~= "number" or v ~= v or v < 0 or v ~= math.floor(v) or v > 1e6 then return nil end
	return v
end

-- the waiting modes of a stop (Line.Stop.loadMode), by the numbers the base's cargo filter window sets
-- (cargofilter_window.tl: initialSelected = loadMode + 1, setStopField("loadMode", index - 1)) in the order of the
-- LoadMode enum (engine.d.tl). LEGACY_UNLOAD_ONLY (3) is left out: the base window does not offer it, so what the
-- engine does with it on a new stop is unknown.
M.LOAD_MODES = { available = 0, any = 1, all = 2,
	load_if_available = 0, full_load_any = 1, full_load_all = 2 }
M.LOAD_MODE_NAMES = { [0] = "available", [1] = "any", [2] = "all" }

-- one load mode as given: a name above (any case) or 0..2. Returns the number, or nil and why.
local function loadModeArg(v, what)
	if type(v) == "number" and M.LOAD_MODE_NAMES[v] then return v end
	if type(v) == "string" then
		local n = M.LOAD_MODES[v:match("^%s*(.-)%s*$"):lower()]
		if n then return n end
		if v:match("^%s*%d+%s*$") and M.LOAD_MODE_NAMES[tonumber(v)] then return tonumber(v) end
	end
	return nil, what .. " must be available, any or all (or 0, 1, 2: LOAD_IF_AVAILABLE, FULL_LOAD_ANY, " ..
		"FULL_LOAD_ALL), got " .. (type(v) == "string" and string.format("%q", v) or "a " .. type(v))
end

-- one stop's forceUnload as given: true / false, 1 / 0 or "1" / "0" (the tool sends booleans). Returns the boolean,
-- or nil and why.
local function forceUnloadArg(v, i)
	if type(v) == "boolean" then return v end
	if v == 1 or v == "1" then return true end
	if v == 0 or v == "0" then return false end
	return nil, string.format("force unload %d must be 0 or 1 (true or false), got %s", i,
		type(v) == "string" and string.format("%q", v) or "a " .. type(v))
end

-- one stop's platform as given: { station, terminal } (0-based, as the lines command shows them), a terminal
-- number (station 0) or "station:terminal". Returns { station, terminal } or nil and why.
local function terminalArg(v, i)
	local st, te
	if type(v) == "table" then
		st, te = v.station == nil and 0 or indexArg(v.station), indexArg(v.terminal)
	elseif type(v) == "string" and v:find(":", 1, true) then
		local a, b = v:match("^%s*(%d+)%s*:%s*(%d+)%s*$")
		st, te = indexArg(a), indexArg(b)
	else
		st, te = 0, indexArg(v)
	end
	if st == nil or te == nil then
		return nil, string.format("terminal %d must be a terminal number or station:terminal (whole numbers >= 0, " ..
			"0-based as the lines and stations commands show them)", i)
	end
	return { station = st, terminal = te }
end

-- a list as Lua holds one: keys 1..n and nothing else
local function isList(t)
	if type(t) ~= "table" then return false end
	local n = #t
	for k in pairs(t) do
		if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then return false end
	end
	return true
end

-- args: action, via, line, stops (a list), name, cargo, sellVehicles, terminals (one per stop), loadModes (one per
-- stop, or one for every stop), forceUnload (one per stop: Line.Stop.stopConfig.forceUnload). Returns { action,
-- via, line, stops, name, cargo, sellVehicles, terminals, loadModes (a list) or loadModeAll (a number),
-- forceUnload (a list of booleans) } or nil and why. A line needs two stops: the base makes a one-stop
-- line only on the way to the second click, and nothing runs on it.
-- terminals go for every stop or for none: when one stop has no platform the base's autoAssignTerminals takes the
-- engine's assignment for every stop (allowing changes), so the platforms given to the others would not hold.
function M.lineArgs(args)
	args = type(args) == "table" and args or {}
	if not M.LINE_ACTIONS[args.action] then return nil, "action must be create, update or delete" end
	local out = { action = args.action, via = args.via == nil and "gui" or args.via, sellVehicles = args.sellVehicles == true }
	if not M.VEHICLE_VIAS[out.via] then return nil, "via must be gui or cmd" end
	if args.line ~= nil then
		out.line = entityArg(args.line)
		if out.line == nil then return nil, "line must be an entity id (a whole number >= 0)" end
	end
	if args.name ~= nil then
		if type(args.name) ~= "string" or args.name:match("^%s*$") then return nil, "name must be a non-empty string" end
		if #args.name > M.MAX_NAME_LENGTH then return nil, "name is longer than " .. M.MAX_NAME_LENGTH .. " bytes" end
		out.name = args.name
	end
	if args.cargo ~= nil then
		local c = args.cargo
		if type(c) == "number" then c = string.format("%d", c) end
		if type(c) ~= "string" or c == "" then return nil, "cargo must be a cargo type's id or name" end
		out.cargo = c
	end
	if args.stops ~= nil then
		if type(args.stops) ~= "table" then return nil, "stops must be a list" end
		local n = #args.stops
		for k in pairs(args.stops) do
			if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then return nil, "stops must be a list" end
		end
		if n == 0 then return nil, "stops is empty: give the stations (ids or names)" end
		if n < 2 then return nil, "a line needs at least 2 stops" end
		if n > M.MAX_LINE_STOPS then return nil, "more than " .. M.MAX_LINE_STOPS .. " stops" end
		out.stops = {}
		for i = 1, n do
			local t, err = stopToken(args.stops[i], i)
			if t == nil then return nil, err end
			out.stops[i] = t
		end
	end
	if args.terminals ~= nil then
		if not isList(args.terminals) or #args.terminals == 0 then
			return nil, "terminals must be a list, one per stop"
		end
		if #args.terminals > M.MAX_LINE_STOPS then return nil, "more than " .. M.MAX_LINE_STOPS .. " terminals" end
		out.terminals = {}
		for i = 1, #args.terminals do
			local t, err = terminalArg(args.terminals[i], i)
			if not t then return nil, err end
			out.terminals[i] = t
		end
		if out.stops and #out.terminals ~= #out.stops then
			return nil, string.format("give a terminal for every stop (%d stops, %d terminals): when one stop has " ..
				"none, the base assigns every stop's platform anew (autoAssignTerminals), so some would not hold",
				#out.stops, #out.terminals)
		end
	end
	if args.loadModes ~= nil then
		if type(args.loadModes) == "table" then
			if not isList(args.loadModes) or #args.loadModes == 0 then
				return nil, "loadModes must be one mode, or a list with one per stop"
			end
			if #args.loadModes > M.MAX_LINE_STOPS then return nil, "more than " .. M.MAX_LINE_STOPS .. " load modes" end
			out.loadModes = {}
			for i = 1, #args.loadModes do
				local m, err = loadModeArg(args.loadModes[i], "load mode " .. i)
				if not m then return nil, err end
				out.loadModes[i] = m
			end
			if out.stops and #out.loadModes ~= #out.stops then
				return nil, string.format("give one load mode for every stop, or one for all (%d stops, %d load modes)",
					#out.stops, #out.loadModes)
			end
		else
			local m, err = loadModeArg(args.loadModes, "the load mode")
			if not m then return nil, err end
			out.loadModeAll = m
		end
	end
	if args.forceUnload ~= nil then
		-- one per stop and no "one for all": a count that does not match the line is refused, never spread
		if not isList(args.forceUnload) or #args.forceUnload == 0 then
			return nil, "forceUnload must be a list, one 0 or 1 per stop"
		end
		if #args.forceUnload > M.MAX_LINE_STOPS then return nil, "more than " .. M.MAX_LINE_STOPS .. " force unload values" end
		out.forceUnload = {}
		for i = 1, #args.forceUnload do
			local b, err = forceUnloadArg(args.forceUnload[i], i)
			if b == nil then return nil, err end
			out.forceUnload[i] = b
		end
		if out.stops and #out.forceUnload ~= #out.stops then
			return nil, string.format("give one force unload value for every stop (%d stops, %d values)",
				#out.stops, #out.forceUnload)
		end
	end
	local perStop = out.terminals or out.loadModes or out.loadModeAll or out.forceUnload
	if out.action == "create" then
		if out.line ~= nil then return nil, "create makes a new line: no line" end
		if not out.stops then return nil, "give the stops" end
	else
		if out.line == nil then return nil, "give the line (the lines command lists them)" end
		if out.action == "update" and not (out.stops or out.name or out.cargo or perStop) then
			return nil, "give stops, name, cargo, terminals, load modes or force unload to change"
		end
		if out.action == "delete" and (out.stops or out.name or out.cargo or perStop) then
			return nil, "delete takes no stops, name, cargo, terminals, load modes or force unload"
		end
	end
	return out
end

-- the line requests (gui way) the guiUpdate script hands the speed control: { { id, kind = "create" | "update",
-- line, name, cargo, stops = { { stationGroup } }, terminals = { { station, terminal } }, loadModes = { n },
-- forceUnload = { boolean }, carriers = { n } } }, plain values only; malformed ones are left out
M.LINE_REQUEST_KINDS = { create = true, update = true }
function M.lineRequests(list)
	local out = {}
	if type(list) ~= "table" then return out end
	for _, r in ipairs(list) do
		if type(r) == "table" and tonumber(r.id) and M.LINE_REQUEST_KINDS[r.kind] then
			local stops, good = nil, true
			if r.stops ~= nil then
				stops = {}
				if type(r.stops) ~= "table" then
					good = false
				else
					for _, s in ipairs(r.stops) do
						local sg = type(s) == "table" and tonumber(s.stationGroup) or nil
						if sg == nil then good = false else stops[#stops + 1] = { stationGroup = sg } end
					end
					if #stops == 0 then good = false end
				end
			end
			-- terminals and loadModes: one per stop, whole numbers; a request with a malformed one is left out
			-- whole (sent without them, the engine would pick the platforms the caller did not want)
			local terminals, loadModes, carriers
			if good and r.terminals ~= nil then
				terminals = {}
				if not isList(r.terminals) then good = false end
				for _, t in ipairs(good and r.terminals or {}) do
					local st, te = type(t) == "table" and indexArg(t.station), type(t) == "table" and indexArg(t.terminal)
					if st and te then terminals[#terminals + 1] = { station = st, terminal = te } else good = false end
				end
				if #terminals == 0 or (stops and #terminals ~= #stops) then good = false end
			end
			if good and r.loadModes ~= nil then
				loadModes = {}
				if not isList(r.loadModes) then good = false end
				for _, m in ipairs(good and r.loadModes or {}) do
					if M.LOAD_MODE_NAMES[m] then loadModes[#loadModes + 1] = m else good = false end
				end
				if #loadModes == 0 or (stops and #loadModes ~= #stops) then good = false end
			end
			local forceUnload
			if good and r.forceUnload ~= nil then
				forceUnload = {}
				if not isList(r.forceUnload) then good = false end
				for _, b in ipairs(good and r.forceUnload or {}) do
					if type(b) == "boolean" then forceUnload[#forceUnload + 1] = b else good = false end
				end
				if #forceUnload == 0 or (stops and #forceUnload ~= #stops) then good = false end
			end
			if good and r.carriers ~= nil then
				carriers = {}
				if not isList(r.carriers) then good = false end
				for _, c in ipairs(good and r.carriers or {}) do
					if indexArg(c) then carriers[#carriers + 1] = indexArg(c) else good = false end
				end
			end
			if good and (r.kind == "create" or tonumber(r.line)) then
				out[#out + 1] = { id = tonumber(r.id), kind = r.kind, line = tonumber(r.line), stops = stops,
					name = type(r.name) == "string" and r.name or nil, cargo = tonumber(r.cargo), terminals = terminals,
					loadModes = loadModes, forceUnload = forceUnload, carriers = carriers }
			end
		end
	end
	return out
end

-- list: { { id = n, name = "GRAIN", label = "Grain" } } of cargo types. An id, or an exact name or
-- label (any case), wins; then a unique substring of either.
function M.matchCargo(list, query)
	if type(query) == "number" then query = string.format("%d", query) end
	if type(query) ~= "string" or query == "" then return nil, "give the cargo" end
	local id = query:match("^%d+$") and tonumber(query)
	local q = query:lower()
	local exact, partial = {}, {}
	for _, c in ipairs(list or {}) do
		local n, l = tostring(c.name or ""):lower(), tostring(c.label or ""):lower()
		if (id and c.id == id) or n == q or l == q then exact[#exact + 1] = c
		elseif n:find(q, 1, true) or l:find(q, 1, true) then partial[#partial + 1] = c end
	end
	local hits = #exact > 0 and exact or partial
	if #hits == 1 then return hits[1] end
	local names = {}
	for i = 1, math.min(#hits, 10) do names[#names + 1] = string.format("%s (%s)", tostring(hits[i].name), tostring(hits[i].id)) end
	if #hits == 0 then return nil, string.format("no cargo type matches %q", query) end
	return nil, string.format("%d cargo types match %q: %s", #hits, query, table.concat(names, ", "))
end

-- stations near an entity: radius in metres (default 1000). Returns it, or nil and why.
M.DEFAULT_RADIUS = 1000
function M.radiusArg(v)
	if v == nil then return M.DEFAULT_RADIUS end
	local n = tonumber(v)
	if n == nil or n ~= n or n <= 0 or n > 100000 then return nil, "radius must be a number of metres, above 0 and up to 100000" end
	return n
end

---------------------------------------------------------------------------------------------------------------------
-- industryWorkers: who works at an industry (read only)

-- the base's game script that counts workers arriving by lines (industries/industry_workers.script.tl)
M.WORKERS_SCRIPT = "::/industries/industry_workers.gs"
-- the share of the capacity that must have arrived for the productivity boost (industry_productivity_util.tl)
M.WORKERS_BOOST_FRACTION = 0.5

-- args: entity (one industry) or nothing (all). Returns { entity } or nil and why.
function M.industryWorkersArgs(args)
	args = type(args) == "table" and args or {}
	if args.entity == nil then return {} end
	local e = tonumber(args.entity)
	if e == nil or e ~= math.floor(e) or e < 0 or e > M.MAX_ENTITY_ID then
		return nil, "entity must be an industry's id (the entities --kind industry command lists them)"
	end
	return { entity = e }
end

-- one industry's entry of the workers script's state, read as industry_productivity_util.getIndustryWorkersState
-- does: state_native:findPath({ "industriesState", entity }):asTable(). A plain table (state) is walked instead.
-- Returns the entry (a table), false when the state has none for it (nobody arrived yet: the base reads that as
-- no visitors), or nil and why.
function M.workersEntry(stateNative, plainState, entity)
	if stateNative ~= nil then
		local ok, v = pcall(function() return stateNative:findPath({ "industriesState", entity }) end)
		if not ok then return nil, "state_native:findPath failed: " .. tostring(v) end
		if v == nil then return false end
		local ok2, t = pcall(function() return v:asTable() end)
		if not ok2 or type(t) ~= "table" then return nil, "the industry's entry did not read as a table" end
		return t
	end
	if type(plainState) == "table" then
		local all = plainState.industriesState
		local t = type(all) == "table" and all[entity] or nil
		if t == nil then return false end
		if type(t) ~= "table" then return nil, "the industry's entry is no table" end
		return t
	end
	return nil, "the game script has no state"
end

-- from an entry: the number of last visitors and the newest arrival's game time (nil when none)
function M.visitorsOf(entry)
	if not entry then return 0, nil end
	local list = entry.lastVisitors
	local n, newest = M.size(list), nil
	for i = 1, n do
		local t = tonumber(M.field(M.at(list, i), "time"))
		if t and (newest == nil or t > newest) then newest = t end
	end
	return n, newest
end

-- a town's population from its { residential, commercial, industrial } capacities, as the town HUD shows it
-- (town_hud_react_util.tl: residential, or the larger of the others when it has none). idx: 1-based indices.
function M.townPopulation(caps, idx)
	if caps == nil then return nil end
	idx = idx or { residential = 1, commercial = 2, industrial = 3 }
	local r = tonumber(M.at(caps, idx.residential))
	if r == nil then return nil end
	if r <= 0 then
		r = math.max(tonumber(M.at(caps, idx.industrial)) or 0, tonumber(M.at(caps, idx.commercial)) or 0)
	end
	return r
end

-- the nearest of candidates { { id, name, position = { x, y } } } to pos, with its distance (m, rounded), or nil
function M.nearest(pos, candidates)
	if not pos then return nil end
	local best, bestD
	for _, c in ipairs(candidates or {}) do
		if c.position then
			local d = math.sqrt((c.position.x - pos.x) ^ 2 + (c.position.y - pos.y) ^ 2)
			if bestD == nil or d < bestD then best, bestD = c, d end
		end
	end
	if not best then return nil end
	return best, math.floor(bestD + 0.5)
end

---------------------------------------------------------------------------------------------------------------------
-- industryStocks: an industry's stocks, rules and its construction's params (read only), for checking what mods
-- that rebuild industries (Age of Mobility's upgrades) leave in them across loads and rebuilds

-- the params shown without --all-params: every key with this prefix (AoM's upgrades), and these
M.STOCKS_PARAM_PREFIX = "hummer_aom_upg_"
M.STOCKS_PARAM_KEYS = { "industrialCapacity", "upgrade", "year" }

-- args: entity (one industry), grep (a part of the name, any case), allParams (every param). Returns them or nil
-- and why.
function M.industryStocksArgs(args)
	args = type(args) == "table" and args or {}
	local out, err = M.industryWorkersArgs({ entity = args.entity })
	if not out then return nil, err end
	if args.grep ~= nil then
		if type(args.grep) ~= "string" or args.grep == "" then return nil, "grep must be a part of the name" end
		out.grep = args.grep:lower()
	end
	if args.allParams ~= nil and type(args.allParams) ~= "boolean" then return nil, "allParams must be true or false" end
	out.allParams = args.allParams == true
	return out
end

-- from a construction's params (a plain table): { prefixed = { key = value }, other = { key = value } }, values as
-- plain tables. A key that is there with "" keeps "": the JSON tells it apart from a key that is not there.
function M.pickParams(params, prefix, keys)
	local out = { prefixed = {}, other = {} }
	if type(params) ~= "table" then return out end
	prefix = prefix or M.STOCKS_PARAM_PREFIX
	for k, v in pairs(params) do
		if type(k) == "string" and k:sub(1, #prefix) == prefix then out.prefixed[k] = M.plain(v) end
	end
	for _, k in ipairs(keys or M.STOCKS_PARAM_KEYS) do
		if params[k] ~= nil then out.other[k] = M.plain(params[k]) end
	end
	return out
end

-- a stock list rule as plain data: input as one list per input set (amount per stock, 1-based like the stocks),
-- output as a list of { cargoType, amount } (a map keyed by cargo ids would read as a JSON list when they run 1..n)
function M.ruleOf(rule, cargoName)
	local r = { booster = M.field(rule, "booster"), boostFactor = tonumber(M.field(rule, "boostFactor")),
		capacity = tonumber(M.field(rule, "capacity")), consumptionFactor = tonumber(M.field(rule, "consumptionFactor")),
		priority = tonumber(M.field(rule, "priority")), slot = tonumber(M.field(rule, "slot")) }
	if type(r.booster) ~= "boolean" then r.booster = nil end
	r.input = {}
	for _, set in ipairs(M.toList(M.field(rule, "input"))) do
		local amounts = {}
		for _, n in ipairs(M.toList(set)) do amounts[#amounts + 1] = tonumber(n) or 0 end
		r.input[#r.input + 1] = M.array(amounts)
	end
	M.array(r.input)
	r.output = {}
	local outMap = M.field(rule, "output")
	pcall(function()
		for id, n in pairs(outMap) do
			r.output[#r.output + 1] = { cargoType = tonumber(id), amount = tonumber(n), cargo = cargoName and cargoName(tonumber(id)) or nil }
		end
	end)
	table.sort(r.output, function(a, b) return (a.cargoType or -1) < (b.cargoType or -1) end)
	M.array(r.output)
	return r
end

---------------------------------------------------------------------------------------------------------------------
-- connect: a track or road between two ends (remote_connect.lua does the game side through Track Connector)

M.CONNECT_TRACKS = { standard = true, high_speed = true, simple = true }
M.CONNECT_TIMEOUT = { default = 120, min = 10, max = 1800 }
-- slope in percent, radius in metres: what the planner and the game can do something with. Track Connector's own
-- lists go from 1 to 8 % (tracks) and 3 to 12 % (roads), 40 to 1500 m.
M.CONNECT_SLOPE = { min = 0.5, max = 15 }
M.CONNECT_RADIUS = { min = 30, max = 5000 }

-- one end as given: an entity id (a node, station, station group or station construction), or a part of a
-- station group's name. Returns the number or the trimmed string, or nil and why.
-- (entity ids are above 0 and fit 32 bits; anything else is refused before it reaches an engine lookup)
M.MAX_ENTITY_ID = 2 ^ 31 - 1
local function endToken(v, what)
	if type(v) == "number" then
		if v ~= v or v ~= math.floor(v) or v < 1 or v > M.MAX_ENTITY_ID then
			return nil, what .. " must be an entity id (1 to 2^31-1) or a station's name"
		end
		return v
	end
	if type(v) ~= "string" then
		return nil, what .. " must be an entity id or a station's name (got " .. (v == nil and "nothing" or ("a " .. type(v))) .. ")"
	end
	local s = v:match("^%s*(.-)%s*$")
	if s == "" then return nil, what .. " is empty" end
	if s:match("^%d+$") then return endToken(tonumber(s), what) end
	return s
end

local function numberIn(v, name, lo, hi)
	local n = tonumber(v)
	if type(v) ~= "number" and type(v) ~= "string" then n = nil end
	if n == nil or n ~= n or n < lo or n > hi then return nil, string.format("%s must be a number from %g to %g", name, lo, hi) end
	return n
end

-- args: from, to, road, template, track, electric, slope (%), radius (m), bridges, tunnels, build, clear, timeout.
-- Returns { from, to, road, template, track, electric, slope (a ratio), radius, bridges, tunnels, build, clear,
-- timeout } (slope and radius nil: the mode's defaults) or nil and why.
function M.connectArgs(args)
	args = type(args) == "table" and args or {}
	local out = { road = args.road == true, electric = args.electric == true, build = args.build == true,
		clear = args.clear == true, bridges = args.bridges ~= false, tunnels = args.tunnels ~= false }
	local err
	out.from, err = endToken(args.from, "from")
	if out.from == nil then return nil, err end
	out.to, err = endToken(args.to, "to")
	if out.to == nil then return nil, err end
	if out.from == out.to then return nil, "from and to are the same" end
	for _, k in ipairs({ "road", "electric", "build", "clear", "bridges", "tunnels" }) do
		if args[k] ~= nil and type(args[k]) ~= "boolean" then return nil, k .. " must be true or false" end
	end
	if out.road then
		if args.track ~= nil then return nil, "track goes with tracks, not with road (give the road type as template)" end
		if out.electric then return nil, "electric goes with tracks, not with road" end
		if args.template ~= nil then
			if type(args.template) ~= "string" or not args.template:find("::/", 1, true) then
				return nil, "template must be a street template's full resource name, e.g. " ..
					"::/infrastructure/street/country/country_new_medium.street_template"
			end
			out.template = args.template
		end
	else
		if args.template ~= nil then return nil, "template goes with road (for tracks give track)" end
		local t = args.track == nil and "standard" or args.track
		if type(t) ~= "string" or not (M.CONNECT_TRACKS[t] or t:find("::/", 1, true)) then
			return nil, "track must be standard, high_speed, simple or a track template's full resource name"
		end
		out.track = t
	end
	if args.slope ~= nil then
		out.slope, err = numberIn(args.slope, "slope (%)", M.CONNECT_SLOPE.min, M.CONNECT_SLOPE.max)
		if not out.slope then return nil, err end
		out.slope = out.slope / 100
	end
	if args.radius ~= nil then
		out.radius, err = numberIn(args.radius, "radius (m)", M.CONNECT_RADIUS.min, M.CONNECT_RADIUS.max)
		if not out.radius then return nil, err end
	end
	if out.clear and not out.build then return nil, "clear (knock down town buildings in the way) goes with build" end
	out.timeout = M.CONNECT_TIMEOUT.default
	if args.timeout ~= nil then
		out.timeout, err = numberIn(args.timeout, "timeout (s)", M.CONNECT_TIMEOUT.min, M.CONNECT_TIMEOUT.max)
		if not out.timeout then return nil, err end
	end
	return out
end

---------------------------------------------------------------------------------------------------------------------
-- persons (read only): the sim persons on a vehicle (or on a line), each with its happiness and, aboard, the
-- engine's expected arrival time, next to the game time; and the engine's passenger quality counts for the
-- vehicle, its line and the line's stops. Made to time when a passenger's happiness starts to fall (on boarding,
-- or once the expected arrival is past) by asking every few seconds.

M.PERSONS_LIMIT = 200
M.PERSONS_MAX = 2000 -- each person is four or five component reads: a ship's load at most, within one frame
-- the base's line between happy and unhappy (sim_person_eow.script.tl HappinessBar: below 0.5 is "Unhappy")
M.UNHAPPY_BELOW = 0.5
-- waiting this long at a terminal, the base person window shows a falling happiness (sim_person.tl: arrivalTime +
-- 1000 * 2 * 60)
M.TERMINAL_GRACE_MS = 2 * 60 * 1000

-- args: vehicle, line, town (its residents: the people whose home is one of its buildings) or destination (the
-- people with that entity as one of their destinations: home, shop or work), one of them: an entity id; limit
-- (persons listed, 1..PERSONS_MAX). Returns them or nil and why.
M.PERSONS_FROM = { vehicle = "the vehicles", line = "the lines", town = "entities --kind town",
	destination = "industry-workers, stations --catchment" }
function M.personsArgs(args)
	args = type(args) == "table" and args or {}
	local out = { limit = M.PERSONS_LIMIT }
	local given = {}
	for _, k in ipairs({ "vehicle", "line", "town", "destination" }) do
		if args[k] ~= nil then
			local n = tonumber(args[k])
			if n == nil or n ~= math.floor(n) or n < 0 or n > M.MAX_ENTITY_ID then
				return nil, k .. " must be an entity id (" .. M.PERSONS_FROM[k] .. " lists them)"
			end
			out[k] = n
			given[#given + 1] = k
		end
	end
	if #given > 1 then return nil, "give one of vehicle, line, town, destination, not both (" .. table.concat(given, " and ") .. ")" end
	if #given == 0 then return nil, "give the vehicle (or a line, a town, a destination): its entity id" end
	if args.limit ~= nil then
		local n = tonumber(args.limit)
		if n == nil or n ~= math.floor(n) or n < 1 or n > M.PERSONS_MAX then
			return nil, "limit must be a whole number from 1 to " .. M.PERSONS_MAX
		end
		out.limit = n
	end
	return out
end

-- an engine CargoQualityData (a userdata; api/engine/util.d.tl UtilCargo) as a plain table: total, bad (the
-- unhappy ones, for passengers), averageQuality (nil when the engine has none: nobody there), veryBad. nil in,
-- nil out; a field that does not read is left out.
function M.qualityOf(q)
	if q == nil then return nil end
	local out = { total = tonumber(M.field(q, "countTotal")), bad = tonumber(M.field(q, "countBad")),
		averageQuality = tonumber(M.field(q, "averageQuality")) }
	local vb = M.field(q, "isVeryBad")
	if type(vb) == "boolean" then out.veryBad = vb end
	if next(out) == nil then return nil end
	return out
end

-- over the listed persons { happiness, late, atTerminal = { late }, ... }: how many, how many below UNHAPPY_BELOW,
-- how many aboard past their expected arrival (late), how many waiting past TERMINAL_GRACE_MS (lateWaiting), and
-- the mean, lowest and highest happiness of those with one.
function M.personSummary(persons)
	local out = { count = 0, withHappiness = 0, unhappy = 0, late = 0, lateWaiting = 0 }
	local sum = 0
	for _, p in ipairs(persons or {}) do
		out.count = out.count + 1
		local h = tonumber(p.happiness)
		if h and h == h then
			out.withHappiness = out.withHappiness + 1
			sum = sum + h
			if h < M.UNHAPPY_BELOW then out.unhappy = out.unhappy + 1 end
			if out.minHappiness == nil or h < out.minHappiness then out.minHappiness = h end
			if out.maxHappiness == nil or h > out.maxHappiness then out.maxHappiness = h end
		end
		if p.late == true then out.late = out.late + 1 end
		if type(p.atTerminal) == "table" and p.atTerminal.late == true then out.lateWaiting = out.lateWaiting + 1 end
	end
	if out.withHappiness > 0 then out.meanHappiness = sum / out.withHappiness end
	out.reach = M.reachSummary(persons)
	return out
end

-- over persons { reachable = { walkDrive = { n... }, lines = { n... } } }: how many have the counts, and per place
-- of the engine's list (landUse2ReachableWalkDrive / Lines, {integer, integer} in the tealdef: which land use each
-- is, it does not say) how many reach at least one such destination; none: reaching nothing either way. nil when
-- no person has them.
function M.reachSummary(persons)
	local out = { persons = 0, walkDrive = {}, lines = {}, none = 0 }
	for _, p in ipairs(persons or {}) do
		local r = type(p.reachable) == "table" and p.reachable or nil
		if r then
			out.persons = out.persons + 1
			local any = false
			for _, k in ipairs({ "walkDrive", "lines" }) do
				for i, n in ipairs(type(r[k]) == "table" and r[k] or {}) do
					out[k][i] = out[k][i] or 0
					if tonumber(n) and n > 0 then out[k][i] = out[k][i] + 1; any = true end
				end
			end
			if not any then out.none = out.none + 1 end
		end
	end
	if out.persons == 0 then return nil end
	M.array(out.walkDrive); M.array(out.lines)
	return out
end

---------------------------------------------------------------------------------------------------------------------
-- modhub (remote_modhub.lua): the base's MOD hub > My Mods page, from the main menu. It reads the staging area,
-- re-validates one staging mod, as the page's Re-Validate button does, and uploads one new mod as its Upload
-- button does (modhubPublish). A new mod page, or a mod made public, is not undone from the game, so the upload is
-- held in narrow bounds: one folder of the configuration's list (below), a mod on mod.io held to its page, the
-- visibility always given, one upload per launch; tools/tf3ctl.py adds its own checks and a mark on disk.

-- Which staging folders validate and publish take, and which are on mod.io already, is tf3ctl's configuration (the
-- mod cannot read it): tf3ctl sends its lists with every modhub command, as _modhub = { validateFolders = { ... },
-- publishFolders = { ... }, publishedIds = { [folder] = "mod.io id" } }. Without them (an older tf3ctl, a command
-- written by hand) these tables count, empty: validate and publish take no folder.
-- - validate: validating reads the folder and makes the game ask mod.io for the mod's details; the list keeps a
--   typo, or a half-made folder of another project, from starting minutes of validation on the wrong mod. status
--   reads every staging mod.
-- - publish: separate from validate's list, so a folder fit to validate is not fit to upload by that alone.
-- - publishedIds: the folders already on mod.io, each held to its mod.io page: a first upload of one is refused, and
--   an update only goes to that id. Without this, a lost or remade _metadata/mod.io_fileid.txt would make such a
--   folder look new to both tf3ctl.py and the game, and a first upload would make a second page.
M.MODHUB_VALIDATE_FOLDERS = {}
M.MODHUB_PUBLISH_FOLDERS = {}
M.MODHUB_PUBLISHED_IDS = {}
-- the lists from args._modhub (sets of folder names, and folder -> id), or these tables'; a list of another form
-- counts as empty (refuses every folder), never as these tables
function M.modhubLists(args)
	local m = type(args) == "table" and args._modhub or nil
	if m == nil then
		return { validate = M.MODHUB_VALIDATE_FOLDERS, publish = M.MODHUB_PUBLISH_FOLDERS, ids = M.MODHUB_PUBLISHED_IDS }
	end
	if type(m) ~= "table" then return { validate = {}, publish = {}, ids = {} } end
	local function set(list)
		local out = {}
		if type(list) ~= "table" then return out end
		for _, f in ipairs(list) do if type(f) == "string" and f ~= "" then out[f] = true end end
		return out
	end
	local ids = {}
	if type(m.publishedIds) == "table" then
		for f, id in pairs(m.publishedIds) do
			if type(f) == "string" and type(id) == "string" and id:find("^%d+$") then ids[f] = id end
		end
	end
	return { validate = set(m.validateFolders), publish = set(m.publishFolders), ids = ids }
end
M.MODHUB_PUBLISH_SEC = { default = 900, max = 3600 } -- s for the whole publish command (waits, validation, upload)
M.MODHUB_CHANGELOG_MAX = 5000 -- characters; mod.io takes far more, a longer one here is a mistake
M.MODHUB_STATUS_WAIT = { default = 30, max = 120 } -- s status waits for mod.io and the staging mods' sync
M.MODHUB_VALIDATE_SEC = { default = 300, max = 1800 } -- s a validation may take before it is aborted
M.MODHUB_MESSAGES = { default = 50, max = 500 } -- validator messages listed in an answer (all are counted)
M.MODHUB_STATES = { "Sync", "Ready", "Publishing", "HasResult" } -- Modhub.StagingModData.State
M.LOG_LEVELS = { "Critical", "Error", "Warning", "Message", "Verbose", "Raw" } -- LogLevel, both of the api's lists

-- the folder name in a staging mod's id. The game logs the id as "StagingArea,<folder>" (modHubId=... in
-- stdout.txt) and takes it so on its --validate command line; whether Modhub.ModId.value carries the prefix in
-- Lua is not known, so both forms are read.
function M.stagingFolder(value)
	if type(value) ~= "string" or value == "" then return nil end
	return value:match("^StagingArea,(.+)$") or value
end

-- a staging folder name as given: a plain folder name, not a path
function M.stagingFolderArg(v)
	if type(v) ~= "string" or v == "" then return nil, "give a staging folder name (modhub status lists them)" end
	if #v > 200 or v:find("[/\\,%c]") or v == "." or v == ".." then
		return nil, "a staging folder is a plain folder name: " .. v:sub(1, 200)
	end
	return v
end

local function secondsArg(v, lim, what, positive)
	if v == nil then return lim.default end
	local n = tonumber(v)
	if n == nil or n ~= n or n < 0 or n > lim.max or (positive and n == 0) then
		return nil, what .. " must be " .. (positive and "more than 0" or "0") .. " to " .. lim.max .. " seconds"
	end
	return n
end

-- validate's / publish's refusal of a folder not in its list (allowed: a set)
function M.modhubNotListed(what, allowed, f, key)
	local names = {}
	for k in pairs(allowed) do names[#names + 1] = k end
	if #names == 0 then
		return what .. " takes no staging folder: tf3ctl's configuration lists none (modhub." .. key .. ")"
	end
	table.sort(names)
	return what .. " takes only these staging folders: " .. table.concat(names, ", ") .. " (not " .. f .. ")"
end

-- args: folder (only that mod in the list), wait (s to wait for mod.io and the sync; 0: answer at once)
function M.modhubStatusArgs(args)
	args = type(args) == "table" and args or {}
	local out = {}
	if args.folder ~= nil then
		local f, err = M.stagingFolderArg(args.folder)
		if not f then return nil, err end
		out.folder = f
	end
	local w, err = secondsArg(args.wait, M.MODHUB_STATUS_WAIT, "wait")
	if not w then return nil, err end
	out.wait = w
	out.lists = M.modhubLists(args) -- for each mod's validateAllowed
	return out
end

-- args: folder (required, from modhubLists(args).validate), timeout (s), messages (how many to list)
function M.modhubValidateArgs(args)
	args = type(args) == "table" and args or {}
	local f, err = M.stagingFolderArg(args.folder)
	if not f then return nil, err end
	local allowed = M.modhubLists(args).validate
	if not allowed[f] then return nil, M.modhubNotListed("validate", allowed, f, "validateFolders") end
	local t
	t, err = secondsArg(args.timeout, M.MODHUB_VALIDATE_SEC, "timeout", true)
	if not t then return nil, err end
	local n = M.MODHUB_MESSAGES.default
	if args.messages ~= nil then
		n = tonumber(args.messages)
		if n == nil or n ~= math.floor(n) or n < 0 or n > M.MODHUB_MESSAGES.max then
			return nil, "messages must be a whole number 0-" .. M.MODHUB_MESSAGES.max
		end
	end
	return { folder = f, timeout = t, messages = n }
end

-- args: folder (required, from modhubLists(args).publish), public (true / false, required: no default visibility),
-- one of firstUpload = true (a new mod page) or update = true with modioId (the mod.io id tools/tf3ctl.py read from
-- the staging folder's _metadata/mod.io_fileid.txt: the update goes only to that page), changelog (text, required),
-- dryRun, timeout (s, the whole command), messages (validator messages listed), version ("X.Y.Z", optional) with
-- revision (mod.json's, which tools/tf3ctl.py reads: Lua has no io; required with version), updateMetadata
-- (true / false, an update only: false when not given; a first upload is always true). Both or neither of
-- firstUpload and update is refused: a new page and an update must never be taken for each other.
function M.modhubPublishArgs(args)
	args = type(args) == "table" and args or {}
	local f, err = M.stagingFolderArg(args.folder)
	if not f then return nil, err end
	local lists = M.modhubLists(args)
	if not lists.publish[f] then return nil, M.modhubNotListed("publish", lists.publish, f, "publishFolders") end
	if args.firstUpload ~= nil and args.firstUpload ~= true then return nil, "firstUpload is true or not given" end
	if args.update ~= nil and args.update ~= true then return nil, "update is true or not given" end
	if args.firstUpload and args.update then
		return nil, "give firstUpload = true (a new mod) or update = true (a mod already on mod.io), not both"
	end
	if not args.firstUpload and not args.update then
		return nil, "give firstUpload = true (a new mod) or update = true with modioId (a mod already on mod.io)"
	end
	-- updateMetadata: whether the page's fields (modinfo.json's name, summary and description) go up again. A first
	-- upload always sends them (the page's box is disabled for a new mod); an update sends them only when asked:
	-- they replace what mod.io's page holds, and a description put there by other means is lost.
	if args.updateMetadata ~= nil and type(args.updateMetadata) ~= "boolean" then
		return nil, "updateMetadata is true or false"
	end
	if args.firstUpload and args.updateMetadata == false then
		return nil, "updateMetadata = false is only for an update: a first upload sends modinfo.json's name, summary "
			.. "and description (the page's box is disabled for a new mod)"
	end
	local modioId
	if args.update then
		modioId = args.modioId
		if type(modioId) ~= "string" or not modioId:find("^%d+$") or #modioId > 20 then
			return nil, "an update needs modioId, the mod.io id (digits) of _metadata/mod.io_fileid.txt"
		end
	elseif args.modioId ~= nil then
		return nil, "modioId is only for an update: a first upload has no mod.io id yet"
	end
	local pinned = lists.ids[f]
	if pinned and args.firstUpload then
		return nil, f .. " is on mod.io already (mod " .. pinned .. "): a first upload would make a second page"
	end
	if pinned and modioId ~= pinned then
		return nil, f .. " is mod.io mod " .. pinned .. ", not " .. tostring(modioId) .. ": not updated"
	end
	if type(args.public) ~= "boolean" then
		return nil, "give public = true or false: there is no default visibility"
	end
	if type(args.changelog) ~= "string" or not args.changelog:find("%S") then
		return nil, "give a changelog (text)"
	end
	if #args.changelog > M.MODHUB_CHANGELOG_MAX then
		return nil, "the changelog is longer than " .. M.MODHUB_CHANGELOG_MAX .. " characters"
	end
	if args.dryRun ~= nil and type(args.dryRun) ~= "boolean" then return nil, "dryRun is true or false" end
	local t
	t, err = secondsArg(args.timeout, M.MODHUB_PUBLISH_SEC, "timeout", true)
	if not t then return nil, err end
	local n = M.MODHUB_MESSAGES.default
	if args.messages ~= nil then
		n = tonumber(args.messages)
		if n == nil or n ~= math.floor(n) or n < 0 or n > M.MODHUB_MESSAGES.max then
			return nil, "messages must be a whole number 0-" .. M.MODHUB_MESSAGES.max
		end
	end
	local version
	if args.version ~= nil then
		version, err = M.modhubVersionArg(args.version, args.revision)
		if not version then return nil, err end
	elseif args.revision ~= nil then
		return nil, "revision is only given with version"
	end
	return { folder = f, public = args.public, firstUpload = args.firstUpload == true, update = args.update == true,
		updateMetadata = args.firstUpload == true or args.updateMetadata == true, modioId = modioId,
		changelog = args.changelog, dryRun = args.dryRun == true, timeout = t, messages = n,
		version = version, revision = version and args.revision or nil }
end

-- a version for PublishSettings.additionalMetadata: "X.Y.Z", whole numbers without leading zeros, Y and Z 0-99,
-- and the same number as mod.json's revision (X*10000 + Y*100 + Z, the rule of the author's mods): a version
-- that says one release and a revision that says another is refused. Whether mod.io's file version takes it is
-- not known (the game sent "1.0" there for force unload 1.0.3, 2026-11-22).
function M.modhubVersionArg(v, revision)
	if type(v) ~= "string" then return nil, "version is a string X.Y.Z" end
	local x, y, z = v:match("^(%d+)%.(%d+)%.(%d+)$")
	if not x or #v > 20 then return nil, "version is X.Y.Z (whole numbers only): " .. v:sub(1, 40) end
	for _, p in ipairs({ x, y, z }) do
		if #p > 1 and p:sub(1, 1) == "0" then return nil, "version has no leading zeros: " .. v end
	end
	x, y, z = tonumber(x), tonumber(y), tonumber(z)
	if y > 99 or z > 99 then return nil, "version's Y and Z are 0-99 (revision X*10000+Y*100+Z): " .. v end
	if type(revision) ~= "number" or revision ~= math.floor(revision) or revision < 1 then
		return nil, "version needs revision, mod.json's (a whole number of 1 or more)"
	end
	local want = x * 10000 + y * 100 + z
	if want ~= revision then
		return nil, string.format("version %s is revision %d, but mod.json's revision is %d (that is %d.%d.%d)", v,
			want, revision, math.floor(revision / 10000), math.floor(revision / 100) % 100, revision % 100)
	end
	return v
end

-- whether a finished validation lets the upload go without a person. The base's Upload button needs a result
-- without criticalPc (mod_manager_react_util.tl 1808-1809), and asks a person to "Proceed Anyway" when levelPc or
-- levelConsole is Error or Critical (1819-1820, validationLevelIsFailed 20-22): that question is not answered here,
-- so those are refused too. r: validationSummary's table (levels as names). Returns nil when it may go, else why.
function M.publishValidationBlock(r)
	if type(r) ~= "table" then return "no validation result" end
	if r.criticalPc ~= false then return r.criticalPc == true and "the validation has critical PC issues"
		or "the validation's criticalPc cannot be read" end
	if r.criticalConsole == true then return "the validation has critical console issues" end
	for _, k in ipairs({ "levelPc", "levelConsole" }) do
		local lv = r[k]
		if lv == "Error" or lv == "Critical" then
			return "the validation's " .. k .. " is " .. lv .. ": the base page would ask a person to proceed anyway"
		end
		if type(lv) ~= "string" then return "the validation's " .. k .. " cannot be read" end
	end
	return nil
end

-- what the base's My Mods page says of a finished validation (mod_manager_react_util.tl, "Validation: ..."), with
-- the counts it makes: every message counted by its level, PC and console alike (consoleOnly is counted on top).
-- r: { messages = { { level = <name>, file, message, context, consoleOnly } }, criticalPc, criticalConsole,
-- levelPc, levelConsole } with levels as names. limit: messages listed; all are counted.
function M.validationSummary(r, limit)
	if type(r) ~= "table" then return nil end
	limit = limit or M.MODHUB_MESSAGES.default
	local counts = { critical = 0, error = 0, warning = 0, other = 0, consoleOnly = 0 }
	local list = {}
	local msgs = type(r.messages) == "table" and r.messages or {}
	for i, m in ipairs(msgs) do
		local lv = type(m) == "table" and m.level or nil
		if lv == "Critical" then counts.critical = counts.critical + 1
		elseif lv == "Error" then counts.error = counts.error + 1
		elseif lv == "Warning" then counts.warning = counts.warning + 1
		else counts.other = counts.other + 1 end
		if type(m) == "table" and m.consoleOnly == true then counts.consoleOnly = counts.consoleOnly + 1 end
		if i <= limit then list[#list + 1] = m end
	end
	local text
	if counts.critical > 0 then text = "Validation: " .. counts.critical .. " Critical Issues"
	elseif counts.error > 0 and counts.warning > 0 then
		text = "Validation: " .. counts.error .. " Errors, " .. counts.warning .. " Warnings"
	elseif counts.error > 0 then text = "Validation: " .. counts.error .. " Errors"
	elseif counts.warning > 0 then text = "Validation: " .. counts.warning .. " Warnings"
	else text = "Validation: No Issues Found" end
	return { criticalPc = r.criticalPc, criticalConsole = r.criticalConsole, levelPc = r.levelPc,
		levelConsole = r.levelConsole, counts = counts, messageCount = #msgs, messages = M.array(list),
		truncated = #msgs > #list or nil, text = text }
end


---------------------------------------------------------------------------------------------------------------------
-- debug commands (remote_debug.lua does the game side): api.cmd.debug's stock amount and simulation steps, to cut
-- the waiting on maps made for tests (a harbour's stock filling up, a full load, a town growing). Test saves only.

M.DEBUG_FUNCTIONS = { stockSet = "api.cmd.debug.makeStockSetCargoAmountCmd",
	steps = "api.cmd.debug.makeGamePerformSimulationStepsCmd" }
M.STOCK_MAX_AMOUNT = 100000 -- a stock list's stock is also held to its capacity (the base debug panel's slider max)
M.STEPS_MAX = 10000
M.CARGO_NAME_MAX = 100

-- the debug function at path (DEBUG_FUNCTIONS) or nil. There or not goes by nil only: the engine's api entries are
-- callable tables whose metatable cannot be read (see terrainFunctions), so a callable check would miss them.
function M.debugFunction(path, root)
	return valueAt(path, root)
end

local function wholeNumber(v)
	local n = tonumber(v)
	if n == nil or n ~= n or n ~= math.floor(n) then return nil end
	return n
end

-- The stock lists under a construction, through its subconstructions as the base finds a warehouse's or an
-- industry's window from the construction (the base takes the first; the caller here refuses two or more)
-- (view_manager_util.tl: the WAREHOUSE / INDUSTRY component of one of con.subconstructions; the
-- stock list entity in its stockList, as cargo_util.getStockListEntityFromOwner). A warehouse (warehouse.script.lua)
-- has one subconstruction holding all its stocks: one mixed stock for the universal modules (their capacities
-- summed) and one stock for each specialized module. c: the CONSTRUCTION component; read(e, kind): that component
-- of e, or nil (only ids the engine has may reach getComponent: read checks). -> { { entity, kind, stockList } },
-- one per stock list (an owner listed twice, in subconstructions and industries, counts once).
M.STOCK_OWNER_KINDS = { "WAREHOUSE", "INDUSTRY", "TOWN_BUILDING" }
function M.stockOwnersOf(c, read)
	local out, seenEntity, seenList = {}, {}, {}
	if c == nil then return out end
	for _, list in ipairs({ "subconstructions", "industries", "townBuildings" }) do
		for _, v in ipairs(M.toList(M.field(c, list))) do
			v = tonumber(v)
			if v and v >= 0 and not seenEntity[v] then
				seenEntity[v] = true
				for _, kind in ipairs(M.STOCK_OWNER_KINDS) do
					local s = tonumber(M.field(read(v, kind), "stockList"))
					if s and s >= 0 then
						if not seenList[s] then
							seenList[s] = true
							out[#out + 1] = { entity = v, kind = kind, stockList = s }
						end
						break
					end
				end
			end
		end
	end
	return out
end

-- The warehouses whose WAREHOUSE component names construction e, for a construction whose subconstructions do
-- not list its warehouse (a game's warehouse 46841 of construction 46840 was not reached from 46840, 2026-11-23,
-- while entities --kind warehouse showed it so). ids: the entities with a WAREHOUSE component; read(v, kind) as for
-- stockOwnersOf. -> { { entity, kind = "WAREHOUSE", stockList } }, in the order of ids
function M.warehousesOf(e, ids, read)
	local out, seen = {}, {}
	for _, v in ipairs(M.toList(ids)) do
		v = tonumber(v)
		if v and v >= 0 and not seen[v] then
			seen[v] = true
			local w = read(v, "WAREHOUSE")
			local s = tonumber(M.field(w, "stockList"))
			if tonumber(M.field(w, "construction")) == e and s and s >= 0 then
				out[#out + 1] = { entity = v, kind = "WAREHOUSE", stockList = s }
			end
		end
	end
	return out
end

-- stockList: args entity (a stock list, an industry / town building / warehouse holding one, a construction with
-- one of those under it, or a vehicle)
function M.stockListArgs(args)
	args = type(args) == "table" and args or {}
	local e = wholeNumber(args.entity)
	if e == nil or e < 0 or e > M.MAX_ENTITY_ID then
		return nil, "give the entity: an industry's, station's or vehicle's id (industry-stocks, stations, vehicles)"
	end
	return { entity = e }
end

-- stockSet: entity (as stockList), stock (the stock's id, 0-based as the engine counts them; -1 = a vehicle's
-- load, which needs cargo), amount (0..STOCK_MAX_AMOUNT), cargo (a cargo type's resource name, e.g. COAL: optional
-- for a stock list's stock), dryRun. -> the request, or nil and why. Whether the stock is there and takes that
-- cargo and amount is checked in the game, against the stock list read there.
function M.stockSetRequest(args)
	args = type(args) == "table" and args or {}
	local r, err = M.stockListArgs(args)
	if not r then return nil, err end
	local stock = wholeNumber(args.stock)
	if stock == nil or stock < -1 or stock > 1000 then
		return nil, "stock must be a stock's id (0, 1, ... as stock list shows them; -1 for a vehicle's load)"
	end
	local amount = wholeNumber(args.amount)
	if amount == nil or amount < 0 or amount > M.STOCK_MAX_AMOUNT then
		return nil, "amount must be a whole number from 0 to " .. M.STOCK_MAX_AMOUNT
	end
	local cargo = args.cargo
	if cargo ~= nil then
		if type(cargo) ~= "string" or cargo == "" or #cargo > M.CARGO_NAME_MAX or cargo:find("[%c%s]") then
			return nil, "cargo must be a cargo type's name as stock list shows it (e.g. COAL)"
		end
	end
	if stock == -1 and cargo == nil then return nil, "stock -1 (a vehicle's load) needs cargo" end
	if args.dryRun ~= nil and type(args.dryRun) ~= "boolean" then return nil, "dryRun must be true or false" end
	r.stock, r.amount, r.cargo, r.dryRun = stock, amount, cargo, args.dryRun == true
	return r
end

-- steps: count (1..STEPS_MAX simulation steps), dryRun, allowRunning (send while the game is not paused)
function M.stepsRequest(args)
	args = type(args) == "table" and args or {}
	local n = wholeNumber(args.count)
	if n == nil or n < 1 or n > M.STEPS_MAX then
		return nil, "count must be a whole number from 1 to " .. M.STEPS_MAX
	end
	if args.dryRun ~= nil and type(args.dryRun) ~= "boolean" then return nil, "dryRun must be true or false" end
	if args.allowRunning ~= nil and type(args.allowRunning) ~= "boolean" then
		return nil, "allowRunning must be true or false"
	end
	return { count = n, dryRun = args.dryRun == true, allowRunning = args.allowRunning == true }
end

-- One step is 200 of game time (measured 2026-11-22, paused: steps 1 / 10 moved it 200 / 2000; 20 steps make a
-- day). The engine's callback comes before the steps have all run (steps 1000 answered at 100 of them; the rest
-- ran on at about 65 steps a second), so the answer waits for the steps' own marks.
M.STEP_GAME_TIME = 200
M.STEPS_WAIT_MIN_SEC = 30
M.STEPS_WAIT_SEC_PER_10000 = 200 -- 1000 steps took about 15 s on a small test save: 10000 at that pace, ~150 s

-- how long a steps command may take, from the send to the last step: at least STEPS_WAIT_MIN_SEC
function M.stepsWaitSec(count)
	return math.max(M.STEPS_WAIT_MIN_SEC, (tonumber(count) or 0) / 10000 * M.STEPS_WAIT_SEC_PER_10000)
end

-- whether steps sent at before (gameTime, updateCount) have all run by now: the update count up by count, or the
-- game time up by count steps. -> done, and which mark said so ("updateCount" / "gameTime"); nil when neither
-- can be read at both ends
function M.stepsDone(before, now, count)
	before, now = before or {}, now or {}
	local readable = false
	if before.updateCount and now.updateCount then
		readable = true
		if now.updateCount - before.updateCount >= count then return true, "updateCount" end
	end
	if before.gameTime and now.gameTime then
		readable = true
		if now.gameTime - before.gameTime >= count * M.STEP_GAME_TIME then return true, "gameTime" end
	end
	if not readable then return nil end
	return false
end


---------------------------------------------------------------------------------------------------------------------
-- town develop / town size (remote_town_grow.lua does the game side): buildings added at a point
-- (makeTownDevelopAtCmd) and a town's size factors set (makeTownUpdateSizeCmd), to give a test map's harbour or
-- station the houses and shops round it without running years of steps. Test saves only.

M.TOWN_GROW_FUNCTIONS = { develop = "api.cmd.makeTownDevelopAtCmd", size = "api.cmd.makeTownUpdateSizeCmd",
	vec2f = "api.type.Vec2f.new", send = "api.cmd.sendCommand" }
M.TOWN_DEVELOP_MAX = 200 -- commands in one town develop
M.TOWN_GROW_RADIUS = 250 -- default circle the buildings near the point are counted in (a harbour's catchment)
M.TOWN_GROW_RADIUS_MAX = 2000
-- a size factor's upper bound: the base's growth script raises the factors step by step from 1. 25 since
-- 2026-11-26 (was 5): measured in a game, makeTownUpdateSizeCmd(town, {20,20,20}, true) was taken, 40 steps took the
-- town from 384 to 719 buildings (the centre filled with high-rises), and a year later the factors were still 20,
-- the count unchanged, no error
M.TOWN_GROW_SIZE_MAX = 25

local function flagArg(args, key)
	local v = args[key]
	if v ~= nil and type(v) ~= "boolean" then return nil, key .. " must be true or false" end
	return v == true
end

-- townDevelop: at ("x,y" or a list, metres), count (1..TOWN_DEVELOP_MAX, default 1), streets, upgrade (booleans,
-- default false), radius (m, for the counts near the point), dryRun. -> the request, or nil and why
function M.townDevelopRequest(args)
	args = type(args) == "table" and args or {}
	if args.at == nil then return nil, "give at (x,y in metres)" end
	local p, err = M.numberList(args.at, 2)
	if not p then return nil, "at: " .. err end
	if #p ~= 2 then return nil, "at needs x,y (finite numbers)" end
	local L = M.BUILD_LIMITS.xy
	if math.abs(p[1]) > L or math.abs(p[2]) > L then return nil, "at: x and y must be within " .. L end
	local n = args.count == nil and 1 or wholeNumber(args.count)
	if n == nil or n < 1 or n > M.TOWN_DEVELOP_MAX then
		return nil, "count must be a whole number from 1 to " .. M.TOWN_DEVELOP_MAX
	end
	local radius = args.radius == nil and M.TOWN_GROW_RADIUS or tonumber(args.radius)
	if not finite(radius) or radius <= 0 or radius > M.TOWN_GROW_RADIUS_MAX then
		return nil, "radius must be a number above 0 and at most " .. M.TOWN_GROW_RADIUS_MAX .. " (m)"
	end
	local r = { at = { x = p[1], y = p[2] }, count = n, radius = radius }
	for _, k in ipairs({ "streets", "upgrade", "dryRun" }) do
		local v, ferr = flagArg(args, k)
		if v == nil then return nil, ferr end
		r[k] = v
	end
	return r
end

-- townSize: entity (a town), factors ("r,c,i" or a list: residential, commercial, industrial, each
-- 0..TOWN_GROW_SIZE_MAX, as the town's sizeFactors), updateAll (boolean: all buildings to their target capacity),
-- dryRun. -> the request, or nil and why
function M.townSizeRequest(args)
	args = type(args) == "table" and args or {}
	local e = wholeNumber(args.entity)
	if e == nil or e < 0 or e > M.MAX_ENTITY_ID then return nil, "give the town's entity id (entities --kind town)" end
	if args.factors == nil then return nil, "give factors: residential,commercial,industrial (e.g. 1.5,1.2,1)" end
	local f, err = M.numberList(args.factors, 3)
	if not f then return nil, "factors: " .. err end
	if #f ~= 3 then return nil, "factors needs 3 numbers: residential,commercial,industrial" end
	for i = 1, 3 do
		if f[i] < 0 or f[i] > M.TOWN_GROW_SIZE_MAX then
			return nil, "factors: each from 0 to " .. M.TOWN_GROW_SIZE_MAX .. " (the town's sizeFactors; 1 as a new town)"
		end
	end
	local r = { entity = e, factors = f }
	for _, k in ipairs({ "updateAll", "dryRun" }) do
		local v, ferr = flagArg(args, k)
		if v == nil then return nil, ferr end
		r[k] = v
	end
	return r
end

-- town building counts: list of { town, kind ("residential" / "commercial" / "industrial" / nil), capacity, near
-- (true when within the circle) } -> { [town] = { buildings, residential, commercial, industrial, unknownKind,
-- capacity = {...}, near = { same, without capacity } } }, totals, nearTotals
local function emptyCount()
	return { buildings = 0, residential = 0, commercial = 0, industrial = 0, unknownKind = 0,
		capacity = { residential = 0, commercial = 0, industrial = 0 } }
end
local function addTo(c, b)
	c.buildings = c.buildings + 1
	if b.kind and c[b.kind] then
		c[b.kind] = c[b.kind] + 1
		c.capacity[b.kind] = c.capacity[b.kind] + (tonumber(b.capacity) or 0)
	else
		c.unknownKind = c.unknownKind + 1
	end
end
function M.townBuildingCounts(list)
	local towns, total, near = {}, emptyCount(), emptyCount()
	for _, b in ipairs(list or {}) do
		local t = b.town or -1
		towns[t] = towns[t] or emptyCount()
		addTo(towns[t], b)
		addTo(total, b)
		if b.near then addTo(near, b) end
	end
	return towns, total, near
end

-- the difference of two counts (after - before) in the plain kinds, nil when either is missing
function M.townCountDelta(before, after)
	if not before or not after then return nil end
	local d = {}
	for _, k in ipairs({ "buildings", "residential", "commercial", "industrial" }) do
		d[k] = (after[k] or 0) - (before[k] or 0)
	end
	return d
end

---------------------------------------------------------------------------------------------------------------------
-- parcels (read only, remote_parcels.lua): the town building parcels on each side of a road piece (edge)

M.PARCELS_RECT_MAX = 2000 -- m, a rect's longest side
M.PARCELS_MAX_EDGES = 400 -- edges answered for a rect; more are counted, not listed (truncated)
-- ParcelData's two lists: type.d.tl names them leftEntities and rightParcels (the engine's binding has two names of
-- 12 letters, as those are); the other spellings are read too, in case the documentation is off
M.PARCEL_LEFT_FIELDS = { "leftEntities", "leftParcels" }
M.PARCEL_RIGHT_FIELDS = { "rightParcels", "rightEntities" }

-- edge (one road piece's entity) or rect ("x0,y0,x1,y1" or a list, metres; either order), list (parcels one by one:
-- on for an edge, off for a rect unless asked). -> { edge, list } / { rect = { x0, y0, x1, y1 }, list }, or nil, why
function M.parcelsRequest(args)
	args = type(args) == "table" and args or {}
	if (args.edge == nil) == (args.rect == nil) then return nil, "give edge (a road piece's id) or rect (x0,y0,x1,y1)" end
	local list, lerr = flagArg(args, "list")
	if list == nil then return nil, lerr end
	if args.edge ~= nil then
		local e = wholeNumber(args.edge)
		if e == nil or e < 0 or e > M.MAX_ENTITY_ID then return nil, "edge must be a road piece's entity id (0 or more)" end
		return { edge = e, list = args.list == nil or list }
	end
	local r, err = M.numberList(args.rect, 4)
	if not r then return nil, "rect: " .. err end
	if #r ~= 4 then return nil, "rect needs x0,y0,x1,y1" end
	local L = M.BUILD_LIMITS.xy
	for i = 1, 4 do if math.abs(r[i]) > L then return nil, "rect: x and y must be within " .. L end end
	local x0, x1 = math.min(r[1], r[3]), math.max(r[1], r[3])
	local y0, y1 = math.min(r[2], r[4]), math.max(r[2], r[4])
	if x1 - x0 > M.PARCELS_RECT_MAX or y1 - y0 > M.PARCELS_RECT_MAX then
		return nil, "rect: at most " .. M.PARCELS_RECT_MAX .. " m a side"
	end
	return { rect = { x0 = x0, y0 = y0, x1 = x1, y1 = y1 }, list = list }
end

-- whether point p ({ x, y }) is in the rect (edges included)
function M.inRect(p, r)
	return p ~= nil and p.x ~= nil and p.y ~= nil and p.x >= r.x0 and p.x <= r.x1 and p.y >= r.y0 and p.y <= r.y1
end

-- a ParcelData (a table or the engine's record) -> left ids, right ids (lists of numbers), the field names read.
-- The first spelling there wins for each side; nil data gives two empty lists.
function M.parcelSides(pd)
	local fields = {}
	local function side(names)
		for _, k in ipairs(names) do
			local v = pd ~= nil and M.field(pd, k) or nil
			if v ~= nil then
				fields[#fields + 1] = k
				local out = {}
				for _, x in ipairs(M.toList(v)) do
					local n = tonumber(x)
					if n then out[#out + 1] = n end
				end
				return out
			end
		end
		return {}
	end
	local left = side(M.PARCEL_LEFT_FIELDS)
	local right = side(M.PARCEL_RIGHT_FIELDS)
	return left, right, fields
end

-- a parcel's faces (Parcel.faces: each with points, Vec3f) -> { x, y, z (the mean of all points), area (m², the
-- faces' areas seen from above, summed: shoelace), faces, points }, or nil when no point reads
function M.faceSummary(faces)
	local sx, sy, sz, n, area, nf = 0, 0, 0, 0, 0, 0
	for _, f in ipairs(M.toList(faces)) do
		local pts = {}
		for _, p in ipairs(M.toList(M.field(f, "points"))) do
			local x, y, z = tonumber(M.field(p, "x")), tonumber(M.field(p, "y")), tonumber(M.field(p, "z"))
			if finite(x) and finite(y) then
				pts[#pts + 1] = { x, y }
				sx, sy, sz, n = sx + x, sy + y, sz + (finite(z) and z or 0), n + 1
			end
		end
		if #pts > 0 then nf = nf + 1 end
		local a = 0
		for i = 1, #pts do
			local p, q = pts[i], pts[i % #pts + 1]
			a = a + p[1] * q[2] - q[1] * p[2]
		end
		area = area + math.abs(a) / 2
	end
	if n == 0 then return nil end
	local function r2(v) return math.floor(v * 100 + 0.5) / 100 end
	return { x = r2(sx / n), y = r2(sy / n), z = r2(sz / n), area = r2(area), faces = nf, points = n }
end

---------------------------------------------------------------------------------------------------------------------
-- company / company init (remote_company.lua)

-- the world's population as the base's company_util.computeWorldPopulation counts it: the residential capacity
-- (the first of each town's person capacities) summed over the towns. nil when the map could not be read
function M.worldPopulation(capsMap)
	if capsMap == nil then return nil end
	local total = 0
	local ok = pcall(function()
		for _, caps in pairs(capsMap) do total = total + (tonumber(M.at(caps, 1)) or 0) end
	end)
	return ok and total or nil
end

-- what a company read says, in one line. Measured 2026-11-23 (e2e of 32bfbc7): a newgame game with generated towns
-- has its basePopulation (793) and a rank after 10 days without company init; one started with no towns
-- (--no-towns, or a flat base with towns placed later) has basePopulation 0, and company_growth then never makes
-- its state (its update returns while basePopulation <= 0), also after towns were placed
function M.companyDiagnosis(s)
	if s.mapEditor then return "the map editor: the base's company scripts do nothing here" end
	if s.mission then return "a mission: company progression is the mission's" end
	if not s.company.running then return "the base's company script is not running" end
	local world = tonumber(s.worldPopulation) or 0
	if not s.company.initialized then
		return "company.gs has no basePopulation: the game's start event (initNewGameFromMap) has not set it (not "
			.. "seen in a game yet). company init sends it"
	end
	if s.company.basePopulation == 0 then
		if world > 0 then
			return "basePopulation is 0 (the game started with no town population); the towns have " .. world
				.. " now. company_growth does nothing while it is 0 (no rank, no ticket price multiplier): company "
				.. "init sends the start event again, for a basePopulation from today's towns"
		end
		return "basePopulation is 0 and the towns have no population: company_growth does nothing (no rank), as in "
			.. "the base. Place towns, let them grow a little, then company init"
	end
	if not s.growth.initialized then
		return "basePopulation is set; company_growth has no companyState yet (it makes it in its update: run the "
			.. "game a few days and look again)"
	end
	return "the company scripts have their state, as after the base's new-game page"
end

-- whether company init sends the start event: { send, reason, noPopulation }. force always sends (refusals aside)
function M.companyInitDecision(s, force)
	local base, world = s.company.basePopulation, tonumber(s.worldPopulation) or 0
	if force then return { send = true, reason = "forced" } end
	if base == nil then return { send = true, reason = "company.gs has no basePopulation" } end
	if base == 0 and world > 0 then
		return { send = true, reason = "basePopulation is 0 and the towns have " .. world .. " now" }
	end
	if base == 0 then
		return { send = false, noPopulation = true, reason = "basePopulation is 0 and the towns have no population: "
			.. "the event would set it to 0 again. Place towns, then company init (force = true sends anyway)" }
	end
	return { send = false, reason = "company.gs has its basePopulation (" .. tostring(base) .. "): nothing to do "
		.. "(force = true sends anyway, which resets the company's progression)" }
end

-- whether a read after a send shows the event ran: basePopulation set anew (other than before); company.script's
-- companies emptied; company_growth's entry for the player gone, or made again lower (its update makes it again
-- at once from basePopulation: experience = the population, level 1). A forced send on a map whose population and
-- company did not change may show none of these. From nil the base's legacy update (company_legacy_util, version
-- below 2) also sets basePopulation without any event, so that case cannot tell them apart
function M.companyInitSeen(before, now)
	local b, n = before.company.basePopulation, now.company.basePopulation
	if n ~= nil and n ~= b then return true end
	if (before.company.companies or 0) > 0 and now.company.companies == 0 then return true end
	local bp, np = before.growth.player, now.growth.player
	if bp and not np then return true end
	if bp and np then
		for _, k in ipairs({ "level", "potentialLevel", "experience" }) do
			local x, y = tonumber(bp[k]), tonumber(np[k])
			if x and y and y < x then return true end
		end
	end
	return false
end

-- what the base's company button at the bottom left shows (game_bar.tl CompanyButton, read 2026-11-23): the rank
-- when company_growth's entry for the player has experience above 0, else the word "Achievements"
function M.companyRankButton(player)
	if type(player) == "table" and (tonumber(player.experience) or 0) > 0 then return "rank" end
	return "achievements"
end

-- why company init must not send (nil: it may)
function M.companyInitRefusal(s)
	if s.mapEditor then return "not in the map editor: the base's company scripts do nothing there" end
	if s.mission then return "not in a mission: its start event is the mission's own (initMission)" end
	if not s.company.running then return "the base's company script (" .. tostring(s.company.script) .. ") is not running" end
	return nil
end

---------------------------------------------------------------------------------------------------------------------
-- town connections / town connect (remote_town_connect.lua)

M.TOWN_CONNECT_MAX_TOWNS = 64
M.TOWN_CONNECT_MAX_PAIRS = 256

-- a list of entity ids: "1,2" or { 1, 2 }. -> list, or nil and why
local function entityIds(v, what, most)
	local parts = {}
	if type(v) == "string" then
		for part in (v .. ","):gmatch("([^,]*),") do parts[#parts + 1] = part end
	elseif type(v) == "number" then
		parts[1] = v
	elseif type(v) == "table" then
		for i = 1, #v do parts[i] = v[i] end
	else
		return nil, what .. ": give entity ids separated by commas"
	end
	if #parts == 0 then return nil, what .. ": empty" end
	if #parts > most then return nil, what .. ": at most " .. most end
	local out, seen = {}, {}
	for _, x in ipairs(parts) do
		local e = wholeNumber(x)
		if e == nil or e < 0 or e > M.MAX_ENTITY_ID then return nil, what .. ": not an entity id: " .. tostring(x) end
		if seen[e] then return nil, what .. ": " .. e .. " twice" end
		seen[e] = true
		out[#out + 1] = e
	end
	return out
end

-- "801:802,802:803" or { { 801, 802 }, ... } (town entity ids) -> list of { a, b }, or nil and why
local function townPairs(v)
	local list = {}
	if type(v) == "string" then
		for part in (v .. ","):gmatch("([^,]*),") do
			local a, b = part:match("^%s*([^:]+):([^:]+)%s*$")
			if not a then return nil, "pairs: write town:town, e.g. 801:802 (not " .. part .. ")" end
			list[#list + 1] = { a, b }
		end
	elseif type(v) == "table" then
		for i = 1, #v do
			if type(v[i]) ~= "table" then return nil, "pairs: each a pair { town, town }" end
			list[i] = { v[i][1], v[i][2] }
		end
	else
		return nil, "pairs: write town:town,town:town"
	end
	if #list == 0 then return nil, "pairs: empty" end
	if #list > M.TOWN_CONNECT_MAX_PAIRS then return nil, "pairs: at most " .. M.TOWN_CONNECT_MAX_PAIRS end
	local out = {}
	for _, p in ipairs(list) do
		local a, b = wholeNumber(p[1]), wholeNumber(p[2])
		if not (a and b and a >= 0 and b >= 0 and a <= M.MAX_ENTITY_ID and b <= M.MAX_ENTITY_ID) then
			return nil, "pairs: not town ids: " .. tostring(p[1]) .. ":" .. tostring(p[2])
		end
		if a == b then return nil, "pairs: a town with itself (" .. a .. ")" end
		out[#out + 1] = { a, b }
	end
	return out
end

-- townConnections: entity (one town, optional). -> the request, or nil and why
function M.townConnectionsRequest(args)
	args = type(args) == "table" and args or {}
	local r = {}
	if args.indexBase ~= nil then
		if args.indexBase ~= 0 and args.indexBase ~= 1 then return nil, "indexBase must be 0 or 1" end
		r.indexBase = args.indexBase
	end
	if args.entity == nil then return r end
	local e = wholeNumber(args.entity)
	if e == nil or e < 0 or e > M.MAX_ENTITY_ID then return nil, "entity: a town's id (entities --kind town)" end
	r.entity = e
	return r
end

-- townConnect: auto (makeTownAutoDetectConnectionsCmd: detect connections over the roads there are) or build
-- (makeTownConnectWithIndustriesCmd: streets between the towns of the connections, and to all industries, as the
-- map editor's Generate). entities (towns; nil: all), pairs (build: town:town to add), default (build: add the
-- engine's default connections, as the editor's Propose Default Connections), keep (build: keep the street
-- connections there are; default true, false removes them), indexBase (0 or 1: how the engine numbers the towns
-- in its connections, when the map does not tell), dryRun. -> the request, or nil and why
function M.townConnectRequest(args)
	args = type(args) == "table" and args or {}
	local r = {}
	for _, k in ipairs({ "auto", "build", "default", "dryRun" }) do
		local v, err = flagArg(args, k)
		if v == nil then return nil, err end
		r[k] = v
	end
	if r.auto == r.build then return nil, "give auto (detect the connections over the roads) or build (streets), one of them" end
	if args.keep ~= nil and type(args.keep) ~= "boolean" then return nil, "keep must be true or false" end
	r.keep = args.keep ~= false
	if args.entities ~= nil then
		local list, err = entityIds(args.entities, "entities", M.TOWN_CONNECT_MAX_TOWNS)
		if not list then return nil, err end
		r.entities = list
	end
	if args.pairs ~= nil then
		local list, err = townPairs(args.pairs)
		if not list then return nil, err end
		r.pairs = list
	end
	if args.indexBase ~= nil then
		if args.indexBase ~= 0 and args.indexBase ~= 1 then return nil, "indexBase must be 0 or 1" end
		r.indexBase = args.indexBase
	end
	if r.auto and (r.pairs or r.default or args.keep ~= nil) then
		return nil, "pairs, default and keep go with build (auto only detects, it builds nothing)"
	end
	return r
end

-- how the engine numbers towns in a map's townConnections: 0 when an index 0 is there, 1 when the index n (the
-- number of towns) is, else nil (not told by these lists)
function M.townIndexBase(lists, n)
	local zero, top = false, false
	for _, list in ipairs(lists) do
		for _, p in ipairs(list or {}) do
			for _, i in ipairs({ tonumber(M.at(p, 1)), tonumber(M.at(p, 2)) }) do
				if i == 0 then zero = true end
				if i == n then top = true end
			end
		end
	end
	if zero and not top then return 0 end
	if top and not zero then return 1 end
	return nil
end

-- index pairs -> { { from, to } } of town entities (towns: the map's list in its order, each { entity, name }).
-- base nil: pairs left unresolved. An index out of range is kept with its entity nil
function M.townPairsResolved(raw, towns, base)
	local out = {}
	for _, p in ipairs(raw or {}) do
		local a, b = tonumber(M.at(p, 1)), tonumber(M.at(p, 2))
		local row = { index = { a, b } }
		if base ~= nil and a and b then
			local ta, tb = towns[a + 1 - base], towns[b + 1 - base]
			row.from = ta and ta.entity or nil
			row.to = tb and tb.entity or nil
			row.fromName = ta and ta.name or nil
			row.toName = tb and tb.name or nil
		end
		out[#out + 1] = row
	end
	return out
end

-- what build sends: the towns (the chosen ones, in the map's order) and the connections as index pairs into that
-- list in the engine's numbering. mapTowns: { { entity, name } } in the map's order; existing / defaults: the map's
-- townConnections and the engine's default ones (index pairs); base: the engine's numbering (nil: not known).
-- -> { townEntities, connections, pairs (as entity pairs), dropped }, or nil and why
function M.townConnectPlan(r, mapTowns, existing, defaults, base)
	-- nothing chosen and nothing added: the map's towns and pairs as they are, as the editor's Generate sends them
	-- (no numbering needed then), when every town has its entity
	if not r.entities and not r.pairs and not r.default then
		local all, ents = true, {}
		for i, t in ipairs(mapTowns) do
			if t.entity == nil then all = false end
			ents[i] = t.entity
		end
		if all then
			local conns = {}
			for i, p in ipairs(existing or {}) do conns[i] = { tonumber(M.at(p, 1)), tonumber(M.at(p, 2)) } end
			return { townEntities = ents, connections = conns,
				pairs = M.townPairsResolved(existing, mapTowns, base), dropped = 0, asMap = true }
		end
	end
	local pos = {}
	for i, t in ipairs(mapTowns) do if t.entity ~= nil then pos[t.entity] = i end end
	local chosen = {}
	if r.entities then
		for _, e in ipairs(r.entities) do
			if not pos[e] then return nil, "entity " .. e .. " is no town of this map (town connections lists them)" end
			chosen[e] = true
		end
	else
		for _, t in ipairs(mapTowns) do if t.entity ~= nil then chosen[t.entity] = true end end
	end
	local list = {}
	for _, t in ipairs(mapTowns) do if t.entity ~= nil and chosen[t.entity] then list[#list + 1] = t.entity end end
	local newIndex = {}
	for i, e in ipairs(list) do newIndex[e] = i end
	local wanted, seen, dropped = {}, {}, 0
	local function add(a, b)
		if a == nil or b == nil or a == b then dropped = dropped + 1; return end
		if not (newIndex[a] and newIndex[b]) then dropped = dropped + 1; return end
		local k = math.min(a, b) .. ":" .. math.max(a, b)
		if seen[k] then return end
		seen[k] = true
		wanted[#wanted + 1] = { a, b }
	end
	local fromMap = {} -- (index pairs into mapTowns, all of it, towns without an entity too)
	for _, p in ipairs(existing or {}) do fromMap[#fromMap + 1] = p end
	if r.default then for _, p in ipairs(defaults or {}) do fromMap[#fromMap + 1] = p end end
	if #fromMap > 0 and base == nil then
		return nil, "how the engine numbers the towns in its connections is not known on this map (no index 0 or "
			.. #mapTowns .. " in them): give indexBase 0 or 1"
	end
	for _, row in ipairs(M.townPairsResolved(fromMap, mapTowns, base)) do add(row.from, row.to) end
	for _, p in ipairs(r.pairs or {}) do
		if not (pos[p[1]] and pos[p[2]]) then
			return nil, "pairs: " .. p[1] .. ":" .. p[2] .. " is not two towns of this map"
		end
		if not (newIndex[p[1]] and newIndex[p[2]]) then
			return nil, "pairs: " .. p[1] .. ":" .. p[2] .. " has a town that is not among entities"
		end
		add(p[1], p[2])
	end
	if #wanted > 0 and base == nil then
		return nil, "how the engine numbers the towns in its connections is not known on this map: give indexBase 0 or 1"
	end
	local conns = {}
	for i, p in ipairs(wanted) do conns[i] = { newIndex[p[1]] - 1 + base, newIndex[p[2]] - 1 + base } end
	return { townEntities = list, connections = conns, pairs = wanted, dropped = dropped }
end

---------------------------------------------------------------------------------------------------------------------
-- around (read only, remote_around.lua): what stands near a point, one entry per entity with its kind and box

M.AROUND_RADIUS = { default = 100, max = 2000 } -- m
M.AROUND_LIMIT = { default = 200, max = 2000 } -- entries listed (nearest first); more are counted, not listed
M.AROUND_SCAN_MAX = 10000 -- entities the octree gives that are looked at; more: truncated (dropped says how many)
-- the time the entities are looked at for, in one frame of the GUI: past it the rest is left (timeTruncated)
M.AROUND_TIME_MS = 2000
-- every kind an entry can have; the default leaves out nodes (each road end: the pieces are listed) and what moves
M.AROUND_KINDS = { "street", "track", "node", "town_building", "station", "depot", "industry", "construction",
	"field", "asset", "town", "model", "moving", "other", "map" }
-- map: an entity whose box spans AROUND_MAP_SIZE both ways (the terrain, the world or a grid over the map) never
-- stands in a build's way (a road depot's fit met entity 2, a box 14,336 m square, at every place, 2026-11-23):
-- off unless asked for
M.AROUND_DEFAULT_OFF = { node = true, moving = true, map = true }
M.AROUND_MAP_SIZE = 2000 -- m, both sides: more than any station or industry, less than the smallest map
-- a road or track piece is a line with a width: half of these, a guess (not read from the street type)
M.AROUND_HALF_WIDTH = { street = 6, track = 3 }

-- at ("x,y" or a list), radius, kinds (a list or "a,b"; "all": every kind), limit. -> the request, or nil and why
function M.aroundRequest(args)
	args = type(args) == "table" and args or {}
	if args.at == nil then return nil, "give at (x,y in metres)" end
	local p, err = M.numberList(args.at, 3)
	if not p then return nil, "at: " .. err end
	if #p < 2 then return nil, "at needs x,y (finite numbers)" end
	local L = M.BUILD_LIMITS.xy
	if math.abs(p[1]) > L or math.abs(p[2]) > L then return nil, "at: x and y must be within " .. L end
	local r = M.AROUND_RADIUS.default
	if args.radius ~= nil then
		r = tonumber(args.radius)
		if not finite(r) or r <= 0 or r > M.AROUND_RADIUS.max then
			return nil, string.format("radius must be more than 0 and at most %g m", M.AROUND_RADIUS.max)
		end
	end
	local limit = M.AROUND_LIMIT.default
	if args.limit ~= nil then
		limit = wholeNumber(args.limit)
		if limit == nil or limit < 1 or limit > M.AROUND_LIMIT.max then
			return nil, "limit must be a whole number 1-" .. M.AROUND_LIMIT.max
		end
	end
	local known, kinds = {}, {}
	for _, k in ipairs(M.AROUND_KINDS) do known[k] = true end
	if args.kinds == nil then
		for _, k in ipairs(M.AROUND_KINDS) do if not M.AROUND_DEFAULT_OFF[k] then kinds[k] = true end end
	else
		local list = args.kinds
		if type(list) == "string" then
			local t = {}
			for part in (list .. ","):gmatch("([^,]*),") do t[#t + 1] = part end
			list = t
		end
		if type(list) ~= "table" or #list == 0 then return nil, "kinds: give kind names separated by commas" end
		for _, k in ipairs(list) do
			k = type(k) == "string" and k:gsub("^%s+", ""):gsub("%s+$", "") or k
			if k == "all" then
				for _, a in ipairs(M.AROUND_KINDS) do kinds[a] = true end
			elseif known[k] then
				kinds[k] = true
			else
				return nil, "kinds: unknown kind " .. tostring(k) .. " (one of all, " .. table.concat(M.AROUND_KINDS, ", ") .. ")"
			end
		end
	end
	if args.lanes ~= nil and type(args.lanes) ~= "boolean" then return nil, "lanes must be true or false" end
	return { x = p[1], y = p[2], radius = r, limit = limit, kinds = kinds, lanes = args.lanes == true }
end

-- lanes (read only, remote_lanes.lua): edges ("a,b" or a list of road / track piece ids, 1-EDGE_LANES_MAX),
-- network (default true: the transport network's edges too) -> the request, or nil and why
M.EDGE_LANES_MAX = 20
function M.edgeLanesRequest(args)
	args = type(args) == "table" and args or {}
	local list = args.edges
	if type(list) == "number" then list = { list } end
	if type(list) == "string" then
		local t = {}
		for part in (list .. ","):gmatch("([^,]*),") do t[#t + 1] = part end
		list = t
	end
	if type(list) ~= "table" or #list == 0 then return nil, "edges: give piece ids separated by commas" end
	if #list > M.EDGE_LANES_MAX then return nil, "edges: at most " .. M.EDGE_LANES_MAX .. " pieces" end
	local out = {}
	for _, x in ipairs(list) do
		local n = tonumber(type(x) == "string" and x:gsub("^%s+", ""):gsub("%s+$", "") or x)
		if n == nil or n ~= math.floor(n) or n < 0 or n > 2 ^ 31 then
			return nil, "edges: " .. tostring(x) .. " is no entity id (a whole number, 0 or more)"
		end
		out[#out + 1] = n
	end
	if args.network ~= nil and type(args.network) ~= "boolean" then return nil, "network must be true or false" end
	return { edges = out, network = args.network ~= false }
end

-- strips (read only, remote_strips.lua): edges ("a,b", a list or one id: 1-STRIPS_EDGES_MAX track pieces) or at
-- (x,y) and radius (default STRIPS_RADIUS.default m), not both; limit (strips per answer, 1-STRIPS_LIMIT.max) ->
-- { edges } or { x, y, radius }, with limit; or nil and why
M.STRIPS_EDGES_MAX = 20
M.STRIPS_RADIUS = { default = 30, max = 500 } -- m (a strip runs on beyond the circle: a small circle is enough)
M.STRIPS_LIMIT = { default = 20, max = 40 } -- (remote_strips.lua's STRIPS_MAX)
function M.stripsRequest(args)
	args = type(args) == "table" and args or {}
	local limit = M.STRIPS_LIMIT.default
	if args.limit ~= nil then
		limit = wholeNumber(args.limit)
		if limit == nil or limit < 1 or limit > M.STRIPS_LIMIT.max then
			return nil, "limit must be a whole number 1-" .. M.STRIPS_LIMIT.max
		end
	end
	if args.edges ~= nil and args.at ~= nil then return nil, "give edges or at, not both" end
	if args.edges ~= nil then
		local r, err = M.edgeLanesRequest({ edges = args.edges })
		if not r then return nil, err end
		if #r.edges > M.STRIPS_EDGES_MAX then return nil, "edges: at most " .. M.STRIPS_EDGES_MAX .. " pieces" end
		return { edges = r.edges, limit = limit }
	end
	if args.at == nil then return nil, "give edges (piece ids) or at (x,y in metres)" end
	local p, err = M.numberList(args.at, 3)
	if not p then return nil, "at: " .. err end
	if #p < 2 then return nil, "at needs x,y (finite numbers)" end
	local L = M.BUILD_LIMITS.xy
	if math.abs(p[1]) > L or math.abs(p[2]) > L then return nil, "at: x and y must be within " .. L end
	local r = M.STRIPS_RADIUS.default
	if args.radius ~= nil then
		r = tonumber(args.radius)
		if not finite(r) or r <= 0 or r > M.STRIPS_RADIUS.max then
			return nil, string.format("radius must be more than 0 and at most %g m", M.STRIPS_RADIUS.max)
		end
	end
	return { x = p[1], y = p[2], radius = r, limit = limit }
end

-- a transf's turn about the vertical (radians) from its first column (m11, m12: cos, sin); nil when not readable
function M.transfAngle(m11, m12)
	if not (finite(m11) and finite(m12)) or (m11 == 0 and m12 == 0) then return nil end
	return math.atan2(m12, m11)
end

-- a point in a construction's own frame: place = { x, y, z, angle } -> { dx, dy, dz } (dx along its x axis)
function M.toLocal(place, x, y, z)
	local a = place.angle or 0
	local ox, oy = x - place.x, y - place.y
	local c, s = math.cos(a), math.sin(a)
	local function r3(v) return math.floor(v * 1000 + 0.5) / 1000 end
	return { dx = r3(c * ox + s * oy), dy = r3(-s * ox + c * oy),
		dz = (z and place.z) and r3(z - place.z) or nil }
end

-- the distance in the plane from (px, py) to a box { x0, y0, x1, y1 } (0 inside it)
function M.distToBox(px, py, b)
	local dx = math.max(b.x0 - px, 0, px - b.x1)
	local dy = math.max(b.y0 - py, 0, py - b.y1)
	return math.sqrt(dx * dx + dy * dy)
end

-- the distance in the plane from (px, py) to the segment a-b ({ x, y } each)
function M.distToSegment(px, py, a, b)
	local vx, vy = b.x - a.x, b.y - a.y
	local L2 = vx * vx + vy * vy
	local t = L2 > 0 and ((px - a.x) * vx + (py - a.y) * vy) / L2 or 0
	t = math.max(0, math.min(1, t))
	local qx, qy = a.x + t * vx, a.y + t * vy
	return math.sqrt((px - qx) ^ 2 + (py - qy) ^ 2)
end

-- a bounding volume's bbox (Box3 with min / max Vec3f, or the engine's userdata) -> { x0, y0, z0, x1, y1, z1 } or nil
function M.boxOf(bb)
	local lo, hi = bb and M.field(bb, "min"), bb and M.field(bb, "max")
	local x0, y0, z0 = tonumber(lo and M.field(lo, "x")), tonumber(lo and M.field(lo, "y")), tonumber(lo and M.field(lo, "z"))
	local x1, y1, z1 = tonumber(hi and M.field(hi, "x")), tonumber(hi and M.field(hi, "y")), tonumber(hi and M.field(hi, "z"))
	if not (finite(x0) and finite(y0) and finite(x1) and finite(y1)) then return nil end
	return { x0 = math.min(x0, x1), y0 = math.min(y0, y1), z0 = z0, x1 = math.max(x0, x1), y1 = math.max(y0, y1), z1 = z1 }
end

---------------------------------------------------------------------------------------------------------------------
-- running costs (remote_runcost.lua, remote_gs.script.lua): a vehicle model's running-cost fields read, and written
-- at run time for a measurement (does the engine bill a rewritten value?). runningCosts reads only (the GUI's view);
-- runningCostsSet writes, test saves only (tf3ctl names the loaded save in _testSave, as for road --ignore-errors),
-- through the game script (where "script", the way price_probe wrote metadata.cost.price in 2026-11-16) or in the
-- GUI's own Lua state (where "gui"). finance reads the finance table and the vehicles' running costs (read only).

M.COMMANDS.runningCosts = true
M.COMMANDS.runningCostsSet = true
M.COMMANDS.finance = true
M.CHANGES_GAME.runningCostsSet = true

-- the event the GUI sends the game script (makeScriptingSendEventCmd's id and names); the game script only listens
-- while the mod setting gameScript is on (it subscribes in its update then)
M.RUNCOST_EVENT_ID = M.RUNCOST_EVENT_ID -- (set near the top: scriptEventRequest refuses it)
-- (names of their own: subscribeToEvent goes by the name, and another mod's event may be called "write")
M.RUNCOST_EVENT_WRITE = "hummer_remote_probe.runningCosts.write"
M.RUNCOST_EVENT_READ = "hummer_remote_probe.runningCosts.read"
M.RUNCOST_WAIT_SEC = 15

-- the fields read: metadata.cost and metadata.maintenance (api/type.d.tl Model.Metadata: Cost { price, priceScale },
-- Maintenance { lifespan, runningCosts, runningCostScale, maintenanceScale, topSpeedMaintenanceFactorPenaltyPerLevel })
M.RUNCOST_READ = {
	{ "cost", "price" }, { "cost", "priceScale" },
	{ "maintenance", "lifespan" }, { "maintenance", "runningCosts" }, { "maintenance", "runningCostScale" },
	{ "maintenance", "maintenanceScale" }, { "maintenance", "topSpeedMaintenanceFactorPenaltyPerLevel" },
}
-- the fields that may be written (all in metadata.maintenance): what a running or maintenance bill could be made of
M.RUNCOST_WRITABLE = { runningCosts = "maintenance", runningCostScale = "maintenance", maintenanceScale = "maintenance" }
M.RUNCOST_SET_MAX = 1e9
M.RUNCOST_SCALE_MAX = 100

-- the model argument: an id (a whole number, or digits) or a part of the file name
local function modelQuery(v)
	if type(v) == "number" and v == math.floor(v) and v >= 0 then return string.format("%d", v) end
	if type(v) == "string" and v:find("%S") and #v <= 512 and not v:find("%c") then return v:match("^%s*(.-)%s*$") end
	return nil
end

-- ops: { { field, set = n } or { field, scale = k } }, at most one per field. Returns the checked list or nil + why
function M.runningCostOps(ops)
	if type(ops) ~= "table" then return nil, "ops must be a list of { field, set } or { field, scale }" end
	local out, seen = {}, {}
	for i, op in ipairs(ops) do
		if type(op) ~= "table" then return nil, "ops[" .. i .. "] must be { field, set } or { field, scale }" end
		local f = op.field
		if type(f) ~= "string" or M.RUNCOST_WRITABLE[f] == nil then
			local names = {}
			for k in pairs(M.RUNCOST_WRITABLE) do names[#names + 1] = k end
			table.sort(names)
			return nil, "field must be one of " .. table.concat(names, ", ") .. " (got " .. tostring(f) .. ")"
		end
		if seen[f] then return nil, f .. " is given twice" end
		seen[f] = true
		if (op.set == nil) == (op.scale == nil) then return nil, f .. ": give set or scale (one of them)" end
		if op.set ~= nil then
			if not finite(op.set) or op.set < 0 or op.set > M.RUNCOST_SET_MAX then
				return nil, f .. ": set must be a number from 0 to " .. string.format("%d", M.RUNCOST_SET_MAX)
			end
			out[#out + 1] = { field = f, group = M.RUNCOST_WRITABLE[f], set = op.set }
		else
			if not finite(op.scale) or op.scale <= 0 or op.scale > M.RUNCOST_SCALE_MAX then
				return nil, f .. ": scale must be a number above 0 and at most " .. M.RUNCOST_SCALE_MAX
			end
			out[#out + 1] = { field = f, group = M.RUNCOST_WRITABLE[f], scale = op.scale }
		end
	end
	if #out == 0 then return nil, "ops must name at least one field" end
	return out
end

-- runningCosts (read): model, limit (vehicles of the model listed, default 20, 0-50).
-- runningCostsSet (write): model, ops, where ("script", the default, or "gui"), _testSave (a test save's name,
-- tf3ctl's word: a second fence, as for road --ignore-errors). Returns the checked args or nil + why
M.RUNCOST_VEHICLES = 20
M.RUNCOST_VEHICLES_MAX = 50
function M.runningCostsArgs(args, write)
	args = type(args) == "table" and args or {}
	local q = modelQuery(args.model)
	if not q then return nil, "give model: an id or a part of the file name (models --grep lists them)" end
	local out = { model = q, limit = M.RUNCOST_VEHICLES }
	if args.limit ~= nil then
		local n = tonumber(args.limit)
		if n == nil or n ~= math.floor(n) or n < 0 or n > M.RUNCOST_VEHICLES_MAX then
			return nil, "limit must be a whole number from 0 to " .. M.RUNCOST_VEHICLES_MAX
		end
		out.limit = n
	end
	if not write then
		if args.ops ~= nil or args.where ~= nil then
			return nil, "ops and where go with runningCostsSet (runningCosts only reads)"
		end
		return out
	end
	if not M.testSaveOrCoop(args._testSave, args._testSaveRules, args._coop) then
		return nil, "runningCostsSet is for test saves only (tf3ctl names the loaded save; " .. tostring(args._testSave)
			.. " is no test save's name): nothing written"
	end
	local ops, err = M.runningCostOps(args.ops)
	if not ops then return nil, err end
	local where = args.where == nil and "script" or args.where
	if where ~= "script" and where ~= "gui" then return nil, "where must be script or gui" end
	out.ops, out.where, out.testSave, out.testSaveRules = ops, where, args._testSave, M.testSaveRules(args._testSaveRules)
	out.coop = coopOwner(args._coop)
	return out
end

-- the value each op writes, from the value read now in the Lua state that writes: { field, group, from, to } or nil
-- + why (a field that is not a number cannot be scaled; a negative one, as a -1 the base did not fill in, neither)
function M.runningCostTargets(before, ops)
	local out = {}
	for _, op in ipairs(ops) do
		local from = type(before) == "table" and type(before[op.group]) == "table" and before[op.group][op.field] or nil
		local to = op.set
		if op.scale then
			if type(from) ~= "number" then return nil, op.field .. " cannot be scaled: it reads " .. tostring(from) end
			if from < 0 then return nil, op.field .. " cannot be scaled: it reads " .. tostring(from) .. " (set it)" end
			to = from * op.scale
		end
		out[#out + 1] = { field = op.field, group = op.group, from = from, to = to }
	end
	return out
end

-- the game script's request: what the GUI hands makeScriptingSendEventCmd (plain values only)
function M.runningCostRequest(req, modelId, a)
	local ops = {}
	for _, op in ipairs(a.ops or {}) do ops[#ops + 1] = { field = op.field, set = op.set, scale = op.scale } end
	return { req = req, model = modelId, ops = ops, testSave = a.testSave, coop = coopOwner(a.coop),
		testSaveRules = testSaveRulesCopy(a.testSaveRules) }
end

-- the game script checks the request again (a script event can be sent by hand: script-event): the same rules
function M.runningCostRequestChecked(p)
	if type(p) ~= "table" then return nil, "no request" end
	local req, model = tonumber(p.req), tonumber(p.model)
	if req == nil or model == nil or model < 0 or model ~= math.floor(model) then return nil, "req and model must be numbers" end
	if not M.testSaveOrCoop(p.testSave, p.testSaveRules, p.coop) then
		return nil, "for test saves only (" .. tostring(p.testSave) .. " is no test save's name): nothing written"
	end
	local ops, err = M.runningCostOps(p.ops)
	if not ops then return nil, err end
	return { req = req, model = model, ops = ops }
end

-- finance: columns (of the finance table, 1-8, default 4), vehicles (entity ids, at most 50), since (a game time:
-- the vehicles' and the fleet's running costs from then to now; default: one twelfth of a year back)
M.FINANCE_COLUMNS = 4
M.FINANCE_COLUMNS_MAX = 8
function M.financeArgs(args)
	args = type(args) == "table" and args or {}
	local out = { columns = M.FINANCE_COLUMNS }
	if args.columns ~= nil then
		local n = tonumber(args.columns)
		if n == nil or n ~= math.floor(n) or n < 1 or n > M.FINANCE_COLUMNS_MAX then
			return nil, "columns must be a whole number from 1 to " .. M.FINANCE_COLUMNS_MAX
		end
		out.columns = n
	end
	if args.vehicles ~= nil then
		if type(args.vehicles) ~= "table" then return nil, "vehicles must be a list of entity ids" end
		local list, seen = {}, {}
		for _, e in ipairs(args.vehicles) do
			local n = entityArg(e)
			if n == nil then return nil, "vehicles must be a list of entity ids (whole numbers >= 0)" end
			if not seen[n] then seen[n] = true; list[#list + 1] = n end
		end
		if #list > M.MAX_VEHICLE_ENTITIES then return nil, "at most " .. M.MAX_VEHICLE_ENTITIES .. " vehicles at once" end
		out.vehicles = list
	end
	if args.since ~= nil then
		local n = tonumber(args.since)
		if not finite(n) or n < 0 then return nil, "since must be a game time (a number >= 0)" end
		out.since = math.floor(n)
	end
	return out
end

-- The fields of RUNCOST_READ as one Lua state sees them: { cost = { price, priceScale }, maintenance = { ... } }, a
-- field nil when it cannot be read; nil + why when the model or its metadata cannot be read. rep: api.res.modelRep
function M.readRunningCostFields(rep, id)
	local okG, md = pcall(function() return rep.get(id).metadata end)
	if not okG or md == nil then return nil, "modelRep.get(" .. tostring(id) .. ").metadata: " .. tostring(md) end
	local out = { cost = {}, maintenance = {} }
	for _, gf in ipairs(M.RUNCOST_READ) do
		local ok, v = pcall(function() return md[gf[1]][gf[2]] end)
		if ok then out[gf[1]][gf[2]] = tonumber(v) end
	end
	return out
end

function M.closeTo(a, b)
	if type(a) ~= "number" or type(b) ~= "number" then return false end
	return math.abs(a - b) <= 1e-5 * math.max(1, math.abs(b))
end

-- Writes each target straight into the object modelRep.get hands out (rep.get(id).metadata.<group>.<field> = to),
-- as price_probe wrote metadata.cost.price (direct, 2026-11-16), then reads it back. One entry per target: { field,
-- from, to, ok, error (the engine's words), readBack }
function M.writeRunningCosts(rep, id, targets)
	local out = {}
	for _, t in ipairs(targets) do
		local ok, err = pcall(function() rep.get(id).metadata[t.group][t.field] = t.to end)
		local okR, back = pcall(function() return rep.get(id).metadata[t.group][t.field] end)
		out[#out + 1] = { field = t.field, from = t.from, to = t.to, ok = ok,
			error = (not ok) and tostring(err) or nil, readBack = okR and tonumber(back) or nil,
			readBackError = (not okR) and tostring(back) or nil,
			-- a write that raised nothing but did not stick (a copy handed out, say). Within 1e-5 of the value: the
			-- engine may keep the field as a float (not known)
			stuck = ok and okR and M.closeTo(tonumber(back), t.to) or false }
	end
	return out
end

---------------------------------------------------------------------------------------------------------------------
-- collision detail (build / road --collision-detail): every field ProposalData has by the API's types
-- (api/tealdef/api/type.d.tl:2722-2784, ProposalData and its records; Box3f 868, Vec3f 583, Vec2f 500, EdgePos 1203,
-- EdgeId 1188, TpNetLinkProposal 2474; engine.d.tl BoundingVolume 225, BaseParallelStrip 210, TransportNetwork 1363),
-- copied out of the engine's object as plain JSON. Why: the answer's collisions / hits name what is in the way, not
-- which part of it or how high (a T pier refused at 20 m where 15 m of room was thought enough, 2026-11-24); what
-- the engine hands back beyond that is only known by reading all of it. Read field by field under pcall: a field
-- that raises is named with its error (unread), one that reads nil is named (absent), lists and maps longer than
-- the limit are cut and say so (truncated); keys the types do not name are listed where they can be seen (a plain
-- table's own keys, a userdata's metatable keys: unlisted), and a few guessed names are tried on the collision's
-- records (guessed: only those that read something). Read only: nothing is called but # and indexing.
M.COLLISION_DETAIL_LIMITS = { items = 40, depth = 10, values = 4000, unlisted = 24 }

local SH = {} -- the shapes, by the types' names
SH.vec3 = { vec = { "x", "y", "z" } }
SH.vec2 = { vec = { "x", "y" } }
SH.box3 = { box = true }
SH.entity = { entity = true }
SH.scalar = { scalar = true }
SH.edgeId = { record = { { "entity", SH.entity }, { "index", SH.scalar } } }
SH.edgePos = { record = { { "edgeId", SH.edgeId }, { "param", SH.scalar } } }
SH.proposalData = { record = {
	{ "collisionInfo", { record = {
		-- (EntityData: entity only in the types; the guesses are tried on it, see guessed)
		{ "collisionEntities", { list = { record = { { "entity", SH.entity } }, guess = true } } },
		-- (trees and rocks taken away on their own, util.d.tl getAutoRemovalEntityImpact: entity -> pairs of ints)
		{ "autoRemovalEntity2models", { map = { list = { list = SH.scalar } } } },
		{ "buildingEntities", { list = SH.entity } },
		{ "removableModules", { list = SH.entity } },
	}, guess = true } },
	{ "errorState", { record = {
		{ "critical", SH.scalar }, { "messages", { list = SH.scalar } }, { "warnings", { list = SH.scalar } },
		{ "infos", { list = SH.scalar } },
	} } },
	{ "old2new", { map = SH.scalar } },
	{ "toAddData", { list = { record = {
		{ "boundingVolume", { record = { { "bbox", SH.box3 } } } },
		-- (Station component: no fields in the types worth copying here; its text and size)
		{ "subconstructionDatas", { list = { record = { { "station", { any = true } } } } } },
	} } } },
	{ "parallelProposal", { record = {
		{ "toAdd", { list = { record = { { "rangeGroups", { list = { list = { record = {
			{ "edge", SH.entity }, { "bounds", { list = SH.scalar } } } } } } } } } } },
		{ "toRemove", { list = SH.entity } },
	} } },
	{ "terrainPreviewHeightModLocations", { list = SH.vec3 } },
	{ "terrainPreviewHeightModCutFill", { list = SH.vec2 } },
	-- (a transport network's lists by their lengths only: the whole graph is not about the collision)
	{ "entity2tn", { map = { record = { { "nodes", { size = true } }, { "edges", { size = true } },
		{ "turnaroundEdges", { size = true } } } } } },
	{ "tpNetLinkProposal", { record = {
		{ "toRemove", { list = { record = { { "link", { list = SH.edgePos } } } } } },
		{ "toAdd", { list = { record = { { "link", { list = SH.edgePos } } } } } },
	} } },
	{ "costs", SH.scalar },
} }
M.COLLISION_DETAIL_SHAPE = SH.proposalData
-- names not in the types, tried on the collision's records: a field the engine binds that its types leave out
-- would read here (guesses: none of them is known to be there)
M.COLLISION_DETAIL_GUESSES = { "type", "kind", "position", "pos", "model", "models", "modelIndex", "modelId",
	"boundingVolume", "bbox", "box", "part", "edge", "node", "height", "flags", "reason", "entity0", "entity1",
	"other", "point", "data" }

-- one value out: a number, boolean or string as it is; anything else its text
local function scalarOf(v)
	local t = type(v)
	if t == "number" then return finite(v) and v or tostring(v) end
	if t == "boolean" or t == "string" then return v end
	return tostring(v)
end

function M.collisionDetail(data, where, limits)
	local L = {}
	for k, v in pairs(M.COLLISION_DETAIL_LIMITS) do L[k] = v end
	for k, v in pairs(limits or {}) do L[k] = v end
	local st = { values = 0, absent = {}, unread = {}, truncated = {}, unlisted = {}, guessed = {} }
	local function get(v, k)
		local ok, x = pcall(function() return v[k] end)
		return ok, x
	end
	local function count()
		st.values = st.values + 1
		return st.values <= L.values
	end
	-- the keys of v the shape does not name: a plain table's own (pairs), a userdata's metatable's and its
	-- __index table's (getmetatable may not be there: then none)
	local function unlisted(v, known, path)
		if #st.unlisted >= L.unlisted then return end
		local keys, seen = {}, {}
		local function take(k)
			if type(k) == "string" and not k:find("^__") and not known[k] and not seen[k] then
				seen[k] = true
				keys[#keys + 1] = k
			end
		end
		if type(v) == "table" then
			pcall(function() for k in pairs(v) do take(k) end end)
		else
			local okM, mt = pcall(function() return getmetatable(v) end)
			if okM and type(mt) == "table" then
				pcall(function() for k in pairs(mt) do take(k) end end)
				local okI, idx = pcall(function() return mt.__index end)
				if okI and type(idx) == "table" then pcall(function() for k in pairs(idx) do take(k) end end) end
			end
		end
		if #keys > 0 then
			table.sort(keys)
			st.unlisted[#st.unlisted + 1] = { path = path, keys = M.array(keys) }
		end
	end
	local read
	-- a list: by # and [i] (an engine vector or a table), the first L.items
	local function list(v, shape, path, depth)
		local okN, n = pcall(function() return #v end)
		if not okN or type(n) ~= "number" then
			st.unread[#st.unread + 1] = { path = path, error = "not a list (#: " .. tostring(okN and n or n) .. ")",
				text = tostring(v) }
			return nil
		end
		local out = {}
		local keep = math.min(n, L.items)
		for i = 1, keep do
			if st.values > L.values then keep = i - 1; break end
			local ok, x = get(v, i)
			local p = path .. "[" .. i .. "]"
			if not ok then
				st.unread[#st.unread + 1] = { path = p, error = tostring(x) }
				out[#out + 1] = false
			else
				local r = read(x, shape, p, depth + 1)
				if r == nil then r = false end -- (a hole would end the JSON list: false for nil)
				out[#out + 1] = r
			end
		end
		if keep < n then st.truncated[#st.truncated + 1] = { path = path, total = n, kept = keep } end
		return M.array(out)
	end
	-- a map: pairs (a Lua table or an engine map that walks), else its asTable; -> { { key, value } } by key, as the
	-- keys are entities (numbers), which JSON keys are not
	local function map(v, shape, path, depth)
		local keys, vals = {}, {}
		local ok, err = pcall(function() for k, x in pairs(v) do keys[#keys + 1] = k; vals[k] = x end end)
		if not ok then
			local at = select(2, get(v, "asTable"))
			local okT, t = false, nil
			if type(at) == "function" then okT, t = pcall(at, v) end
			if okT and type(t) == "table" then
				keys, vals = {}, {}
				for k, x in pairs(t) do keys[#keys + 1] = k; vals[k] = x end
			else
				st.unread[#st.unread + 1] = { path = path, error = "not a map (pairs: " .. tostring(err) .. ")",
					text = tostring(v) }
				return nil
			end
		end
		table.sort(keys, function(a, b)
			if type(a) == type(b) and (type(a) == "number" or type(a) == "string") then return a < b end
			return tostring(a) < tostring(b)
		end)
		local out = {}
		local keep = math.min(#keys, L.items)
		for i = 1, keep do
			if st.values > L.values then keep = i - 1; break end
			local k = keys[i]
			local r = read(vals[k], shape, path .. "[" .. tostring(k) .. "]", depth + 1)
			out[#out + 1] = { key = scalarOf(k), value = r }
		end
		if keep < #keys then st.truncated[#st.truncated + 1] = { path = path, total = #keys, kept = keep } end
		return M.array(out)
	end
	-- anything the types do not shape: a scalar, a table walked, a userdata by its text and length
	-- (counted in the value budget, and a table met again on the way down is not walked again: a cycle, or a
	-- large tree, would hold the GUI thread)
	local function any(v, path, depth, seen)
		local t = type(v)
		if t ~= "table" and t ~= "userdata" then return scalarOf(v) end
		if not count() then return nil end
		seen = seen or {}
		if seen[v] then return { text = tostring(v), again = true } end
		seen[v] = true
		local out = { text = tostring(v) }
		local okN, n = pcall(function() return #v end)
		if okN and type(n) == "number" then out.size = n end
		if t == "table" and depth < L.depth then
			local fields, cut = {}, false
			pcall(function()
				local i = 0
				for k, x in pairs(v) do
					i = i + 1
					if i > L.items or st.values > L.values then cut = true; break end
					fields[tostring(k)] = any(x, path .. "." .. tostring(k), depth + 1, seen)
				end
			end)
			out.fields = fields
			if cut then st.truncated[#st.truncated + 1] = { path = path, kept = L.items } end
		end
		return out
	end
	function read(v, shape, path, depth)
		if v == nil then return nil end
		if not count() then return nil end
		if depth > L.depth then
			st.truncated[#st.truncated + 1] = { path = path, reason = "depth " .. L.depth }
			return nil
		end
		if shape.scalar then return scalarOf(v) end
		if shape.entity then return tonumber(v) or scalarOf(v) end
		if shape.size then
			local ok, n = pcall(function() return #v end)
			return { size = ok and tonumber(n) or nil, error = not ok and tostring(n) or nil }
		end
		if shape.vec then
			local out = {}
			for _, k in ipairs(shape.vec) do
				local ok, x = get(v, k)
				if ok then out[k] = tonumber(x) else st.unread[#st.unread + 1] = { path = path .. "." .. k, error = tostring(x) } end
			end
			return out
		end
		if shape.box then
			local b = M.boxOf(v)
			if not b then st.unread[#st.unread + 1] = { path = path, error = "no min / max x, y read", text = tostring(v) } end
			return b
		end
		if shape.list then return list(v, shape.list, path, depth) end
		if shape.map then return map(v, shape.map, path, depth) end
		if shape.any then return any(v, path, depth) end
		local out, known = {}, {}
		for _, f in ipairs(shape.record) do
			local name, sub = f[1], f[2]
			known[name] = true
			known[name .. "_native"] = true -- (the same list as a native vector: not read twice)
			local p = path == "" and name or (path .. "." .. name)
			local ok, x = get(v, name)
			if not ok then
				st.unread[#st.unread + 1] = { path = p, error = tostring(x) }
			elseif x == nil then
				st.absent[#st.absent + 1] = p
			else
				local r = read(x, sub, p, depth + 1)
				if r ~= nil then out[name] = r end
			end
		end
		unlisted(v, known, path == "" and "(ProposalData)" or path)
		if shape.guess and type(v) == "userdata" then
			for _, g in ipairs(M.COLLISION_DETAIL_GUESSES) do
				if not known[g] then
					local ok, x = get(v, g)
					if ok and x ~= nil and #st.guessed < L.unlisted then
						st.guessed[#st.guessed + 1] = { path = path .. "." .. g, value = any(x, path .. "." .. g, depth + 1) }
					end
				end
			end
		end
		return out
	end
	local out = { from = where, types = "api/tealdef/api/type.d.tl ProposalData (2722-2784)",
		limits = { items = L.items, depth = L.depth, values = L.values } }
	if data == nil then
		out.none = true
		return out
	end
	local okR, fields = pcall(read, data, SH.proposalData, "", 0)
	if okR then out.fields = fields else out.error = tostring(fields) end
	if st.values > L.values then out.valuesCut = string.format("more than %d values: the rest not read", L.values) end
	out.absent = #st.absent > 0 and M.array(st.absent) or nil
	out.unread = #st.unread > 0 and M.array(st.unread) or nil
	out.truncated = #st.truncated > 0 and M.array(st.truncated) or nil
	out.unlisted = #st.unlisted > 0 and M.array(st.unlisted) or nil
	out.guessed = #st.guessed > 0 and M.array(st.guessed) or nil
	return out
end

-- how each box in the way (hits[i].box, remote_around.lua) meets each box of the proposal's own (mine: the new
-- constructions' boxes, or a road piece's from its ends): the overlap in x, y and z, or how far apart they are on
-- each axis (gap > 0: apart; a height unknown on either side: no z). Boxes are axis aligned: a T pier's box runs from
-- its foot to its beam, so an overlap here says the boxes meet, not which model does
function M.collisionOverlaps(mine, hits)
	local out = {}
	for _, h in ipairs(hits or {}) do
		local hb = h.box
		for i, m in ipairs(mine or {}) do
			if hb and m then
				local o = { entity = h.id, kind = h.kind, name = h.name, mine = i, box = hb }
				local axes = { { "x", hb.x0, hb.x1, m.x0, m.x1 }, { "y", hb.y0, hb.y1, m.y0, m.y1 },
					{ "z", hb.z0, hb.z1, m.z0, m.z1 } }
				local all = true
				o.overlap, o.gap = {}, {}
				for _, a in ipairs(axes) do
					local k, a0, a1, b0, b1 = a[1], a[2], a[3], a[4], a[5]
					if finite(a0) and finite(a1) and finite(b0) and finite(b1) then
						-- (a box from a piece's ends may run downhill: z0 above z1, remote_around.lua)
						a0, a1 = math.min(a0, a1), math.max(a0, a1)
						b0, b1 = math.min(b0, b1), math.max(b0, b1)
						local lo, hi = math.max(a0, b0), math.min(a1, b1)
						if hi >= lo then o.overlap[k] = M.array({ lo, hi }) else o.gap[k] = lo - hi; all = false end
					elseif k == "z" then
						o.noZ = true
					end
				end
				o.meet = all
				if next(o.gap) == nil then o.gap = nil end
				out[#out + 1] = o
			end
		end
	end
	return #out > 0 and M.array(out) or nil
end

---------------------------------------------------------------------------------------------------------------------
-- other mods' commands (remote_modext.lua): a mod that ships EXT_FILE gets its own commands through the probe
-- (tf3ctl mod --list, tf3ctl mod <modId> <command> [JSON]). The pure parts are here: the file's table checked, the
-- call's arguments, and whether an answer can be written as JSON.

M.EXT_FILE = "remote_probe_ext.lua"
M.EXT_API = 1 -- the form of EXT_FILE this probe reads; a file asking for a newer one is refused, not guessed at
M.EXT_TAGS = { reads = true, changes = true }
M.EXT_NAME_MAX = 64
M.EXT_DESCRIPTION_MAX = 500
M.EXT_TIMEOUT_DEFAULT = 20 -- seconds a deferred answer may take, unless the call asks for another
M.EXT_TIMEOUT_MAX = 120
M.EXT_RESULT_MAX = 1000000 -- characters of JSON in one answer (saveUserdata writes it as one Lua string)
-- modList reads only; modRead runs a command tagged reads and refuses one tagged changes (nothing run), which the
-- tool then sends again as modChange: so a command that changes the game always arrives as a command name the
-- tool's owner check and the mod's "who used the game" know as changing, without either looking into the file
M.COMMANDS.modList = true
M.COMMANDS.modRead = true
M.COMMANDS.modChange = true
M.CHANGES_GAME.modChange = true

local function extName(s)
	return type(s) == "string" and s ~= "" and #s <= M.EXT_NAME_MAX and s:match("^[%w_%.%-]+$") ~= nil
end
M.extName = extName

-- raw: what requiring a mod's EXT_FILE returned. Returns { api, commands = { [name] = { run, tag, changes,
-- description, notes } }, notes } or nil and why. A command without a tag, or with one this probe does not know,
-- counts as changing the game: the safe side.
function M.extTable(raw)
	if type(raw) ~= "table" then
		return nil, M.EXT_FILE .. " returned " .. type(raw) .. ", not a table (return { api = 1, commands = { ... } })"
	end
	local apiV = raw.api
	if apiV ~= nil and (type(apiV) ~= "number" or apiV % 1 ~= 0 or apiV < 1) then
		return nil, "api must be a whole number from 1 (got " .. tostring(apiV) .. ")"
	end
	apiV = apiV or 1
	if apiV > M.EXT_API then
		return nil, "written for ext api " .. apiV .. "; this remote probe reads api " .. M.EXT_API .. " (update the probe)"
	end
	if type(raw.commands) ~= "table" then return nil, "commands must be a table of name = { run = function, ... }" end
	local out, notes = { api = apiV, commands = {} }, {}
	for name, c in pairs(raw.commands) do
		if not extName(name) then
			notes[#notes + 1] = "command " .. tostring(name) .. " left out: a name is 1-" .. M.EXT_NAME_MAX
				.. " letters, digits, _ . -"
		elseif type(c) ~= "table" or type(c.run) ~= "function" then
			notes[#notes + 1] = "command " .. name .. " left out: it has no run function"
		else
			local e = { run = c.run, description = "", tag = c.tag, notes = {} }
			if type(c.description) == "string" then
				e.description = c.description:sub(1, M.EXT_DESCRIPTION_MAX)
			elseif c.description ~= nil then
				e.notes[#e.notes + 1] = "description is not a string"
			end
			if c.tag == nil then
				e.tag = "changes"
				e.notes[#e.notes + 1] = "no tag: taken as changes"
			elseif not M.EXT_TAGS[c.tag] then
				e.notes[#e.notes + 1] = "tag " .. tostring(c.tag) .. " is not reads or changes: taken as changes"
				e.tag = "changes"
			end
			e.changes = e.tag ~= "reads"
			out.commands[name] = e
		end
	end
	if next(out.commands) == nil then
		return nil, "no usable command" .. (#notes > 0 and (" (" .. table.concat(notes, "; ") .. ")") or "")
	end
	table.sort(notes)
	out.notes = notes
	return out
end

-- the list entry of one mod's commands, sorted by name
function M.extListEntry(modId, t)
	local names = {}
	for name in pairs(t.commands) do names[#names + 1] = name end
	table.sort(names)
	local cmds = {}
	for _, name in ipairs(names) do
		local c = t.commands[name]
		cmds[#cmds + 1] = { name = name, description = c.description, tag = c.tag, changes = c.changes,
			notes = #c.notes > 0 and M.array(c.notes) or nil }
	end
	return { mod = modId, api = t.api, commands = M.array(cmds), notes = #t.notes > 0 and M.array(t.notes) or nil }
end

-- modRead / modChange args: mod, command, args (a table, given to the command as it came), timeout (seconds)
function M.extCallArgs(a)
	a = a or {}
	if not extName(a.mod) then return nil, "give the mod's id (mod --list shows the mods with commands)" end
	if not extName(a.command) then return nil, "give the command's name (mod --list shows them)" end
	local args = a.args
	if args == nil then args = {} end
	if type(args) ~= "table" then return nil, "the command's arguments must be a JSON object or list" end
	local timeout = M.EXT_TIMEOUT_DEFAULT
	if a.timeout ~= nil then
		timeout = tonumber(a.timeout)
		if timeout == nil or timeout ~= timeout or timeout < 1 or timeout > M.EXT_TIMEOUT_MAX then
			return nil, string.format("timeout must be between 1 and %d seconds", M.EXT_TIMEOUT_MAX)
		end
	end
	return { mod = a.mod, command = a.command, args = args, timeout = timeout }
end

-- Why v cannot go into an answer as JSON, or nil when it can. The encoder above writes anything (a function as its
-- name, a cycle as "<cycle>"), so an ext's answer is checked first: a wrong answer is an error, not a wrong value.
function M.extResultError(v)
	local seen = {}
	local function walk(x, path, depth)
		local t = type(x)
		if t == "boolean" or t == "string" then return nil end
		if t == "number" then
			if x ~= x or x == math.huge or x == -math.huge then return path .. " is not a finite number" end
			return nil
		end
		if t ~= "table" then return path .. " is a " .. t .. ", which JSON has no form for" end
		if seen[x] then return path .. " is a table that holds itself (a cycle)" end
		if depth > 20 then return path .. " is nested more than 20 deep" end
		seen[x] = true
		local keys = {}
		for k in pairs(x) do keys[#keys + 1] = k end
		table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
		for _, k in ipairs(keys) do
			local kt = type(k)
			if kt ~= "string" and not (kt == "number" and k % 1 == 0 and k == k) then
				return path .. " has a key of type " .. kt
			end
			local err = walk(x[k], kt == "number" and (path .. "[" .. string.format("%d", k) .. "]") or (path .. "." .. k), depth + 1)
			if err then return err end
		end
		seen[x] = nil -- (a table met twice side by side is fine: only one holding itself is not)
		return nil
	end
	if v == nil then return "result is nil" end
	return walk(v, "result", 0)
end

---------------------------------------------------------------------------------------------------------------------
-- calendar speed: the base's 0.25x-4x slider (game_bar_widgets.tl, CalendarEditorDateSpeedControl). The engine keeps
-- it as GAME_SPEED.millisPerDay, an integer (milliseconds of game time per calendar day; 0 = the calendar stands),
-- and the slider sends makeGameSetCalendarSpeedCmd(millisPerDay) with round(getDefaultDayDuration() / factor).
-- It is not the simulation speed (speed / run): a slower calendar keeps vehicles running at the same pace while
-- the date, and with it what is booked per day or month, moves slower.
-- calendarSpeed reads only; calendarSpeedSet changes it (any save: it is the base's own slider, and set back the same way)
M.COMMANDS.calendarSpeed = true
M.COMMANDS.calendarSpeedSet = true
M.CHANGES_GAME.calendarSpeedSet = true

-- status's luaLoad: whether a Lua state has load / loadstring / setfenv (asked before any eval is built on them).
-- read(name) is the caller's own closure over its globals (each Lua state has its own; core's would be core's), and
-- is called under pcall: TF3's init.lua may raise on a global it does not know. Each value is type(v), or "raised"
-- when reading it raised; read itself not a function: all "unread"
M.LUA_LOAD_NAMES = { "load", "loadstring", "setfenv" }
function M.luaLoadKinds(read)
	local out = {}
	for _, n in ipairs(M.LUA_LOAD_NAMES) do
		local ok, v = false, nil
		if type(read) == "function" then ok, v = pcall(read, n) end
		if type(read) ~= "function" then out[n] = "unread" else out[n] = ok and type(v) or "raised" end
	end
	return out
end

-- the game script's as status answers it: a table of the three names' kinds as strings (its "raised" kept), else
-- "unread": the script did not write them (gameScript off, the main menu, an older remote_probe's script)
function M.luaLoadGs(v)
	local out = {}
	for _, n in ipairs(M.LUA_LOAD_NAMES) do
		local k = type(v) == "table" and v[n] or nil
		out[n] = type(k) == "string" and k or "unread"
	end
	return out
end

-- the slider's steps, as the base lists them (a value between them is shown, inserted into the list, by the base too)
M.CALENDAR_FACTORS = { 0, 0.25, 0.5, 1, 2, 4 }
-- a millisPerDay given directly: 0 (stands) or within these bounds. The base's slowest step is 4x the default
-- day, its fastest a quarter of it; the bounds only keep a typo (a day of 0.01 ms, or of a year) from being sent
M.CALENDAR_MIN_MS, M.CALENDAR_MAX_MS = 100, 3600000

local function isFactorStep(f)
	for _, s in ipairs(M.CALENDAR_FACTORS) do if f == s then return true end end
	return false
end

-- what the numbers mean, as the slider shows them: factor = defaultDayMs / millisPerDay ("Paused" for 0)
function M.calendarInfo(millisPerDay, defaultDayMs)
	local ms = tonumber(millisPerDay)
	local def = tonumber(defaultDayMs)
	if def ~= nil and not (def > 0) then def = nil end
	local r = { millisPerDay = ms, defaultDayMs = def, paused = ms == 0 }
	if ms == nil then return r end
	if ms == 0 then r.factor = 0; r.text = "Paused"; r.step = true; return r end
	if def ~= nil and ms > 0 then
		r.factor = def / ms
		-- step: the base matches the factor exactly against its list (else it inserts it); the label has two digits
		r.step = isFactorStep(r.factor)
		r.text = (string.format("%.2f", r.factor):gsub("0+$", ""):gsub("%.$", "")) .. "x" -- "1x", not "1.0x" under Lua 5.3
	end
	return r
end

-- args: { factor = one of CALENDAR_FACTORS } or { millisPerDay = a whole number }, not both.
-- returns millisPerDay, or nil and why
function M.calendarSpeedArg(args, defaultDayMs)
	if type(args) ~= "table" then return nil, "calendar speed needs factor or millisPerDay" end
	local f, ms = args.factor, args.millisPerDay
	if f ~= nil and ms ~= nil then return nil, "give factor or millisPerDay, not both" end
	if f == nil and ms == nil then return nil, "calendar speed needs factor or millisPerDay" end
	if f ~= nil then
		if type(f) ~= "number" or f ~= f then return nil, "factor must be a number" end
		if not isFactorStep(f) then
			return nil, "factor must be one of the slider's steps: 0, 0.25, 0.5, 1, 2, 4 (or give millisPerDay)"
		end
		if f == 0 then return 0 end
		local def = tonumber(defaultDayMs)
		if def == nil or not (def > 0) then return nil, "cannot read the default day duration to turn a factor into millisPerDay" end
		return math.floor(def / f + 0.5)
	end
	if type(ms) ~= "number" or ms ~= ms then return nil, "millisPerDay must be a number" end
	if ms ~= math.floor(ms) then return nil, "millisPerDay must be a whole number" end
	if ms ~= 0 and (ms < M.CALENDAR_MIN_MS or ms > M.CALENDAR_MAX_MS) then
		return nil, ("millisPerDay must be 0 or between %d and %d"):format(M.CALENDAR_MIN_MS, M.CALENDAR_MAX_MS)
	end
	return ms
end

---------------------------------------------------------------------------------------------------------------------
-- eval (remote_eval.lua): a piece of Lua run in a running game, its value read back as JSON. Meant for reading what
-- a mod made (a constant, a table it keeps, a rep's field) without a release of the tool for each such read.
--
-- eval reads only: the code runs in an environment without the entry points that write or send (EVAL_BLOCKED,
-- api's proxy below). Lua cannot fence it fully: a userdata's methods and fields are the engine's own (a rep's
-- metadata written in place stays written), and a module's functions run with the full globals they were loaded
-- with. evalWrite runs with every global (test saves only, tf3ctl's check too); its app is a proxy whose save
-- entry points raise (EVAL_SAVE_NAMES), best effort: the real app is still in reach (require("_G"), a module's own).
-- No time limit: TF3's Lua has no debug.sethook, so an endless loop freezes the game.
M.COMMANDS.eval = true
M.COMMANDS.evalWrite = true
M.CHANGES_GAME.evalWrite = true -- (eval only reads: no "who used the game" entry, as the other reads)
M.EVAL_EVENT_READ = "hummer_remote_probe.eval.read" -- (sent with RUNCOST_EVENT_ID: script-event refuses that id)
M.EVAL_EVENT_WRITE = "hummer_remote_probe.eval.write"
M.EVAL_WAIT_SEC = 15
M.EVAL_DEPTH = 6
M.EVAL_DEPTH_MAX = 16
M.EVAL_CHARS = 200000 -- characters of the value's JSON
M.EVAL_CHARS_MIN = 1000
M.EVAL_CHARS_MAX = M.EXT_RESULT_MAX
M.EVAL_CODE_MAX = 100000
M.EVAL_KEEP_SEC = 60 -- how long the game script keeps an answer in its state (it would go into a save made then)
M.EVAL_PRINT_LINES = 200
M.EVAL_PRINT_CHARS = 20000
-- globals the read-only environment does not have: the game's writers (app saves and loads, game.interface builds
-- and sets), files, modules' internals and the loaders that would take the environment off
M.EVAL_BLOCKED = { "app", "game", "io", "package", "debug", "dofile", "loadfile", "loadstring", "setfenv", "getfenv",
	"collectgarbage", "module", "rawset", "rawget", "rawequal" }
-- api's members the read-only environment does not have (commands, the GUI's), and the names of functions it drops
-- anywhere under api (api.util.setAppConfig, saveAppConfig, ...)
M.EVAL_API_BLOCKED = { "cmd", "gui" }
M.EVAL_WRITER_PATTERNS = { "^set", "^save", "^send", "^add", "^remove", "^delete", "^write", "^clear", "^reset",
	"^apply", "^register", "^unregister", "^subscribe", "^unsubscribe", "^execute", "^enqueue" }
M.EVAL_OS_KEEP = { "time", "date", "clock", "difftime" }
M.EVAL_REQUIRE_BLOCKED = { "_G", "debug", "io", "os", "package", "ffi", "jit" }
M.EVAL_SAVE_NAMES = { "saveGame", "deleteSavegame" }
M.EVAL_SAVE_REFUSAL = "eval does not save: use tf3ctl save"

-- args: code (a string), depth, maxChars, gs (bool); write: evalWrite, also a test save's name in _testSave.
-- In coop (_coop) evalWrite goes to a person's save only with _userAsked (tf3ctl's --user-asked): its code can
-- reach the real saveGame / deleteSavegame (their replacement is best effort), so it could write over the person's
-- save, the one thing coop still keeps
-- returns { code, depth, maxChars, gs, testSave, testSaveRules, coop, userAsked } or nil and why
function M.evalArgs(args, write)
	args = type(args) == "table" and args or {}
	local code = args.code
	if type(code) ~= "string" or not code:match("%S") then return nil, "give the Lua code to run (code)" end
	if #code > M.EVAL_CODE_MAX then return nil, "code is longer than " .. M.EVAL_CODE_MAX .. " characters" end
	local out = { code = code, depth = M.EVAL_DEPTH, maxChars = M.EVAL_CHARS, gs = args.gs == true }
	if args.gs ~= nil and type(args.gs) ~= "boolean" then return nil, "gs must be true or false" end
	if args.depth ~= nil then
		local n = tonumber(args.depth)
		if n == nil or n ~= math.floor(n) or n < 1 or n > M.EVAL_DEPTH_MAX then
			return nil, "depth must be a whole number from 1 to " .. M.EVAL_DEPTH_MAX
		end
		out.depth = n
	end
	if args.maxChars ~= nil then
		local n = tonumber(args.maxChars)
		if n == nil or n ~= math.floor(n) or n < M.EVAL_CHARS_MIN or n > M.EVAL_CHARS_MAX then
			return nil, "maxChars must be a whole number from " .. M.EVAL_CHARS_MIN .. " to " .. M.EVAL_CHARS_MAX
		end
		out.maxChars = n
	end
	if write then
		local userAsked = args._userAsked == true
		if not M.testSaveOrCoop(args._testSave, args._testSaveRules, userAsked and args._coop or nil) then
			return nil, "evalWrite is for test saves only (tf3ctl names the loaded save; " .. tostring(args._testSave)
				.. " is no test save's name" .. (coopOwner(args._coop) and "; in coop a person's save needs "
				.. "--user-asked" or "") .. "): nothing run"
		end
		out.testSave, out.testSaveRules = args._testSave, M.testSaveRules(args._testSaveRules)
		out.coop = coopOwner(args._coop)
		out.userAsked = userAsked or nil
	end
	return out
end

-- the game script's request (plain values only), and its check there (a script event can be sent by hand)
function M.evalRequest(req, a, write)
	return { req = req, code = a.code, depth = a.depth, maxChars = a.maxChars, write = write == true,
		testSave = a.testSave, coop = coopOwner(a.coop), userAsked = a.userAsked == true or nil,
		testSaveRules = testSaveRulesCopy(a.testSaveRules) }
end

function M.evalRequestChecked(p, write)
	if type(p) ~= "table" then return nil, "no request" end
	local req = tonumber(p.req)
	if req == nil then return nil, "req must be a number" end
	if (p.write == true) ~= (write == true) then return nil, "the request's write does not match the event's name" end
	local a, err = M.evalArgs({ code = p.code, depth = p.depth, maxChars = p.maxChars, _testSave = p.testSave,
		_testSaveRules = p.testSaveRules, _coop = p.coop, _userAsked = p.userAsked }, write)
	if not a then return nil, err end
	a.req = req
	return a
end

local function inList(list, x)
	for _, v in ipairs(list) do if v == x then return true end end
	return false
end

local function writerName(k)
	if type(k) ~= "string" then return false end
	for _, p in ipairs(M.EVAL_WRITER_PATTERNS) do if k:match(p) then return true end end
	return false
end

-- the real globals: _ENV under Lua 5.2+ (the game's), _G under LuaJIT (the tests'). Read through pcall: the
-- game's _G is no plain table
local REAL = (type(_ENV) == "table" and _ENV) or _G
local function realGlobal(k)
	local ok, v = pcall(function() return REAL[k] end)
	if ok then return v end
	return nil
end

local unpack = table.unpack or unpack -- (Lua 5.2+ has only table.unpack, LuaJIT both)
local proxyReal = setmetatable({}, { __mode = "k" }) -- proxy -> the table it shows
local realProxy = setmetatable({}, { __mode = "k" }) -- a table shown through a view -> that view (the last made)


-- a call's values as the code may see them: a table the code sees only through a view (an argument it handed in,
-- returned again) goes back as that view, so a call cannot give the real one out. Any other table (the engine's
-- answer, made for the call) stays itself: it is the code's to change, and viewing it would make lists unsortable.
local function rewrapValues(...)
	local n = select("#", ...)
	local vals = { ... }
	for i = 1, n do
		local v = vals[i]
		if type(v) == "table" and realProxy[v] then vals[i] = realProxy[v] end
	end
	return unpack(vals, 1, n)
end

-- the arguments for an engine's callable table: the views as the real tables, since the engine takes its own
-- tables (api.type's), not a view of them (one level only: a view inside a table the code made stays a view). A
-- callback is wrapped so that a real table the engine hands it back (an argument passed on) reaches the code as its
-- view again, and the views it returns go back real
local function unwrapArgs(...)
	local n = select("#", ...)
	local args = { ... }
	for i = 1, n do
		local a = args[i]
		if type(a) == "table" and proxyReal[a] then
			args[i] = proxyReal[a]
		elseif type(a) == "function" then
			args[i] = function(...)
				local back, m = unwrapArgs(a(rewrapValues(...)))
				return unpack(back, 1, m)
			end
		end
	end
	return args, n
end

-- a read-only view of a table: its fields read through (tables as views again, functions called with the real
-- table as self), writes raise, and drop(k) hides a member. pairs works under Lua 5.2+ (__pairs). The view of a
-- callable table calls the real one (the game's api.engine.getComponent and its like are tables with __call, not
-- functions). callReal: calling a callable table under this view gives it the real tables for the views among its
-- arguments; only api's (the engine's own bindings, which read their arguments into the engine's types). A Lua
-- function (a library's, a module's, one a mod hung under api) gets the views as they are: it could write into a
-- real table (table.insert, ...).
-- a table whose metatable can be read and whose __call is a Lua function is Lua's (a mod's), not the engine's: the
-- engine's bindings hide their metatable (getmetatable gives false), so only they get the real tables, and a Lua
-- __call, which could write into them, gets the views
local function luaCallable(t)
	local ok, mt = pcall(getmetatable, t)
	if not ok or type(mt) ~= "table" then return false end
	local ok2, c = pcall(function() return mt.__call end) -- (no rawget in the game's Lua)
	return ok2 and type(c) == "function"
end

local function readOnlyView(t, drop, cache, callReal)
	cache = cache or setmetatable({}, { __mode = "k" })
	local key = drop or false
	local side = callReal and "call" or "plain"
	cache[side] = cache[side] or setmetatable({}, { __mode = "k" })
	local byDrop = cache[side]
	byDrop[key] = byDrop[key] or setmetatable({}, { __mode = "k" })
	if byDrop[key][t] then return byDrop[key][t] end
	local p = {}
	local fns = {}
	local function call(f, self, ...)
		if self == p then self = t end
		return f(self, ...)
	end
	local function view(v)
		if type(v) == "table" and not proxyReal[v] then return readOnlyView(v, drop, cache, callReal) end
		if type(v) == "function" then
			if not fns[v] then
				fns[v] = function(...) return call(v, ...) end
			end
			return fns[v]
		end
		return v
	end
	setmetatable(p, {
		__index = function(_, k)
			if drop and drop(t, k) then return nil end
			local ok, v = pcall(function() return t[k] end)
			if not ok then return nil end
			return view(v)
		end,
		__newindex = function(_, k) error("eval reads only: cannot write " .. tostring(k) .. " (eval --write can, on a test save)", 2) end,
		__pairs = function()
			local function it(_, k)
				local nk, v = next(t, k)
				while nk ~= nil and drop and drop(t, nk) do nk, v = next(t, nk) end
				if nk == nil then return nil end
				return nk, view(v)
			end
			return it, p, nil
		end,
		__len = function() return #t end,
		-- (a table that cannot be called raises as calling it would: "attempt to call a table value")
		__call = function(_, ...)
			if not callReal or luaCallable(t) then return t(...) end
			local args, n = unwrapArgs(...)
			return rewrapValues(t(unpack(args, 1, n)))
		end,
		__metatable = "eval: a read-only view",
	})
	proxyReal[p] = t
	realProxy[t] = p
	byDrop[key][t] = p
	return p
end

-- what a value shows, a proxy's table for a proxy
function M.evalUnwrap(v)
	return proxyReal[v] or v
end

local function capturePrint(out)
	out.print, out.printChars, out.printTruncated = {}, 0, false
	return function(...)
		local parts = {}
		for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
		local line = table.concat(parts, "\t")
		if #out.print >= M.EVAL_PRINT_LINES or out.printChars >= M.EVAL_PRINT_CHARS then
			out.printTruncated = true
			return
		end
		local room = M.EVAL_PRINT_CHARS - out.printChars
		if #line > room then line, out.printTruncated = line:sub(1, room) .. "<truncated>", true end
		out.print[#out.print + 1] = line
		out.printChars = out.printChars + #line
	end
end

-- the environment the code runs in. opts: write (the full one), globals (a function k -> the real global; the
-- tests' own), captured (a table that gets print's lines). The read-only one: EVAL_BLOCKED gone; api a view without
-- EVAL_API_BLOCKED and without functions named as writers; os with EVAL_OS_KEEP only; the libraries' tables
-- read-only views; load forced to text and to this environment; require refuses EVAL_REQUIRE_BLOCKED and gives
-- a read-only view of a module. The full one: every global, app a view whose EVAL_SAVE_NAMES raise.
function M.evalEnv(opts)
	opts = opts or {}
	local get = opts.globals or realGlobal
	local captured = opts.captured or {}
	local env = {}
	local own = {}
	local print_ = capturePrint(captured)
	own.print = print_
	own.debugPrint = function(...)
		local parts = {}
		for i = 1, select("#", ...) do
			local v = (select(i, ...))
			parts[i] = type(v) == "string" and v or M.json(M.evalDump(v, { depth = 4, maxChars = 4000 }).value)
		end
		print_(table.concat(parts, "\t"))
	end
	own._G = env
	local cache = setmetatable({}, { __mode = "k" })
	if opts.write then
		local app = get("app")
		if app ~= nil then
			-- app's own members, its functions called with app as self, except the save entry points, which raise
			local saveFns, fns = {}, {}
			for _, n in ipairs(M.EVAL_SAVE_NAMES) do saveFns[n] = function() error(M.EVAL_SAVE_REFUSAL, 2) end end
			local p = {}
			setmetatable(p, {
				__index = function(_, k)
					if saveFns[k] then return saveFns[k] end
					local v = app[k]
					if type(v) ~= "function" then return v end
					if not fns[v] then
						fns[v] = function(self, ...)
							if self == p then return v(app, ...) end
							return v(self, ...)
						end
					end
					return fns[v]
				end,
				__newindex = function(_, k, v) app[k] = v end,
				__metatable = "eval: app without its save entry points",
			})
			proxyReal[p] = app
			own.app = p
		end
		setmetatable(env, { __index = function(_, k)
			if own[k] ~= nil then return own[k] end
			return get(k)
		end })
		return env
	end
	local blocked = {}
	for _, n in ipairs(M.EVAL_BLOCKED) do blocked[n] = true end
	local metaOf = get("getmetatable")
	local function dropApi(t, k)
		if t == get("api") and inList(M.EVAL_API_BLOCKED, k) then return true end
		if writerName(k) then
			-- a function, or a table that may be called: the game's are tables with __call whose getmetatable gives
			-- false, and a plain Lua table (a namespace like api.engine.system) has no metatable at all
			local ok, v = pcall(function() return t[k] end)
			if not ok then return false end
			if type(v) == "function" then return true end
			if type(v) == "table" then
				local okM, m = pcall(metaOf, v)
				return not okM or m ~= nil
			end
			return false
		end
		return false
	end
	local function dropLib() return false end
	local osReal = get("os")
	if type(osReal) == "table" then
		local o = {}
		for _, n in ipairs(M.EVAL_OS_KEEP) do o[n] = osReal[n] end
		own.os = readOnlyView(o, nil, cache)
	end
	local loadReal = get("load")
	if type(loadReal) == "function" then
		own.load = function(chunk, name, _mode, e)
			if type(chunk) ~= "string" then return nil, "eval's load takes a string only" end
			return loadReal(chunk, name or "=eval.load", "t", e == nil and env or e)
		end
	end
	local requireReal = get("ug_require") or get("require")
	local function req(name)
		if inList(M.EVAL_REQUIRE_BLOCKED, name) then error("eval reads only: require(\"" .. tostring(name) .. "\") is not here", 2) end
		local m = requireReal(name)
		if type(m) == "table" then return readOnlyView(m, dropApi, cache) end
		return m
	end
	if type(requireReal) == "function" then
		own.require = req
		if get("ug_require") ~= nil then own.ug_require = req end
	end
	local real = get("getmetatable")
	if type(real) == "function" then
		own.getmetatable = function(v)
			local m = real(v)
			if type(m) == "table" then return readOnlyView(m, dropLib, cache) end
			return m
		end
	end
	setmetatable(env, { __index = function(_, k)
		if own[k] ~= nil then return own[k] end
		if blocked[k] then return nil end
		local v = get(k)
		if k == "api" and v ~= nil then return readOnlyView(v, dropApi, cache, true) end
		if type(v) == "table" then return readOnlyView(v, dropLib, cache) end
		return v
	end })
	return env
end

-- a Lua value as plain JSON-ready values. opts: depth (tables deeper are "<depth limit: type>"), maxChars (a budget:
-- strings and entries past it are cut, marked "<truncated: ...>"). A table met again inside itself is "<cycle>";
-- functions and threads "<function>" / "<thread>"; NaN and the infinities "nan" / "inf" / "-inf"; a userdata
-- walked with pairs, else as a list (#, [i]), else its tostring. Keys of a table that is no list are strings.
-- returns { value, truncated }
function M.evalDump(v, opts)
	opts = opts or {}
	local maxDepth = opts.depth or M.EVAL_DEPTH
	local budget = opts.maxChars or M.EVAL_CHARS
	local truncated = false
	local stack = {}
	local function spend(n)
		budget = budget - n
		return budget >= 0
	end
	local walk
	local function entries(x)
		-- (k, v) pairs of a table or a userdata, nil when it cannot be walked
		local list = {}
		local ok = pcall(function()
			for k, val in pairs(x) do
				list[#list + 1] = { k, val }
				if #list > 100000 then break end
			end
		end)
		if ok and (#list > 0 or type(x) == "table") then return list end
		if type(x) == "table" then return list end
		local okN, n = pcall(function() return #x end)
		if okN and type(n) == "number" and n > 0 then
			list = {}
			for i = 1, math.min(n, 100000) do
				local okI, val = pcall(function() return x[i] end)
				if okI then list[#list + 1] = { i, val } else list[#list + 1] = { i } end -- (false stays false)
			end
			return list
		end
		return nil
	end
	walk = function(x, depth)
		x = proxyReal[x] or x
		local t = type(x)
		if t == "nil" or t == "boolean" then return x end
		if t == "number" then
			if x ~= x then return "nan" end
			if x == math.huge then return "inf" end
			if x == -math.huge then return "-inf" end
			spend(8)
			return x
		end
		if t == "string" then
			if budget <= 0 then truncated = true; return "<truncated: " .. #x .. " chars>" end
			if #x > budget then
				truncated = true
				local keep = math.max(0, math.floor(budget) - 64) -- (room for the mark and the rest)
				spend(#x)
				return x:sub(1, keep) .. "<truncated: " .. (#x - keep) .. " more chars>"
			end
			spend(#x + 2)
			return x
		end
		if t == "function" or t == "thread" then spend(12); return "<" .. t .. ">" end
		if t ~= "table" and t ~= "userdata" then return tostring(x) end
		if stack[x] then return "<cycle>" end
		if depth >= maxDepth then
			truncated = true
			return "<depth limit: " .. t .. ">"
		end
		local list = entries(x)
		if list == nil then
			local okS, s = pcall(tostring, x)
			s = okS and s or "<userdata>"
			spend(#s + 2)
			return s
		end
		stack[x] = true
		local n, isList = #list, true
		local seenIdx = {}
		for _, e in ipairs(list) do
			local k = e[1]
			if type(k) ~= "number" or k < 1 or k % 1 ~= 0 or k > n then isList = false; break end
			seenIdx[k] = true
		end
		if isList then for i = 1, n do if not seenIdx[i] then isList = false; break end end end
		local out = {}
		if isList and n > 0 then
			table.sort(list, function(a, b) return a[1] < b[1] end)
			for i, e in ipairs(list) do
				if budget <= 0 then
					truncated = true
					out[i] = "<truncated: " .. (n - i + 1) .. " more>"
					break
				end
				spend(2)
				local val = walk(e[2], depth + 1)
				if val == nil then val = "<nil>" end
				out[i] = val
			end
			M.array(out)
		else
			for _, e in ipairs(list) do
				local okK, ks = pcall(tostring, e[1])
				e.key = okK and ks or "<key>"
			end
			-- the same text from two keys (1 and "1"): the string's key first, so the order does not follow pairs
			table.sort(list, function(a, b)
				if a.key ~= b.key then return a.key < b.key end
				local ta, tb = type(a[1]), type(b[1])
				if ta ~= tb then return ta == "string" or (tb ~= "string" and ta < tb) end
				return false
			end)
			for i, e in ipairs(list) do
				if budget <= 0 then
					truncated = true
					out["<truncated>"] = (#list - i + 1) .. " more"
					break
				end
				local key = e.key
				if out[key] ~= nil then
					local j = 2
					while out[key .. " (" .. j .. ")"] ~= nil do j = j + 1 end
					key = key .. " (" .. j .. ")"
				end
				spend(#key + 4)
				out[key] = walk(e[2], depth + 1)
			end
		end
		stack[x] = nil
		return out
	end
	local value = walk(v, 0)
	return { value = value, truncated = truncated }
end

-- compiles code as an expression first ("return " .. code), else as statements; runs it in env.
-- opts: depth, maxChars, clock (seconds, for ms), traceback (debug.traceback when the state has one).
-- returns { ok = true, value, values (when more than one), n, ms, truncated } or
-- { ok = false, kind = "compile" | "runtime", error, traceback }; print's lines are the caller's (opts.captured)
function M.evalRun(code, env, opts)
	opts = opts or {}
	local loadFn = opts.load or realGlobal("load")
	if type(loadFn) ~= "function" then return { ok = false, kind = "compile", error = "this Lua state has no load" } end
	-- a load that drops the environment would run the code with the real globals: refuse then (the read-only one
	-- would not hold, and nothing would say so)
	local chk = loadFn("return _G", "=eval.check", "t", env)
	local okC, got = false, nil
	if chk then okC, got = pcall(chk) end
	if not okC or got ~= env then
		return { ok = false, kind = "compile", error = "this Lua state's load does not take an environment: nothing run" }
	end
	local fn = loadFn("return " .. code, "=eval", "t", env)
	if not fn then
		local f2, err = loadFn(code, "=eval", "t", env)
		if not f2 then return { ok = false, kind = "compile", error = tostring(err) } end
		fn = f2
	end
	local clock = opts.clock
	local t0 = clock and clock()
	local tb = opts.traceback
	local traceback
	local function handler(e)
		if tb then
			local ok, s = pcall(tb, tostring(e), 2)
			if ok then traceback = s end
		end
		return e
	end
	local res = (function(...) return { n = select("#", ...), ... } end)(xpcall(fn, handler))
	local ms = (clock and t0) and math.floor((clock() - t0) * 1000 + 0.5) or nil
	if not res[1] then
		local okE, e = pcall(tostring, res[2])
		return { ok = false, kind = "runtime", error = okE and e or "<an error whose tostring raised>",
			traceback = traceback, ms = ms }
	end
	return M.evalPack(res, opts, ms)
end

-- the values code returned (res: xpcall's, packed with n) as the answer's fields, each dumped (evalDump) and the
-- whole cut to maxChars of JSON once more ("<too large: N chars>")
function M.evalPack(res, opts, ms)
	opts = opts or {}
	local d = { depth = opts.depth or M.EVAL_DEPTH, maxChars = opts.maxChars or M.EVAL_CHARS }
	local n = (res.n or #res) - 1
	local out = { ok = true, n = n, ms = ms, truncated = false }
	if n >= 1 then
		local first = M.evalDump(res[2], d)
		out.value, out.truncated = first.value, first.truncated
		local size = #M.json(out.value)
		if size > d.maxChars then out.value, out.truncated = "<too large: " .. size .. " chars>", true end
	end
	if n > 1 then
		local values = {}
		for i = 1, n do
			local one = M.evalDump(res[i + 1], d)
			if one.value == nil then values[i] = "<nil>" else values[i] = one.value end
			out.truncated = out.truncated or one.truncated
		end
		local size = #M.json(values)
		if size > d.maxChars then
			out.values, out.truncated = "<too large: " .. size .. " chars>", true
		else
			out.values = M.array(values)
		end
	end
	return out
end

-- the whole answer within EVAL_CHARS_MAX of JSON (value and values are cut each to maxChars, print apart): values
-- go first, then value, then print, each replaced by its mark
function M.evalCap(r)
	local function size() local ok, j = pcall(M.json, r); return ok and #j or math.huge end
	if size() <= M.EVAL_CHARS_MAX then return r end
	if r.values ~= nil then r.values, r.truncated = "<too large: the answer is over " .. M.EVAL_CHARS_MAX .. " chars>", true end
	if size() > M.EVAL_CHARS_MAX and r.value ~= nil then
		r.value, r.truncated = "<too large: the answer is over " .. M.EVAL_CHARS_MAX .. " chars>", true
	end
	if size() > M.EVAL_CHARS_MAX then r.print, r.printTruncated = M.array({}), true end
	return r
end

-- runs one request in this Lua state: the environment for write or not, print captured. ctx: clock, globals.
-- returns the answer's fields: ok, value, values, n, ms, truncated, print, printTruncated (and kind, error,
-- traceback when not ok)
function M.evalHere(a, write, ctx)
	ctx = ctx or {}
	local captured = {}
	local env = M.evalEnv({ write = write, globals = ctx.globals, captured = captured })
	local dbg = realGlobal("debug")
	local tb = type(dbg) == "table" and dbg.traceback or nil
	local r = M.evalRun(a.code, env, { depth = a.depth, maxChars = a.maxChars, clock = ctx.clock, traceback = tb })
	r.print = M.array(captured.print or {})
	r.printTruncated = captured.printTruncated == true
	return M.evalCap(r)
end

return M
