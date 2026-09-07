import { screen, waitFor } from '@testing-library/react'
import { HttpResponse, http } from 'msw'
import { describe, expect, it } from 'vitest'
import { API_BASE_URL } from '@/api/skills'
import { createActorSkills } from '@/mocks/factories/actor'
import { server } from '@/test/setup'
import { renderWithProviders } from '@/test/utils'
import { ProvenancePanel } from '../ProvenancePanel'

const WORLD = 'isekai'

function firstSkillId(): string {
  const [skill] = createActorSkills().skills
  if (!skill) {
    throw new Error('the fixture actor holds no skills')
  }
  return skill.id
}

describe('ProvenancePanel', () => {
  it('prompts for a selection when no skill is chosen', () => {
    renderWithProviders(<ProvenancePanel world={WORLD} skillId={null} />)

    expect(screen.getByText(/select a skill/i)).toBeInTheDocument()
  })

  it('renders the motif, prompt hash and event ids of the selected skill', async () => {
    const skillId = firstSkillId()
    const provenance = createActorSkills().skills.find((skill) => skill.id === skillId)?.provenance
    if (!provenance) {
      throw new Error('the fixture skill carries no provenance')
    }

    renderWithProviders(<ProvenancePanel world={WORLD} skillId={skillId} />)

    expect(await screen.findByText(provenance.motif_id)).toBeInTheDocument()
    expect(screen.getByText(provenance.prompt_hash)).toBeInTheDocument()
    for (const eventId of provenance.event_ids) {
      expect(screen.getByText(eventId)).toBeInTheDocument()
    }
  })

  it('says "no capture" for a skill with no model calls to join', async () => {
    // The fixture actor's skills carry no model_call row; an empty panel here
    // would be indistinguishable from a failed load.
    renderWithProviders(<ProvenancePanel world={WORLD} skillId={firstSkillId()} />)

    expect(await screen.findByText(/no capture/i)).toBeInTheDocument()
  })

  it('lists the model calls once there are any', async () => {
    const skillId = firstSkillId()
    server.use(
      http.get(`${API_BASE_URL}/worlds/:world/skills/:skillId/provenance`, () =>
        HttpResponse.json({
          motif_id: 'motif:dodge-then-strike',
          event_ids: ['3d1c8a97-5f20-41d6-8b7c-9e4a0d2c6b02'],
          prompt_hash: 'sha256:8f1c0b2d4e6a7931',
          calls: [{ model: 'qwen3.8-27b', latency_ms: 1840 }],
        })
      )
    )

    renderWithProviders(<ProvenancePanel world={WORLD} skillId={skillId} />)

    expect(await screen.findByText(/qwen3\.8-27b/)).toBeInTheDocument()
    expect(screen.queryByText(/no capture/i)).not.toBeInTheDocument()
  })

  it('shows the prompt and response of a captured call', async () => {
    const skillId = firstSkillId()
    server.use(
      http.get(`${API_BASE_URL}/worlds/:world/skills/:skillId/provenance`, () =>
        HttpResponse.json({
          motif_id: 'motif:dodge-then-strike',
          event_ids: ['3d1c8a97-5f20-41d6-8b7c-9e4a0d2c6b02'],
          prompt_hash: 'sha256:8f1c0b2d4e6a7931',
          calls: [
            {
              model: 'qwen3.8-27b',
              prompt: 'invent one skill for a dodge into a strike',
              response: '{"name": "Answering Step"}',
              latency_ms: 1840,
            },
          ],
        })
      )
    )

    renderWithProviders(<ProvenancePanel world={WORLD} skillId={skillId} />)

    expect(
      await screen.findByText(/invent one skill for a dodge into a strike/)
    ).toBeInTheDocument()
    expect(screen.getByText(/Answering Step/)).toBeInTheDocument()
  })

  it('reports a failed load rather than rendering an empty panel', async () => {
    server.use(
      http.get(`${API_BASE_URL}/worlds/:world/skills/:skillId/provenance`, () =>
        HttpResponse.json({ detail: 'unknown skill' }, { status: 404 })
      )
    )

    renderWithProviders(<ProvenancePanel world={WORLD} skillId="skill:missing" />)

    await waitFor(() => {
      expect(screen.getByText(/could not load provenance/i)).toBeInTheDocument()
    })
  })
})
