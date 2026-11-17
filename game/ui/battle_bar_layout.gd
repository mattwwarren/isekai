class_name BattleBarLayout
extends RefCounted

## The battle bar's line packer (#1169). Pure statics: it takes item sizes and the
## sizes the caller reads from its tokens, and returns every rect, the line counts and
## the bar's size. It reads no node and no live text, so it is unit-testable without a
## tree, and the bar's height is known in the same call that places its rects.
##
## Items arrive in array order, each a Dictionary:
##   w        natural single-line width
##   h        one-line height
##   hidden   takes no place, no height, no gap (default false)
##   lead     leads line 1 in the two-line arrangement (default false)
##   trail    a text slot: takes the width left on its line, never sets the layout (default false)
##   floor    trail items only: the constant reserve the structure decision uses (default 0)
##   widths   the child widths of an item that wraps internally (optional)
##
## Text never decides where a button goes. The only text-derived numbers that reach the
## structure are the trail items' `floor`, which the caller measures from constant samples.


## Natural width of a row of `widths` with `sep` between neighbours.
static func natural_width(widths: Array, sep: float) -> float:
	var total := 0.0
	for index in widths.size():
		if index > 0:
			total += sep
		total += float(widths[index])
	return total


## Greedy wrap count of `widths` at `avail`: 1 for an empty list.
static func flow_lines(widths: Array, sep: float, avail: float) -> int:
	var lines := 1
	var line_w := -1.0
	for item in widths:
		var w := float(item)
		if line_w < 0.0:
			line_w = w
		elif line_w + sep + w <= avail:
			line_w += sep + w
		else:
			lines += 1
			line_w = w
	return lines


## The content width at which the single-line arrangement first fits: every visible
## button's natural width, plus each visible trail item's gap and floor.
static func single_line_width(items: Array, spec: Dictionary) -> float:
	var button_widths: Array = []
	for item in items:
		if _shown(item) and not _is_trail(item):
			button_widths.append(float(item.get("w", 0.0)))
	var total := natural_width(button_widths, float(spec["gap_x"]))
	var preceded := not button_widths.is_empty()
	for item in items:
		if not _shown(item) or not _is_trail(item):
			continue
		if preceded:
			total += float(spec["trail_gap"])
		total += float(item.get("floor", 0.0))
		preceded = true
	return total


## Packs `items` into `spec` (`avail`, `gap_x`, `gap_y`, `flow_y`, `trail_gap`). Returns
## `rects` (Array of Rect2, content-local, index-aligned with `items`), `lines` (wrapped
## line count per item), `clamped` (a button wider than `avail`), `single_line` (which
## arrangement was chosen) and `size` (the bar's content size, padding excluded).
static func pack(items: Array, spec: Dictionary) -> Dictionary:
	var avail := float(spec["avail"])
	var count := items.size()
	var rects: Array = []
	var line_counts: Array[int] = []
	var clamps: Array[bool] = []
	rects.resize(count)
	line_counts.resize(count)
	clamps.resize(count)
	for index in count:
		rects[index] = Rect2()
		line_counts[index] = 0
		clamps[index] = false
	var single := single_line_width(items, spec) <= avail
	var plan := _plan_single(items, spec) if single else _plan_two(items, spec)
	var size := Vector2.ZERO
	var top := 0.0
	for line: Array in plan:
		var line_h := 0.0
		for entry: Dictionary in line:
			line_h = maxf(line_h, float(entry["h"]))
		for entry: Dictionary in line:
			var index := int(entry["index"])
			var rect := Rect2(
				float(entry["x"]),
				top + (line_h - float(entry["h"])) * 0.5,
				float(entry["w"]),
				float(entry["h"])
			)
			rects[index] = rect
			line_counts[index] = int(entry["lines"])
			clamps[index] = bool(entry["clamped"])
			if rect.size.x > 0.0:
				size.x = maxf(size.x, rect.end.x)
		top += line_h + float(spec["gap_y"])
	if not plan.is_empty():
		size.y = top - float(spec["gap_y"])
	return {
		"rects": rects,
		"lines": line_counts,
		"clamped": clamps,
		"single_line": single,
		"size": size,
	}


## One line: every visible button in array order, then the visible trail items.
static func _plan_single(items: Array, spec: Dictionary) -> Array:
	var row: Array = []
	var x := 0.0
	for index in items.size():
		var item: Dictionary = items[index]
		if not _shown(item) or _is_trail(item):
			continue
		if not row.is_empty():
			x += float(spec["gap_x"])
		var entry := _button_entry(index, item, spec, x)
		row.append(entry)
		x = float(entry["x"]) + float(entry["w"])
	row.append_array(_trail_entries(items, spec, x, not row.is_empty()))
	return [row]


## Two lines or more. Line 1 is the lead (Hold) and the trail items in the rest of its width,
## sealed: no button shares it. The remaining buttons follow next-fit from the line below.
static func _plan_two(items: Array, spec: Dictionary) -> Array:
	var avail := float(spec["avail"])
	var gap_x := float(spec["gap_x"])
	var lead := _lead_index(items)
	var plan: Array = []
	var first: Array = []
	var x := 0.0
	if lead >= 0:
		var lead_entry := _button_entry(lead, items[lead], spec, 0.0)
		first.append(lead_entry)
		x = float(lead_entry["w"])
	first.append_array(_trail_entries(items, spec, x, lead >= 0))
	if not first.is_empty():
		plan.append(first)
	var current: Array = []
	var current_w := 0.0
	for index in items.size():
		var item: Dictionary = items[index]
		if not _shown(item) or _is_trail(item) or index == lead:
			continue
		var entry := _button_entry(index, item, spec, 0.0)
		if bool(entry["clamped"]):
			if not current.is_empty():
				plan.append(current)
				current = []
			plan.append([entry])
			continue
		var w := float(entry["w"])
		if current.is_empty():
			current = [entry]
			current_w = w
		elif current_w + gap_x + w <= avail:
			entry["x"] = current_w + gap_x
			current.append(entry)
			current_w += gap_x + w
		else:
			plan.append(current)
			current = [entry]
			current_w = w
	if not current.is_empty():
		plan.append(current)
	return plan


## One button's entry. A button wider than `avail` is clamped to it, takes its own line,
## and wraps internally (its height grows by the flow's own lines).
static func _button_entry(index: int, item: Dictionary, spec: Dictionary, x: float) -> Dictionary:
	var avail := float(spec["avail"])
	var w := float(item.get("w", 0.0))
	var h := float(item.get("h", 0.0))
	if w <= avail:
		return {"index": index, "x": x, "w": w, "h": h, "lines": 1, "clamped": false}
	var widths: Array = item.get("widths", [])
	var lines := flow_lines(widths, float(spec["gap_x"]), avail)
	var wrapped_h := lines * h + (lines - 1) * float(spec["flow_y"])
	return {"index": index, "x": 0.0, "w": avail, "h": wrapped_h, "lines": lines, "clamped": true}


## The visible trail items from `x` on, each after `trail_gap` when something precedes it.
## Each takes the width left on its line: an earlier one at most its `w`, the last one all
## of what remains. A slot that is out of room has width 0 and keeps its height.
static func _trail_entries(items: Array, spec: Dictionary, x: float, preceded: bool) -> Array:
	var avail := float(spec["avail"])
	var trail_gap := float(spec["trail_gap"])
	var indices: Array[int] = []
	for index in items.size():
		if _shown(items[index]) and _is_trail(items[index]):
			indices.append(index)
	var out: Array = []
	var cursor := x
	for position in indices.size():
		var index := indices[position]
		var item: Dictionary = items[index]
		if preceded:
			cursor += trail_gap
		var start := minf(cursor, avail)
		var remaining := maxf(avail - start, 0.0)
		var is_last := position == indices.size() - 1
		var width := remaining if is_last else minf(float(item.get("w", 0.0)), remaining)
		(
			out
			. append(
				{
					"index": index,
					"x": start,
					"w": width,
					"h": float(item.get("h", 0.0)),
					"lines": 1,
					"clamped": false,
				}
			)
		)
		cursor = start + width
		preceded = true
	return out


static func _lead_index(items: Array) -> int:
	for index in items.size():
		var item: Dictionary = items[index]
		if _shown(item) and not _is_trail(item) and bool(item.get("lead", false)):
			return index
	return -1


static func _shown(item: Dictionary) -> bool:
	return not bool(item.get("hidden", false))


static func _is_trail(item: Dictionary) -> bool:
	return bool(item.get("trail", false))
