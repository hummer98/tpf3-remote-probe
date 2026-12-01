-- Vehicle configs as the base builds them, and the gui way of the vehicle commands. Required by both Lua states
-- of the remote probe: the guiUpdate script (remote_vehicles.lua: the cmd way, and what it reads back) and the
-- speed control's react recipe (gui/remote_speed.script.lua: the gui way).
--
-- Why the gui way runs in the recipe: the base's vehicle_react_util.tl registers a react recipe when it loads,
-- and react.RegisterRecipe fails in the guiUpdate state ("react.lua:298: table index is nil", 2026-11-16 12:24
-- JST: the recipe id comes from the react backend, which only react states have). The vehicle store itself runs
-- in a react state, and other base modules (music_player.tl) load in our recipe's join.
local M = {}

M.VEHICLE_UTIL = "/gui/line_vehicle_mgmt/vehicle_util.tl"
M.VEHICLE_REACT_UTIL = "/gui/line_vehicle_mgmt/vehicle_react_util.tl"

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

-- one part as the store builds it (vehicle_util.makePart); the base function itself when it loads.
-- forward: false turns the part round (a multiple unit's end car); nil is forward, as a single model is bought
function M.makePart(req, modelId, forward)
	if forward == nil then forward = true end
	local okU, vu = pcall(req, M.VEHICLE_UTIL)
	if okU and type(vu) == "table" and type(vu.makePart) == "function" then return vu.makePart(modelId, forward, nil) end
	local part = api.type.TransportVehiclePart.new()
	part.part.modelId = modelId
	local tv = api.res.modelRep.get(modelId).metadata.transportVehicle
	local lcs = {}
	for _ in ipairs(toList(tv.compartments)) do
		local lc = api.type.LoadConfig.new()
		lc.loadConfigIndex = 0
		lcs[#lcs + 1] = lc
	end
	part.part.reversed = not forward
	part.part.compartment2loadConfig = lcs
	return part
end

-- a single-model vehicle, as the store's buy button makes it
function M.newConfig(req, modelId)
	local config = api.type.TransportVehicleConfig.new()
	config.vehicles = { M.makePart(req, modelId) }
	config.vehicleGroups = { 1 } -- not a multiple unit
	config.muFileNames = {}
	return config
end

-- multiple unit muId (api.res.multipleUnitRep) as the store's cart opens it (vehicle_store_window.tl,
-- addVehicleToCart): each of mu.vehicles in order, its model by api.res.modelRep.find(name), turned round when
-- forward is false. Returns { id, fileName (the unit's name: what the store puts in muFileNames), name,
-- parts = { { modelId, forward, name } } } or nil and why. Everything is checked here, before anything is sent:
-- a part the engine cannot build would be its assertion, not a refusal.
-- muFileNames gets getName's name only, as the store puts it in (vehicle_store_window.tl, elemStatic.path): a
-- unit without one is refused, since the store could not send it either.
function M.muParts(muId)
	local okM, mu = pcall(function() return api.res.multipleUnitRep.get(muId) end)
	if not okM or mu == nil then return nil, "no multiple unit " .. tostring(muId) end
	local okN, fileName = pcall(function() return api.res.multipleUnitRep.getName(muId) end)
	if not okN or type(fileName) ~= "string" or fileName == "" then
		return nil, "multiple unit " .. tostring(muId) .. " has no file name"
	end
	local out = { id = muId, fileName = fileName, parts = {} }
	local okT, title = pcall(function() return mu.name end)
	if okT and type(title) == "string" then out.name = title end
	local vehicles = toList(field(mu, "vehicles"))
	if #vehicles == 0 then return nil, fileName .. " lists no vehicles" end
	for i, v in ipairs(vehicles) do
		local name = field(v, "name")
		if type(name) ~= "string" or name == "" then
			return nil, string.format("%s: vehicle %d has no model name", fileName, i)
		end
		local okF, id = pcall(function() return api.res.modelRep.find(name) end)
		id = okF and tonumber(id) or nil
		if id == nil or id < 0 then return nil, string.format("%s: vehicle %d (%s) is no model the game has", fileName, i, name) end
		local okV, tv = pcall(function() return api.res.modelRep.get(id).metadata.transportVehicle end)
		if not okV or tv == nil then
			return nil, string.format("%s: vehicle %d (%s) is no vehicle model", fileName, i, name)
		end
		out.parts[i] = { modelId = id, forward = field(v, "forward") == true, name = name }
	end
	return out
end

-- a multiple unit (muParts) as the store's buy button sends it (onClickBuyWithCart): all its parts in order, one
-- group of that many, with the unit's file name
function M.newMuConfig(req, mu)
	local config = api.type.TransportVehicleConfig.new()
	local parts = {}
	for i, p in ipairs(mu.parts) do parts[i] = M.makePart(req, p.modelId, p.forward) end
	config.vehicles = parts
	config.vehicleGroups = { #parts }
	config.muFileNames = { mu.fileName }
	return config
end

-- a train put together part by part (buy --parts), as the store's cart sends one (onClickBuyWithCart): each part a
-- group of its own (vehicleGroups 1 each, muFileNames "" each: the cart's groups for parts that are no multiple
-- unit), all forward, in the order given. Unlike the cart, nothing is moved to the front: the order is the caller's.
function M.newPartsConfig(req, modelIds)
	local config = api.type.TransportVehicleConfig.new()
	local parts, groups, names = {}, {}, {}
	for i, id in ipairs(modelIds) do
		parts[i] = M.makePart(req, id, true)
		groups[i] = 1
		names[i] = ""
	end
	config.vehicles = parts
	config.vehicleGroups = groups
	config.muFileNames = names
	return config
end

-- the carrier's name (api.type.enum.Carrier) or the value as text, nil when none is read
local CARRIERS = { "ROAD", "RAIL", "TRAM", "AIR", "WATER", "OTHER" }
local function carrierName(v)
	if v == nil then return nil end
	for _, n in ipairs(CARRIERS) do
		local ok, x = pcall(function() return api.type.enum.Carrier[n] end)
		if ok and x ~= nil and x == v then return n end
	end
	return tostring(v)
end

-- Whether modelIds (in order) make a train the store would let one buy; nil when they do, else why. Checked before
-- anything is sent, since a train the engine cannot build may be its assertion (which kills the game) rather than a
-- refusal: every part a vehicle model; with 2 parts or more, one carrier for all, RAIL or TRAM (the store's
-- acceptsMultiVehicle: no other carrier gets a cart), and power from some part's engine (the store greys out Buy,
-- "Vehicles Are Not Valid", when the train has neither power nor thrust; vehicle_store_window.tl,
-- vehicle_store_util.tl, 40444). One part is checked as --model is: a vehicle model, nothing more.
-- Returns also the carrier's name of each part, for the answer.
function M.trainCheck(modelIds)
	local carriers, carrier, power = {}, nil, false
	if type(modelIds) ~= "table" or #modelIds == 0 then return "no parts", carriers end
	for i, id in ipairs(modelIds) do
		local okM, meta = pcall(function() return api.res.modelRep.get(id).metadata end)
		local tv = okM and meta and field(meta, "transportVehicle") or nil
		if tv == nil then return string.format("part %d (%s) is no vehicle model", i, tostring(id)), carriers end
		carriers[i] = carrierName(field(tv, "carrier"))
		local land = field(meta, "landVehicle")
		local engines = land and toList(field(land, "engines")) or {}
		local first = engines[1]
		if first ~= nil and (tonumber(field(first, "power")) or 0) > 0 then power = true end
	end
	if #modelIds == 1 then return nil, carriers end
	for i = 1, #modelIds do -- not ipairs: a part whose carrier is not read leaves a hole
		local c = carriers[i]
		if c == nil then return string.format("part %d (%s): its carrier cannot be read", i, tostring(modelIds[i])), carriers end
		if c ~= "RAIL" and c ~= "TRAM" then
			return string.format("part %d (%s) is %s: only rail and tram vehicles make a train of parts", i,
				tostring(modelIds[i]), c), carriers
		end
		carrier = carrier or c
		if c ~= carrier then
			return string.format("part %d (%s) is %s, part 1 is %s: all parts must be of one carrier", i,
				tostring(modelIds[i]), c, carrier), carriers
		end
	end
	if not power then return "no part has an engine with power: the train could not move (the store would not sell it)", carriers end
	return nil, carriers
end

-- a component of e, nil when e has none. Read in pcall: a lookup that fails is the same as none here.
local function componentOf(e, kind)
	local ok, v = pcall(function() return api.engine.getComponent(e, api.type.ComponentType[kind]) end)
	return ok and v or nil
end

-- --depot of a buy or a duplicate, checked before the engine is asked: its buy command asserts
-- (GetComponentDataIndex, 2026-12-02 05:53 JST) on an entity without VEHICLE_DEPOT, and a depot's construction
-- (what `build` answers with) is such an entity. So: the entity itself when it is a depot; the one depot of a
-- construction that has exactly one (the depots command lists the depot, not its construction). Returns the
-- depot's entity and, when it was read from a construction, the id given; or nil and why.
function M.depotFor(id)
	if componentOf(id, "VEHICLE_DEPOT") ~= nil then return id end
	local con = componentOf(id, "CONSTRUCTION")
	if con == nil then
		return nil, string.format("depot %d is neither a vehicle depot nor a construction (the depots command lists the depots)", id)
	end
	local list = toList(field(con, "depots"))
	if #list == 0 then
		return nil, string.format("depot %d is a construction with no depot in it (the depots command lists the depots)", id)
	end
	if #list > 1 then
		local ids = {}
		for i, d in ipairs(list) do ids[i] = tostring(d) end
		return nil, string.format("depot %d is a construction with %d depots (%s): give one of them (the depots command lists them)",
			id, #list, table.concat(ids, ", "))
	end
	local d = tonumber(list[1])
	if d == nil or componentOf(d, "VEHICLE_DEPOT") == nil then
		return nil, string.format("depot %d: its one depot %s is not a vehicle depot", id, tostring(list[1]))
	end
	return d, id
end

-- --line of a buy or a duplicate: it must be a line (a LINE component), or the engine refuses the vehicle only
-- after it is bought. Returns nil, or why.
function M.checkLine(id)
	if componentOf(id, "LINE") ~= nil then return nil end
	return string.format("line %d is not a line (the lines command lists them)", id)
end

-- as manager_window.tl duplicateVehicles: a copy of the vehicle's config whose parts are new. Returns the config
-- and the parts' model ids.
function M.cloneConfig(vehicleConfig)
	local config = api.type.TransportVehicleConfig.new(vehicleConfig)
	local parts, modelIds = {}, {}
	for _, p in ipairs(toList(config.vehicles)) do
		p.purchaseTime = 0
		p.maintenanceState = 1
		parts[#parts + 1] = p
		modelIds[#modelIds + 1] = tonumber(p.part.modelId)
	end
	config.vehicles = parts
	return config, modelIds
end

-- autoLoadConfig as HandleVehicleChanges sets it: one true per compartment. The engine asserts that both lists
-- have the same size (UpdateConfigFromModelIds, vehicle_util_engine.cpp:353) and the assertion kills the game,
-- uncatchable by pcall: a cmd buy sent with it empty crashed TF3 (2026-11-16 13:21 JST). So the cmd way
-- leaves out only the purchaseTime stamp, which is what it is there to test.
function M.fitAutoLoad(config)
	local parts = {}
	for _, p in ipairs(toList(config.vehicles)) do
		local n = #toList(p.part.compartment2loadConfig)
		local list = {}
		for i = 1, n do list[i] = true end
		p.autoLoadConfig = list
		parts[#parts + 1] = p
	end
	config.vehicles = parts
	return config
end

-- { modelId, purchaseTime, reversed } per part, in order: a record, so a part without one of them cannot shift the
-- rest. reversed only on a part turned round (any such part: a multiple unit's end car, a locomotive the other way
-- round in a duplicated train): the answers of parts all forward keep their shape
function M.partsOf(list)
	local out = {}
	for _, p in ipairs(toList(list)) do
		local part = field(p, "part")
		local reversed = part and field(part, "reversed")
		if reversed ~= true then reversed = nil end
		out[#out + 1] = { modelId = tonumber(part and field(part, "modelId")), purchaseTime = tonumber(field(p, "purchaseTime")),
			reversed = reversed }
	end
	return out
end

-- Failure.Reason (api/type.d.tl, 40444) by name, and the base line manager's text for the ones it names
-- (manager_window.tl, cannotAssignToLine). "Unkown" is the engine's own spelling.
M.FAILURE_REASONS = { "Unkown", "NoPath", "NoElectric", "NoTram", "NoTramButTramTrack", "NoTramTrackButRail", "NoRail",
	"NoRoad", "NoSmallAircraft", "NoSmallShip" }
M.FAILURE_TEXTS = { NoElectric = "Missing electric tracks.", NoTram = "Missing tram tracks.",
	NoTramButTramTrack = "Incompatible tracks.", NoTramTrackButRail = "Missing tram support on tracks.",
	NoSmallAircraft = "No path for big airplanes.", NoSmallShip = "No path for big ships." }

-- a Failure.Reason value by name; unknown: the value as text, so a new value shows up instead of vanishing
function M.failureName(v)
	if v == nil then return nil end
	local okE, enum = pcall(function() return api.type.Failure.Reason end)
	for _, n in ipairs(M.FAILURE_REASONS) do
		local ok, x = pcall(function() return enum[n] end)
		if okE and ok and x ~= nil and x == v then return n end
	end
	return tostring(v)
end

-- why the engine would not put vehicle e on line: the base line manager asks the same after a refused
-- makeVehicleSetLineCmd (getFailedPathReason, fullLine true). { reason, message, position } or { reasonError }.
function M.failedPathReason(e, line)
	local ok, f = pcall(function() return api.engine.util.line.getFailedPathReason(e, line, true) end)
	if not ok then return { reasonError = tostring(f) } end
	if f == nil then return { reasonError = "getFailedPathReason gave nothing" } end
	local out = {}
	local okR, v = pcall(function() return f.reason end)
	out.reason = okR and M.failureName(v) or nil
	out.message = out.reason and M.FAILURE_TEXTS[out.reason] or nil
	local okP, pos = pcall(function()
		local p = f.pos
		if p == nil then return nil end
		local x, y, z = tonumber(p.x), tonumber(p.y), tonumber(p.z)
		if not (x and y) then return nil end
		return { x = x, y = y, z = z }
	end)
	if okP then out.position = pos end
	return out
end

-- vehicle e onto line, as the base's HandleVehicleChanges sends it after a buy (makeVehicleSetLineCmd, first stop
-- 0), but with a callback that keeps the engine's answer: the base's only logs it. report.setLine gets one entry
-- per vehicle: { entity, line } at once, ok (true / false) when the answer is in, and on a refusal the reason.
function M.sendToLine(report, e, line)
	report.setLine = report.setLine or {}
	local entry = { entity = e, line = line }
	report.setLine[#report.setLine + 1] = entry
	local ok, err = pcall(function()
		api.cmd.sendCommand(api.cmd.makeVehicleSetLineCmd(e, line, 0), function(_, success)
			if success == true then
				entry.ok = true
				return
			end
			entry.ok = false
			local okF, f = pcall(M.failedPathReason, e, line)
			if okF then
				for k, v in pairs(f) do entry[k] = v end
			else
				entry.reasonError = tostring(f)
			end
		end)
	end)
	if not ok then
		entry.ok = false
		entry.sendError = tostring(err)
	end
end

-- The gui way of one request (core.vehicleRequests): the base's HandleVehicleChanges, called as the vehicle store
-- (buy, replace, sell) and the clone button (duplicate) call it. Main thread only (the recipe's join).
-- report: { sentParts, entities, failures, setLine } filled now and by the callbacks later; error when the request
-- could not be sent at all (the module does not load, the vehicle is gone).
-- A line: the base gets none (-1), and the vehicle goes onto it from onBuy here (sendToLine): the base sends it
-- the same way, but its callback only logs a refusal (vehicle_react_util.tl), and a refused ship stayed in its
-- depot with no word why (2026-11-22). The buy itself (purchaseTime, autoload) is still the base's.
function M.performGui(req, r, report)
	local ok, vru = pcall(req, M.VEHICLE_REACT_UTIL)
	if not ok then error("could not load " .. M.VEHICLE_REACT_UTIL .. ": " .. tostring(vru), 0) end
	if type(vru) ~= "table" or type(vru.HandleVehicleChanges) ~= "function" then
		error(M.VEHICLE_REACT_UTIL .. " has no HandleVehicleChanges", 0)
	end
	report.entities, report.failures = report.entities or {}, report.failures or {}
	local onBuy = function(results)
		for _, x in ipairs(toList(results)) do
			local e = tonumber(toList(x)[1])
			report.entities[#report.entities + 1] = e
			if e and r.line and r.line >= 0 and (r.kind == "buy" or r.kind == "duplicate") then
				pcall(M.sendToLine, report, e, r.line)
			end
		end
	end
	local onFail = function(reason) report.failures[#report.failures + 1] = tostring(reason) end
	local config, changes
	if r.kind == "buy" or r.kind == "duplicate" then
		-- the depot and line as the guiUpdate state checked them (depotFor, checkLine), once more here: the
		-- engine's assertion is not caught by anything on the way
		local depot, why = M.depotFor(r.depot)
		if depot == nil then error(why, 0) end
		if r.line and r.line >= 0 then
			local whyLine = M.checkLine(r.line)
			if whyLine then error(whyLine, 0) end
		end
		local entity = -1 -- the store marks a new vehicle with a negative entity; the clone button with -source-1
		if r.kind == "buy" and r.parts then
			-- checked again in this state: the guiUpdate state checked it before sending, but a bad train here
			-- could be the engine's assertion
			local why = M.trainCheck(r.parts)
			if why then error(why, 0) end
			-- one part is sent as --model sends it (muFileNames {}, the store's own buy button): the cart's form
			-- ({ "" }) is only ever sent by the store for rail and tram, and one part has no carrier rule here
			if #r.parts == 1 then
				config = M.newConfig(req, r.parts[1])
			else
				config = M.newPartsConfig(req, r.parts)
			end
		elseif r.kind == "buy" and r.mu then
			local mu, err = M.muParts(r.mu)
			if not mu then error(err, 0) end
			config = M.newMuConfig(req, mu)
		elseif r.kind == "buy" then
			config = M.newConfig(req, r.modelId)
		else
			local tv = api.engine.getComponent(r.vehicle, api.type.ComponentType.TRANSPORT_VEHICLE)
			if not tv then error("no vehicle " .. tostring(r.vehicle), 0) end
			config = M.cloneConfig(tv.transportVehicleConfig)
			entity = -r.vehicle - 1
		end
		changes = {}
		for _ = 1, r.count or 1 do changes[#changes + 1] = { vehicleEntity = entity, config = config } end
		vru.HandleVehicleChanges(changes, {},
			-- no line for the base: onBuy sends the vehicle (sendToLine), with stop 0 as the base would (the line
			-- manager works its first stop out by its send scheme; the store gives none)
			function() return { -1, depot } end, -- the depot as checked above (a construction's one depot, read)
			function() return 0 end,
			onBuy, onFail)
	elseif r.kind == "replace" then
		config = M.newConfig(req, r.modelId)
		vru.HandleVehicleChanges({ { vehicleEntity = r.vehicle, config = config } }, {},
			function() return { -1, -1 } end, nil, nil, nil)
	else -- sell: an empty config is the store's way to say "sell" (no protected entities given: nothing is kept)
		config = api.type.TransportVehicleConfig.new()
		config.vehicles = {}
		vru.HandleVehicleChanges({ { vehicleEntity = r.vehicle, config = config } }, {},
			function() return { -1, -1 } end, nil, nil, nil)
	end
	-- HandleVehicleChanges stamped these (purchaseTime) into the config it sent
	if r.kind ~= "sell" then report.sentParts = M.partsOf(field(config, "vehicles")) end
end

return M
