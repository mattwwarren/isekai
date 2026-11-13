/**
 * Where each node sits.
 *
 * A breadth-first walk from the roots rather than a layout library. A skill
 * usually has one parent, but a fused skill has two (RFC 0015 B6), so a node is
 * placed once, one row below its deepest held parent: the walk visits each held
 * child once and only through held parents, and depth is the longest path. For
 * a forest that is exactly the generation the walk always produced, so
 * single-parent placements are unchanged. Pulling in a DAG layout engine would
 * be a dependency for a problem this small.
 */

import type { TreeState } from './store'
import { rootIds } from './store'

export const NODE_WIDTH = 200
export const COLUMN_GAP = 60
export const ROW_HEIGHT = 140

export interface Placement {
  id: string
  x: number
  y: number
}

export interface TreeEdge {
  id: string
  source: string
  target: string
}

export function layoutTree(state: TreeState): Placement[] {
  // Discovery order: roots first, then each generation as the walk reaches it.
  // Only held children are walked, so a ghost or a retired parent cannot take a
  // slot, and `seen` keeps a cyclic lineage map from looping.
  const order = rootIds(state)
  const seen = new Set(order)
  for (let index = 0; index < order.length; index += 1) {
    const id = order[index] as string
    for (const child of state.lineage[id] ?? []) {
      if (state.skills[child] !== undefined && !seen.has(child)) {
        seen.add(child)
        order.push(child)
      }
    }
  }

  // Longest path over held-parent edges. Bounded by the node count, so a cycle
  // settles instead of growing forever.
  const depth = new Map<string, number>(order.map((id) => [id, 0]))
  for (let pass = 0; pass < order.length; pass += 1) {
    let changed = false
    for (const id of order) {
      const here = depth.get(id) ?? 0
      for (const child of state.lineage[id] ?? []) {
        if (state.skills[child] !== undefined && (depth.get(child) ?? 0) < here + 1) {
          depth.set(child, here + 1)
          changed = true
        }
      }
    }
    if (!changed) {
      break
    }
  }

  // Stable grouping by depth: within a row, discovery order is the x order.
  const rows = new Map<number, string[]>()
  for (const id of order) {
    const row = depth.get(id) ?? 0
    rows.set(row, [...(rows.get(row) ?? []), id])
  }

  const placements: Placement[] = []
  for (const row of [...rows.keys()].sort((a, b) => a - b)) {
    ;(rows.get(row) ?? []).forEach((id, index) => {
      placements.push({ id, x: index * (NODE_WIDTH + COLUMN_GAP), y: row * ROW_HEIGHT })
    })
  }
  return placements
}

/**
 * The lineage edges to draw: one per held parent of each held child. An edge
 * from a parent this actor no longer holds would render as a stray line from
 * nowhere, so those are skipped.
 */
export function treeEdges(tree: TreeState): TreeEdge[] {
  return Object.entries(tree.lineage).flatMap(([parent, children]) =>
    children
      .filter((child) => tree.skills[parent] && tree.skills[child])
      .map((child) => ({ id: `${parent}->${child}`, source: parent, target: child }))
  )
}
