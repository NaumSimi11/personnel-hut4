import { nextTick } from 'vue'
import type { LocationQuery } from 'vue-router'

/**
 * Landing on one item from a notification or its email (0139): the link
 * carries ?task=<id> or ?request=<id>; the page scrolls that item into view
 * and marks it for a moment, so the person acts on it straight away.
 */
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const MARK_MS = 4000

/** The id the link asked to open under `key`, or null when absent or not an id. */
export function arrivalId(query: LocationQuery, key: string): string | null {
  const raw = query[key]
  const value = Array.isArray(raw) ? raw[0] : raw
  return typeof value === 'string' && UUID.test(value) ? value.toLowerCase() : null
}

/** Scroll the element with this data-testid into view and mark it; false when it is not on the page. */
export async function revealByTestId(testId: string): Promise<boolean> {
  await nextTick()
  const el = document.querySelector<HTMLElement>(`[data-testid="${testId}"]`)
  if (!el) return false
  el.scrollIntoView({ behavior: 'smooth', block: 'center' })
  el.classList.add('arrived')
  window.setTimeout(() => el.classList.remove('arrived'), MARK_MS)
  return true
}
