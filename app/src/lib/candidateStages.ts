import { jobIsWorkable, nextAction, type NextAction } from '@/lib/hiringFlow'
import { offerNextStep } from '@/lib/offers'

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

const firstOf = (raw: unknown): unknown => (Array.isArray(raw) ? raw[0] : raw)

/**
 * ?stage= onto a stage view; missing or unknown is Screening. An old
 * ?tab=interviews link (no stage) opens the Interview view; the other old
 * tabs (applications, board) keep the default.
 */
export function stageFromQuery(raw: unknown, tab?: unknown, landing: StageViewKey = 'screening'): StageViewKey {
  const first = firstOf(raw)
  if (typeof first === 'string' && isStageView(first)) return first
  return firstOf(tab) === 'interviews' ? 'interview' : landing
}

export type StageView = { key: StageViewKey; label: string; count: number; closed: number }

/** The four views: who is in play at each open stage, every hire, and who closed at each stage. */
export function stageViews(
  inPlay: Readonly<Record<string, number>>,
  hired: number,
  closed: Readonly<Record<string, number>> = {},
): StageView[] {
  return STAGE_VIEW_KEYS.map((key) => ({
    key,
    label: STAGE_VIEW_LABEL[key],
    count: key === 'hired' ? hired : (inPlay[key] ?? 0),
    closed: key === 'hired' ? 0 : (closed[key] ?? 0),
  }))
}

/** Where the tab opens without ?stage=: the first stage with someone in play, else with someone closed, else Screening. */
export function landingStage(views: ReadonlyArray<StageView>): StageViewKey {
  return (views.find((v) => v.count > 0) ?? views.find((v) => v.closed > 0))?.key ?? 'screening'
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
  scorecards?: ReadonlyArray<{ id: string }> | null
}

/** nextAction from a row and the interviews and offers embedded in its query. */
export function rowNextAction(row: FlowRow, jobStatus: string): NextAction {
  return nextAction({
    stage_key: row.stage_key,
    in_play: row.in_play,
    jobStatus,
    interviews: (row.interviews ?? []).flatMap((i) => (isInterviewStatus(i.status) ? [{ status: i.status }] : [])),
    offerAccepted: (row.offers ?? []).some((o) => o.status === 'accepted'),
    scorecards: (row.scorecards ?? []).length,
  })
}

const shortDate = (iso: string) => new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'short' })

/**
 * The row's status chip. "To schedule" stops being true once an interview is
 * booked, so the chip says when instead; every other status reads as it is.
 */
export function rowStatusLabel(
  subStatusKey: string | null,
  label: string | null,
  interviews: ReadonlyArray<{ status: string; scheduled_at: string }> | null,
  formatDate: (iso: string) => string = shortDate,
): string | null {
  if (subStatusKey !== 'interview_to_schedule') return label
  const booked = nextInterview(interviews)
  return booked ? `Interview booked ${formatDate(booked.scheduled_at)}` : label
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

/** The offer moves that wait on a reviewer (candidates.review), as in offerActions. */
const REVIEWER_OFFER_STEPS: ReadonlySet<string> = new Set(['draft', 'approved', 'extended'])

/**
 * The Offer view's "Open offer" link, or null when there is no offer to work
 * on here (not in the Offer stage, or the offer is accepted: Confirm hire is
 * then the row's step). It is the row's primary button when the offer's next
 * step (offerNextStep) is this viewer's to take on a workable job: making or
 * moving it on as a reviewer, or deciding it as an approver while it is in
 * approval. Otherwise it is a secondary link. It never competes with
 * rowNextAction, which offers nothing in the Offer stage until acceptance.
 */
export function offerLink(
  row: { stage_key: string; in_play: boolean; offers: ReadonlyArray<{ status: string; created_at: string }> | null },
  jobStatus: string,
  can: { review: boolean; approve: boolean },
): { primary: boolean } | null {
  if (row.stage_key !== 'offer') return null
  const offers = row.offers ?? []
  if (offers.some((o) => o.status === 'accepted')) return null
  const offer = currentOffer(offers)
  const actionable = row.in_play && jobIsWorkable(jobStatus)
  if (!actionable) return { primary: false }
  if (!offer) return { primary: can.review }
  if (offerNextStep(offer.status) === null) return { primary: false }
  return { primary: offer.status === 'in_approval' ? can.approve : can.review && REVIEWER_OFFER_STEPS.has(offer.status) }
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
  scorecards?: { id: string }[] | null
}

export const CANDIDATE_COLUMNS = `id, stage_key, sub_status_key, in_play, closed_at, closed_reason, next_action, next_action_due,
       source:candidate_sources!applications_source_key_fkey(label),
       candidate:candidates(id, full_name, email, phone, do_not_contact),
       owner:people!applications_owner_id_fkey(full_name),
       employment_period:employment_periods!applications_employment_period_id_fkey(person_id),
       interviews(status, kind, scheduled_at),
       offers(status, created_at),
       scorecards(id)`
