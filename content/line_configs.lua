-- Lines as the base builds them, and the gui way of the line commands. Required by both Lua states of the remote
-- probe: the guiUpdate script (remote_lines.lua: the cmd way, and what it reads back) and the speed control's react
-- recipe (gui/remote_speed.script.lua: the gui way).
--
-- The base line manager (manager_window.tl newLine / addStop / reactLineCommit) builds a line in three steps:
--   1. a path of stops, each new one from line_util.makeNewStop (a StopConfig with one load and maxLoad entry per
--      cargo type, and the waiting time by carrier); stops it keeps are those of the line as it is
--      (line_util.getReactLineFromGameState)
--   2. line_util.autoLoadConfig: which cargo each stop loads (from the stations' stocks), and the platforms of stops
--      that have none (through autoAssignTerminals)
--   3. line_util.autoAssignTerminals: Line.Stop per stop, platforms from lineSystem.getBestLineAssignment, 0/0
--      where that finds none "to prevent ASSERT during command execution"; then makeLineCreateCmd or
--      makeLineUpdateCmd.
-- The gui way calls these functions; the cmd way repeats what matters of them by hand (a fallback in case
-- line_util.tl does not load in the recipe: unverified in game). Both check every stop before sending: the engine
-- asserts on a stop without a platform, and an assertion kills the game, uncatchable by pcall (a vehicle config of
-- the wrong size did, 2026-11-16 13:21 JST).
local M = {}

M.LINE_UTIL = "/gui/line_vehicle_mgmt/line_util.tl"
M.ENTITY_UTIL = "/scripts/entity_util.tl"
-- line colours for the cmd way, which does not load the base's palette (line_colors.gres, read by line_util)
M.COLORS = { { 0.86, 0.2, 0.2 }, { 0.2, 0.5, 0.86 }, { 0.2, 0.7, 0.3 }, { 0.9, 0.6, 0.1 }, { 0.6, 0.3, 0.8 },
	{ 0.1, 0.7, 0.7 }, { 0.85, 0.4, 0.6 }, { 0.5, 0.5, 0.5 } }

local function toList(v)
	if type(v) == "table" then return v end
	local out = {}
	if v == nil then return out end
	-- engine vectors: # and [i] work, ipairs may not
	local ok, n = pcall(function() return #v end)
	if ok and type(n) == "number" then for i = 1, n do out[i] = v[i] end end
	return out
end
M.toList = toList

local function field(t, k)
	local ok, v = pcall(function() return t[k] end)
	if ok then return v end
	return nil
end
M.field = field

local function CT() return api.type.ComponentType end

-- the base's makeIdvector (line_util.tl, cargofilter_window.tl): one value per cargo type of
-- cargoTypeRep.getAll(true), at id + 1. The engine reads these per cargo type, so they are made exactly as the base
-- makes them (same list, same size).
function M.idVector(value)
	local out = {}
	for k in pairs(api.res.cargoTypeRep.getAll(true)) do out[k + 1] = value end
	return out
end

-- load only cargo (a cargo type id), as the cargo filter window sets it for a stop
function M.cargoLoads(cargoId)
	local v = M.idVector(false)
	v[cargoId + 1] = true
	return v
end

-- whether a stop's platform takes cargoId, from its Terminal flags (as line_util.isTerminalCargoTypeAllowed goes
-- by the terminal): passengers need passengersLoad or passengersUnload, any other cargo cargoLoad or cargoUnload.
-- A flag the engine does not give counts as allowed (nothing to go by). Returns true, or nil and why.
-- (Stricter than the base for cargo, whose check is commented out; used by --cargo only: what the engine does with
-- cargo turned on at a platform that handles none is unknown, so it is not sent.)
function M.terminalTakes(stop, cargoId)
	local group = api.engine.getComponent(field(stop, "stationGroup"), CT().STATION_GROUP)
	local station = toList(group and field(group, "stations"))[(tonumber(field(stop, "station")) or -1) + 1]
	local sc = station and api.engine.getComponent(station, CT().STATION)
	local t = sc and toList(field(sc, "terminals"))[(tonumber(field(stop, "terminal")) or -1) + 1]
	if not t then return true end
	local passenger = cargoId == api.res.cargoTypeRep.getPassengerCargoTypeId()
	local load, unload = field(t, passenger and "passengersLoad" or "cargoLoad"), field(t, passenger and "passengersUnload" or "cargoUnload")
	if load == false and unload == false then return nil, passenger and "takes no passengers" or "takes no cargo" end
	return true
end

---------------------------------------------------------------------------------------------------------------------
-- Which cargo each stop loads: the rules of the base's line_util.autoLoadConfig (game build 40456), kept here
-- because line_util requires react modules and cannot be loaded in the guiUpdate script's Lua state, where the cmd
-- way runs. The function names of the base are given at each step. Two parts: reading a stop (readStopCargo, the
-- engine) and the plan (planLoads, pure).

-- a flag of the engine's Terminal: nil (not given) counts as allowed, as in terminalTakes (the base reads nil as not
-- allowed; the engine gives booleans, so it should not matter)
local function allowed(v) return v ~= false end

-- the cargo types of one station's catchment, as cargo_util.getInputOutputStocksForStation reads them with
-- skipStorage true (real: industries and town buildings) and false (all: a storage stock counts as both an input
-- and an output, so a warehouse takes and gives what it can hold)
local function stationStocks(station)
	local T = api.type.enum.StockListType
	local realIn, realOut, allIn, allOut = {}, {}, {}, {}
	for _, e in ipairs(toList(api.engine.system.catchmentAreaSystem.getStationCatchables(station, true))) do
		local list = api.engine.getComponent(e, CT().STOCK_LIST)
		for i, stock in ipairs(toList(list and field(list, "stocks"))) do
			local kind = tonumber(field(stock, "type"))
			for _, c in ipairs(toList(api.engine.util.stock.getStockCargoTypes(e, i - 1))) do
				c = tonumber(c)
				if c then
					if kind == T.InputStock then realIn[c] = true end
					if kind == T.OutputStock then realOut[c] = true end
					if kind ~= T.OutputStock then allIn[c] = true end
					if kind ~= T.InputStock then allOut[c] = true end
				end
			end
		end
	end
	return realIn, realOut, allIn, allOut
end

-- line_util.isReallyPassengerStop: people in the catchment, or another station they can walk to. reach: the
-- engine's getStation2stationsAndDistancesMap(), read once per line (false when it could not be read: then a
-- passenger station counts as one, as the probe did before)
local function reallyPassengerStop(station, reach)
	local people = toList(api.engine.system.catchmentAreaSystem.getStationCatchables(station, false))
	if #people > 0 then return true end
	if reach == false then return true end
	local r = reach and reach[station]
	if r then
		for other in pairs(r) do
			if other ~= station then return true end
		end
	end
	return false
end

function M.readReach()
	local ok, m = pcall(function() return api.engine.system.catchmentAreaSystem.getStation2stationsAndDistancesMap() end)
	if ok and m ~= nil then return m end
	return false
end

-- one stop (a Line.Stop: station and terminal 0-based, after platform assignment), as
-- collectRealCargoInfoAndPassengerCount reads it: every station of the stop's station group, cargo unloaded only
-- where the platform unloads cargo (getTerminal; no platform: allowed) and loaded only where it loads cargo; the
-- warehouse sets without what the stop's industries and town buildings already take or give. Passengers:
-- addPassengerByDefault (a passenger station, at a platform that takes passengers) and whether the stop counts as a
-- passenger stop. Errors when the engine cannot be read.
function M.readStopCargo(stop, reach)
	local group = api.engine.getComponent(field(stop, "stationGroup"), CT().STATION_GROUP)
	local stations = toList(group and field(group, "stations"))
	local si, ti = tonumber(field(stop, "station")) or -1, tonumber(field(stop, "terminal")) or -1
	local terminal
	if si >= 0 and stations[si + 1] then
		local sc = api.engine.getComponent(stations[si + 1], CT().STATION)
		terminal = sc and toList(field(sc, "terminals"))[ti + 1]
	end
	local canLoad = not terminal or allowed(field(terminal, "cargoLoad"))
	local canUnload = not terminal or allowed(field(terminal, "cargoUnload"))
	-- isTerminalCargoTypeAllowed: passengers need a platform that loads or unloads them; other cargo always passes
	local passengersAllowed = not terminal or not (field(terminal, "passengersLoad") == false and field(terminal, "passengersUnload") == false)
	local info = { realInput = {}, realOutput = {}, warehouseInput = {}, warehouseOutput = {},
		passengersAllowed = passengersAllowed, passengerLoad = false, passengerStop = false }
	for _, st in ipairs(stations) do
		local realIn, realOut, allIn, allOut = stationStocks(st)
		if canUnload then
			for c in pairs(realIn) do info.realInput[c] = true end
			for c in pairs(allIn) do info.warehouseInput[c] = true end
		end
		if canLoad then
			for c in pairs(realOut) do info.realOutput[c] = true end
			for c in pairs(allOut) do info.warehouseOutput[c] = true end
		end
		if passengersAllowed and api.engine.util.station.isStationOfType(st, false) then
			info.passengerLoad = true
			if reallyPassengerStop(st, reach) then info.passengerStop = true end
		end
	end
	for c in pairs(info.realInput) do info.warehouseInput[c] = nil end
	for c in pairs(info.realOutput) do info.warehouseOutput[c] = nil end
	return info
end

-- every stop of a list read; infos[i] nil where it could not be read. Returns infos and how many could not.
function M.readLineCargo(list)
	local reach = M.readReach()
	local infos, unread = {}, 0
	for i, s in ipairs(list) do
		local ok, info = pcall(M.readStopCargo, s, reach)
		if ok and type(info) == "table" then infos[i] = info else unread = unread + 1 end
	end
	return infos, unread
end

-- the plan, from a stop's infos (readStopCargo, in line order; every one read). Returns loads (per stop, the set
-- of cargo type ids it loads) and matched (the cargo types with a stop that takes them, from activateLoadingStops).
function M.planLoads(infos, passengerId)
	local n = #infos
	local loads, passengerStops = {}, 0
	for i, info in ipairs(infos) do
		loads[i] = {}
		if info.passengerLoad then loads[i][passengerId] = true end
		if info.passengerStop then passengerStops = passengerStops + 1 end
	end
	-- removePassengersIfSinglePassengerStop
	if passengerStops < 2 then
		for i = 1, n do loads[i][passengerId] = nil end
	end
	-- classifyCargoTypes: a warehouse is the source of a cargo only real consumers on the line take, and the sink of
	-- one only real producers give
	local producer, consumer, source, sink = {}, {}, {}, {}
	for _, info in ipairs(infos) do
		for c in pairs(info.realOutput) do producer[c] = true end
		for c in pairs(info.realInput) do consumer[c] = true end
	end
	for c in pairs(consumer) do if not producer[c] then source[c] = true end end
	for c in pairs(producer) do if not consumer[c] then sink[c] = true end end
	-- acceptsCargo, activateCargoType (isTerminalCargoTypeAllowed: only passengers are ever refused)
	local function accepts(info, c) return info.realInput[c] or (sink[c] and info.warehouseInput[c]) or false end
	local function activate(i, c)
		if c == passengerId and not infos[i].passengersAllowed then return end
		loads[i][c] = true
	end
	local function acceptedElsewhere(i, c)
		for j, other in ipairs(infos) do
			if j ~= i and accepts(other, c) then return true end
		end
		return false
	end
	-- activateLoadingStops
	local matched = {}
	for i, info in ipairs(infos) do
		for c in pairs(info.realOutput) do
			if acceptedElsewhere(i, c) then activate(i, c); matched[c] = true end
		end
		for c in pairs(info.warehouseOutput) do
			if source[c] and acceptedElsewhere(i, c) then activate(i, c); matched[c] = true end
		end
	end
	-- activateFallbackCargo: nothing matched on a cargo line with a consumer: everything produced loads
	if n > 1 and passengerStops < 2 and next(consumer) ~= nil and next(matched) == nil then
		for i, info in ipairs(infos) do
			for c in pairs(info.realOutput) do activate(i, c) end
		end
	end
	-- keepMatchedCargoOnBoard: from each stop loading a matched cargo, on round the line (back to the first stop)
	-- up to the next stop that takes it, every stop between loads it too, so it is not unloaded there
	for c in pairs(matched) do
		local positions = {}
		for i = 1, n do if loads[i][c] then positions[#positions + 1] = i end end
		for _, p in ipairs(positions) do
			for offset = 1, n - 1 do
				local k = (p - 1 + offset) % n + 1
				if accepts(infos[k], c) then break end
				activate(k, c)
			end
		end
	end
	return loads, matched
end

-- a stop's load vector (makeIdvector) from a set of cargo type ids
local function loadVector(set)
	local v = M.idVector(false)
	for c in pairs(set or {}) do v[c + 1] = true end
	return v
end

-- each stop's StopConfig copied with the load and maxLoad given (forceUnload and the rest kept); list changed in place
local function setLoads(list, loadOf)
	for i, s in ipairs(list) do
		local cfg = api.type.Line.StopConfig.new(s.stopConfig)
		cfg.load = loadOf(i)
		cfg.maxLoad = M.idVector(1)
		s.stopConfig = cfg
	end
end

-- the cmd way's autoLoadConfig: every stop's load from the plan, maxLoad full (makeIdvector(100, true)), the rest
-- of each stop's config kept (the base only sets load and maxLoad). A stop that cannot be read: nothing changes
-- (the stops keep what they had, new ones passengers as makeNewStop) and the note says so. Returns a note or nil.
function M.applyAutoLoads(comp)
	local list = toList(comp.stops)
	local infos, unread = M.readLineCargo(list)
	if unread > 0 then
		return string.format("%d of %d stops could not be read, so the loads were not worked out (the stops keep " ..
			"theirs, new ones load passengers at passenger stations)", unread, #list)
	end
	local loads = M.planLoads(infos, api.res.cargoTypeRep.getPassengerCargoTypeId())
	setLoads(list, function(i) return loadVector(loads[i]) end)
	comp.stops = list
	return nil
end

-- --cargo: load only cargoId, as the cargo filter window sets it after the base's autoLoadConfig (cargofilter_window.tl:
-- each stop's StopConfig copied, maxLoad full, the line marked customFilters so autoLoadConfig leaves it alone from
-- then on): the stops where the plan above loads cargoId, so it stays on board through stops that do not take it and
-- comes off where one does.
-- Not as the base, on purpose: when the plan loads it nowhere (no stop on the line takes it, e.g. it goes on from
-- a transfer station; or passengers with fewer than two passenger stops), it loads where it is given (an output or
-- storage stock in reach of a platform that loads cargo; passengers: every stop), as the probe did before, since the
-- caller asked for it; and a stop that cannot be read loads it too. Either way the note says so. No stop giving it
-- is an error. Returns a note or nil.
function M.applyCargo(comp, cargoId)
	local passengerId = api.res.cargoTypeRep.getPassengerCargoTypeId()
	local passenger = cargoId == passengerId
	local list = toList(comp.stops)
	for i, s in ipairs(list) do
		local ok, why = M.terminalTakes(s, cargoId)
		if not ok then
			error(string.format("stop %d (station group %s): its platform %s; nothing sent", i, tostring(field(s, "stationGroup")), why), 0)
		end
	end
	local infos, unread = M.readLineCargo(list)
	local load, any, note = {}, false, nil
	if unread == 0 then
		local loads = M.planLoads(infos, passengerId)
		for i = 1, #list do
			load[i] = loads[i][cargoId] == true
			any = any or load[i]
		end
	end
	if not any then
		for i = 1, #list do
			local info = infos[i]
			load[i] = passenger or not info or info.realOutput[cargoId] == true or info.warehouseOutput[cargoId] == true
			any = any or (info ~= nil and load[i])
		end
		if not passenger and not any and unread == 0 then
			error("no stop gives this cargo (no output or storage stock of it in reach of a loading platform); nothing sent", 0)
		end
		if unread > 0 then
			note = string.format("--cargo: %d of %d stops could not be read, so they load it too; a stop that loads " ..
				"a cargo does not unload it", unread, #list)
		else
			note = (passenger and "--cargo: fewer than two stops are passenger stops, so it loads at every stop"
				or "--cargo: no stop on the line takes it, so it loads where it is given") ..
				"; it comes off only at a stop that does not load it"
		end
	end
	setLoads(list, function(i) return load[i] and M.cargoLoads(cargoId) or M.idVector(false) end)
	comp.stops = list
	comp.customFilters = true
	return note
end
-- { stationGroup, station, terminal } per stop, as numbers
function M.stopsOf(stops)
	local out = {}
	for _, s in ipairs(toList(stops)) do
		out[#out + 1] = { stationGroup = tonumber(field(s, "stationGroup")), station = tonumber(field(s, "station")),
			terminal = tonumber(field(s, "terminal")) }
	end
	return out
end

-- every stop has a station and a terminal that exist. Returns true, or nil and why. The base leaves -1 where the
-- station group has no station (autoAssignTerminals), and the engine asserts on that.
function M.checkStops(stops)
	local list = M.stopsOf(stops)
	if #list == 0 then return nil, "no stops" end
	for i, s in ipairs(list) do
		if not s.stationGroup or not s.station or not s.terminal or s.station < 0 or s.terminal < 0 then
			return nil, string.format("stop %d (station group %s): no platform was assigned (station %s, terminal %s); " ..
				"nothing sent", i, tostring(s.stationGroup), tostring(s.station), tostring(s.terminal))
		end
		local group = api.engine.getComponent(s.stationGroup, CT().STATION_GROUP)
		local stations = toList(group and field(group, "stations"))
		local station = stations[s.station + 1]
		if station == nil then
			return nil, string.format("stop %d: station %d of station group %d does not exist (%d stations); nothing sent",
				i, s.station, s.stationGroup, #stations)
		end
		local sc = api.engine.getComponent(station, CT().STATION)
		local n = #toList(sc and field(sc, "terminals"))
		if s.terminal >= n then
			return nil, string.format("stop %d: terminal %d of station %d does not exist (%d terminals); nothing sent",
				i, s.terminal, station, n)
		end
	end
	return true
end

-- the carriers one platform serves (stationGroupSystem.getCarriers with a station and terminal, as the base's
-- line_util.getLineCarriers asks for a stop that has one), as a set of the Carrier enum's values. nil when it cannot
-- be read. Only to be asked for a station and terminal that exist (checkTerminals looks first): what the engine does
-- with one past the end is unknown.
function M.terminalCarriers(groupId, station, terminal)
	local ok, set = pcall(function()
		local out, any = {}, false
		for _, c in ipairs(toList(toList(api.engine.system.stationGroupSystem.getCarriers(groupId, station, terminal))[1])) do
			if tonumber(c) then out[tonumber(c)], any = true, true end
		end
		return any and out or nil
	end)
	return ok and set or nil
end

local function carrierNames(set)
	local names = {}
	local ok, enum = pcall(function() return api.type.enum.Carrier end)
	for c in pairs(set or {}) do
		local n = tostring(c)
		for _, k in ipairs({ "ROAD", "RAIL", "TRAM", "AIR", "WATER", "OTHER" }) do
			if ok and enum and field(enum, k) == c then n = k end
		end
		names[#names + 1] = n
	end
	table.sort(names)
	return #names > 0 and table.concat(names, "+") or "none"
end
M.carrierNames = carrierNames

-- Platforms given by the caller (--terminals), checked before anything goes out: per stop, a station of its
-- station group and a terminal of that station that exist (the engine asserts on one that does not, and an
-- assertion kills the game whatever pcall says), whose carriers can be read; then one carrier that every given
-- platform serves, and that is in need (a set of Carrier values: the carriers of the line's vehicles) when given.
-- A ship line at a road platform, or at a pier out of the station's range, would otherwise reach the engine.
-- stops: { { stationGroup } } in order; terminals: { { station, terminal } }, one per stop. Returns the carriers
-- they share (a set), or nil and why.
function M.checkTerminals(stops, terminals, need)
	stops, terminals = toList(stops), toList(terminals)
	if #stops == 0 then return nil, "no stops" end
	if #terminals ~= #stops then
		return nil, string.format("give a terminal for every stop (%d stops, %d terminals): when one stop has none, " ..
			"the base assigns every stop's platform anew (autoAssignTerminals), so some would not hold; nothing sent",
			#stops, #terminals)
	end
	local common, each = nil, {}
	for i, s in ipairs(stops) do
		local g = tonumber(field(s, "stationGroup"))
		local t = terminals[i]
		local st, te = tonumber(field(t, "station")), tonumber(field(t, "terminal"))
		if not g or not st or not te or st < 0 or te < 0 then
			return nil, string.format("stop %d: no station and terminal given; nothing sent", i)
		end
		local group = api.engine.getComponent(g, CT().STATION_GROUP)
		local stations = toList(group and field(group, "stations"))
		local station = stations[st + 1]
		if station == nil then
			return nil, string.format("stop %d: station %d of station group %d does not exist (%d stations); nothing sent",
				i, st, g, #stations)
		end
		local sc = api.engine.getComponent(station, CT().STATION)
		local n = #toList(sc and field(sc, "terminals"))
		if te >= n then
			return nil, string.format("stop %d: terminal %d of station %d (station group %d) does not exist (%d " ..
				"terminals; the stations command lists them); nothing sent", i, te, station, g, n)
		end
		local set = M.terminalCarriers(g, st, te)
		if not set then
			return nil, string.format("stop %d: the carriers of station %d terminal %d (station group %d) could not be " ..
				"read, so whether the line's vehicles can stop there is unknown; nothing sent", i, st, te, g)
		end
		each[#each + 1] = string.format("stop %d %d:%d %s", i, st, te, carrierNames(set))
		if common == nil then
			common = {}
			for c in pairs(set) do common[c] = true end
		else
			for c in pairs(common) do if not set[c] then common[c] = nil end end
		end
	end
	if next(common) == nil then
		return nil, "the terminals given share no carrier (" .. table.concat(each, "; ") .. "): no vehicle could " ..
			"serve them all; nothing sent"
	end
	if need and next(need) ~= nil then
		local both = {}
		for c in pairs(common) do if need[c] then both[c] = true end end
		if next(both) == nil then
			return nil, string.format("the terminals given serve %s, the line's vehicles run on %s; nothing sent",
				carrierNames(common), carrierNames(need))
		end
		common = both
	end
	return common
end

-- a copy of cfg (a StopConfig) with forceUnload set: StopConfig.new(old) and one field changed on the copy, as the
-- base copies a stop's config (line_util.tl getReactLineFromGameState, manager_window.tl's passenger toggle); the
-- copy keeps load, maxLoad and the destroy flags. A copy rather than cfg.forceUnload = on: the stop's StopConfig is
-- the engine's, and whether a write into it holds is not known (applyCargo copies the same way). forceUnload
-- (engine.d.tl): unload at a compatible input stock even when it has no space, the cargo being destroyed; it does
-- not make a stop without a compatible input stock unload.
function M.withForceUnload(cfg, on)
	local out = api.type.Line.StopConfig.new(cfg)
	out.forceUnload = on
	return out
end

-- the per-stop settings of a request onto the stops (Line.Stop) about to be sent: station and terminal (r.terminals),
-- loadMode (r.loadModes) and stopConfig.forceUnload (r.forceUnload), by position. stops: a Lua list, changed in
-- place. Errors when the counts differ.
function M.applyPerStop(stops, r)
	if r.terminals and #r.terminals ~= #stops then
		error(string.format("give a terminal for every stop (%d stops, %d terminals); nothing sent", #stops, #r.terminals), 0)
	end
	if r.loadModes and #r.loadModes ~= #stops then
		error(string.format("give a load mode for every stop (%d stops, %d load modes); nothing sent", #stops, #r.loadModes), 0)
	end
	if r.forceUnload and #r.forceUnload ~= #stops then
		error(string.format("give a force unload value for every stop (%d stops, %d values); nothing sent", #stops, #r.forceUnload), 0)
	end
	for i, s in ipairs(stops) do
		if r.terminals then s.station, s.terminal = r.terminals[i].station, r.terminals[i].terminal end
		-- a number, as the base's cargo filter window sets it (compStop.loadMode = newStopState.loadMode)
		if r.loadModes then s.loadMode = r.loadModes[i] end
		if r.forceUnload then s.stopConfig = M.withForceUnload(s.stopConfig, r.forceUnload[i]) end
	end
end

-- the stops as built hold what the request asked for: the platforms given (checked again here, in the Lua state
-- that sends: the station may have changed since the guiUpdate script looked), the load modes and force unload.
-- Returns true, or nil and why.
function M.checkRequested(stops, r)
	local list = toList(stops)
	if r.terminals then
		local groups = {}
		for i, s in ipairs(list) do
			groups[i] = { stationGroup = field(s, "stationGroup") }
			local want = r.terminals[i]
			if want and (tonumber(field(s, "station")) ~= want.station or tonumber(field(s, "terminal")) ~= want.terminal) then
				return nil, string.format("stop %d: built with station %s terminal %s, not %d:%d as asked; nothing sent", i,
					tostring(field(s, "station")), tostring(field(s, "terminal")), want.station, want.terminal)
			end
		end
		local need
		if r.carriers then
			need = {}
			for _, c in ipairs(r.carriers) do need[c] = true end
		end
		local ok, why = M.checkTerminals(groups, r.terminals, need)
		if not ok then return nil, why end
	end
	if r.loadModes then
		if #r.loadModes ~= #list then return nil, "the load modes are not one per stop; nothing sent" end
		for i, s in ipairs(list) do
			-- a number, as the base's cargo filter reads it (data.loadMode as integer + 1); anything else cannot
			-- be compared. The value sent is ours (0..2, checked), so this only catches a builder that dropped it.
			local m = field(s, "loadMode")
			if type(m) == "number" and m ~= r.loadModes[i] then
				return nil, string.format("stop %d: built with load mode %s, not %d as asked; nothing sent", i,
					tostring(m), r.loadModes[i])
			end
		end
	end
	if r.forceUnload then
		if #r.forceUnload ~= #list then return nil, "the force unload values are not one per stop; nothing sent" end
		for i, s in ipairs(list) do
			local cfg = field(s, "stopConfig")
			local f = cfg and field(cfg, "forceUnload")
			if f ~= r.forceUnload[i] then
				return nil, string.format("stop %d: built with force unload %s, not %s as asked; nothing sent", i,
					tostring(f), tostring(r.forceUnload[i]))
			end
		end
	end
	return true
end

-- the waiting time the base gives a new stop (line_util.makeNewStop): 30 s where road or tram stop without rail
local function waitingTime(groupId)
	local C = api.type.enum.Carrier
	local road, rail = false, false
	local ok = pcall(function()
		for _, c in ipairs(toList(toList(api.engine.system.stationGroupSystem.getCarriers(groupId, -1, -1))[1])) do
			if c == C.ROAD or c == C.TRAM then road = true end
			if c == C.RAIL then rail = true end
		end
	end)
	return (ok and road and not rail) and 30 or 60
end

-- passengers on at a passenger station, as the base's autoLoadConfig does (addPassengerByDefault, line_util.tl).
-- Not as the base, on purpose: the base's makeNewStop loads nothing and leaves it to autoLoadConfig; the probe kept
-- passengers here so that a new stop of a line autoLoadConfig skips (custom filters) or cannot be worked out for
-- (a stop's catchment unread) still takes people. Otherwise applyAutoLoads (cmdLine) works the loads out anew.
local function passengerLoads(groupId)
	local loads = M.idVector(false)
	local group = api.engine.getComponent(groupId, CT().STATION_GROUP)
	for _, st in ipairs(toList(group and field(group, "stations"))) do
		local ok, isPassenger = pcall(function() return api.engine.util.station.isStationOfType(st, false) end)
		if ok and isPassenger then
			loads[api.res.cargoTypeRep.getPassengerCargoTypeId() + 1] = true
			return loads, true
		end
	end
	return loads, false
end

-- a stop at a station group with no platform yet, as makeNewStop + autoAssignTerminals make it before assignment
function M.newStop(groupId)
	local s = api.type.Line.Stop.new()
	s.stationGroup = groupId
	s.station = -1
	s.terminal = -1
	local cfg = api.type.Line.StopConfig.new()
	cfg.load = passengerLoads(groupId)
	cfg.maxLoad = M.idVector(1)
	cfg.forceUnload = false
	s.stopConfig = cfg
	s.alternativeTerminals = {}
	s.maxAdditionalWaitingTime = waitingTime(groupId)
	return s
end

-- The cmd way. r: { kind = "create" | "update", line, stops = { { stationGroup } } or nil, cargo }. Returns the
-- Line component to send and notes (platforms the engine found none for, stops that could not be read). An update
-- keeps the line's own stop (platform, waiting times, force unload) for each requested stop at the same station
-- group, in order, as the line manager keeps the stops it does not touch; waypoints go. With stops, every stop's
-- load is then worked out again as autoLoadConfig does (applyAutoLoads), unless the line has customFilters.
function M.cmdLine(r)
	local old = r.kind == "update" and api.engine.getComponent(r.line, CT().LINE) or nil
	if r.kind == "update" and not old then error("no line " .. tostring(r.line), 0) end
	local comp
	if old then
		comp = api.type.Line.new(old)
	else
		comp = api.type.Line.new()
		comp.reservationPriority = 1.0 -- manager_window.tl newLine
	end
	local notes = {}
	if r.stops then
		local oldStops, used, stops = toList(comp.stops), {}, {}
		for _, want in ipairs(r.stops) do
			local stop
			for i, o in ipairs(oldStops) do
				if not used[i] and tonumber(field(o, "stationGroup")) == want.stationGroup then
					used[i], stop = true, o
					stop.waypoints = {}
					break
				end
			end
			stops[#stops + 1] = stop or M.newStop(want.stationGroup)
		end
		-- the platforms given go on before the assignment, so it is not asked for (every stop has one)
		M.applyPerStop(stops, r)
		comp.stops = stops
		-- as autoAssignTerminals: only when a stop has no platform, then the engine's assignment for every stop
		-- (allowing changes, so kept stops may move too, as in the base), 0/0 where it has none
		local needed = false
		for _, s in ipairs(stops) do needed = needed or tonumber(s.station) < 0 or tonumber(s.terminal) < 0 end
		local best = needed and toList(api.engine.system.lineSystem.getBestLineAssignment(r.kind == "update" and r.line or -1, comp, true)) or {}
		for k, s in ipairs(needed and stops or {}) do
			local v = best[k]
			local st, te = tonumber(field(v, "station")), tonumber(field(v, "terminal"))
			if st and te and st >= 0 and te >= 0 then
				s.station, s.terminal = st, te
			else
				local group = api.engine.getComponent(s.stationGroup, CT().STATION_GROUP)
				if #toList(group and field(group, "stations")) > 0 then
					s.station, s.terminal = 0, 0
					notes[#notes + 1] = string.format("stop %d: the engine found no platform; station 0 terminal 0 " ..
						"used, as the base does", k)
				end
			end
		end
		comp.stops = stops
		-- as the line manager: autoLoadConfig after the stops change, unless the line has its own cargo filter
		-- (customFilters); --cargo sets the loads itself below
		if not r.cargo and not field(comp, "customFilters") then
			local note = M.applyAutoLoads(comp)
			if note then notes[#notes + 1] = note end
		end
	elseif r.terminals or r.loadModes or r.forceUnload then
		-- an update of the line's own stops (waypoints kept): their platforms, load modes and force unload as given
		local stops = toList(comp.stops)
		M.applyPerStop(stops, r)
		comp.stops = stops
	end
	if r.cargo then
		local note = M.applyCargo(comp, r.cargo)
		if note then notes[#notes + 1] = note end
	end
	local ok, why = M.checkStops(comp.stops)
	if not ok then error(why, 0) end
	ok, why = M.checkRequested(comp.stops, r)
	if not ok then error(why, 0) end
	return comp, notes
end

-- the per-stop settings onto the base's path (Line.ReactVia, waypoints skipped): station1 / terminal1 (1-based, as
-- makeNewStop's stationIndex1 / terminalIndex1), passThroughStopData.loadMode and passThroughStopData.stopConfig's
-- forceUnload, which autoAssignTerminals copies into the Line.Stop (line_util.tl: newStop.stopConfig =
-- passThroughStopData.stopConfig; autoLoadConfig after this changes only load and maxLoad). With a platform on every stop, neither autoLoadConfig nor autoAssignTerminals
-- asks the engine for an assignment.
local function applyPerStopVias(path, r)
	local vias = {}
	for _, v in ipairs(path) do if v.stop then vias[#vias + 1] = v.stop end end
	if r.terminals and #r.terminals ~= #vias then
		error(string.format("give a terminal for every stop (%d stops, %d terminals); nothing sent", #vias, #r.terminals), 0)
	end
	if r.loadModes and #r.loadModes ~= #vias then
		error(string.format("give a load mode for every stop (%d stops, %d load modes); nothing sent", #vias, #r.loadModes), 0)
	end
	if r.forceUnload and #r.forceUnload ~= #vias then
		error(string.format("give a force unload value for every stop (%d stops, %d values); nothing sent", #vias, #r.forceUnload), 0)
	end
	for i, stop in ipairs(vias) do
		if r.terminals then stop.station1, stop.terminal1 = r.terminals[i].station + 1, r.terminals[i].terminal + 1 end
		if r.loadModes then
			stop.passThroughStopData = stop.passThroughStopData or {}
			stop.passThroughStopData.loadMode = r.loadModes[i]
		end
		if r.forceUnload then
			stop.passThroughStopData = stop.passThroughStopData or {}
			stop.passThroughStopData.stopConfig = M.withForceUnload(stop.passThroughStopData.stopConfig, r.forceUnload[i])
		end
	end
end

-- The gui way: the line built by the base's line_util as the line manager builds it. Returns the Line component.
local function guiLine(lu, req, r)
	local state
	if r.kind == "update" then
		state = lu.getReactLineFromGameState(r.line)
		if not state then error("no line " .. tostring(r.line), 0) end
	else
		state = { path = {}, reservationPriority = 1.0 } -- manager_window.tl newLine
	end
	-- the platforms given, checked before the base's line_util sees them: its autoLoadConfig reads
	-- stationGroup.stations[station1] and station.terminals[terminal1] without looking (line_util.getTerminal), and
	-- the station may have changed since the guiUpdate script checked
	if r.terminals then
		local groups = {}
		if r.stops then
			for i, s in ipairs(r.stops) do groups[i] = { stationGroup = s.stationGroup } end
		else
			for _, v in ipairs(state.path or {}) do
				if v.stop then groups[#groups + 1] = { stationGroup = v.stop.stationGroup } end
			end
		end
		local need
		if r.carriers then
			need = {}
			for _, c in ipairs(r.carriers) do need[c] = true end
		end
		local ok, why = M.checkTerminals(groups, r.terminals, need)
		if not ok then error(why, 0) end
	end
	if r.stops then
		-- a stop of the line at the same station group keeps its via (platform, settings), as when the line
		-- manager adds a stop; the others are new, as when a station is clicked. Waypoints go.
		local old, used, path = state.path or {}, {}, {}
		for _, want in ipairs(r.stops) do
			local via
			for i, v in ipairs(old) do
				if not used[i] and v.stop and v.stop.stationGroup == want.stationGroup then
					used[i], via = true, v
					break
				end
			end
			path[#path + 1] = via or lu.makeNewStop({ stationGroup = want.stationGroup })
		end
		state.path = path
		applyPerStopVias(state.path, r)
		-- autoLoadConfig assigns platforms only to stops without one, as after a click (none, when they are given)
		lu.autoLoadConfig(state)
	elseif r.terminals or r.loadModes or r.forceUnload then
		applyPerStopVias(state.path or {}, r)
	end
	local entity = state.entityAndRevision and state.entityAndRevision.entity or nil
	local comp = api.type.Line.new()
	comp.stops = lu.autoAssignTerminals(entity, state.path)
	if state.customFilters ~= nil then comp.customFilters = state.customFilters end
	if state.reservationPriority ~= nil then comp.reservationPriority = state.reservationPriority end
	if r.cargo then
		local note = M.applyCargo(comp, r.cargo)
		-- the gui way has no notes in its answer: the log, only when it happens
		if note then print("[remote_probe] " .. note) end
	end
	local ok, why = M.checkStops(comp.stops)
	if not ok then error(why, 0) end
	ok, why = M.checkRequested(comp.stops, r)
	if not ok then error(why, 0) end
	return comp
end

-- The gui way of one request (core.lineRequests): create or update, through the base's line_util, in the speed
-- control's join (main thread). report: sentStops and sentName now, success and entity from the command's
-- callback later; error when nothing could be sent. Renames and deletes are engine commands in the base too, and
-- go from the guiUpdate script in both ways.
function M.performGui(req, r, report)
	local ok, lu = pcall(req, M.LINE_UTIL)
	if not ok then error("could not load " .. M.LINE_UTIL .. ": " .. tostring(lu), 0) end
	for _, f in ipairs({ "makeNewStop", "autoLoadConfig", "autoAssignTerminals", "getReactLineFromGameState",
		"makeLineName", "makeLineColor" }) do
		if type(lu) ~= "table" or type(lu[f]) ~= "function" then error(M.LINE_UTIL .. " has no " .. f, 0) end
	end
	local comp = guiLine(lu, req, r)
	report.sentStops = M.stopsOf(comp.stops)
	if r.kind == "create" then
		local player = api.engine.util.getPlayer()
		local name = r.name or lu.makeLineName(player)
		report.sentName = name
		api.cmd.sendCommand(api.cmd.makeLineCreateCmd(name, lu.makeLineColor(player), player, comp),
			function(res, success, entities)
				report.success = success == true
				local first = toList(entities)[1]
				report.entity = tonumber(first and toList(first)[1]) or tonumber(field(res, "resultEntity"))
			end)
	else
		api.cmd.sendCommand(api.cmd.makeLineUpdateCmd(r.line, comp), function(_, success) report.success = success == true end)
	end
end

return M
