/**
 * The tree the viewer draws, and the three events that change it.
 *
 * A reducer over a plain object rather than a query cache: a stream event
 * patches what is already on screen (R5 -- "live updates patch the store, no
 * refetch"), and expressing that as a cache invalidation would mean refetching
 * the whole tree every time one node moved.
 *
 * Lineage is stored as the same parent-to-children map the oracle sends rather
 * than being recomputed from each skill's `lineage` array, so a seeded tree and
 * a live-patched one are the same shape. `grant` and `evolution` differ only in
 * that an evolution's skill carries a parent, which is what draws the edge --
 * so both go through one function.
 */

import type { ActorSkills, DecayDistribution, Skill, SkillGrant } from '@/api/types'

/**
 * Below this proficiency a skill is drawn as dormant.
 *
 * Mirrors the oracle's own DORMANCY_FLOOR (`domain/skill_progress.py`). Only
 * used to keep the greying honest between a `decay` event and the next seed:
 * the seeded value comes from the oracle's `dormant` list, which is the row
 * flag itself and stays authoritative wherever it is available.
 */
export const DORMANCY_FLOOR = 15

export interface TreeState {
  /** Every known skill by id. */
  skills: Record<string, Skill>
  /** Immediate parent to its children, as the oracle sends it. */
  lineage: Record<string, string[]>
  /** Ids drawn greyed. */
  dormant: string[]
  /** Most recent grants first -- what the feed lists. */
  feed: FeedEntry[]
}

export interface FeedEntry {
  skillId: string
  name: string
  motifId: string
  kind: 'grant' | 'evolution'
}

export type TreeEvent =
  | { type: 'seed'; document: ActorSkills }
  | { type: 'grant'; payload: SkillGrant }
  | { type: 'evolution'; payload: SkillGrant }
  | { type: 'decay'; payload: DecayDistribution }

export const emptyTree: TreeState = { skills: {}, lineage: {}, dormant: [], feed: [] }

const FEED_LIMIT = 20

export function treeReducer(state: TreeState, event: TreeEvent): TreeState {
  switch (event.type) {
    case 'seed':
      return seed(event.document)
    case 'grant':
      return addSkill(state, event.payload.skill, 'grant')
    case 'evolution':
      return addSkill(state, event.payload.skill, 'evolution')
    case 'decay':
      return applyDecay(state, event.payload)
  }
}

function seed(document: ActorSkills): TreeState {
  const skills: Record<string, Skill> = {}
  for (const skill of document.skills) {
    skills[skill.id] = skill
  }
  return {
    skills,
    lineage: document.lineage,
    dormant: [...document.dormant],
    feed: [],
  }
}

function addSkill(state: TreeState, skill: Skill, kind: FeedEntry['kind']): TreeState {
  // A resend is the ordinary case, not an error: the oracle re-dispatches a
  // grant no ack has covered, so the same skill can arrive twice. Replacing
  // the entry rather than appending keeps that idempotent by id.
  const parent = skill.lineage.at(-1)
  const lineage = parent ? withChild(state.lineage, parent, skill.id) : state.lineage
  const known = state.skills[skill.id] !== undefined

  return {
    skills: { ...state.skills, [skill.id]: skill },
    lineage,
    dormant: state.dormant.filter((id) => id !== skill.id),
    feed: known
      ? state.feed
      : [
          { skillId: skill.id, name: skill.name, motifId: skill.provenance.motif_id, kind },
          ...state.feed,
        ].slice(0, FEED_LIMIT),
  }
}

function withChild(
  lineage: Record<string, string[]>,
  parent: string,
  child: string
): Record<string, string[]> {
  const children = lineage[parent] ?? []
  if (children.includes(child)) {
    return lineage
  }
  return { ...lineage, [parent]: [...children, child] }
}

function applyDecay(state: TreeState, distribution: DecayDistribution): TreeState {
  const skills: Record<string, Skill> = {}
  const dormant: string[] = []

  for (const [id, skill] of Object.entries(state.skills)) {
    // A reset zeroes everything the actor holds; the oracle sends no
    // per-skill amounts for that branch because there is nothing to
    // distribute (skill_service.apply_player_death).
    const spent = distribution.reset ? skill.proficiency : (distribution.distribution[id] ?? 0)
    const proficiency = Math.max(skill.proficiency - spent, 0)
    skills[id] = { ...skill, proficiency }
    if (proficiency < DORMANCY_FLOOR) {
      dormant.push(id)
    }
  }

  return { ...state, skills, dormant }
}

/**
 * The ids with no parent inside this tree -- where the DAG's layout starts.
 *
 * A skill counts as a root when its parent is not a skill this actor holds, not
 * merely when no lineage entry names it. Lineage is a real chain and the actor
 * need not own all of it: `skill:undertow` descends from `skill:riptide`, which
 * the player may never have been granted. Treating that as parented would leave
 * it unreachable from any root, and the walk that places nodes would never
 * reach it -- a skill the player holds, missing from their own tree.
 */
export function rootIds(state: TreeState): string[] {
  const parented = new Set(
    Object.entries(state.lineage)
      .filter(([parent]) => state.skills[parent] !== undefined)
      .flatMap(([, children]) => children)
  )
  return Object.keys(state.skills)
    .filter((id) => !parented.has(id))
    .sort()
}
