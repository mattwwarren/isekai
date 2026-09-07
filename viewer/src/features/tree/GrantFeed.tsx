import type { FeedEntry } from './store'

interface GrantFeedProps {
  entries: FeedEntry[]
  onSelect: (skillId: string) => void
}

/**
 * What arrived while you were watching.
 *
 * Only live events, never the seeded tree: the canvas already shows everything
 * the actor holds, so listing it here too would bury the one thing this panel
 * is for -- noticing that something just happened.
 */
export function GrantFeed({ entries, onSelect }: GrantFeedProps): React.ReactElement {
  return (
    <section className="flex flex-col gap-2" aria-label="Recent grants">
      <h2 className="font-semibold text-sm">Recent</h2>
      {entries.length === 0 ? (
        <p className="text-muted-foreground text-xs">
          Nothing yet. Skills appear here as they are earned.
        </p>
      ) : (
        <ul className="flex flex-col gap-1">
          {entries.map((entry) => (
            <li key={entry.skillId}>
              <button
                type="button"
                onClick={() => onSelect(entry.skillId)}
                className="w-full rounded border border-border px-2 py-1 text-left hover:bg-muted"
              >
                <span className="block font-medium text-xs">{entry.name}</span>
                <span className="block text-[10px] text-muted-foreground">
                  {entry.kind === 'evolution' ? 'evolved' : 'granted'} · {entry.motifId}
                </span>
              </button>
            </li>
          ))}
        </ul>
      )}
    </section>
  )
}
