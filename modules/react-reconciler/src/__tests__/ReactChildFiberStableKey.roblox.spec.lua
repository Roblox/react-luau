local Packages = script.Parent.Parent.Parent
local JestGlobals = require(Packages.Dev.JestGlobals)
local jest = JestGlobals.jest
local jestExpect = JestGlobals.expect
local describe = JestGlobals.describe
local it = JestGlobals.it
local beforeEach = JestGlobals.beforeEach

local React
local ReactNoop
local Scheduler
local ReactFeatureFlags

beforeEach(function()
	jest.resetModules()
	ReactFeatureFlags = require(Packages.Shared).ReactFeatureFlags
	ReactFeatureFlags.fixStableKeyMutation = true
	React = require(Packages.React)
	ReactNoop = require(Packages.Dev.ReactNoopRenderer)
	Scheduler = require(Packages.Scheduler)
end)

describe("ReactFixStableKeyMutation", function()
	it("does not mutate element.key when reconciling dictionary children", function()
		local child = React.createElement("span", { prop = "a" })
		ReactNoop.render(React.createElement("div", nil, {
			First = child,
		}))
		Scheduler.unstable_flushAllWithoutAsserting()

		jestExpect(child.key).toBeNil()
		jestExpect(ReactNoop.getChildren()).toEqual({
			{
				type = "div",
				children = {
					{ type = "span", children = {}, prop = "a", hidden = false },
				},
				prop = nil,
				hidden = false,
			},
		})
	end)

	it(
		"does not collide or orphan instances when a cached element moves to a new table key",
		function()
			-- Reproduces virtualized modulo-keyed grids (e.g. GridOfCollectionItems)
			-- where cached elements keep the same index/entry while `keySlotCount`
			-- changes, moving an already-reconciled element to a new table key while
			-- another item takes its previous key.
			local cache = {}
			local function makeTile(index: number)
				if not cache[index] then
					cache[index] = React.createElement("span", { prop = index })
				end
				return cache[index]
			end

			local function Grid(
				props: { startIdx: number, endIdx: number, modulus: number }
			)
				local items = {}
				for index = props.startIdx, props.endIdx do
					items[`tile{index % props.modulus}`] = makeTile(index)
				end
				return React.createElement(React.Fragment, nil, items)
			end

			-- Render 1: indices 1..6 with modulus 6 -> index 6 is under "tile0".
			ReactNoop.render(React.createElement(Grid, {
				startIdx = 1,
				endIdx = 6,
				modulus = 6,
			}))
			Scheduler.unstable_flushAllWithoutAsserting()
			jestExpect(cache[6].key).toBeNil()

			-- Render 2: modulus grows to 8 (e.g. pagination / resize).
			-- Cached element 6 moves from "tile0" -> "tile6"; new element 8 takes "tile0".
			ReactNoop.render(React.createElement(Grid, {
				startIdx = 1,
				endIdx = 8,
				modulus = 8,
			}))
			Scheduler.unstable_flushAllWithoutAsserting()

			-- Render 3: scroll window shifts (triggers mapRemainingChildren).
			-- With the old in-place key mutation bug, the duplicate "tile0" fiber
			-- was overwritten in existingChildren and permanently orphaned.
			ReactNoop.render(React.createElement(Grid, {
				startIdx = 3,
				endIdx = 8,
				modulus = 8,
			}))
			Scheduler.unstable_flushAllWithoutAsserting()

			local renderedProps = {}
			for _, child in ReactNoop.getChildren() do
				table.insert(renderedProps, child.prop)
			end
			table.sort(renderedProps)
			jestExpect(renderedProps).toEqual({ 3, 4, 5, 6, 7, 8 })
		end
	)

	it("allows the same hoisted element under two different table keys", function()
		local divider = React.createElement("hr", { prop = "sep" })

		ReactNoop.render(React.createElement("div", nil, {
			Top = divider,
			Bottom = divider,
		}))
		Scheduler.unstable_flushAllWithoutAsserting()

		jestExpect(divider.key).toBeNil()
		jestExpect(#ReactNoop.getChildren()[1].children).toBe(2)

		ReactNoop.render(React.createElement("div", nil, {
			Bottom = divider,
		}))
		Scheduler.unstable_flushAllWithoutAsserting()

		jestExpect(#ReactNoop.getChildren()[1].children).toBe(1)
	end)

	it("preserves explicit element.key precedence over table keys", function()
		local mounts = {}
		local function Tracked(props: { label: string })
			React.useEffect(function()
				table.insert(mounts, props.label)
			end, {})
			return React.createElement("span", { prop = props.label })
		end

		ReactNoop.render(React.createElement("div", nil, {
			SlotA = React.createElement(Tracked, { key = "stable", label = "v1" }),
		}))
		Scheduler.unstable_flushAllWithoutAsserting()

		-- Moving to a different table key must still reuse the fiber because explicit key matches.
		ReactNoop.render(React.createElement("div", nil, {
			SlotB = React.createElement(Tracked, { key = "stable", label = "v2" }),
		}))
		Scheduler.unstable_flushAllWithoutAsserting()

		jestExpect(mounts).toEqual({ "v1" })
	end)

	it("does not mutate plain fragment tables passed as children", function()
		local nested = {
			React.createElement("span", { prop = "x" }),
			React.createElement("span", { prop = "y" }),
		}
		ReactNoop.render(React.createElement("div", nil, {
			Group = nested,
		}))
		Scheduler.unstable_flushAllWithoutAsserting()

		jestExpect((nested :: any).key).toBeNil()
		jestExpect(#ReactNoop.getChildren()[1].children).toBe(2)
	end)

	it("throws instead of looping forever on a frozen cyclic table child", function()
		local badItem: any = {}
		badItem.self = badItem
		table.freeze(badItem)

		jestExpect(function()
			ReactNoop.render(React.createElement("div", nil, {
				Item = badItem,
			}))
			Scheduler.unstable_flushAllWithoutAsserting()
		end).toThrow("circular table reference")
	end)

	it(
		"throws instead of looping forever on a mutable indirect cyclic table child",
		function()
			local a: any = {}
			local b: any = { parent = a }
			a.child = b

			jestExpect(function()
				ReactNoop.render(React.createElement("div", nil, {
					Item = a,
				}))
				Scheduler.unstable_flushAllWithoutAsserting()
			end).toThrow("circular table reference")
		end
	)

	it(
		"throws instead of looping forever when an update introduces a cyclic table child",
		function()
			ReactNoop.render(React.createElement("div", nil, {
				Item = { React.createElement("span", { prop = "ok" }) },
			}))
			Scheduler.unstable_flushAllWithoutAsserting()

			local cyclic: any = {}
			cyclic.loop = cyclic

			jestExpect(function()
				ReactNoop.render(React.createElement("div", nil, {
					Item = cyclic,
				}))
				Scheduler.unstable_flushAllWithoutAsserting()
			end).toThrow("circular table reference")
		end
	)

	it(
		"throws instead of looping forever when a cycle passes through React.Fragment",
		function()
			local children: any = {}
			children[1] = React.createElement(React.Fragment, nil, children)

			jestExpect(function()
				ReactNoop.render(React.createElement("div", nil, {
					Item = children,
				}))
				Scheduler.unstable_flushAllWithoutAsserting()
			end).toThrow("circular table reference")
		end
	)

	it(
		"uses reference identity and does not invoke __eq on distinct nested tables",
		function()
			local eqCalled = false
			local mt = {
				__eq = function()
					eqCalled = true
					return true
				end,
			}
			local inner = setmetatable({
				React.createElement("span", { prop = "leaf" }),
			}, mt)
			local outer = setmetatable({ inner }, mt)

			ReactNoop.render(React.createElement("div", nil, {
				Item = outer,
			}))
			Scheduler.unstable_flushAllWithoutAsserting()

			jestExpect(eqCalled).toBe(false)
			jestExpect(#ReactNoop.getChildren()[1].children).toBe(1)
		end
	)
end)
