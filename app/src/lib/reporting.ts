import { z } from 'zod'
import { STAGES, STAGE_LABEL } from '@/lib/stageStatuses'

/**
 * Recruitment reporting (plan 021): the shape the recruitment_report RPC
 * returns, validated at the boundary, plus the small pure helpers the page
 * needs. The database does the counting; this file only presents it.
 */

/**
 * The funnel columns: Zoho's four stages, then what no longer counts as
 * progress: `rejected` and `withdrew` count by status outcome, `closed` the
 * open applications a closed job marked (recruitment_report, 0096). Every
 * application lands in exactly one of them.
 */
export const STAGE_ORDER = [...STAGES, 'rejected', 'withdrew', 'closed'] as const
export type Stage = (typeof STAGE_ORDER)[number]

export const STAGE_HEADER: Record<Stage, string> = { ...STAGE_LABEL, rejected: 'Rejected', withdrew: 'Withdrawn', closed: 'Closed' }

const count = z.number().int().nonnegative().catch(0)

const stageCounts = z.object(
  Object.fromEntries(STAGE_ORDER.map((s) => [s, count])) as Record<Stage, typeof count>,
)

const report = z.object({
  company_id: z.string(),
  from: z.string(),
  to: z.string(),
  kpis: z.object({
    open_roles: count,
    active_candidates: count,
    received: count,
    hires: count,
    median_days_to_hire: z.number().nullable().catch(null),
    avg_days_to_hire: z.number().nullable().catch(null),
  }),
  funnel: z.array(
    z.object({
      job_id: z.string(),
      title: z.string(),
      status: z.string(),
      received: count,
      stages: stageCounts,
      hired: count,
    }),
  ),
  sources: z.array(z.object({ source: z.string(), received: count, interviewed: count, hired: count })),
  // not_responding arrived with 0069 (plan 054); `count` reads an older report's absence as 0.
  attention: z.object({ overdue_next_actions: count, unassigned: count, stale: count, not_responding: count }),
})

export type RecruitmentReport = z.infer<typeof report>

export function parseReport(raw: unknown): RecruitmentReport {
  return report.parse(raw)
}

export function conversion(part: number, whole: number): string {
  if (!whole) return '—'
  return `${Math.round((part / whole) * 100)}%`
}

function isoDate(d: Date): string {
  return d.toISOString().slice(0, 10)
}

/** The last 90 days, ending today. */
export function defaultRange(today = new Date()): { from: string; to: string } {
  const from = new Date(today)
  from.setUTCDate(from.getUTCDate() - 90)
  return { from: isoDate(from), to: isoDate(today) }
}

export function csvCell(value: string | number): string {
  let text = String(value)
  // A leading = + - @ (or tab/CR) would be executed as a formula by Excel
  // and LibreOffice; a leading apostrophe makes it plain text.
  if (/^[=+\-@\t\r]/.test(text)) text = `'${text}`
  return /[",\n']/.test(text) ? `"${text.replace(/"/g, '""')}"` : text
}

export function funnelCsv(data: RecruitmentReport): string {
  const header = ['Job', 'Status', 'Received', ...STAGE_ORDER.map((s) => STAGE_HEADER[s])]
  const rows = data.funnel.map((f) => [f.title, f.status, f.received, ...STAGE_ORDER.map((s) => f.stages[s])])
  return [header, ...rows].map((r) => r.map(csvCell).join(',')).join('\n')
}
