/**
 * The two reads that seed the tree, and the stream URL that keeps it current.
 *
 * Deliberately not routed through `client.ts`: that module carries the
 * template's organization/tenant handling -- a selected-org header, a 403
 * fallback that clears localStorage -- and the oracle's world routes are
 * exempt from tenant auth entirely (they present a shared secret instead).
 * Reusing it would mean sending tenant identity the oracle explicitly does
 * not want and reacting to a 403 it will never send.
 */

import type { ActorSkills, SkillProvenance } from './types'

export const API_BASE_URL: string = import.meta.env.VITE_API_URL || 'http://localhost:8000'

/**
 * The oracle's shared secret, when this deployment has one.
 *
 * Empty in local development, matching the oracle's own default: an empty
 * ORACLE_TOKEN disables the check there. It travels as a query parameter
 * rather than a header because the stream's client is EventSource, which
 * cannot set headers -- and the two reads use the same form so there is one
 * way to pass the token rather than two.
 */
const ISEKAI_TOKEN: string = import.meta.env.VITE_ISEKAI_TOKEN || ''

export class ApiError extends Error {
  readonly status: number

  constructor(status: number, message: string) {
    super(message)
    this.name = 'ApiError'
    this.status = status
  }
}

function withToken(path: string): string {
  const url = new URL(path, API_BASE_URL)
  if (ISEKAI_TOKEN) {
    url.searchParams.set('token', ISEKAI_TOKEN)
  }
  return url.toString()
}

async function getJson<T>(path: string): Promise<T> {
  const response = await fetch(withToken(path))
  if (!response.ok) {
    throw new ApiError(response.status, `${response.status} ${response.statusText}`)
  }
  return (await response.json()) as T
}

export function getActorSkills(world: string, actor: string): Promise<ActorSkills> {
  return getJson<ActorSkills>(
    `/worlds/${encodeURIComponent(world)}/actors/${encodeURIComponent(actor)}/skills`
  )
}

export function getSkillProvenance(world: string, skillId: string): Promise<SkillProvenance> {
  return getJson<SkillProvenance>(
    `/worlds/${encodeURIComponent(world)}/skills/${encodeURIComponent(skillId)}/provenance`
  )
}

/** Where `useActorStream` points its EventSource. Built here so the token lives in one place. */
export function actorStreamUrl(world: string, actor: string): string {
  return withToken(
    `/worlds/${encodeURIComponent(world)}/actors/${encodeURIComponent(actor)}/stream`
  )
}
