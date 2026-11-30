import { nextAction, type NextAction } from '@/lib/hiringFlow'

/**
 * The job's Candidates tab, one stage at a time (plan 2026-11-30, Task 5):
 * which stage view ?stage= names, the four views with their counts, which
 * rows are still being worked and which sit under "Closed", and the one next
 * step a row offers from what was loaded with it. Pure, so the tab only draws.
 */

export const STAGE_VIEW_KEYS = ['screening', 'interview', 'offer', 'hired'] as const
export type StageViewKey = (typeof STAGE_VIEW_KEYS)[number]

const STAGE_VIEW_LABEL: Readonly<Record<StageViewKey, string>> = {
  screening: 'Screening',
  interview: 'Interview',
  offer: 'Offer',
  hired: 'Hired',
}

const isStageView = (raw: string): raw is StageViewKey => (STAGE_VIEW_KEYS as readonly string[]).includes(raw)

/** ?stage= onto a stage view; missing or unknown is Screening. */
export function stageFromQuery(raw: unknown): StageViewKey {
  const first = Array.isArray(raw) ? raw[0] : raw
  return typeof first === 'string' && isStageView(first) ? first : 'screening'
}

export type StageView = { key: StageViewKey; label: string; count: number }

/** The four views: who is in play at each open stage, and every hire. */
export function stageViews(inPlay: Readonly<Record<string, number>>, hired: number): StageView[] {
  return STAGE_VIEW_KEYS.map((key) => ({ key, label: STAGE_VIEW_LABEL[key], count: key === 'hired' ? hired : (inPlay[key] ?? 0) }))
}

type PlayRow = { id: string; stage_key: string; in_play: boolean }

/** Rows still being worked, and the closed ones (rejected, withdrawn, closed with the job). A hire is never closed. */
export function splitClosed<T extends Omit<PlayRow, 'id'>>(rows: ReadonlyArray<T>): { active: T[]; closed: T[] } {
  const isClosed = (a: T) => !a.in_play && a.stage_key !== 'hired'
  return { active: rows.filter((a) => !isClosed(a)), closed: rows.filter(isClosed) }
}

/** The ticked ids that are still active rows in this view (bulk Set status works within one stage). */
export function keepSelected(selected: ReadonlyArray<string>, rows: ReadonlyArray<PlayRow>): string[] {
  const active = new Set(splitClosed(rows).active.map((a) => a.id))
  return selected.filter((id) => active.has(id))
}

type InterviewStatus = 'scheduled' | 'completed' | 'cancelled'
const INTERVIEW_STATUSES: ReadonlySet<string> = new Set<InterviewStatus>(['scheduled', 'completed', 'cancelled'])
const isInterviewStatus = (s: string): s is InterviewStatus => INTERVIEW_STATUSES.has(s)

export type FlowRow = {
  stage_key: string
  in_play: boolean
  interviews: ReadonlyArray<{ status: string }> | null
  offers: ReadonlyArray<{ status: string }> | null
}

/** nextAction from a row and the interviews and offers embedded in its query. */
export function rowNextAction(row: FlowRow, jobStatus: string): NextAction {
  return nextAction({
    stage_key: row.stage_key,
    in_play: row.in_play,
    jobStatus,
    interviews: (row.interviews ?? []).flatMap((i) => (isInterviewStatus(i.status) ? [{ status: i.status }] : [])),
    offerAccepted: (row.offers ?? []).some((o) => o.status === 'accepted'),
  })
}

/** The earliest interview still to be held, for the row's line. */
export function nextInterview<T extends { status: string; scheduled_at: string }>(interviews: ReadonlyArray<T> | null): T | null {
  const booked = (interviews ?? []).filter((i) => i.status === 'scheduled')
  return [...booked].sort((a, b) => a.scheduled_at.localeCompare(b.scheduled_at))[0] ?? null
}

/** The offer the row speaks of: an accepted one, else the newest. */
export function currentOffer<T extends { status: string; created_at: string }>(offers: ReadonlyArray<T> | null): T | null {
  const list = offers ?? []
  return list.find((o) => o.status === 'accepted') ?? [...list].sort((a, b) => b.created_at.localeCompare(a.created_at))[0] ?? null
}

/** A row of the Candidates tab, with its interviews and offers embedded (one query, bounded by the page). */
export type CandidateRow = {
  id: string
  stage_key: string
  sub_status_key: string | null
  in_play: boolean
  closed_at: string | null
  closed_reason: string | null
  next_action: string | null
  next_action_due: string | null
  source: { label: string } | null
  candidate: { id: string; full_name: string; email: string | null; phone: string | null; do_not_contact: boolean } | null
  owner: { full_name: string } | null
  employment_period: { person_id: string } | null
  interviews: { status: string; kind: string; scheduled_at: string }[] | null
  offers: { status: string; created_at: string }[] | null
}

export const CANDIDATE_COLUMNS = `id, stage_key, sub_status_key, in_play, closed_at, closed_reason, next_action, next_action_due,
       source:candidate_sources!applications_source_key_fkey(label),
       candidate:candidates(id, full_name, email, phone, do_not_contact),
       owner:people!applications_owner_id_fkey(full_name),
       employment_period:employment_periods!applications_employment_period_id_fkey(person_id),
       interviews(status, kind, scheduled_at),
       offers(status, created_at)`
