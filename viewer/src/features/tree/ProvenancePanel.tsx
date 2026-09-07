import { useQuery } from '@tanstack/react-query'
import { getSkillProvenance } from '@/api/skills'

interface ProvenancePanelProps {
  world: string
  skillId: string | null
}

/**
 * Why this skill exists: the motif that earned it, the events behind it, and
 * the prompt that produced it.
 *
 * The model calls are their own section because a skill can have none: one
 * granted before C2 (#19) landed, or one nobody ever asked a live model about,
 * has no `model_call` row to join. Saying "no capture" is better than an empty
 * panel that looks like a load that failed.
 */
export function ProvenancePanel({ world, skillId }: ProvenancePanelProps): React.ReactElement {
  const query = useQuery({
    queryKey: ['provenance', world, skillId],
    queryFn: () => getSkillProvenance(world, skillId as string),
    enabled: skillId !== null,
  })

  if (skillId === null) {
    return (
      <section className="flex flex-col gap-2" aria-label="Provenance">
        <h2 className="font-semibold text-sm">Provenance</h2>
        <p className="text-muted-foreground text-xs">Select a skill to see what earned it.</p>
      </section>
    )
  }

  return (
    <section className="flex flex-col gap-2" aria-label="Provenance">
      <h2 className="font-semibold text-sm">Provenance</h2>
      {query.isPending && <p className="text-muted-foreground text-xs">Loading…</p>}
      {query.isError && <p className="text-destructive text-xs">Could not load provenance.</p>}
      {query.data && (
        <dl className="flex flex-col gap-2 text-xs">
          <div>
            <dt className="text-muted-foreground">Motif</dt>
            <dd className="font-mono">{query.data.motif_id}</dd>
          </div>
          <div>
            <dt className="text-muted-foreground">Prompt hash</dt>
            <dd className="break-all font-mono">{query.data.prompt_hash}</dd>
          </div>
          <div>
            <dt className="text-muted-foreground">Events</dt>
            <dd>
              <ul className="flex flex-col gap-0.5 font-mono">
                {query.data.event_ids.map((id) => (
                  <li key={id} className="break-all">
                    {id}
                  </li>
                ))}
              </ul>
            </dd>
          </div>
          <div>
            <dt className="text-muted-foreground">Model calls</dt>
            <dd>
              {query.data.calls.length === 0 ? (
                <span className="text-muted-foreground">no capture</span>
              ) : (
                <ul className="flex flex-col gap-2">
                  {query.data.calls.map((call, index) => (
                    <li
                      key={`${call.model ?? 'call'}-${index}`}
                      className="flex flex-col gap-0.5 font-mono"
                    >
                      <span>
                        {call.model ?? 'unknown model'}
                        {call.latency_ms !== undefined ? ` · ${call.latency_ms}ms` : ''}
                      </span>
                      {call.prompt !== undefined && (
                        <span className="break-all">prompt: {call.prompt}</span>
                      )}
                      {call.response !== undefined && (
                        <span className="break-all">response: {call.response}</span>
                      )}
                    </li>
                  ))}
                </ul>
              )}
            </dd>
          </div>
        </dl>
      )}
    </section>
  )
}
