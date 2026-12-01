-- Tests of road --edge-decoration (a piece's BaseEdge.edgeDecorations: none, left, right or both sides; for a test
-- scene that compares roads without trees, with trees on one side and on both). Run by tests/run.lua with its
-- helpers: dofile(...)(t). The engine's side is tests/fake_game.lua (installBuild): edgeDecorationRep, and a street
-- proposal whose decoration names an id the rep does not know, or no { id, boolean }, is an assertion there.
return function(t)
	local test, eq, truthy, core = t.test, t.eq, t.truthy, t.core
	local roadWorld, roadRun = t.roadWorld, t.roadRun
	local ALLEY = "::/infrastructure/edge_addons/alley.edge"
	local ALLEY_OLD = "::/infrastructure/edge_addons/alley_old.edge"
	local BARRIER = "::/infrastructure/edge_addons/barrier_a.edge"
	local TOWN_OLD = "::/infrastructure/street/town/town_old_medium.street_template"
	local TREES = "::/infrastructure/street/town/town_new_medium_trees.street_template"
	-- a world whose roads include one with trees by default (as the base's town_new_medium_trees: alley both sides)
	local function decoWorld(spec)
		spec = spec or {}
		spec.streets = spec.streets or { [TOWN_OLD] = { yearTo = 1940, cost = 10 },
			[TREES] = { cost = 20, decorations = { { ALLEY, false }, { ALLEY, true } } } }
		return roadWorld(spec)
	end
	local function decoKeys(list)
		local out = {}
		for _, d in ipairs(list or {}) do out[#out + 1] = tostring(d[1] or d.id) .. "/" .. tostring(d[2] == nil and d.flag or d[2]) end
		table.sort(out)
		return table.concat(out, ",")
	end

	test("core.edgeDecorationsRequest: none, left, right, both (and no side: both), resNames, case; nil when not given", function()
		eq(core.edgeDecorationsRequest(nil), nil)
		local r = core.edgeDecorationsRequest({ "none" })
		eq(type(r), "table"); eq(#r, 0, "none: an empty list, not nil")
		eq(#core.edgeDecorationsRequest(" NONE "), 0, "a single text and its case")
		r = core.edgeDecorationsRequest({ "alley:left" })
		eq(#r, 1); eq(r[1].res, "alley"); eq(r[1].side, "left")
		r = core.edgeDecorationsRequest({ " alley : right " })
		eq(#r, 1); eq(r[1].res, "alley"); eq(r[1].side, "right")
		r = core.edgeDecorationsRequest({ "alley:both" })
		eq(#r, 2); eq(r[1].side, "left"); eq(r[2].side, "right"); eq(r[2].res, "alley")
		r = core.edgeDecorationsRequest({ "alley" })
		eq(#r, 2, "no side: both"); eq(r[1].side, "left"); eq(r[2].side, "right")
		r = core.edgeDecorationsRequest({ ALLEY .. ":Left" })
		eq(#r, 1); eq(r[1].res, ALLEY); eq(r[1].side, "left")
		r = core.edgeDecorationsRequest({ ALLEY })
		eq(#r, 2, "a resName's own '::/' is no side"); eq(r[1].res, ALLEY)
		r = core.edgeDecorationsRequest({ "some_mod::/infrastructure/edge_addons/x.edge:right" })
		eq(r[1].res, "some_mod::/infrastructure/edge_addons/x.edge"); eq(r[1].side, "right")
		-- two decorations, a side each
		r = core.edgeDecorationsRequest({ "alley:left", "barrier_a:right" })
		eq(#r, 2); eq(r[1].res, "alley"); eq(r[2].res, "barrier_a"); eq(r[2].side, "right")
	end)

	test("core.edgeDecorationsRequest: bad values refused (empty, not a list, a misspelt side, none beside others, twice, too many)", function()
		local many = {}
		for i = 1, core.EDGE_DECORATIONS_MAX + 1 do many[i] = "d" .. i .. ":left" end
		for _, bad in ipairs({ {}, 5, true, { 5 }, { "" }, { "  " }, { "a@b" }, { "a\nb" }, { string.rep("x", 513) },
			{ "alley:lefft" }, { "alley:" }, { ":left" }, { "none", "alley" }, { "alley:left", "alley:left" },
			{ "alley", "alley:right" }, { a = "alley" }, { "alley", nil, "x" }, many }) do
			local ok, err = core.edgeDecorationsRequest(bad)
			eq(ok, nil, tostring(bad)); truthy(tostring(err):find("edgeDecorations", 1, true), tostring(err))
		end
		local _, err = core.edgeDecorationsRequest({ "alley:lefft" })
		truthy(err:find("side lefft is none of left, right, both", 1, true), err)
		_, err = core.edgeDecorationsRequest({ "alley", "alley:right" })
		truthy(err:find("on the right side twice", 1, true), err)
	end)

	test("core.roadRequest / roadBatchRequest / trackRequest: edgeDecorations a piece's value; not with bridge, not on track", function()
		eq(core.roadRequest({ from = "0,0", to = "30,0" }).edgeDecorations, nil)
		local r = core.roadRequest({ from = "0,0", to = "30,0", edgeDecorations = { "alley:left" } })
		eq(#r.edgeDecorations, 1); eq(r.edgeDecorations[1].side, "left")
		local ok, err = core.roadRequest({ from = "0,0", to = "30,0", edgeDecorations = { "alley:up" } })
		eq(ok, nil); truthy(err:find("side up", 1, true), err)
		ok, err = core.roadRequest({ from = "0,0", to = "30,0", bridge = "concrete", edgeDecorations = { "barrier_a" } })
		eq(ok, nil); truthy(err:find("not with bridge", 1, true), err)
		-- none with a bridge: still a decoration list set, refused the same
		ok = core.roadRequest({ from = "0,0", to = "30,0", bridge = "concrete", edgeDecorations = { "none" } })
		eq(ok, nil)
		r = core.roadBatchRequest({ batch = { { from = "0,0", to = "10,0", edgeDecorations = { "alley:right" } },
			{ from = "10,0", to = "20,0" } } })
		eq(r.pieces[1].edgeDecorations[1].side, "right"); eq(r.pieces[2].edgeDecorations, nil)
		ok, err = core.roadBatchRequest({ batch = { { from = "0,0", to = "10,0" } }, edgeDecorations = { "alley" } })
		eq(ok, nil); truthy(err:find("goes in each piece of batch", 1, true), err)
		ok, err = core.roadBatchRequest({ batch = { { from = "0,0", to = "10,0", edgeDecoration = { "alley" } } } })
		eq(ok, nil); truthy(err:find("edgeDecorations)", 1, true), err)
		ok, err = core.trackRequest({ from = "0,0", to = "50,0", type = "standard", edgeDecorations = { "alley" } })
		eq(ok, nil); truthy(err:find("edgeDecorations goes with road only", 1, true), err)
	end)

	test("road --edge-decoration left / right / both / none: the list sent as {{id, flag}}; read back built, asSent", function()
		local g = decoWorld()
		local id = api.res.edgeDecorationRep.find(ALLEY)
		truthy(id >= 0)
		local cases = {
			{ '{ "alley:left" }', { { id, true } } },
			{ '{ "alley:right" }', { { id, false } } },
			{ '{ "alley:both" }', { { id, true }, { id, false } } },
			{ '{ "alley" }', { { id, true }, { id, false } } },
			{ '{ "none" }', {} },
		}
		for i, cs in ipairs(cases) do
			local y = 500 + 100 * i
			local a = roadRun(g, 7800 + i, string.format('{ from = "0,%d", to = "0,%d", snap = 0, edgeDecorations = %s }',
				y, y + 80, cs[1]))
			truthy(a.ok, a.error)
			local sent = g.streetCmds[#g.streetCmds].comp.edgeDecorations
			eq(#sent, #cs[2], cs[1]); eq(decoKeys(sent), decoKeys(cs[2]), cs[1])
			eq(a.edgeDecorations.given, true)
			eq(#a.edgeDecorations.sent, #cs[2], cs[1])
			for _, d in ipairs(a.edgeDecorations.sent) do
				eq(d.name, ALLEY); eq(d.id, id); eq(d.side, d.flag and "left" or "right")
			end
			eq(#a.edgeDecorations.built, #cs[2], cs[1]); eq(a.edgeDecorations.asSent, true, cs[1])
			for _, d in ipairs(a.edgeDecorations.built) do eq(d.id, id); eq(d.name, ALLEY); eq(d.side, d.flag and "left" or "right") end
			eq(decoKeys(g.edges[a.edge].edgeDecorations), decoKeys(cs[2]), "the fake's built piece")
			truthy(a.edgeDecorations.note:find("Not checked in a game yet", 1, true))
		end
		-- the template's defaults said (town_new_medium_trees: alley both sides), and none sent all the same
		local a = roadRun(g, 7811, string.format('{ from = "200,500", to = "200,580", snap = 0, type = %q, edgeDecorations = { "none" } }', TREES))
		truthy(a.ok, a.error); eq(#a.edgeDecorations.templateDefaults, 2)
		eq(a.edgeDecorations.templateDefaults[1].name, ALLEY); eq(a.edgeDecorations.templateDefaults[1].flag, false)
		eq(a.edgeDecorations.templateDefaults[1].side, "right"); eq(a.edgeDecorations.templateDefaults[2].side, "left")
		eq(#g.streetCmds[#g.streetCmds].comp.edgeDecorations, 0, "none: an empty list sent (whether the engine then adds the defaults is not known)")
		eq(#a.edgeDecorations.built, 0)
		-- two decorations
		a = roadRun(g, 7812, '{ from = "300,500", to = "300,580", snap = 0, edgeDecorations = { "alley:left", "barrier_a:right" } }')
		truthy(a.ok, a.error)
		eq(decoKeys(g.streetCmds[#g.streetCmds].comp.edgeDecorations),
			decoKeys({ { id, true }, { api.res.edgeDecorationRep.find(BARRIER), false } }))
		truthy(not g.crashed, g.crashed)
	end)

	test("road without --edge-decoration: the piece as before (the record's own edgeDecorations); the defaults and the built ones said", function()
		local g = decoWorld()
		local a = roadRun(g, 7821, string.format('{ from = "0,500", to = "0,580", snap = 0, type = %q }', TREES))
		truthy(a.ok, a.error)
		eq(a.edgeDecorations.given, false); eq(a.edgeDecorations.sent, nil); eq(a.edgeDecorations.asSent, nil)
		eq(#a.edgeDecorations.templateDefaults, 2)
		eq(#a.edgeDecorations.built, 0, "the fake keeps what was sent: the record's empty list")
		-- the same piece with and without the option: only edgeDecorations differs
		local g2 = decoWorld()
		roadRun(g2, 7822, string.format('{ from = "0,500", to = "0,580", snap = 0, type = %q, edgeDecorations = { "alley" } }', TREES))
		local p, q = g.streetCmds[1], g2.streetCmds[1]
		eq(#p.comp.edgeDecorations, 0)
		-- the record's own value left alone: a record that comes with one (as the engine's might) is sent with it,
		-- while none sends an empty list in its place
		local preset = { { 52, false }, { 52, false }, { 52, false } }
		local g3 = decoWorld({ segDecosPreset = preset })
		roadRun(g3, 7825, string.format('{ from = "0,500", to = "0,580", snap = 0, type = %q }', TREES))
		eq(decoKeys(g3.streetCmds[1].comp.edgeDecorations), decoKeys(preset), "without it: the record's own value, untouched")
		roadRun(g3, 7826, '{ from = "100,500", to = "100,580", snap = 0, edgeDecorations = { "none" } }')
		eq(#g3.streetCmds[2].comp.edgeDecorations, 0, "none: an empty list over the record's own")
		truthy(not g3.crashed, g3.crashed)
		for _, k in ipairs({ "node0", "node1", "roadTemplate", "roadStyle", "roadType", "type", "typeIndex" }) do eq(p.comp[k], q.comp[k], k) end
		eq(#p.comp.laneConfigs, #q.comp.laneConfigs); eq(p.entity, q.entity)
		eq(#q.comp.edgeDecorations, 2)
		-- an engine that puts the template's defaults on a piece sent without them: read back as built
		g = decoWorld({ decoDefaultsApplied = true })
		a = roadRun(g, 7823, string.format('{ from = "0,500", to = "0,580", snap = 0, type = %q }', TREES))
		truthy(a.ok, a.error); eq(#a.edgeDecorations.built, 2); eq(a.edgeDecorations.built[1].name, ALLEY)
		-- defaults that do not read: said
		g = decoWorld({ streets = { [TOWN_OLD] = { yearTo = 1940, noDecorations = true } } })
		a = roadRun(g, 7824, '{ from = "0,500", to = "0,580", snap = 0 }')
		truthy(a.ok, a.error); eq(a.edgeDecorations.templateDefaults, "unread")
		truthy(not g.crashed, g.crashed)
	end)

	test("road --edge-decoration: an unknown one refused (the names there), nothing sent; out of its years said; read back unread or not as sent", function()
		local g = decoWorld()
		local a = roadRun(g, 7831, '{ from = "0,500", to = "0,580", snap = 0, edgeDecorations = { "trees:left" } }')
		eq(a.ok, false); truthy(a.error:find("no edge decoration trees", 1, true), a.error)
		truthy(a.error:find("::/infrastructure/edge_addons/trees.edge", 1, true), a.error)
		truthy(a.error:find(ALLEY_OLD, 1, true) and a.error:find("(3 in all)", 1, true), a.error)
		truthy(a.error:find("nothing sent", 1, true))
		a = roadRun(g, 7832, '{ from = "0,500", to = "0,580", snap = 0, edgeDecorations = { "trees" }, dryRun = true }')
		eq(a.ok, false, "a dry run refused the same")
		eq(#g.streetCmds, 0); eq(#g.buildCmds, 0)
		-- in a batch: which piece
		a = roadRun(g, 7833, '{ batch = { { from = "0,500", to = "0,580", toNode = "@a" }, { fromNode = "@a", to = "0,660", edgeDecorations = { "x" } } } }')
		eq(a.ok, false); truthy(a.error:find("piece 2 edgeDecorations: no edge decoration x", 1, true), a.error)
		-- the year (1925) before alley's 1940: said, not refused; alley_old to be had
		a = roadRun(g, 7834, '{ from = "0,500", to = "0,580", snap = 0, edgeDecorations = { "alley:left", "alley_old:right" } }')
		truthy(a.ok, a.error); eq(a.edgeDecorations.sent[1].available, false); eq(a.edgeDecorations.sent[1].availability.yearFrom, 1940)
		eq(a.edgeDecorations.sent[2].available, true); truthy(a.edgeDecorations.availabilityNote:find("out of its years", 1, true))
		-- a dry run: the list in the answer, nothing sent
		local before = #g.streetCmds
		a = roadRun(g, 7835, '{ from = "100,500", to = "100,580", snap = 0, edgeDecorations = { "alley:right" }, dryRun = true }')
		truthy(a.ok, a.error); eq(a.dryRun, true); eq(a.edgeDecorations.sent[1].side, "right"); eq(a.edgeDecorations.built, nil)
		eq(#g.streetCmds, before)
		-- unread when built: said; an engine that drops them: asSent false
		g = decoWorld({ edgeDecosUnread = true })
		a = roadRun(g, 7836, '{ from = "0,500", to = "0,580", snap = 0, edgeDecorations = { "alley:left" } }')
		truthy(a.ok, a.error); eq(a.edgeDecorations.built, "unread"); eq(a.edgeDecorations.asSent, false)
		g = decoWorld({ decoDropped = true })
		a = roadRun(g, 7837, '{ from = "0,500", to = "0,580", snap = 0, edgeDecorations = { "alley:left" } }')
		truthy(a.ok, a.error); eq(#a.edgeDecorations.built, 0); eq(a.edgeDecorations.asSent, false)
		truthy(not g.crashed, g.crashed)
	end)

	test("road --batch: each piece its own edgeDecorations (one left, one none, one not given); each read back", function()
		local g = decoWorld()
		local id = api.res.edgeDecorationRep.find(ALLEY)
		local a = roadRun(g, 7841, '{ batch = { { from = "0,500", to = "0,580", toNode = "@a", edgeDecorations = { "alley:left" } }, ' ..
			'{ fromNode = "@a", to = "0,660", toNode = "@b", edgeDecorations = { "none" } }, { fromNode = "@b", to = "0,740" } } }')
		truthy(a.ok, a.error)
		local st = g.streetCmds
		eq(decoKeys(st[#st - 2].comp.edgeDecorations), decoKeys({ { id, true } }))
		eq(#st[#st - 1].comp.edgeDecorations, 0); eq(#st[#st].comp.edgeDecorations, 0)
		eq(a.pieces[1].edgeDecorations.asSent, true); eq(a.pieces[1].edgeDecorations.built[1].side, "left")
		eq(a.pieces[2].edgeDecorations.given, true); eq(#a.pieces[2].edgeDecorations.built, 0)
		eq(a.pieces[3].edgeDecorations.given, false)
		truthy(not g.crashed, g.crashed)
	end)

	test("the side's flag follows EDGE_DECO_LEFT both ways (flipped once a game shows true is right)", function()
		local build = require("hummer_remote_probe::/remote_build.lua")
		local saved = build.EDGE_DECO_LEFT
		for _, left in ipairs({ true, false }) do
			build.EDGE_DECO_LEFT = left
			local g = decoWorld()
			local id = api.res.edgeDecorationRep.find(ALLEY)
			local a = roadRun(g, 7850, '{ from = "0,500", to = "0,580", snap = 0, edgeDecorations = { "alley:left" } }')
			truthy(a.ok, a.error)
			eq(decoKeys(g.streetCmds[#g.streetCmds].comp.edgeDecorations), decoKeys({ { id, left } }), "left as " .. tostring(left))
			eq(a.edgeDecorations.built[1].side, "left")
			a = roadRun(g, 7851, '{ from = "100,500", to = "100,580", snap = 0, edgeDecorations = { "alley:right" } }')
			truthy(a.ok, a.error)
			eq(decoKeys(g.streetCmds[#g.streetCmds].comp.edgeDecorations), decoKeys({ { id, not left } }), "right as " .. tostring(left))
			eq(a.edgeDecorations.built[1].side, "right")
			-- the template's defaults named by the same rule
			a = roadRun(g, 7852, string.format('{ from = "200,500", to = "200,580", snap = 0, type = %q }', TREES))
			eq(a.edgeDecorations.templateDefaults[1].flag, false); eq(a.edgeDecorations.templateDefaults[1].side, left and "right" or "left")
		end
		build.EDGE_DECO_LEFT = saved
	end)

	test("fake: a street proposal whose edge decoration is an id the rep does not know, or no { id, boolean }, dies", function()
		local g = decoWorld({ height = function() return 0 end })
		local function sendWith(decos)
			local sp = api.type.SimpleProposal.new()
			local e = api.type.SegmentAndEntity.new()
			e.entity = -1
			e.comp.node0, e.comp.node1 = 8001, 8003
			e.comp.position0, e.comp.position1 = { x = 100, y = 0, z = 2 }, { x = 300, y = 300, z = 0 }
			e.comp.roadTemplate, e.comp.laneConfigs = TOWN_OLD, g.townLanes()
			e.comp.edgeDecorations = decos
			sp.streetProposal.edgesToAdd = { e }
			g.crashed = nil
			return pcall(api.cmd.sendCommand, api.cmd.makeWorldBuildProposalCmd(sp, {}, false, true), function() end)
		end
		local id = api.res.edgeDecorationRep.find(ALLEY)
		eq(sendWith({ { id, true } }), true, "a known id and a boolean pass")
		truthy(not g.crashed, g.crashed)
		for _, bad in ipairs({ { { 999, true } }, { { id, 1 } }, { id }, "x" }) do
			eq(sendWith(bad), false, tostring(bad))
			truthy(tostring(g.crashed):find("street proposal: edge", 1, true), tostring(g.crashed))
		end
		eq(api.res.edgeDecorationRep.find("nope"), -1); eq(api.res.edgeDecorationRep.getName(id), ALLEY)
	end)
end
