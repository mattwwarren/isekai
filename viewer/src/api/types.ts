/**
 * The contract documents this viewer reads.
 *
 * Hand-written against `contract/schema/skill.json` rather than generated from
 * the oracle's OpenAPI: the JSON Schema in `contract/` is the source of truth
 * both processes validate against (D-TEST), and generating from one process's
 * view of it would make the viewer agree with the oracle instead of with the
 * contract. `Effect` is deliberately left opaque -- the viewer displays skills,
 * it never interprets an effect, and the Effect grammar is large enough that
 * restating it here would be a second definition to keep in step for no gain.
 */

export type DecayClass = 'fast' | 'normal' | 'slow'

export interface Provenance {
  motif_id: string
  event_ids: string[]
  prompt_hash: string
  taught_by?: string | null
}

export interface Costs {
  stamina?: number | null
}

export interface Skill {
  id: string
  name: string
  flavor: string
  lineage: string[]
  trigger: string
  effects: unknown[]
  costs: Costs
  decay_class: DecayClass
  provenance: Provenance
  proficiency: number
}

/**
 * One actor's whole tree, as `GET /worlds/{world}/actors/{actor}/skills` returns it.
 *
 * `lineage` is keyed by immediate parent; a skill absent from every value list
 * is a root. A fused skill (RFC 0015 B6) is listed under both parents, and after
 * a fuse both parents are gone from `skills` but may remain as keys, so a key
 * can dangle; such a child is a root. The shape does not change. `dormant` names the faded skills, which the oracle carries beside
 * the documents rather than inside them because dormancy is a property of the
 * granted row, not of the contract's Skill.
 */
export interface ActorSkills {
  skills: Skill[]
  lineage: Record<string, string[]>
  dormant: string[]
}

/**
 * One recorded model call behind a skill (C2, #19).
 *
 * Empty for a skill granted before #19 landed, or one whose `model_call` row
 * never wrote -- the oracle joins on `prompt_hash` and returns nothing rather
 * than inventing a row.
 */
export interface ProvenanceCall {
  model?: string
  prompt?: string
  response?: string
  latency_ms?: number
}

export interface SkillProvenance extends Provenance {
  calls: ProvenanceCall[]
}

/** The payload a `decay` stream event carries: the distribution that was settled. */
export interface DecayDistribution {
  actor: string
  distribution: Record<string, number>
  reset: boolean
}

/** The payload a `grant` or `evolution` stream event carries. */
export interface SkillGrant {
  actor: string
  skill: Skill
  /**
   * The ids the oracle retired (deleted) with this grant: both parents of a
   * fuse, the replaced parent of a passive or upgrade evolve, `[]` for a legacy
   * pick that kept its parent. Absent from an older oracle, whose viewers infer
   * the retirement from the lineage instead.
   */
  retires?: string[]
}
