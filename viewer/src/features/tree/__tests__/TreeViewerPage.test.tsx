import { screen, waitFor } from '@testing-library/react'
import { Route, Routes } from 'react-router-dom'
import { describe, expect, it } from 'vitest'
import type { Skill } from '@/api/types'
import {
  createActorSkills,
  createChildOf,
  FIXTURE_ACTOR,
  FIXTURE_WORLD,
} from '@/mocks/factories/actor'
import { renderWithProviders } from '@/test/utils'
import { TreeViewerPage } from '../TreeViewerPage'
import type { EventSourceFactory } from '../useActorStream'

/**
 * A stand-in for the browser's EventSource that a test can fire frames into.
 *
 * jsdom ships no EventSource at all, and a real one would open a connection --
 * so the page takes its factory as a prop, and this is what that seam is for.
 */
class StubEventSource {
  static last: StubEventSource | null = null

  readonly url: string
  closed = false
  private readonly listeners = new Map<string, Set<EventListener>>()

  constructor(url: string) {
    this.url = url
    StubEventSource.last = this
  }

  addEventListener(name: string, listener: EventListener): void {
    const existing = this.listeners.get(name) ?? new Set()
    existing.add(listener)
    this.listeners.set(name, existing)
  }

  removeEventListener(name: string, listener: EventListener): void {
    this.listeners.get(name)?.delete(listener)
  }

  close(): void {
    this.closed = true
  }

  emit(name: string, payload: unknown): void {
    for (const listener of this.listeners.get(name) ?? []) {
      listener(new MessageEvent(name, { data: JSON.stringify(payload) }))
    }
  }
}

const createEventSource: EventSourceFactory = (url) =>
  new StubEventSource(url) as unknown as EventSource

/**
 * Rendered through a real route, not directly: the page reads `:world` and
 * `:actor` with useParams, so mounting the component on its own would hand it
 * two empty strings and quietly test the wrong URLs.
 */
function renderPage() {
  return renderWithProviders(
    <Routes>
      <Route
        path="/worlds/:world/actors/:actor"
        element={<TreeViewerPage createEventSource={createEventSource} />}
      />
    </Routes>,
    { routerProps: { initialEntries: [`/worlds/${FIXTURE_WORLD}/actors/${FIXTURE_ACTOR}`] } }
  )
}

function grantedSkill(overrides: Partial<Skill>): Skill {
  const [first] = createActorSkills().skills
  if (!first) {
    throw new Error('the fixture actor holds no skills')
  }
  return { ...first, ...overrides }
}

describe('TreeViewerPage', () => {
  it('renders the fixture actor tree from the mocked routes', async () => {
    renderPage()

    const document = createActorSkills()
    for (const skill of document.skills) {
      expect(await screen.findByTestId(`skill-node-${skill.id}`)).toBeInTheDocument()
    }
  })

  it('greys the skills the oracle reported dormant', async () => {
    renderPage()

    const [dormantId] = createActorSkills().dormant
    if (!dormantId) {
      throw new Error('the fixture actor has no dormant skill')
    }
    expect(await screen.findByTestId(`skill-node-${dormantId}`)).toHaveAttribute(
      'data-dormant',
      'true'
    )
  })

  it('adds a node when a grant event arrives, with no refetch', async () => {
    renderPage()
    await screen.findByTestId('dag-canvas')
    await waitFor(() => expect(StubEventSource.last).not.toBeNull())

    StubEventSource.last?.emit('grant', {
      actor: FIXTURE_ACTOR,
      skill: grantedSkill({ id: 'skill:brand-new', name: 'Brand New', lineage: [] }),
    })

    expect(await screen.findByTestId('skill-node-skill:brand-new')).toBeInTheDocument()
  })

  it('adds a node when an evolution event arrives', async () => {
    renderPage()
    await screen.findByTestId('dag-canvas')
    await waitFor(() => expect(StubEventSource.last).not.toBeNull())

    const [parent] = createActorSkills().skills
    if (!parent) {
      throw new Error('the fixture actor holds no skills')
    }
    StubEventSource.last?.emit('evolution', {
      actor: FIXTURE_ACTOR,
      skill: grantedSkill({ id: 'skill:evolved', name: 'Evolved Form', lineage: [parent.id] }),
    })

    expect(await screen.findByTestId('skill-node-skill:evolved')).toBeInTheDocument()
  })

  it('replaces the two parent nodes with one fused node when a fuse evolution arrives', async () => {
    renderPage()
    await screen.findByTestId('dag-canvas')
    await waitFor(() => expect(StubEventSource.last).not.toBeNull())

    const parents = createActorSkills().skills
    const elder = parents.find((skill) => skill.id === 'skill:warden-s-ear')
    const younger = parents.find((skill) => skill.id === 'skill:undertow')
    if (!elder || !younger) {
      throw new Error('the fixture actor lacks the fuse pair')
    }
    StubEventSource.last?.emit('evolution', {
      actor: FIXTURE_ACTOR,
      skill: createChildOf([elder, younger], { id: 'skill:fused', name: 'Fused' }),
    })

    expect(await screen.findByTestId('skill-node-skill:fused')).toBeInTheDocument()
    expect(screen.getAllByTestId('skill-node-skill:fused')).toHaveLength(1)
    await waitFor(() => {
      expect(screen.queryByTestId('skill-node-skill:warden-s-ear')).toBeNull()
      expect(screen.queryByTestId('skill-node-skill:undertow')).toBeNull()
    })
    expect(screen.getByTestId('skill-node-skill:tide-step')).toBeInTheDocument()
  })

  it('greys a node when a decay event drops it below the dormancy floor', async () => {
    renderPage()
    const document = createActorSkills()
    const target = document.skills.find((skill) => !document.dormant.includes(skill.id))
    if (!target) {
      throw new Error('the fixture actor has no awake skill')
    }
    await screen.findByTestId(`skill-node-${target.id}`)
    await waitFor(() => expect(StubEventSource.last).not.toBeNull())

    StubEventSource.last?.emit('decay', {
      actor: FIXTURE_ACTOR,
      distribution: { [target.id]: target.proficiency },
      reset: false,
    })

    await waitFor(() =>
      expect(screen.getByTestId(`skill-node-${target.id}`)).toHaveAttribute('data-dormant', 'true')
    )
  })

  it('lists an arriving grant in the feed', async () => {
    renderPage()
    await screen.findByTestId('dag-canvas')
    await waitFor(() => expect(StubEventSource.last).not.toBeNull())

    StubEventSource.last?.emit('grant', {
      actor: FIXTURE_ACTOR,
      skill: grantedSkill({ id: 'skill:brand-new', name: 'Brand New', lineage: [] }),
    })

    expect(await screen.findByText('Brand New')).toBeInTheDocument()
  })

  it('points the stream at this actor', async () => {
    renderPage()
    await waitFor(() => expect(StubEventSource.last).not.toBeNull())

    expect(StubEventSource.last?.url).toContain(
      `/worlds/${FIXTURE_WORLD}/actors/${encodeURIComponent(FIXTURE_ACTOR)}/stream`
    )
  })

  it('closes the stream when the page unmounts, releasing the oracle queue', async () => {
    const { unmount } = renderPage()
    await waitFor(() => expect(StubEventSource.last).not.toBeNull())
    const source = StubEventSource.last

    unmount()

    expect(source?.closed).toBe(true)
  })
})
