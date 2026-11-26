import { z } from 'zod'

/**
 * Checklists (plan 047): one person's onboarding or offboarding plan worked
 * as a checkbox list, and the per-company templates it starts from. The
 * database (migration 0040) decides every rule; these helpers shape what
 * is shown and put the refusals into words.
 */

export type ChecklistKind = 'onboarding' | 'offboarding'

export type ChecklistTask = {
  id: string
  title: string
  owner_role: string
  phase_key: string
  due_date: string | null
  critical: boolean
  status: string
  blocked_reason: string | null
  skip_reason: string | null
  done_at: string | null
  owner: { full_name: string } | null
}

export type Phase = { key: string; label: string; sort_order: number }

export const OWNER_ROLES = [
  // 0133: HR's lines go to the company's HR; the General Administrator (the secretary) has the equipment lines.
  { key: 'hr', label: 'HR' },
  { key: 'general_admin', label: 'General Administrator' },
  { key: 'it', label: 'IT' },
  { key: 'manager', label: 'Hiring Manager' },
  { key: 'employee', label: 'Employee' },
  { key: 'finance', label: 'Finance' },
] as const

export const PHASES_FOR: Record<ChecklistKind, string[]> = {
  onboarding: ['before_start', 'day_one', 'week_one', 'month_one'],
  offboarding: ['before_last_day', 'last_day', 'after_departure'],
}

/**
 * Why an open IT line has nobody (plan 073): the company has no IT owner,
 * which the Overview banner also says. Other roles keep their silence — a
 * finance line has no owner anywhere yet, and saying so on every line is noise.
 */
export function unownedNote(task: { owner_role: string; status: string; owner: { full_name: string } | null }): string | null {
  if (task.owner_role !== 'it' || task.owner || task.status === 'done' || task.status === 'skipped') return null
  return 'nobody — no IT person is set for this company'
}

export function ownerLabel(role: string): string {
  return OWNER_ROLES.find((o) => o.key === role)?.label ?? role
}

export type Progress = { closed: number; total: number; percent: number; criticalOpen: number }

const CLOSED = new Set(['done', 'skipped'])

export function progress(tasks: ChecklistTask[]): Progress {
  const total = tasks.length
  const closed = tasks.filter((t) => CLOSED.has(t.status)).length
  const criticalOpen = tasks.filter((t) => t.critical && !CLOSED.has(t.status)).length
  return { closed, total, percent: total ? Math.round((closed / total) * 100) : 0, criticalOpen }
}

export function groupByPhase<T extends { phase_key: string }>(phases: Phase[], tasks: T[]): (Phase & { tasks: T[] })[] {
  return [...phases]
    .sort((a, b) => a.sort_order - b.sort_order)
    .map((p) => ({ ...p, tasks: tasks.filter((t) => t.phase_key === p.key) }))
    .filter((p) => p.tasks.length > 0)
}

/** "3 days before the start", "On the last day" — a line's timing in words. */
export function whenLabel(phaseKey: string, offset: number, kind: ChecklistKind): string {
  const anchor = kind === 'onboarding' ? 'the start' : 'the last day'
  if (offset === 0) return phaseKey === 'day_one' || phaseKey === 'last_day' ? (kind === 'onboarding' ? 'On the first day' : 'On the last day') : `On ${anchor}`
  const n = Math.abs(offset)
  const days = `${n} ${n === 1 ? 'day' : 'days'}`
  return offset < 0 ? `${days} before ${anchor}` : `${days} after ${anchor}`
}

export type TemplateLineForm = {
  title: string
  description: string
  ownerRole: string
  phaseKey: string
  dueOffsetDays: number
  critical: boolean
  requiresEvidence: boolean
}

export function emptyTemplateLine(kind: ChecklistKind): TemplateLineForm {
  return {
    title: '',
    description: '',
    ownerRole: 'hr',
    phaseKey: PHASES_FOR[kind][0] as string,
    dueOffsetDays: -1,
    critical: false,
    requiresEvidence: false,
  }
}

export function lineInput(kind: ChecklistKind) {
  return z.object({
    title: z.string().trim().min(2, 'Enter what has to be done.').max(160),
    description: z.string().trim().max(500),
    ownerRole: z.enum(['hr', 'general_admin', 'it', 'manager', 'employee', 'finance']),
    phaseKey: z.string().refine((k) => PHASES_FOR[kind].includes(k), 'Choose when it is due.'),
    dueOffsetDays: z.number().int().min(-60, 'At most 60 days before.').max(120, 'At most 120 days after.'),
    critical: z.boolean(),
    requiresEvidence: z.boolean(),
  })
}

/** The id order after moving one line up (-1) or down (+1); unchanged at the edges. */
export function moved(ids: string[], id: string, direction: -1 | 1): string[] {
  const i = ids.indexOf(id)
  const j = i + direction
  if (i < 0 || j < 0 || j >= ids.length) return ids
  const next = [...ids]
  next[i] = ids[j] as string
  next[j] = ids[i] as string
  return next
}

export type QueueFilter = { companyId: string; ownerRole: string }

/** Plans in the company, and — when an owner is chosen — with something still open for that owner. */
export function filterPlans<T extends { company_id: string; plan_tasks: { owner_role: string; status: string }[] }>(plans: T[], f: QueueFilter): T[] {
  return plans.filter(
    (p) =>
      (!f.companyId || p.company_id === f.companyId) &&
      (!f.ownerRole || p.plan_tasks.some((t) => t.owner_role === f.ownerRole && !CLOSED.has(t.status))),
  )
}

export function messageForChecklist(error: { code?: string; message: string }): string {
  if (error.code === '42501') return `${error.message} Ask for the grant if this is your job.`
  if (/row-level security/i.test(error.message)) return 'You do not have permission to change this checklist.'
  return error.message
}

/**
 * The line under a person's name in a checklist queue.
 *
 * It carries the role because a queue keyed only on name, company and date
 * renders two different hires identically when they happen to share a name —
 * and picking the wrong one means onboarding, or handing a laptop to, the
 * wrong human.
 */
export type PlanSummary = {
  readonly companyName: string | null
  readonly jobTitle: string | null
  readonly startDate: string
  readonly endDate: string | null
  readonly closed: number
  readonly total: number
}

export function planMeta(plan: PlanSummary, kind: ChecklistKind): string {
  const leaving = kind === 'offboarding'
  const parts = [plan.companyName ?? '—']
  if (plan.jobTitle) parts.push(plan.jobTitle)
  parts.push(`${leaving ? 'last day' : 'starts'} ${plan.startDate}`)
  if (leaving && plan.endDate && plan.endDate !== plan.startDate) {
    parts.push(`employment ends ${plan.endDate}`)
  }
  parts.push(`${plan.closed}/${plan.total} done`)
  return parts.join(' · ')
}

/**
 * Clearing a closed checklist away (plan 066).
 *
 * task.md, on the ordinary shape of a life here: "employe, offboard, close,
 * open, rehire, remove from closed". Somebody leaves and comes back, and the
 * offboarding that closed behind them stays in the Closed section describing
 * a departure their return has undone. On a queue HR reads every week, that
 * is noise — so it goes.
 *
 * A checklist still running does not: it is somebody's open work, and the way
 * to stop it is to complete the plan or cancel the departure, both of which
 * say what happened. `delete_plan` (0085) refuses it too; this is the same
 * rule read ahead of the click, so the button explains itself rather than
 * waiting to refuse.
 */
export type ClearVerdict = { canClear: boolean; reason: string | null }

export function planClearable(plan: { status: string }, permitted: boolean): ClearVerdict {
  if (!permitted) return { canClear: false, reason: 'Clearing a checklist needs "Assign onboarding tasks" in this company.' }
  if (plan.status === 'in_progress') {
    return { canClear: false, reason: 'This checklist is still running. Complete it, or cancel the departure, first.' }
  }
  return { canClear: true, reason: null }
}

/** What the confirm step says, so the wording lives with the rule. */
export function clearConfirmation(name: string, kind: ChecklistKind, lines: number): string {
  const what = kind === 'offboarding' ? 'offboarding' : 'onboarding'
  const n = lines === 1 ? '1 line' : `${lines} lines`
  return `Clears ${name}'s ${what} and its ${n} out of the queue. Documents, handovers and IT requests it produced are kept. This cannot be undone.`
}
