import { z } from 'zod'
import { JOB_STATUS_LABEL } from '@/lib/hiringTabs'

/**
 * Pure logic for the job workspace (plan 017): the five-step journey, the
 * job status lifecycle, screening questions, and the promotion state machine
 * as the UI sees it. The database enforces every transition (jobs RLS,
 * job_channels RLS, advance_promotion in migration 0012); this file decides
 * what to offer.
 */

// ------------------------------------------------------------------ journey

export type StepId = 'request' | 'job' | 'publish' | 'applications' | 'hire'

export const JOB_STEPS: { id: StepId; number: string; label: string }[] = [
  { id: 'request', number: '01', label: 'Hiring request' },
  { id: 'job', number: '02', label: 'Job ready' },
  { id: 'publish', number: '03', label: 'Published' },
  { id: 'applications', number: '04', label: 'Applications' },
  { id: 'hire', number: '05', label: 'Hired' },
]

export type ChannelLite = { channel_key: string; status: string; published_revision: number | null }

const PUBLISHED_STATUSES = new Set(['submitted', 'live', 'closing'])

/** A job that is open (or was) counts as published even before a channel is recorded. */
const PUBLISHED_JOB_STATUSES = new Set(['open', 'on_hold', 'filled', 'closed'])

export function isPublished(channel: ChannelLite): boolean {
  return PUBLISHED_STATUSES.has(channel.status)
}

/** The furthest step the job has reached; later evidence wins over earlier gaps. */
export function currentStep(input: {
  status: string
  channels: ChannelLite[]
  applications: number
  hired: number
}): StepId {
  if (input.hired > 0) return 'hire'
  if (input.applications > 0) return 'applications'
  if (input.channels.some(isPublished) || PUBLISHED_JOB_STATUSES.has(input.status)) return 'publish'
  if (input.status !== 'draft') return 'job'
  return 'request'
}

export function stepIndex(step: StepId): number {
  return JOB_STEPS.findIndex((s) => s.id === step)
}

// ------------------------------------------------------------ job lifecycle

/** The order the status picker lists them in: the job's life, start to end. */
const JOB_STATUS_ORDER = ['draft', 'ready', 'open', 'on_hold', 'filled', 'closed'] as const

export type JobStatusOption = { to: string; label: string; disabled: boolean }

/**
 * The job page's status picker (2026-10-08, HR: "move back to whatever, or
 * next"): every status but the current one, so a job can step back as well
 * as on — a filled job reopened for a second hire, a closed one revived.
 * Ready alone waits for a description, as it always has. The database's
 * stamps (opened_at, closed_at/by) follow whatever is picked.
 */
/**
 * Where a job can move by hand. Ready waits for a description; Filled waits
 * until every position is hired (B7) — the last hire fills the job itself (0090).
 */
export function jobStatusOptions(input: { status: string; hasDescription: boolean; hired?: number; headcount?: number }): JobStatusOption[] {
  const stillOpen = Math.max(0, (input.headcount ?? 0) - (input.hired ?? 0))
  return JOB_STATUS_ORDER.filter((s) => s !== input.status).map((s) => {
    const label = JOB_STATUS_LABEL[s] ?? s
    if (s === 'ready' && !input.hasDescription) return { to: s, label: `${label} (write the description first)`, disabled: true }
    if (s === 'filled' && stillOpen > 0) {
      return { to: s, label: `${label} (${stillOpen} of ${input.headcount} positions still open)`, disabled: true }
    }
    return { to: s, label, disabled: false }
  })
}

export { jobHeadcount } from '@/lib/headcount'

/** The line on a filled job: who is still waiting for an answer. */
export function filledNote(inPlay: number): string {
  if (inPlay === 0) return 'Filled. Nobody else is still in play.'
  return `Filled. ${inPlay} ${inPlay === 1 ? 'candidate is' : 'candidates are'} still in play.`
}

// ------------------------------------------------------ screening questions

export const QUESTION_KINDS = ['text', 'yes_no', 'choice'] as const

export const screeningQuestionsInput = z.array(
  z
    .object({
      id: z.string().min(1),
      prompt: z.string().trim().min(1, 'Every question needs a prompt.').max(300, 'Keep prompts under 300 characters.'),
      kind: z.enum(QUESTION_KINDS),
      required: z.boolean(),
      options: z.array(z.string().trim().min(1, 'Options cannot be empty.')).optional(),
    })
    .refine((q) => q.kind !== 'choice' || (q.options?.length ?? 0) >= 2, {
      message: 'Give a choice question at least two options.',
      path: ['options'],
    }),
)

export type ScreeningQuestion = z.infer<typeof screeningQuestionsInput>[number]

export function newQuestion(): ScreeningQuestion {
  return { id: crypto.randomUUID(), prompt: '', kind: 'text', required: true }
}

/**
 * Stored questions that do not match the schema are repaired item by item
 * rather than dropped, so an edit-and-save never silently erases them. A
 * value that is not a list at all is reported as lossy: the editor must
 * refuse to save over it.
 */
export function salvageQuestions(raw: unknown): { questions: ScreeningQuestion[]; lossy: boolean } {
  const strict = screeningQuestionsInput.safeParse(raw)
  if (strict.success) return { questions: strict.data, lossy: false }
  if (!Array.isArray(raw)) return { questions: [], lossy: true }
  const questions = raw.map((item): ScreeningQuestion => {
    const record = item && typeof item === 'object' ? (item as Record<string, unknown>) : {}
    const kind = QUESTION_KINDS.find((k) => k === record.kind) ?? 'text'
    const options = Array.isArray(record.options)
      ? record.options.filter((o): o is string => typeof o === 'string' && o.trim().length > 0)
      : undefined
    return {
      id: typeof record.id === 'string' && record.id ? record.id : crypto.randomUUID(),
      prompt: typeof record.prompt === 'string' ? record.prompt : '',
      kind,
      required: record.required === true,
      ...(options && { options }),
    }
  })
  return { questions, lossy: false }
}

// ---------------------------------------------------------------- promotion

export type PromotionAction = { to: string; label: string }

/**
 * Mirrors advance_promotion's transition table so the UI shows only what the
 * database would accept. `can` answers capability questions for the
 * promotion's company.
 */
export function promotionActions(
  promo: { status: string; drafted_by: string | null },
  personId: string | null,
  can: (capability: string) => boolean,
): PromotionAction[] {
  const actions: PromotionAction[] = []
  switch (promo.status) {
    case 'requested':
    case 'changes_requested':
      if (can('marketing.draft')) actions.push({ to: 'draft', label: 'Save draft' })
      break
    case 'draft':
      if (can('marketing.draft')) {
        actions.push({ to: 'draft', label: 'Save draft' }, { to: 'in_review', label: 'Submit for review' })
      }
      break
    case 'in_review':
      if (can('marketing.approve') && promo.drafted_by !== personId) {
        actions.push({ to: 'approved', label: 'Approve' }, { to: 'changes_requested', label: 'Request changes' })
      }
      break
    case 'approved':
      if (can('marketing.publish')) actions.push({ to: 'published', label: 'Record publication' })
      break
    default:
      break
  }
  return actions
}

/**
 * RLS refusals as sentences; the RPCs already speak in sentences and are
 * shown verbatim. A candidates write (`… policy for table "candidates"`) is
 * holding-wide, so it names the two capabilities that open it.
 */
/** A refused write on the job row itself (description, status, delete). */
export function friendlyJobsError(message: string): string {
  if (/row-level security/.test(message)) return 'This change needs jobs.edit in this company.'
  return message
}

/** The job row as the job page loads it; Setup and its editors read the same shape. */
export type JobDetail = {
  id: string
  title: string
  description: string | null
  description_revision: number
  screening_questions: unknown
  scorecard_criteria: unknown
  status: string
  company_id: string
  custom: Record<string, unknown> | null
  company: { name: string; short_code: string } | null
  hiring_manager_id: string | null
  hiring_manager: { full_name: string } | null
  skip_statuses: string[]
  request: {
    title: string
    headcount: number
    target_start_date: string | null
    hiring_manager: { full_name: string } | null
  } | null
}

export function friendlyRecruitmentError(message: string): string {
  if (/row-level security.*"candidates"/.test(message)) {
    return 'This needs the "Work the talent pool" capability, or "Record interview feedback" where the candidate applied.'
  }
  if (/row-level security/.test(message)) return 'You do not have permission for this action in this company.'
  return message
}
