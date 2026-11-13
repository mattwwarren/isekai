/**
 * Where nodes sit, and which edges are drawn, for trees built the way the
 * viewer builds them: the fixture actor, a `createChildOf` child, and
 * `treeReducer` events. Covers a forest (unchanged), a live fuse, a reseed of a
 * fused child with dangling parent keys, a shared generation, a depth gap, a
 * ghost id, and a cycle.
 */

import { describe, expect, it } from 'vitest'
import type { ActorSkills, Skill } from '@/api/types'
import { createActorSkills, createChildOf } from '@/mocks/factories/actor'
import { COLUMN_GAP, layoutTree, NODE_WIDTH, ROW_HEIGHT, treeEdges } from '../layout'
import { emptyTree, type TreeState, treeReducer } from '../store'

const COLUMN = NODE_WIDTH + COLUMN_GAP

function seeded(document: ActorSkills = createActorSkills()): TreeState {
  return treeReducer(emptyTree, { type: 'seed', document })
}

function fixture(id: string): Skill {
  const skill = createActorSkills().skills.find((s) => s.id === id)
  if (!skill) throw new Error(`fixture lacks ${id}`)
  return skill
}

function at(tree: TreeState) {
  return Object.fromEntries(layoutTree(tree).map((p) => [p.id, { x: p.x, y: p.y }]))
}

describe('layoutTree on a forest', () => {
  it('places the fixture actor where it always has been', () => {
    const placed = at(seeded())

    expect(placed['skill:tide-step']).toEqual({ x: 0, y: 0 })
    expect(placed['skill:undertow']).toEqual({ x: COLUMN, y: 0 })
    expect(placed['skill:warden-s-ear']).toEqual({ x: 0, y: ROW_HEIGHT })
  })
})

describe('layoutTree after a live fuse', () => {
  const elder = fixture('skill:warden-s-ear')
  const younger = fixture('skill:undertow')
  const fused = createChildOf([elder, younger], { id: 'skill:fused', proficiency: 40 })

  it('places the fused child once and no retired parent', () => {
    const tree = treeReducer(seeded(), {
      type: 'evolution',
      payload: { actor: 'player:fixture', skill: fused },
    })

    const placements = layoutTree(tree)
    const ids = placements.map((p) => p.id)

    expect(ids.filter((id) => id === 'skill:fused')).toHaveLength(1)
    expect(ids).not.toContain('skill:warden-s-ear')
    expect(ids).not.toContain('skill:undertow')
    expect(at(tree)['skill:fused']).toEqual({ x: 0, y: 0 })
    expect(at(tree)['skill:tide-step']).toEqual({ x: COLUMN, y: 0 })
    expect(treeEdges(tree)).toEqual([])
  })
})

describe('layoutTree on a reseed of a fused child', () => {
  it('shows the orphan child as a single root with no edge', () => {
    const fused = createChildOf([fixture('skill:warden-s-ear'), fixture('skill:undertow')], {
      id: 'skill:fused',
    })
    const tree = seeded({
      skills: [fixture('skill:tide-step'), fused],
      lineage: { 'skill:warden-s-ear': ['skill:fused'], 'skill:undertow': ['skill:fused'] },
      dormant: [],
    })

    const placements = layoutTree(tree)

    expect(placements.filter((p) => p.id === 'skill:fused')).toHaveLength(1)
    // Roots sort by id, so `skill:fused` leads the row.
    expect(at(tree)['skill:fused']).toEqual({ x: 0, y: 0 })
    expect(treeEdges(tree)).toEqual([])
  })
})

describe('layoutTree with two held parents in one generation', () => {
  const child = createChildOf([fixture('skill:tide-step'), fixture('skill:undertow')], {
    id: 'skill:c',
  })
  const tree = seeded({
    skills: [...createActorSkills().skills, child],
    lineage: {
      'skill:tide-step': ['skill:warden-s-ear', 'skill:c'],
      'skill:undertow': ['skill:c'],
    },
    dormant: [],
  })

  it('places the child exactly once, one row below its parents', () => {
    const placements = layoutTree(tree)
    expect(placements.filter((p) => p.id === 'skill:c')).toHaveLength(1)
    expect(at(tree)['skill:c']?.y).toBe(ROW_HEIGHT)
  })

  it('draws one edge per held parent with unique ids', () => {
    const edges = treeEdges(tree)
    expect(edges.map((e) => e.id).sort()).toEqual(
      [
        'skill:tide-step->skill:c',
        'skill:tide-step->skill:warden-s-ear',
        'skill:undertow->skill:c',
      ].sort()
    )
    expect(new Set(edges.map((e) => e.id)).size).toBe(edges.length)
  })
})

describe('layoutTree with parents at depths 0 and 2', () => {
  it('places the deep-parent child below both parents, so no edge points up', () => {
    const c1 = createChildOf([fixture('skill:warden-s-ear')], { id: 'skill:c1' })
    const c2 = createChildOf([c1, fixture('skill:undertow')], { id: 'skill:c2' })
    const tree = seeded({
      skills: [...createActorSkills().skills, c1, c2],
      lineage: {
        'skill:tide-step': ['skill:warden-s-ear'],
        'skill:warden-s-ear': ['skill:c1'],
        'skill:c1': ['skill:c2'],
        'skill:undertow': ['skill:c2'],
      },
      dormant: [],
    })

    const placed = at(tree)
    const y = (id: string) => placed[id]?.y ?? Number.NaN

    expect(y('skill:c2')).toBeGreaterThan(y('skill:c1'))
    expect(y('skill:c2')).toBeGreaterThan(y('skill:undertow'))
    for (const edge of treeEdges(tree)) {
      expect(y(edge.target)).toBeGreaterThan(y(edge.source))
    }
  })
})

describe('layoutTree defensive cases', () => {
  it('places no node for a ghost id named by a held parent', () => {
    const tree = seeded({
      skills: createActorSkills().skills,
      lineage: { 'skill:tide-step': ['skill:ghost', 'skill:warden-s-ear'] },
      dormant: [],
    })

    const ids = layoutTree(tree).map((p) => p.id)

    expect(ids).not.toContain('skill:ghost')
    expect(treeEdges(tree).map((e) => e.target)).not.toContain('skill:ghost')
  })

  it('terminates on a cyclic lineage map and places each id once', () => {
    const tree = seeded({
      skills: createActorSkills().skills,
      lineage: {
        'skill:undertow': ['skill:tide-step'],
        'skill:tide-step': ['skill:warden-s-ear'],
        'skill:warden-s-ear': ['skill:tide-step'],
      },
      dormant: [],
    })

    const ids = layoutTree(tree).map((p) => p.id)

    expect(new Set(ids).size).toBe(ids.length)
  })
})
