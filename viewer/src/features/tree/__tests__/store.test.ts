/**
 * The reducer that turns three stream events into a redrawn tree.
 *
 * These are the assertions behind R5's "a grant event adds a node without a
 * refetch": every case below starts from a seeded document and then applies an
 * event, and nothing here goes near the network.
 */

import { describe, expect, it } from 'vitest'
import type { ActorSkills, Skill } from '@/api/types'
import { createActorSkills } from '@/mocks/factories/actor'
import { DORMANCY_FLOOR, emptyTree, rootIds, type TreeState, treeReducer } from '../store'

function seeded(document: ActorSkills = createActorSkills()): TreeState {
  return treeReducer(emptyTree, { type: 'seed', document })
}

function makeSkill(overrides: Partial<Skill> = {}): Skill {
  const [first] = createActorSkills().skills
  if (!first) {
    throw new Error('the fixture actor holds no skills')
  }
  return { ...first, ...overrides }
}

describe('seeding', () => {
  it('loads every skill from the fetched document', () => {
    const document = createActorSkills()

    const tree = seeded(document)

    expect(Object.keys(tree.skills).sort()).toEqual(document.skills.map((skill) => skill.id).sort())
  })

  it('keeps the oracle lineage map as sent', () => {
    const document = createActorSkills()

    expect(seeded(document).lineage).toEqual(document.lineage)
  })

  it('starts the feed empty, because nothing has happened yet', () => {
    expect(seeded().feed).toEqual([])
  })

  it('carries the oracle dormant list rather than recomputing it', () => {
    const document = createActorSkills()

    expect(seeded(document).dormant).toEqual(document.dormant)
  })
})

describe('a grant event', () => {
  it('adds a node without a refetch', () => {
    const tree = seeded()
    const skill = makeSkill({ id: 'skill:new', name: 'New Thing', lineage: [] })

    const next = treeReducer(tree, { type: 'grant', payload: { actor: 'player:1', skill } })

    expect(next.skills['skill:new']).toEqual(skill)
    expect(Object.keys(next.skills)).toHaveLength(Object.keys(tree.skills).length + 1)
  })

  it('lists the new skill in the feed', () => {
    const skill = makeSkill({ id: 'skill:new', name: 'New Thing', lineage: [] })

    const next = treeReducer(seeded(), { type: 'grant', payload: { actor: 'player:1', skill } })

    expect(next.feed[0]).toMatchObject({ skillId: 'skill:new', name: 'New Thing', kind: 'grant' })
  })

  it('is idempotent by id, because the oracle resends an unacked grant', () => {
    const skill = makeSkill({ id: 'skill:new', lineage: [] })
    const once = treeReducer(seeded(), { type: 'grant', payload: { actor: 'player:1', skill } })

    const twice = treeReducer(once, { type: 'grant', payload: { actor: 'player:1', skill } })

    expect(Object.keys(twice.skills)).toHaveLength(Object.keys(once.skills).length)
    expect(twice.feed).toHaveLength(once.feed.length)
  })

  it('wakes a skill that was dormant', () => {
    const document = createActorSkills()
    const [dormantId] = document.dormant
    if (!dormantId) {
      throw new Error('the fixture actor has no dormant skill')
    }
    const skill = makeSkill({ id: dormantId, proficiency: 40, lineage: [] })

    const next = treeReducer(seeded(document), {
      type: 'grant',
      payload: { actor: 'player:1', skill },
    })

    expect(next.dormant).not.toContain(dormantId)
  })
})

describe('an evolution event', () => {
  it('adds the child and the lineage edge to its parent', () => {
    const tree = seeded()
    const [parentId] = Object.keys(tree.skills)
    if (!parentId) {
      throw new Error('the fixture actor holds no skills')
    }
    const child = makeSkill({ id: 'skill:child', lineage: [parentId] })

    const next = treeReducer(tree, {
      type: 'evolution',
      payload: { actor: 'player:1', skill: child },
    })

    expect(next.skills['skill:child']).toEqual(child)
    expect(next.lineage[parentId]).toContain('skill:child')
  })

  it('is marked as an evolution in the feed, not a grant', () => {
    const tree = seeded()
    const [parentId] = Object.keys(tree.skills)
    const child = makeSkill({ id: 'skill:child', lineage: [parentId as string] })

    const next = treeReducer(tree, {
      type: 'evolution',
      payload: { actor: 'player:1', skill: child },
    })

    expect(next.feed[0]?.kind).toBe('evolution')
  })

  it('does not duplicate an edge the seed already carried', () => {
    const document = createActorSkills()
    const tree = seeded(document)
    const child = document.skills.find((skill) => skill.lineage.length > 0)
    if (!child) {
      throw new Error('the fixture actor has no skill with a parent')
    }
    const parentId = child.lineage.at(-1) as string

    const next = treeReducer(tree, {
      type: 'evolution',
      payload: { actor: 'player:1', skill: child },
    })

    expect(next.lineage[parentId]?.filter((id) => id === child.id)).toHaveLength(1)
  })
})

describe('a decay event', () => {
  it('spends the named amount from the named skill only', () => {
    const document = createActorSkills()
    const target = document.skills.find((skill) => skill.proficiency > 10)
    if (!target) {
      throw new Error('the fixture actor has no skill with proficiency to spend')
    }
    const others = document.skills.filter((skill) => skill.id !== target.id)

    const next = treeReducer(seeded(document), {
      type: 'decay',
      payload: { actor: 'player:1', distribution: { [target.id]: 5 }, reset: false },
    })

    expect(next.skills[target.id]?.proficiency).toBeCloseTo(target.proficiency - 5)
    for (const other of others) {
      expect(next.skills[other.id]?.proficiency).toBeCloseTo(other.proficiency)
    }
  })

  it('marks a skill dormant once it falls below the floor', () => {
    const document = createActorSkills()
    const target = document.skills.find((skill) => skill.proficiency > DORMANCY_FLOOR)
    if (!target) {
      throw new Error('the fixture actor has no awake skill')
    }

    const next = treeReducer(seeded(document), {
      type: 'decay',
      payload: {
        actor: 'player:1',
        distribution: { [target.id]: target.proficiency },
        reset: false,
      },
    })

    expect(next.dormant).toContain(target.id)
  })

  it('never takes a skill below zero', () => {
    const document = createActorSkills()
    const [target] = document.skills
    if (!target) {
      throw new Error('the fixture actor holds no skills')
    }

    const next = treeReducer(seeded(document), {
      type: 'decay',
      payload: { actor: 'player:1', distribution: { [target.id]: 9999 }, reset: false },
    })

    expect(next.skills[target.id]?.proficiency).toBe(0)
  })

  it('zeroes every skill on a reset, which carries no distribution', () => {
    const document = createActorSkills()

    const next = treeReducer(seeded(document), {
      type: 'decay',
      payload: { actor: 'player:1', distribution: {}, reset: true },
    })

    expect(Object.values(next.skills).map((skill) => skill.proficiency)).toEqual(
      document.skills.map(() => 0)
    )
    expect(next.dormant.sort()).toEqual(document.skills.map((skill) => skill.id).sort())
  })

  it('restores every skill a death kept from the grants that follow the reset', () => {
    // RFC 0011 (proposed) A2: a body with two slots keeps two skills, so the
    // oracle sends one grant per kept skill after the reset.
    const document = createActorSkills()
    const [first, second] = document.skills
    if (!first || !second || document.skills.length < 3) {
      throw new Error('the fixture actor holds fewer than three skills')
    }
    const keptFirst = makeSkill({ id: first.id, proficiency: 42 })
    const keptSecond = makeSkill({ id: second.id, proficiency: 17 })

    const reset = treeReducer(seeded(document), {
      type: 'decay',
      payload: { actor: 'player:1', distribution: {}, reset: true },
    })
    const once = treeReducer(reset, {
      type: 'grant',
      payload: { actor: 'player:1', skill: keptFirst },
    })
    const next = treeReducer(once, {
      type: 'grant',
      payload: { actor: 'player:1', skill: keptSecond },
    })

    expect(next.skills[first.id]?.proficiency).toBe(42)
    expect(next.skills[second.id]?.proficiency).toBe(17)
    for (const other of document.skills.slice(2)) {
      expect(next.skills[other.id]?.proficiency).toBe(0)
    }
    expect(next.dormant).not.toContain(first.id)
    expect(next.dormant).not.toContain(second.id)
  })

  it('leaves the tree shape alone', () => {
    const document = createActorSkills()
    const tree = seeded(document)

    const next = treeReducer(tree, {
      type: 'decay',
      payload: { actor: 'player:1', distribution: {}, reset: true },
    })

    expect(next.lineage).toEqual(tree.lineage)
    expect(Object.keys(next.skills).sort()).toEqual(Object.keys(tree.skills).sort())
  })
})

describe('rootIds', () => {
  it('names the skills whose parent is also in the tree as non-roots', () => {
    const document = createActorSkills()
    const tree = seeded(document)

    const roots = rootIds(tree)

    const parented = new Set(
      Object.entries(document.lineage)
        .filter(([parent]) => tree.skills[parent] !== undefined)
        .flatMap(([, children]) => children)
    )
    expect(roots.every((id) => !parented.has(id))).toBe(true)
    expect(roots.length).toBeGreaterThan(0)
  })

  it('treats a skill whose parent the actor no longer holds as a root', () => {
    // The fixture actor holds skill:undertow, which descends from
    // skill:riptide -- a skill they were never granted. Anything else strands
    // it: no root reaches it, so nothing ever places it on the canvas.
    const document = createActorSkills()
    const orphan = document.skills.find(
      (skill) =>
        skill.lineage.length > 0 &&
        !document.skills.some((other) => other.id === skill.lineage.at(-1))
    )
    if (!orphan) {
      throw new Error('the fixture actor has no skill with an unheld parent')
    }

    expect(rootIds(seeded(document))).toContain(orphan.id)
  })
})
