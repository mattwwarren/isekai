/**
 * The reducer that turns three stream events into a redrawn tree.
 *
 * These are the assertions behind R5's "a grant event adds a node without a
 * refetch": every case below starts from a seeded document and then applies an
 * event, and nothing here goes near the network.
 */

import { describe, expect, it } from 'vitest'
import type { ActorSkills, Skill } from '@/api/types'
import { createActorSkills, createChildOf } from '@/mocks/factories/actor'
import {
  DORMANCY_FLOOR,
  emptyTree,
  parentIdsOf,
  rootIds,
  type TreeState,
  treeReducer,
} from '../store'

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
    // RFC 0011 A2: a body with two slots keeps two skills, so the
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

describe('a fused evolution event', () => {
  // Fixture parents: elder `warden-s-ear` (lineage [tide-step]) and younger
  // `undertow` (lineage [tide-step, riptide]). Neither is in the other's lineage.
  const elder = createActorSkills().skills.find((s) => s.id === 'skill:warden-s-ear')
  const younger = createActorSkills().skills.find((s) => s.id === 'skill:undertow')
  if (!elder || !younger) {
    throw new Error('fixture lacks the fuse pair')
  }
  const fused = createChildOf([elder, younger], { id: 'skill:fused', proficiency: 40 })
  const fuseEvent = {
    type: 'evolution',
    payload: { actor: 'player:fixture', skill: fused },
  } as const

  it('places the child under both parents and retires both', () => {
    const tree = treeReducer(seeded(), fuseEvent)

    expect(tree.skills['skill:fused']).toBeDefined()
    expect(tree.skills['skill:warden-s-ear']).toBeUndefined()
    expect(tree.skills['skill:undertow']).toBeUndefined()
    expect(tree.skills['skill:tide-step']).toBeDefined()
    expect(tree.dormant).not.toContain('skill:warden-s-ear')
    expect(tree.lineage['skill:warden-s-ear']).toContain('skill:fused')
    expect(tree.lineage['skill:undertow']).toContain('skill:fused')
    expect(tree.lineage['skill:tide-step']).toBeUndefined()
    expect(tree.lineage['skill:riptide']).toBeUndefined()
    expect(rootIds(tree)).toEqual(['skill:fused', 'skill:tide-step'])
  })

  it('matches the state a reseed of the same ledger gives', () => {
    const live = treeReducer(seeded(), fuseEvent)
    const reseeded = seeded({
      skills: [createActorSkills().skills[0] as Skill, fused],
      lineage: { 'skill:warden-s-ear': ['skill:fused'], 'skill:undertow': ['skill:fused'] },
      dormant: [],
    })

    expect(live.skills).toEqual(reseeded.skills)
    expect(live.lineage).toEqual(reseeded.lineage)
    expect(rootIds(live)).toEqual(rootIds(reseeded))
  })

  it('keeps a surviving sibling of a retired parent as a root under that parent key', () => {
    const sibling = createChildOf([younger], { id: 'skill:sibling', name: 'Sibling' })
    const afterSibling = treeReducer(seeded(), {
      type: 'grant',
      payload: { actor: 'player:fixture', skill: sibling },
    })

    const tree = treeReducer(afterSibling, fuseEvent)

    expect(tree.skills['skill:sibling']).toBeDefined()
    expect(tree.lineage['skill:undertow']).toEqual(['skill:sibling', 'skill:fused'])
    expect(rootIds(tree)).toContain('skill:sibling')
  })

  it('is idempotent when the fuse event is resent', () => {
    const once = treeReducer(seeded(), fuseEvent)

    const twice = treeReducer(once, fuseEvent)

    expect(twice.skills).toEqual(once.skills)
    expect(twice.lineage).toEqual(once.lineage)
    expect(twice.feed).toEqual(once.feed)
  })

  it('places an ordinary evolve under its one parent and removes nothing', () => {
    const parent = createActorSkills().skills.find((s) => s.id === 'skill:undertow')
    if (!parent) throw new Error('fixture lacks undertow')
    const evolved = createChildOf([parent], { id: 'skill:evolved' })

    const tree = treeReducer(seeded(), {
      type: 'evolution',
      payload: { actor: 'player:fixture', skill: evolved },
    })

    expect(tree.skills['skill:undertow']).toBeDefined()
    expect(tree.lineage['skill:undertow']).toEqual(['skill:evolved'])
  })

  it('does not treat a grandchild as a fuse of its grandparent and parent', () => {
    const parent = createActorSkills().skills.find((s) => s.id === 'skill:warden-s-ear')
    if (!parent) throw new Error('fixture lacks warden-s-ear')
    const grandchild = createChildOf([parent], { id: 'skill:grandchild' })
    // parent.lineage = [tide-step], so the grandchild's lineage is [tide-step, warden-s-ear]
    const tree = treeReducer(seeded(), {
      type: 'grant',
      payload: { actor: 'player:fixture', skill: grandchild },
    })

    expect(tree.skills['skill:warden-s-ear']).toBeDefined()
    expect(tree.skills['skill:tide-step']).toBeDefined()
    expect(tree.lineage['skill:warden-s-ear']).toEqual(['skill:grandchild'])
  })

  it('falls back to the last parent and removes nothing when one parent is absent', () => {
    const withoutElder = { ...seeded(), skills: { ...seeded().skills } }
    delete withoutElder.skills['skill:warden-s-ear']

    const tree = treeReducer(withoutElder, fuseEvent)

    expect(tree.skills['skill:undertow']).toBeDefined()
    expect(tree.lineage['skill:undertow']).toEqual(['skill:fused'])
  })

  it('keeps the A5-shaped seed map as sent and treats the orphan child as a root', () => {
    const document = {
      skills: [createActorSkills().skills[0] as Skill, fused],
      lineage: { 'skill:warden-s-ear': ['skill:fused'], 'skill:undertow': ['skill:fused'] },
      dormant: [],
    }

    const tree = seeded(document)

    expect(tree.lineage).toEqual(document.lineage)
    expect(rootIds(tree)).toContain('skill:fused')
  })
})

describe('an evolution event that carries retires', () => {
  // The fixture parent `undertow` (lineage [tide-step, riptide]) is made dormant
  // so the retire has a dormant entry to drop.
  const parent = createActorSkills().skills.find((s) => s.id === 'skill:undertow')
  if (!parent) {
    throw new Error('fixture lacks undertow')
  }
  const child = createChildOf([parent], { id: 'skill:evolved', proficiency: 40 })

  function seededWithDormantParent(): TreeState {
    const document = createActorSkills()
    return seeded({ ...document, dormant: [...document.dormant, parent.id] })
  }

  function evolutionOf(retires?: string[]) {
    const payload = { actor: 'player:fixture', skill: child }
    return {
      type: 'evolution',
      payload: retires === undefined ? payload : { ...payload, retires },
    } as const
  }

  it('retires the named parent and keeps the child under it', () => {
    const tree = treeReducer(seededWithDormantParent(), evolutionOf([parent.id]))

    expect(tree.skills[parent.id]).toBeUndefined()
    expect(tree.dormant).not.toContain(parent.id)
    expect(tree.skills['skill:evolved']).toBeDefined()
    expect(tree.lineage[parent.id]).toEqual(['skill:evolved'])
  })

  it('matches the state a reseed of the same ledger gives', () => {
    const before = createActorSkills()
    const live = treeReducer(seededWithDormantParent(), evolutionOf([parent.id]))
    const reseeded = seeded({
      skills: [...before.skills.filter((skill) => skill.id !== parent.id), child],
      lineage: { 'skill:tide-step': ['skill:warden-s-ear'], [parent.id]: ['skill:evolved'] },
      dormant: before.dormant.filter((id) => id !== parent.id),
    })

    expect(live.skills).toEqual(reseeded.skills)
    expect(live.lineage).toEqual(reseeded.lineage)
    expect(live.dormant).toEqual(reseeded.dormant)
    expect(rootIds(live)).toEqual(rootIds(reseeded))
  })

  it('keeps the parent when retires is empty, the legacy pick', () => {
    const tree = treeReducer(seededWithDormantParent(), evolutionOf([]))

    expect(tree.skills[parent.id]).toBeDefined()
    expect(tree.dormant).toContain(parent.id)
    expect(tree.lineage[parent.id]).toEqual(['skill:evolved'])
  })

  it('behaves as an older oracle does when retires is absent', () => {
    const tree = treeReducer(seededWithDormantParent(), evolutionOf())

    expect(tree.skills[parent.id]).toBeDefined()
    expect(tree.lineage[parent.id]).toEqual(['skill:evolved'])
  })

  it('ignores a retires id the store does not hold', () => {
    const base = seededWithDormantParent()

    const tree = treeReducer(base, evolutionOf(['skill:never-held']))

    expect(tree.skills[parent.id]).toBeDefined()
    expect(tree.dormant).toEqual(base.dormant)
    expect(Object.keys(tree.skills).sort()).toEqual(
      [...Object.keys(base.skills), 'skill:evolved'].sort()
    )
    expect(tree.lineage[parent.id]).toEqual(['skill:evolved'])
  })

  it('is idempotent when the event is resent', () => {
    const once = treeReducer(seededWithDormantParent(), evolutionOf([parent.id]))

    const twice = treeReducer(once, evolutionOf([parent.id]))

    expect(twice.skills).toEqual(once.skills)
    expect(twice.lineage).toEqual(once.lineage)
    expect(twice.feed).toEqual(once.feed)
  })
})

describe('parentIdsOf', () => {
  const [basic, , lineaged] = createActorSkills().skills as [Skill, Skill, Skill]
  const skills = { [basic.id]: basic, [lineaged.id]: lineaged }

  it('gives no parent for a first-generation skill', () => {
    expect(parentIdsOf(basic, skills)).toEqual([])
  })

  it('gives the one held parent for an evolve', () => {
    const child = createChildOf([lineaged], { id: 'skill:x' })
    expect(parentIdsOf(child, { ...skills, [lineaged.id]: lineaged })).toEqual([lineaged.id])
  })

  it('gives the elder then the younger for a fuse', () => {
    const elder = { ...basic, id: 'skill:e', lineage: [] as string[] }
    const younger = { ...basic, id: 'skill:y', lineage: ['skill:r'] }
    const child = createChildOf([elder, younger], { id: 'skill:c' })
    const held = { [elder.id]: elder, [younger.id]: younger }
    expect(parentIdsOf(child, held)).toEqual(['skill:e', 'skill:y'])
  })

  it('falls back to the last id when no reading matches', () => {
    const orphan = { ...basic, id: 'skill:o', lineage: ['skill:a', 'skill:b'] }
    expect(parentIdsOf(orphan, {})).toEqual(['skill:b'])
  })
})
