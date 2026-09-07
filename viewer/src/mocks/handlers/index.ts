import { actorHandlers, resetActor } from './actor'

export const handlers = [...actorHandlers]

// Reset all handlers to initial state (for test isolation)
export function resetAllHandlers(): void {
  resetActor()
}

export { resetActor }
