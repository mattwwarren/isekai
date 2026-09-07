/**
 * The live half: an EventSource per actor, dispatched into the tree reducer.
 *
 * The oracle names each frame (`event: grant`), so this subscribes per name
 * rather than switching inside one `onmessage` -- an unknown name is then
 * simply not listened for, instead of falling through a switch.
 */

import { useEffect } from 'react'
import { actorStreamUrl } from '@/api/skills'
import type { DecayDistribution, SkillGrant } from '@/api/types'
import type { TreeEvent } from './store'

/** Injectable so tests can drive a stub rather than open a real connection. */
export type EventSourceFactory = (url: string) => EventSource

const NAMES = ['grant', 'evolution', 'decay'] as const

export function useActorStream(
  world: string,
  actor: string,
  dispatch: (event: TreeEvent) => void,
  createEventSource: EventSourceFactory = (url) => new EventSource(url)
): void {
  useEffect(() => {
    const source = createEventSource(actorStreamUrl(world, actor))

    const listeners = NAMES.map((name) => {
      const listener = (event: MessageEvent<string>): void => {
        const payload: unknown = JSON.parse(event.data)
        dispatch(
          name === 'decay'
            ? { type: 'decay', payload: payload as DecayDistribution }
            : { type: name, payload: payload as SkillGrant }
        )
      }
      source.addEventListener(name, listener as EventListener)
      return [name, listener] as const
    })

    return () => {
      for (const [name, listener] of listeners) {
        source.removeEventListener(name, listener as EventListener)
      }
      // Closing is what releases the oracle's queue for this actor: the SSE
      // route unsubscribes when the connection drops.
      source.close()
    }
  }, [world, actor, dispatch, createEventSource])
}
