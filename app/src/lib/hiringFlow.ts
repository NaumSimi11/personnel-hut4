import type { SubStatusRow } from '@/lib/hiringLabels'
import { pickableStatusGroups } from '@/lib/stageStatuses'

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
 * The single next step for a candidate, or null when there is none to take:
 * the job is not open, the application is out of play, an interview is booked
 * but not yet held, or the offer is not yet accepted.
 */
export function nextAction(a: {
  stage_key: string
  in_play: boolean
  jobStatus: string
  interviews: { status: 'scheduled' | 'completed' | 'cancelled' }[]
  offerAccepted: boolean
}): NextAction {
  if (!a.in_play || a.jobStatus !== 'open') return null
  switch (a.stage_key) {
    case 'screening':
      return { kind: 'invite', label: 'Invite to interview' }
    case 'interview':
      if (a.interviews.some((i) => i.status === 'completed')) return { kind: 'offer', label: 'Make offer' }
      if (a.interviews.some((i) => i.status === 'scheduled')) return null
      return { kind: 'schedule', label: 'Schedule interview' }
    case 'offer':
      return a.offerAccepted ? { kind: 'confirm', label: 'Confirm hire' } : null
    default:
      return null
  }
}

// ----------------------------------------------------------------- statuses

/** The statuses one stage lists: live, in sort order, never a rejection (those go through Reject) or Hired. */
export function stageStatusOptions(rows: ReadonlyArray<SubStatusRow>, stageKey: string): { key: string; label: string }[] {
  const group = pickableStatusGroups(rows.filter((r) => r.outcome !== 'rejected')).find((g) => g.stageKey === stageKey)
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
