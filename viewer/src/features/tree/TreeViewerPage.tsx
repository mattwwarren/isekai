import { useQuery } from '@tanstack/react-query'
import { useCallback, useEffect, useReducer, useState } from 'react'
import { useParams } from 'react-router-dom'
import { getActorSkills } from '@/api/skills'
import { DagCanvas } from './DagCanvas'
import { GrantFeed } from './GrantFeed'
import { ProvenancePanel } from './ProvenancePanel'
import { emptyTree, treeReducer } from './store'
import { type EventSourceFactory, useActorStream } from './useActorStream'

interface TreeViewerPageProps {
  /** Injected by tests so a stub stands in for a real connection. */
  createEventSource?: EventSourceFactory
}

export function TreeViewerPage({
  createEventSource,
}: TreeViewerPageProps = {}): React.ReactElement {
  const params = useParams<{ world: string; actor: string }>()
  const world = params.world ?? ''
  const actor = params.actor ?? ''

  const [tree, dispatch] = useReducer(treeReducer, emptyTree)
  const [selectedId, setSelectedId] = useState<string | null>(null)

  const seed = useQuery({
    queryKey: ['actor-skills', world, actor],
    queryFn: () => getActorSkills(world, actor),
    enabled: world !== '' && actor !== '',
  })

  // The fetch seeds the store once; every later change arrives on the stream
  // and patches it in place (R5). Re-seeding on each render of the same
  // document would throw away exactly those patches.
  const seededDocument = seed.data
  useEffect(() => {
    if (seededDocument) {
      dispatch({ type: 'seed', document: seededDocument })
    }
  }, [seededDocument])

  const streamFactory = createEventSource ?? defaultEventSource
  useActorStream(world, actor, dispatch, streamFactory)

  const select = useCallback((skillId: string) => setSelectedId(skillId), [])

  return (
    <main className="flex h-screen w-screen">
      <div className="flex-1 border-border border-r">
        {seed.isPending ? (
          <p className="p-4 text-muted-foreground text-sm">Loading tree…</p>
        ) : seed.isError ? (
          <p className="p-4 text-destructive text-sm">Could not load this actor&rsquo;s tree.</p>
        ) : (
          <DagCanvas tree={tree} selectedId={selectedId} onSelect={select} />
        )}
      </div>
      <aside className="flex w-80 flex-col gap-6 overflow-y-auto p-4">
        <header>
          <h1 className="font-semibold text-base">{actor}</h1>
          <p className="text-muted-foreground text-xs">{world}</p>
        </header>
        <GrantFeed entries={tree.feed} onSelect={select} />
        <ProvenancePanel world={world} skillId={selectedId} />
      </aside>
    </main>
  )
}

const defaultEventSource: EventSourceFactory = (url) => new EventSource(url)

export default TreeViewerPage
