--!strict

-- 1. TYPE CONSTRUCTION

--- The `nil` singleton type.
type function nil_type(): type
	return types.singleton(nil)
end

--[[ 
	Combines components with `combiner`, handling the 0 and 1 component cases
	(the `types.unionof`/`intersectionof` constructors need at least two).
	`empty` is the identity returned when there are no components.
]]
type function combine(components: { type }, combiner: (...type) -> type, empty: type): type
	if #components == 0 then
		return empty
	elseif #components == 1 then
		return components[1]
	end
	return combiner(table.unpack(components))
end

--- Union of `components`. An empty union is `never`.
type function union_of(components: { type }): type
	return combine(components, types.unionof, types.never)
end

--- Intersection of `components`. An empty intersection is `unknown`.
type function intersection_of(components: { type }): type
	return combine(components, types.intersectionof, types.unknown)
end

--[[
	Removes `to_remove` from the top level of a union. Non-unions are returned
	unchanged, unless they ARE `to_remove`, in which case the result is `never`.
]]
type function remove_from_union(input: type, to_remove: type): type
	if input.tag == "union" then
		local kept: { type } = {}
		for _, component in input:components() do
			if component ~= to_remove then
				table.insert(kept, component)
			end
		end
		return union_of(kept)
	end

	return if input == to_remove then types.never else input
end

--[[
	`T?` without a duplicate `nil`. `types.optional` always appends `nil`, so on
	its own `number?` would become `number | nil | nil`. `unknown` and `any`
	already include `nil`, so they are returned as they are too.
]]
type function make_optional(input: type): type
	local nil_t = nil_type()
	if input == nil_t or input.tag == "unknown" or input.tag == "any" then
		return input
	end

	if input.tag == "union" then
		for _, component in input:components() do
			if component == nil_t then
				return input
			end
		end
	end

	return types.optional(input)
end

-- 2. TYPE TRAVERSAL

--[[
	Whether `a` and `b` are the same type. Use this, never `==`, to compare
	types: Luau's `==` compares structure but ignores property NAMES
	(`{ a: number } == { b: number }` is true), so here it is only the quick
	first check. Every step stops on recursive types.
]]
type function is_same(a: type, b: type): boolean
	if rawequal(a, b) then
		return true -- the very same value
	elseif a ~= b then
		return false
	end

	local tag = a.tag
	if tag ~= "table" and tag ~= "function" and tag ~= "union" and tag ~= "intersection" and tag ~= "negation" then
		return true -- nothing inside that could hold a table, so `==` was enough
	end

	-- Cheap: a table's own property names must match.
	if tag == "table" then
		for key, prop in a:properties() do
			if (prop.read == nil) ~= (b:readproperty(key) == nil) or (prop.write == nil) ~= (b:writeproperty(key) == nil) then
				return false
			end
		end
	end

	-- Thorough: names at every depth, through cycles.
	local ok, same = pcall(function()
		return a:issubtypeof(b) and b:issubtypeof(a)
	end)
	if ok then
		return same
	end
	-- No `issubtypeof` in this Luau version: the printed types differ when the
	-- names do (the printer cuts very long types short, the one blind spot).
	return tostring(a) == tostring(b)
end

--- `is_same` for types that may be missing: two missing sides are the same.
type function is_same_optional(a: type?, b: type?): boolean
	if a == nil or b == nil then
		return a == nil and b == nil
	end
	return is_same(a, b)
end

--[[
	Looks `input` up among the tables currently being converted (the ones
	above it, from the outermost down), so recursive types
	(`type Node = { next: Node? }`) reuse the in-progress result instead of
	recursing forever. Endless recursion always comes back to one of these,
	so finished tables never need checking.

	A list, not a `{ [type]: type }` map: every property access hands back a
	fresh `type` value, so identity never matches.
]]
type function find_visited(visited: { { from: type, to: type } }, input: type): type?
	for _, entry in visited do
		if is_same(entry.from, input) then
			return entry.to
		end
	end
	return nil
end

--[[
	Appends every member of a (possibly nested) union or intersection to `out`,
	`tag` saying which: `(A | B) | C` gives A, B, C. Anything else, including
	the other kind, is a single member.
]]
type function collect_members(input: type, tag: string, out: { type })
	if input.tag == tag then
		for _, component in input:components() do
			collect_members(component, tag, out)
		end
	else
		table.insert(out, input)
	end
end

--[[
	Applies `on_leaf` to every non-union, non-intersection type inside `input`
	and rebuilds the same union/intersection shape around the results.

	This is what makes `Partial<A | B>` work: the operation is applied to `A`
	and `B` separately and the union is rebuilt.
]]
type function map_leaves(input: type, on_leaf: (leaf: type) -> type): type
	local tag = input.tag
	if tag ~= "union" and tag ~= "intersection" then
		return on_leaf(input)
	end

	local mapped: { type } = {}
	for _, component in input:components() do
		table.insert(mapped, map_leaves(component, on_leaf))
	end

	return if tag == "union" then union_of(mapped) else intersection_of(mapped)
end

--- Errors with a readable message unless `input` is a table type.
type function assert_table(input: type)
	assert(input.tag == "table", `expected table got {input.tag}`)
end

-- 3. PROPERTY EDITING

--- Intersects two optional types: nil acts as "no constraint".
type function intersect_optional(a: type?, b: type?): type?
	if a == nil then
		return b
	elseif b == nil or is_same(a, b) then
		return a
	end
	return clean(types.intersectionof(a, b), nil)
end

--[[ 
	Sets a property's read/write types, using the compact `setproperty` form
	when they are identical. Passing nil clears that side.
]]
type function set_property(target: type, key: type, read: type?, write: type?)
	if is_same_optional(read, write) then
		target:setproperty(key, read)
	else
		target:setreadproperty(key, read)
		target:setwriteproperty(key, write)
	end
end

--[[
	Sets an indexer. Luau indexers currently have ONE value type for reads and
	writes, so both sides must match.

	TODO: restore the read/write split below once Luau supports it (today
	`setreadindexer`/`setwriteindexer` error with "luau does not yet support
	separate read/write types for indexers"). ReadOnly's indexer handling in
	`rewrite_table_in_place` needs updating at the same time.
]]
type function set_indexer(target: type, index: type, read: type?, write: type?)
	assert(read and write and is_same(read, write), "indexers can't have separate read and write types yet")
	target:setindexer(index, read)

	-- if read == write and read ~= nil then
	-- 	target:setindexer(index, read)
	-- else
	-- 	if read then
	-- 		target:setreadindexer(index, read)
	-- 	end
	-- 	if write then
	-- 		target:setwriteindexer(index, write)
	-- 	end
	-- end
end

-- 4. TABLE REWRITING

--[[
	Rewrites one property according to `mode`:

	"optional"  -> `T` becomes `T?`                           (Partial)

	"required"  -> `nil` is removed from `T`                  (Required)

	"readonly"  -> the write side is dropped; write-only      (ReadOnly)
	               properties are removed entirely

	"readwrite" -> a missing side is filled from the other    (ReadWrite)
	               side; properties that already have both
	               sides keep them unchanged

	Returns the new (read, write) pair. A nil side means "no such side";
	if both sides end up nil, `set_property` removes the property.
]]
type function rewrite_property(mode: string, read: type?, write: type?): (type?, type?)
	if mode == "readonly" then
		return read, nil
	elseif mode == "readwrite" then
		return read or write, write or read
	end

	local transform: (type) -> type

	if mode == "optional" then
		transform = make_optional
	elseif mode == "required" then
		transform = function(prop_type: type): type
			return remove_from_union(prop_type, nil_type())
		end
	else
		error(`unknown rewrite mode {mode}`)
	end

	return read and transform(read), write and transform(write)
end

--[[
	Rewrites every property of `source` into `out` IN PLACE (callers pass a
	copy of `source` as `out`). If `descend` is given, each property type (and
	the indexer's value type) is then run through it, which is how the Deep*
	variants recurse.

	Properties are read from `source`, not `out`: nested types then stay the
	original ones, which is what `find_visited` compares against.

	The rewrite runs BEFORE descending. For a recursive type, `descend` can
	return a table that is still being built, and reading members back out of
	a union (as Required does to drop `nil`) only gives a snapshot of such a
	table, which cuts the cycle. Rewriting first means only the original,
	finished types are ever read back.
]]
type function rewrite_table_in_place(source: type, out: type, mode: string, descend: ((type) -> type)?)
	local function descend_optional(prop_type: type?): type?
		return if prop_type ~= nil and descend ~= nil then descend(prop_type) else prop_type
	end

	for key, prop in source:properties() do
		local read, write = rewrite_property(mode, prop.read, prop.write)
		-- Normal fields have identical read/write types: descend once and reuse,
		-- otherwise every nesting level doubles the work.
		local same = is_same_optional(read, write)
		read = descend_optional(read)
		write = if same then read else descend_optional(write)
		set_property(out, key, read, write)
	end

	-- Indexers are rewritten like properties.
	local indexer = source:indexer()
	if not indexer then
		return
	end

	local read, write = indexer.readresult, indexer.writeresult

	-- ReadOnly can't remove an indexer's write side, so it only recurses.
	-- TODO: drop the write side here once Luau supports read-only indexers.
	if mode ~= "readonly" then
		read, write = rewrite_property(mode, read, write)
	end

	local same = is_same_optional(read, write)
	read = descend_optional(read)
	write = if same then read else descend_optional(write)

	set_indexer(out, indexer.index, read, write)
end

--- Shallow rewrite of one table type; returns a modified copy.
type function rewrite_shallow(target: type, mode: string): type
	assert_table(target)

	local out = types.copy(target)
	rewrite_table_in_place(target, out, mode, nil)
	return out
end

--[[
	Deep rewrite of one table type; returns a modified copy. `visited` holds
	the tables being rewritten above this one (see `find_visited`).
]]
type function rewrite_deep(target: type, mode: string, visited: { { from: type, to: type } }): type
	assert_table(target)

	local seen = find_visited(visited, target)
	if seen then
		return seen
	end

	-- Registered before descending, so a cycle back to `target` finds `out`.
	local out = types.copy(target)
	table.insert(visited, { from = target, to = out })

	local function descend(nested: type): type
		return map_leaves(nested, function(leaf: type): type
			if leaf.tag == "table" then
				return rewrite_deep(leaf, mode, visited)
			end
			return leaf
		end)
	end

	rewrite_table_in_place(target, out, mode, descend)
	table.remove(visited) -- finished: no longer above anything
	return out
end

--[[
	Applies a rewrite mode to every table inside `input` (through unions and intersections),
	either shallowly or deeply.
]]
type function rewrite(input: type, mode: string, deep: boolean): type
	local visited: { { from: type, to: type } } = {}
	return map_leaves(input, function(target: type): type
		if deep then
			return rewrite_deep(target, mode, visited)
		end
		return rewrite_shallow(target, mode)
	end)
end

-- 5. INTERSECTION MERGING

--[[
	Merges `source` into `target` (mutating `target`): properties present in
	both are intersected, others are copied across, and so is a metatable
	only `source` has.

	Returns false, changing nothing, when both have metatables and they
	differ: a table holds only one, so `source` can't be merged in.
]]
type function merge_table_into(target: type, source: type): boolean
	local src_metatable = source:metatable()
	if src_metatable then
		local tgt_metatable = target:metatable()
		if tgt_metatable == nil then
			target:setmetatable(src_metatable)
		elseif not is_same(tgt_metatable, src_metatable) then
			return false
		end
	end

	for key, src_prop in source:properties() do
		local read = intersect_optional(target:readproperty(key), src_prop.read)
		local write = intersect_optional(target:writeproperty(key), src_prop.write)
		set_property(target, key, read, write)
	end

	local src_indexer = source:indexer()
	if not src_indexer then
		return true
	end

	local tgt_indexer = target:indexer()
	if not tgt_indexer then
		-- Only the source has an indexer: copy it across.
		set_indexer(target, src_indexer.index, src_indexer.readresult, src_indexer.writeresult)
		return true
	end

	-- A table holds only one indexer, and intersecting different key types
	-- (`string & number`) gives a key no value can have. Keep the first
	-- indexer instead (same as TypeForge).
	if not is_same(tgt_indexer.index, src_indexer.index) then
		return true
	end

	-- Same key type: intersect the value types.
	set_indexer(
		target,
		tgt_indexer.index,
		intersect_optional(tgt_indexer.readresult, src_indexer.readresult),
		intersect_optional(tgt_indexer.writeresult, src_indexer.writeresult)
	)
	return true
end

--[[
	Flattens an intersection of tables into one table. Steps:
	1. unwrap nested intersections into a flat member list
	2. distribute over unions:  (A | B) & C  ->  (A & C) | (B & C)
	3. merge all table members into one; non-table members stay intersected,
	   and so do tables whose metatable differs from the merged table's
	Non-table, non-intersection, non-union types are returned unchanged.
]]
type function flatten_table(input: type): type
	local tag = input.tag

	if tag == "union" then
		local branches: { type } = {}
		for _, branch in input:components() do
			table.insert(branches, flatten_table(branch))
		end
		return union_of(branches)
	elseif tag ~= "intersection" then
		return input
	end

	-- 1. Flatten
	local members: { type } = {}
	collect_members(input, "intersection", members)

	-- 2. Distribute over the first union found; recursion handles the rest.
	for index, member in members do
		if member.tag == "union" then
			local branches: { type } = {}
			for _, branch in member:components() do
				local expanded = table.clone(members)
				expanded[index] = branch
				table.insert(branches, flatten_table(intersection_of(expanded)))
			end
			return union_of(branches)
		end
	end

	-- 3. Split into mergeable tables and everything else.
	local tables: { type } = {}
	local others: { type } = {}
	for _, member in members do
		table.insert(if member.tag == "table" then tables else others, member)
	end

	if #tables == 0 then
		return intersection_of(others) -- e.g. `string & number`: nothing to merge
	end

	-- A table whose metatable differs from the merged table's can't join it
	-- (a table holds one metatable): it stays intersected with the result, so
	-- its methods aren't lost.
	local merged = tables[1]
	local unmerged: { type } = {}
	if #tables > 1 then
		merged = types.copy(merged) -- never mutate the caller's type
		for index = 2, #tables do
			if not merge_table_into(merged, tables[index]) then
				table.insert(unmerged, tables[index])
			end
		end
	end

	-- Non-tables first, then the merged table, then the tables that couldn't join it.
	table.insert(others, merged)
	for _, member in unmerged do
		table.insert(others, member)
	end
	return intersection_of(others)
end

-- 6. CLEANING

--[[
	Equality that ignores the order of union/intersection members, so
	`number | string` matches `string | number`. Everything else uses `is_same`.
]]
type function same_type(a: type, b: type): boolean
	local tag = a.tag
	if tag ~= b.tag then
		return false
	elseif tag ~= "union" and tag ~= "intersection" then
		return is_same(a, b)
	end

	local a_members, b_members = a:components(), b:components()
	if #a_members ~= #b_members then
		return false
	end

	local used: { [number]: boolean } = {}
	for _, a_member in a_members do
		local found = false
		for index, b_member in b_members do
			if not used[index] and same_type(a_member, b_member) then
				used[index] = true
				found = true
				break
			end
		end
		if not found then
			return false
		end
	end
	return true
end

--- Whether `list` holds a type equal (by `same_type`) to `input`.
type function contains_type(list: { type }, input: type): boolean
	for _, item in list do
		if same_type(item, input) then
			return true
		end
	end
	return false
end

--- The primitive a singleton belongs to: `"a"` -> "string", `true` -> "boolean".
type function singleton_kind(input: type): string?
	return if input.tag == "singleton" then type(input:value()) else nil
end

--[[
	Whether `member` adds nothing to the union/intersection of `members`:
	- absorption: A | (A & B) -> A,        A & (A | B) -> A
	- literals:   "a" | string -> string,  "a" & string -> "a"  (same for booleans)
]]
type function is_redundant(member: type, index: number, members: { type }, is_union: boolean): boolean
	local opposite = if is_union then "intersection" else "union"
	local kind = singleton_kind(member)

	for other_index, other in members do
		if other_index == index then
			continue
		end

		if member.tag == opposite and contains_type(member:components(), other) then
			return true
		elseif is_union and kind ~= nil and other.tag == kind then
			return true
		elseif not is_union and singleton_kind(other) == member.tag then
			return true
		end
	end
	return false
end

--[[
	Simplifies a union or intersection: cleans and flattens its members, drops
	`never` from unions and `unknown` from intersections (collapsing to
	`unknown` / `never` when one is present), then drops duplicates and
	members the others already cover.
]]
type function clean_members(input: type, is_union: boolean, visited: { { from: type, to: type } }?): type
	local tag = input.tag
	local identity = if is_union then "never" else "unknown"
	local absorbing = if is_union then "unknown" else "never"

	-- 1. Clean every member. Nested members of the same kind are spliced in
	--    from `input` before cleaning, not read back from the cleaned result:
	--    for a recursive type that would give a snapshot of a table still being
	--    built (see `rewrite_table_in_place`). A member can still clean into
	--    this kind (`(A | B) & unknown` -> `A | B`); its snapshot then still
	--    means the same type, since cleaning never changes meaning.
	local components: { type } = {}
	collect_members(input, tag, components)

	local members: { type } = {}
	for _, component in components do
		local cleaned = clean(component, visited)
		for _, member in (if cleaned.tag == tag then cleaned:components() else { cleaned }) do
			if member.tag == absorbing then
				return member -- A | unknown = unknown, A & never = never
			elseif member.tag ~= identity and not contains_type(members, member) then
				table.insert(members, member)
			end
		end
	end

	-- 2. Drop members the others already cover.
	local kept: { type } = {}
	for index, member in members do
		if not is_redundant(member, index, members, is_union) then
			table.insert(kept, member)
		end
	end

	return if is_union then union_of(kept) else intersection_of(kept)
end

--[[
	Cleans every property and indexer type of a copy of the table `input`.
	Like `rewrite_deep`, reads from `input` and checks `visited` first, so
	recursive types end instead of overflowing the stack.
]]
type function clean_table(input: type, visited: { { from: type, to: type } }): type
	local seen = find_visited(visited, input)
	if seen then
		return seen
	end

	local out = types.copy(input)
	table.insert(visited, { from = input, to = out })

	for key, prop in input:properties() do
		local read = if prop.read then clean(prop.read, visited) else nil
		local write = if is_same_optional(prop.write, prop.read) then read elseif prop.write then clean(prop.write, visited) else nil
		set_property(out, key, read, write)
	end

	local indexer = input:indexer()
	if indexer then
		local result = clean(indexer.readresult, visited)
		set_indexer(out, clean(indexer.index, visited), result, result)
	end

	table.remove(visited) -- finished: no longer above anything
	return out
end

--[[
	Removes redundancy without changing what a type means (see `clean_members`).
	Given a `visited` list, property and indexer types are cleaned too,
	recursing into nested tables; given nil, tables are left as they are.
]]
type function clean(input: type, visited: { { from: type, to: type } }?): type
	local tag = input.tag
	if tag == "union" or tag == "intersection" then
		return clean_members(input, tag == "union", visited)
	elseif tag == "negation" then
		return types.negationof(clean(input:inner(), visited))
	elseif tag == "table" and visited then
		return clean_table(input, visited)
	end
	return input
end

-- 7. PUBLIC API

--[[
	Every type except `input`. Negating a negation gives back what was
	negated (`~~string` is `string`): unwrapped here, because Luau itself
	gets a literal `~~string` wrong and rejects every value, strings too.
]]
export type function Negate(input: type): type
	return if input.tag == "negation" then input:inner() else types.negationof(input)
end

--- Makes every property optional.
export type function Partial(input: type): type
	return rewrite(input, "optional", false)
end

--- `Partial` applied recursively to nested tables.
export type function DeepPartial(input: type): type
	return rewrite(input, "optional", true)
end

--- Removes `nil` from every property.
export type function Required(input: type): type
	return rewrite(input, "required", false)
end

--- `Required` applied recursively to nested tables.
export type function DeepRequired(input: type): type
	return rewrite(input, "required", true)
end

--[[ 
	Removes the write side of every property. Write-only properties have
	nothing left to expose, so they are removed from the table.
]]
export type function ReadOnly(input: type): type
	return rewrite(input, "readonly", false)
end

--- `ReadOnly` applied recursively to nested tables.
export type function DeepReadOnly(input: type): type
	return rewrite(input, "readonly", true)
end

--[[
	Makes every read-only or write-only property readable and writable by
	giving the missing side the same type as the existing one. Properties
	that already have both sides keep them, even when the two types differ.
]]
export type function ReadWrite(input: type): type
	return rewrite(input, "readwrite", false)
end

--- `ReadWrite` applied recursively to nested tables.
export type function DeepReadWrite(input: type): type
	return rewrite(input, "readwrite", true)
end

--- Collapses an intersection of tables into a single table type.
export type function FlattenTable(input: type): type
	return flatten_table(input)
end

--[[
	Removes redundancy from a type without changing what it means: duplicate
	members (order ignored), `A | (A & B)` and `A & (A | B)`, literals covered
	by their primitive (`"a" | string`), and `never` / `unknown` in unions /
	intersections. Recurses into table properties and indexers.
]]
export type function Clean(input: type): type
	return clean(input, {})
end

return nil
