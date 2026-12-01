import type { Outcome, SubStatusRow } from '@/lib/hiringLabels'
import type { OutreachEvent, SubStatus } from '@/lib/outreach'
import { longDate } from '@/lib/candidatePool'

/**
 * Statuses on every stage (plan 068, migration 0088). 0069's sub-statuses
 * lived inside New and Screening only; now every stage may carry its own,
 * an admin adds and retires them from Hiring → Labels, and
 * `set_application_status` sets one at any stage. Pure shaping — the
 * database decides which status fits which stage, and refuses a retired one.
 * The "not responding" rule stays where it was, in outreach.ts.
 *
 * Since plan 075 (migrations 0095/0096) the stages are Zoho's four. Rejected
 * and withdrawn are outcomes of a status, not stages; whether an application
 * is still being worked is `in_play`, never its stage.
 *
 * This file imports no values from other lib modules but candidatePool.ts's
 * date helper, used only inside a function: dashboard.ts builds on STAGES at
 * load time, so a cycle through here must never be read while loading.
 */

export const STAGES = ['screening', 'interview', 'offer', 'hired'] as const
export type StageKey = (typeof STAGES)[number]

export const STAGE_LABEL: Record<StageKey, string> = {
  screening: 'Screening',
  interview: 'Interview',
  offer: 'Offered',
  hired: 'Hired',
}

/** The stage filter's pseudo-value (plan 054): open outreach with no activity in 30 days. */
export const NOT_RESPONDING_FILTER = 'not_responding'

const OUTREACH_STAGES = new Set<string>(['screening'])
const LIVE_STAGES: readonly StageKey[] = STAGES.filter((s) => s !== 'hired')
/** HR's contact statuses (0098); the import alone turns them into the candidate's contact rule. */
const NEVER_CONTACT = 'do_not_contact'
const CONTACT_LATER_STATUSES = new Set<string>(['contact_in_future'])
const RETIRED_SUFFIX = ' (retired)'

function stageRank(stageKey: string): number {
  const i = (STAGES as readonly string[]).indexOf(stageKey)
  return i >= 0 ? i : STAGES.length
}

function byStageThenOrder(a: SubStatusRow, b: SubStatusRow): number {
  return stageRank(a.stage_key) - stageRank(b.stage_key) || a.sort_order - b.sort_order || a.key.localeCompare(b.key)
}

function displayLabel(row: SubStatusRow): string {
  return row.archived_at ? `${row.label}${RETIRED_SUFFIX}` : row.label
}

/** Every status by key, retired ones marked, so an application that still carries one reads properly. */
export function statusLabels(rows: ReadonlyArray<SubStatusRow>): Record<string, string> {
  return Object.fromEntries(rows.map((r) => [r.key, displayLabel(r)]))
}

/** The statuses that may be picked: unretired, in stage order then sort order. */
export function liveStatuses(rows: ReadonlyArray<SubStatusRow>): SubStatus[] {
  return rows
    .filter((r) => r.archived_at === null)
    .sort(byStageThenOrder)
    .map(({ key, stage_key, label, sort_order }) => ({ key, stage_key, label, sort_order }))
}

/** The statuses with this outcome that may be picked (Reject and Withdraw pickers): unretired, stage then sort order. */
export function statusesByOutcome(rows: ReadonlyArray<SubStatusRow>, outcome: Outcome): SubStatus[] {
  return liveStatuses(rows.filter((r) => r.outcome === outcome))
}

/**
 * The first live status of a stage that keeps the application in play — what
 * a quick "Move to interview" or "Prepare offer" sets. Null when the stage has none.
 */
export function firstOpenStatus(rows: ReadonlyArray<SubStatusRow>, stageKey: string): SubStatus | null {
  return liveStatuses(rows.filter((r) => r.stage_key === stageKey && r.outcome === 'open'))[0] ?? null
}

/** A stage's label ("Offered" for `offer`); a key the app does not know reads as itself. */
export function stageName(key: string): string {
  return (STAGE_LABEL as Record<string, string>)[key] ?? key
}

export type StatusFilterGroup = { stageKey: string; stageLabel: string; options: { key: string; label: string }[] }

/**
 * The status filter's option groups: one per stage that has any, retired
 * statuses included (an old application can still be found by one), and
 * only the `stageKeys` groups when the list is already narrowed.
 */
export function statusFilterGroups(rows: ReadonlyArray<SubStatusRow>, stageKeys?: ReadonlyArray<string>): StatusFilterGroup[] {
  const sorted = [...rows].filter((r) => !stageKeys || stageKeys.includes(r.stage_key)).sort(byStageThenOrder)
  const stages = [...new Set(sorted.map((r) => r.stage_key))]
  return stages.map((s) => ({
    stageKey: s,
    stageLabel: stageName(s),
    options: sorted.filter((r) => r.stage_key === s).map((r) => ({ key: r.key, label: displayLabel(r) })),
  }))
}

/**
 * The status picker's groups: every live status by stage — picking one moves
 * the application to its stage — or only those of one outcome (Reject,
 * Withdraw). "Hired" is never offered: it is set by confirming the hire.
 * With `currentStage`, that stage's group comes first, so the natural pick
 * ends the application where it is instead of moving it back a stage.
 */
export function pickableStatusGroups(
  rows: ReadonlyArray<SubStatusRow>,
  outcome?: Outcome,
  currentStage?: string,
): StatusFilterGroup[] {
  const groups = statusFilterGroups(
    rows.filter((r) => r.archived_at === null && r.outcome !== 'hired' && (!outcome || r.outcome === outcome)),
  )
  if (!currentStage) return groups
  return [...groups.filter((g) => g.stageKey === currentStage), ...groups.filter((g) => g.stageKey !== currentStage)]
}

/**
 * "Job closed — Position filled (6 Nov 2026)": what an application its job's
 * closing marked shows where its status would be. Null when nothing closed it.
 */
export function closureLine(closedAt: string | null, closedReason: string | null): string | null {
  if (!closedAt) return null
  const reason = (closedReason ?? '').trim().replace(/\.$/, '')
  const day = longDate(closedAt)
  return reason ? `Job closed — ${reason} (${day})` : `Job closed (${day})`
}

export type ClosedOutcome = Extract<Outcome, 'rejected' | 'withdrew'>
type ClosableRow = { in_play: boolean; stage_key: string; closed_at: string | null; sub_status_key: string | null }

/**
 * A candidate closed by a decision — rejected, withdrew, declined the offer —
 * not by a hire or the job's closing (0140). Such a row shows its status in red
 * and offers Reopen. Null for anything else.
 */
export function closedOutcome(row: ClosableRow, rows: ReadonlyArray<SubStatusRow>): ClosedOutcome | null {
  if (row.in_play || row.closed_at || row.stage_key === 'hired') return null
  const outcome = rows.find((r) => r.key === row.sub_status_key)?.outcome
  return outcome === 'rejected' || outcome === 'withdrew' ? outcome : null
}

/**
 * The stages whose statuses a stage filter can still show: every stage but
 * Hired for "In progress", Screening for "Not responding", the stage
 * itself for a stage, and every stage (undefined) for "All stages".
 */
export function filterStagesFor(stageFilter: string): readonly string[] | undefined {
  if (stageFilter === 'all') return undefined
  if (stageFilter === 'live') return LIVE_STAGES
  if (stageFilter === NOT_RESPONDING_FILTER) return [...OUTREACH_STAGES]
  return [stageFilter]
}

/**
 * The warning beside a contact status (do_not_contact,
 * contact_in_future): the status labels the
 * application, while the candidate's own contact rule (0067) is what blocks
 * or delays outreach — a separate, deliberate step.
 */
export function contactHint(key: string): string | null {
  if (key === NEVER_CONTACT) {
    return 'This only labels the application. To stop anyone contacting this person, set Do not contact on their candidate record.'
  }
  if (CONTACT_LATER_STATUSES.has(key)) {
    return 'This only labels the application. To come back to this person later, set Contact later on their candidate record.'
  }
  return null
}

/** "Status: <from or —> → <to> · <note>", the timeline line of a `status_change` event. */
export function statusChangeLine(event: OutreachEvent, labels: Record<string, string>): string {
  const label = (key: string | null): string => (key ? (labels[key] ?? key) : '—')
  const move = `Status: ${label(event.from_sub_status_key)} → ${label(event.to_sub_status_key)}`
  return event.body ? `${move} · ${event.body}` : move
}

/** What the set-status dialog calls itself: outreach where a status means contact, a status elsewhere. */
export function statusEventTitle(stageKey: string): 'Outreach' | 'Status' {
  return OUTREACH_STAGES.has(stageKey) ? 'Outreach' : 'Status'
}

export function noStatusesHint(stage: string): string {
  return `No statuses at ${stage} yet. An admin adds them under Hiring → Labels.`
}

/**
 * Whether the Reject / Withdrawn dialog offers to email the candidate. A
 * rejection may send the polite decline (an optional tick box). A withdrawal
 * never emails: the candidate withdrew themselves (board card B1). Neither
 * does a hiring manager's own call, such as "contact in future".
 */
export function decisionEmailOffered(
  mode: 'reject' | 'withdraw',
  picked: Pick<SubStatusRow, 'key' | 'hm_only'> | undefined,
): boolean {
  if (mode === 'withdraw') return false
  return !picked?.hm_only
}

/** Statuses whose note is required — set_application_status refuses them without one (0113). */
const NOTE_REQUIRED = new Set(['offer_declined'])

/** Whether picking this status needs a note: a declined offer says why (board card B6). */
export function statusNeedsNote(statusKey: string): boolean {
  return NOTE_REQUIRED.has(statusKey)
}
