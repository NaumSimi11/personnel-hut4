import type { SubStatusRow } from '@/lib/hiringLabels'
import { pickableStatusGroups } from '@/lib/stageStatuses'
import { isPublished, type ChannelLite } from '@/lib/jobWorkspace'

/**
 * The hiring flow's rules in one place: the job page's four tabs, the one
 * next step a candidate offers, the statuses a stage lists, and where a job
 * can be moved by hand. Pure, so the screens only draw what this decides.
 */

// --------------------------------------------------------------------- tabs

export type JobTabId = 'overview' | 'setup' | 'candidates' | 'activity'

export const JOB_TABS: readonly { id: JobTabId; label: string }[] = [
  { id: 'overview', label: 'Overview' },
  { id: 'setup', label: 'Setup' },
  { id: 'candidates', label: 'Candidates' },
  { id: 'activity', label: 'Activity' },
]

const LEGACY_TABS: Readonly<Record<string, JobTabId>> = {
  board: 'candidates',
  applications: 'candidates',
  interviews: 'candidates',
  description: 'setup',
  channels: 'setup',
  promotion: 'setup',
  overview: 'overview',
  setup: 'setup',
  candidates: 'candidates',
  activity: 'activity',
}

/** An old link's tab id (or none) onto one of the four tabs; anything unknown lands on Overview. */
export function legacyTab(raw: string | undefined): JobTabId {
  return (raw !== undefined && Object.hasOwn(LEGACY_TABS, raw) ? LEGACY_TABS[raw] : undefined) ?? 'overview'
}

// -------------------------------------------------------------- next action

export type NextAction = { kind: 'invite' | 'schedule' | 'offer' | 'confirm'; label: string } | null

/**
 * Job statuses candidates can be moved on. A draft counts too: working a
 * candidate depends on the application being open, never on the job being
 * published yet (HR, 16 Dec; 0149).
 */
const WORKABLE_JOB_STATUSES: ReadonlySet<string> = new Set(['draft', 'ready', 'open'])

/** Whether candidates on a job in this status can be moved on (Draft, Ready or Open). */
export function jobIsWorkable(jobStatus: string): boolean {
  return WORKABLE_JOB_STATUSES.has(jobStatus)
}

/**
 * The single next step for a candidate, or null when there is none to take:
 * the job is on hold, closed or filled, the application is out of play, an interview is booked
 * but not yet held (and nobody has sent a scorecard), or the offer is not yet accepted.
 * A submitted scorecard is enough for Make offer — nobody has to find "Mark completed"
 * first (walkthrough, 16 Dec).
 */
export function nextAction(a: {
  stage_key: string
  in_play: boolean
  jobStatus: string
  interviews: { status: 'scheduled' | 'completed' | 'cancelled' }[]
  offerAccepted: boolean
  /** Scorecards submitted for this application (any interview). */
  scorecards?: number
}): NextAction {
  if (!a.in_play || !jobIsWorkable(a.jobStatus)) return null
  switch (a.stage_key) {
    case 'screening':
      return { kind: 'invite', label: 'Invite to interview' }
    case 'interview':
      if ((a.scorecards ?? 0) > 0 || a.interviews.some((i) => i.status === 'completed')) return { kind: 'offer', label: 'Make offer' }
      if (a.interviews.some((i) => i.status === 'scheduled')) return null
      return { kind: 'schedule', label: 'Schedule interview' }
    case 'offer':
      return a.offerAccepted ? { kind: 'confirm', label: 'Confirm hire' } : null
    default:
      return null
  }
}

// ----------------------------------------------------------------- statuses

/**
 * The statuses one stage lists: live, in sort order, never a rejection (those
 * go through Reject) or Hired, and never one the job skips (its optional
 * stages switched off, jobs.skip_statuses).
 */
export function stageStatusOptions(
  rows: ReadonlyArray<SubStatusRow>,
  stageKey: string,
  skip: readonly string[] = [],
): { key: string; label: string }[] {
  const skipped = new Set(skip)
  const group = pickableStatusGroups(rows.filter((r) => r.outcome !== 'rejected' && !skipped.has(r.key))).find(
    (g) => g.stageKey === stageKey,
  )
  return group ? group.options.map((o) => ({ key: o.key, label: o.label })) : []
}

// --------------------------------------------------------------- job status

type ManualOption = { to: 'open' | 'on_hold' | 'closed' | 'draft' | 'ready'; label: string; needsApproval: boolean }

const opt = (to: ManualOption['to'], label: string, needsApproval: boolean): ManualOption => ({ to, label, needsApproval })

/** Where a job can be moved by hand; stepping back to Ready or Draft from a live job needs approval. */
export function manualJobStatusOptions(status: string): ManualOption[] {
  const back = [opt('ready', 'Back to Ready', true), opt('draft', 'Back to Draft', true)]
  switch (status) {
    case 'open':
      return [opt('on_hold', 'On hold', false), opt('closed', 'Closed', false), ...back]
    case 'on_hold':
      return [opt('open', 'Reopen', false), opt('closed', 'Closed', false), ...back]
    case 'closed':
    case 'filled':
      return [opt('open', 'Reopen', false), ...back]
    case 'ready':
      return [opt('draft', 'Back to Draft', false)]
    default:
      return []
  }
}

export type JobBackTarget = 'draft' | 'ready'

/** The Status card's line while a move back (0138) waits for its approval. */
export function jobBackWaiting(to: JobBackTarget): string {
  return `Waiting for approval: back to ${to === 'ready' ? 'Ready' : 'Draft'}`
}

// -------------------------------------------------------------------- setup

export type SetupStepId = 'team' | 'description' | 'channels' | 'promotion'

/** `optional` is a step not done that never blocks the job going live. */
export type SetupStep = { id: SetupStepId; number: number; label: string; state: 'done' | 'todo' | 'optional'; optional: boolean }

/**
 * The Setup tab's checklist, in the order a recruiter works it: name the
 * hiring manager, write the description, publish a channel, and optionally
 * promote. A cancelled promotion does not count as one.
 */
export function setupProgress(
  job: { hiring_manager_id: string | null; description: string | null },
  channels: ReadonlyArray<ChannelLite>,
  promotions: ReadonlyArray<{ status: string }>,
): SetupStep[] {
  const step = (id: SetupStepId, number: number, label: string, done: boolean, optional = false): SetupStep => ({
    id,
    number,
    label,
    state: done ? 'done' : optional ? 'optional' : 'todo',
    optional,
  })
  return [
    step('team', 1, 'Team', Boolean(job.hiring_manager_id)),
    step('description', 2, 'Description', (job.description ?? '').trim().length > 0),
    step('channels', 3, 'Channels', channels.some(isPublished)),
    step('promotion', 4, 'Promotion', promotions.some((p) => p.status !== 'cancelled'), true),
  ]
}

/**
 * A draft job becomes Ready by itself once its description is saved (not
 * blank). Ready is not open: only publishing a channel opens the job.
 */
export function readyAfterDescriptionSave(status: string, description: string): boolean {
  return status === 'draft' && description.trim().length > 0
}

/**
 * Setup step 2 offers "Make the job Ready" for a draft whose saved
 * description is not blank: a job approved back to Draft, or a draft
 * described before the auto-move existed, need not be re-saved.
 */
export function makeReadyOffered(job: { status: string; description: string | null }): boolean {
  return readyAfterDescriptionSave(job.status, job.description ?? '')
}

/**
 * A draft job's one next step, for whoever may edit it: "Make the job Ready"
 * once the description is written; until then the line says what is missing
 * instead of the step being hidden. Null for a job past draft.
 */
export function draftJobStep(job: { status: string; description: string | null }): { canMakeReady: boolean; line: string } | null {
  if (job.status !== 'draft') return null
  return makeReadyOffered(job)
    ? { canMakeReady: true, line: 'The description is written. Make the job Ready, then publish a listing in Setup to open it.' }
    : { canMakeReady: false, line: 'Write the description in Setup, step 2 — then the job can be made Ready.' }
}

const JOB_STATE_BADGE: Readonly<Record<string, string>> = {
  draft: 'Job not published yet',
  ready: 'Job not published yet',
  on_hold: 'Job on hold',
  closed: 'Job closed',
  filled: 'Job filled',
}

/** The small badge on a candidate's application row when its job is not live; null for an open job. */
export function jobStateBadge(status: string): string | null {
  return status === 'open' ? null : (JOB_STATE_BADGE[status] ?? `Job ${status.replace('_', ' ')}`)
}

const REOPENED_JOB_LINE: Readonly<Record<string, string>> = {
  open: 'Its job is open again, with its candidates.',
  ready: 'Its job is Ready: publish a listing in Setup to open it.',
  draft: 'Its job is a draft: open it and make it Ready.',
  closed: 'Its job stays closed (it was closed for another reason): open it and reopen it there.',
}

/** What the Hiring requests page says after a reopen: the job's state now, and the next step. */
export function reopenedRequestNotice(jobStatus: string | null): string {
  if (!jobStatus) return 'Request reopened. Prepare its job next.'
  return `Request reopened. ${REOPENED_JOB_LINE[jobStatus] ?? `Its job is ${jobStatus.replace('_', ' ')}.`}`
}

/**
 * The Overview's extra line for a Ready job that still has a live channel
 * (say, after an approved move back): republishing opens the job again.
 */
export function liveChannelOnReadyJob(status: string, channels: ReadonlyArray<ChannelLite>): string | null {
  return status === 'ready' && channels.some(isPublished)
    ? 'A channel is still live — republish it in Setup to reopen the job.'
    : null
}

// ----------------------------------------------------------- optional stages

/** The job's skip list with one optional stage switched on (removed) or off (added once); a new array. */
export function nextSkipStatuses(skip: ReadonlyArray<string>, status: string, on: boolean): string[] {
  return on ? skip.filter((s) => s !== status) : [...new Set([...skip, status])]
}

/** Optional stages are chosen before the job opens (0105, spec 3.3), by whoever may edit it. */
export function optionalStagesEditable(canEdit: boolean, status: string): boolean {
  return canEdit && (status === 'draft' || status === 'ready')
}
