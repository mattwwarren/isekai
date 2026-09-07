/**
 * Where each node sits.
 *
 * A generation-per-row walk rather than a layout library: lineage is a forest
 * of shallow trees (a skill has exactly one parent, and depth is what buys its
 * budget), so the layout is a breadth-first walk and nothing more. Pulling in a
 * DAG layout engine would be a dependency for a problem this shape does not
 * have.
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

export function layoutTree(state: TreeState): Placement[] {
  const placements: Placement[] = []
  const seen = new Set<string>()
  let generation = rootIds(state)
  let depth = 0

  while (generation.length > 0) {
    generation.forEach((id, index) => {
      placements.push({ id, x: index * (NODE_WIDTH + COLUMN_GAP), y: depth * ROW_HEIGHT })
      seen.add(id)
    })

    // `seen` guards the walk rather than trusting the data: a lineage map that
    // somehow pointed back at an ancestor would otherwise loop forever, and a
    // viewer is the wrong place to discover that by hanging.
    generation = generation.flatMap((id) =>
      (state.lineage[id] ?? []).filter((child) => !seen.has(child))
    )
    depth += 1
  }

  return placements
}
