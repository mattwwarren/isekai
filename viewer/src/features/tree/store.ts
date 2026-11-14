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
  /**
   * Immediate parent to its children, as the oracle sends it. A fused child is
   * listed under both parents, and a parent key may name a retired skill.
   */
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
      return addSkill(state, event.payload.skill, 'evolution', event.payload.retires)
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

function addSkill(
  state: TreeState,
  skill: Skill,
  kind: FeedEntry['kind'],
  retires?: string[]
): TreeState {
  // A resend is the ordinary case, not an error: the oracle re-dispatches a
  // grant no ack has covered, so the same skill can arrive twice. Replacing
  // the entry rather than appending keeps that idempotent by id.
  const parents = parentIdsOf(skill, state.skills)
  // The oracle sends the ids it retired with the grant (`retires`: both parents
  // of a fuse, the replaced parent of an evolve, `[]` for a legacy pick that
  // kept its parent), so the view drops exactly those: the result must match
  // what a reseed of the same ledger gives. An older oracle sends no `retires`;
  // then a fuse is inferred from the lineage (RFC 0015 B6) and retires both
  // parents. An id the store does not hold is ignored.
  const retired = retires ?? (parents.length === 2 ? parents : [])
  const known = state.skills[skill.id] !== undefined

  let lineage = withoutIds(state.lineage, retired)
  for (const parent of parents) {
    lineage = withChild(lineage, parent, skill.id)
  }

  const skills = { ...state.skills, [skill.id]: skill }
  for (const id of retired) {
    delete skills[id]
  }

  return {
    skills,
    lineage,
    dormant: state.dormant.filter((id) => id !== skill.id && !retired.includes(id)),
    feed: known
      ? state.feed
      : [
          { skillId: skill.id, name: skill.name, motifId: skill.provenance.motif_id, kind },
          ...state.feed,
        ].slice(0, FEED_LIMIT),
  }
}

/**
 * The immediate parents a skill was granted under, elder first.
 *
 * This oracle sends `retires` with an `evolution` payload, which names what to
 * drop; the parents themselves are still not on the stream, and an older oracle
 * sends no `retires` at all. So this reads the `lineage` tail against the
 * skills already held, and its fuse reading is the fallback for that older
 * oracle:
 *
 * - An evolve: the last id is held and its own lineage is the child's minus that
 *   last id. One parent.
 * - A fuse: the last two ids are held and the elder's lineage plus the elder's id
 *   is the child's minus its last id. Two parents, elder first.
 * - Otherwise the last id alone, as before.
 *
 * The evolve reading is checked first, so in the fallback (no `retires`) a
 * legitimate evolve can never be read as a fuse and retire nodes it should keep.
 */
export function parentIdsOf(skill: Skill, skills: Record<string, Skill>): string[] {
  const { lineage } = skill
  const last = lineage.at(-1)
  if (last === undefined) {
    return []
  }
  const head = lineage.slice(0, -1)
  const younger = skills[last]
  if (younger && sameIds(younger.lineage, head)) {
    return [last]
  }
  const elderId = lineage.at(-2)
  const elder = elderId === undefined ? undefined : skills[elderId]
  if (elderId !== undefined && elder && younger && sameIds([...elder.lineage, elderId], head)) {
    return [elderId, last]
  }
  return [last]
}

function sameIds(a: string[], b: string[]): boolean {
  return a.length === b.length && a.every((id, index) => id === b[index])
}

/**
 * Drops `ids` from every children list, and a parent key whose list empties.
 * The keys of retired parents are dropped only when empty; a surviving child
 * under a retired parent keeps that list, exactly as `lineage_tree` reports it.
 */
function withoutIds(lineage: Record<string, string[]>, ids: string[]): Record<string, string[]> {
  if (ids.length === 0) {
    return lineage
  }
  const pruned: Record<string, string[]> = {}
  for (const [parent, children] of Object.entries(lineage)) {
    const kept = children.filter((child) => !ids.includes(child))
    if (kept.length > 0) {
      pruned[parent] = kept
    }
  }
  return pruned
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
