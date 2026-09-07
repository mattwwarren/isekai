/**
 * The mock actor's tree, built from the real contract fixtures.
 *
 * Imported from `contract/fixtures/skill/valid/` rather than hand-written here
 * (D-TEST): those files are what both processes round-trip in CI, so a viewer
 * that renders them is a viewer proven against the same documents the oracle
 * validates. A payload invented in this file would only ever agree with
 * itself.
 */

import type { ActorSkills, Skill, SkillProvenance } from '@/api/types'
import { DORMANCY_FLOOR } from '@/features/tree/store'
import basic from '../../../../contract/fixtures/skill/valid/01_basic.json'
import withLineage from '../../../../contract/fixtures/skill/valid/02_with_lineage.json'
import social from '../../../../contract/fixtures/skill/valid/03_social.json'

export const FIXTURE_WORLD = 'isekai'
export const FIXTURE_ACTOR = 'player:fixture'

const FIXTURE_SKILLS = [basic, social, withLineage] as unknown as Skill[]

/**
 * Built by walking each skill's own `lineage`, the same rule the oracle's
 * `lineage_tree` applies: keyed by immediate parent.
 *
 * `02_with_lineage` names `skill:riptide` as its parent, and that skill is in
 * no fixture -- so it stays in the map as a parent this actor does not hold,
 * which is exactly the dangling case the canvas has to survive.
 */
function lineageOf(skills: Skill[]): Record<string, string[]> {
  const lineage: Record<string, string[]> = {}
  for (const skill of skills) {
    const parent = skill.lineage.at(-1)
    if (parent) {
      lineage[parent] = [...(lineage[parent] ?? []), skill.id]
    }
  }
  return lineage
}

export function createActorSkills(): ActorSkills {
  const skills = FIXTURE_SKILLS.map((skill) => ({ ...skill }))
  return {
    skills,
    lineage: lineageOf(skills),
    // `01_basic` ships at proficiency 0, which is below the oracle's dormancy
    // floor -- so the fixture actor has a greyed node without one being
    // invented for the sake of the view.
    dormant: skills.filter((skill) => skill.proficiency < DORMANCY_FLOOR).map((skill) => skill.id),
  }
}

export function createSkillProvenance(skillId: string): SkillProvenance | null {
  const skill = FIXTURE_SKILLS.find((candidate) => candidate.id === skillId)
  if (!skill) {
    return null
  }
  // No `model_call` fixture exists for these skills, so `calls` stays empty --
  // the same shape the oracle returns for a skill with nothing to join.
  return { ...skill.provenance, calls: [] }
}
