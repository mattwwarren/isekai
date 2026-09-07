import { HttpResponse, http } from 'msw'
import { API_BASE_URL } from '@/api/skills'
import type { ActorSkills } from '@/api/types'
import { createActorSkills, createSkillProvenance } from '../factories/actor'

let tree: ActorSkills = createActorSkills()

export const actorHandlers = [
  http.get(`${API_BASE_URL}/worlds/:world/actors/:actor/skills`, () => HttpResponse.json(tree)),

  http.get(`${API_BASE_URL}/worlds/:world/skills/:skillId/provenance`, ({ params }) => {
    const provenance = createSkillProvenance(String(params.skillId))
    if (!provenance) {
      return HttpResponse.json({ detail: 'unknown skill' }, { status: 404 })
    }
    return HttpResponse.json(provenance)
  }),
]

/** Restore the fixture tree, so one test's mutation is not another's starting state. */
export function resetActor(): void {
  tree = createActorSkills()
}
