/**
 * Hiring requests by status (2 Dec): one click-filter per status present, and
 * the status each row shows. An approved request follows its job once the job
 * is live or ended, so a request whose position closed reads "Job closed",
 * not "Approved".
 */

export const REQUEST_BUCKETS = [
  'submitted',
  'changes_requested',
  'approved',
  'open',
  'on_hold',
  'filled',
  'closed',
  'rejected',
  'cancelled',
] as const
export type RequestBucket = (typeof REQUEST_BUCKETS)[number]
export type RequestFilter = RequestBucket | 'all'

export const BUCKET_LABEL: Readonly<Record<RequestBucket, string>> = {
  submitted: 'Pending approval',
  changes_requested: 'Changes requested',
  approved: 'Approved',
  open: 'Job open',
  on_hold: 'On hold',
  filled: 'Filled',
  closed: 'Job closed',
  rejected: 'Rejected',
  cancelled: 'Cancelled',
}

const FOLLOWS_JOB: ReadonlySet<string> = new Set(['open', 'on_hold', 'filled', 'closed'])
const isBucket = (raw: unknown): raw is RequestBucket => typeof raw === 'string' && (REQUEST_BUCKETS as readonly string[]).includes(raw)

type RequestLite = { status: string; jobs: ReadonlyArray<{ status: string }> }

/** Where a request sits: its own status, or its job's once an approved request's job is live or ended. */
export function requestBucket(r: RequestLite): RequestBucket {
  const job = r.jobs[0]
  if (r.status === 'approved' && job && FOLLOWS_JOB.has(job.status) && isBucket(job.status)) return job.status
  return isBucket(r.status) ? r.status : 'approved'
}

export type FilterChip = { key: RequestFilter; label: string; count: number }

/** "All", then each status that has requests, in REQUEST_BUCKETS order. */
export function filterChips(rows: ReadonlyArray<RequestLite>): FilterChip[] {
  const counts = new Map<RequestBucket, number>()
  rows.forEach((r) => counts.set(requestBucket(r), (counts.get(requestBucket(r)) ?? 0) + 1))
  return [
    { key: 'all', label: 'All', count: rows.length },
    ...REQUEST_BUCKETS.filter((k) => counts.has(k)).map((k) => ({ key: k, label: BUCKET_LABEL[k], count: counts.get(k) ?? 0 })),
  ]
}

export function requestsIn<T extends RequestLite>(rows: ReadonlyArray<T>, filter: RequestFilter): T[] {
  return filter === 'all' ? [...rows] : rows.filter((r) => requestBucket(r) === filter)
}

/** ?status= onto a filter; anything unknown is All. */
export function statusFromQuery(raw: unknown): RequestFilter {
  const first = Array.isArray(raw) ? raw[0] : raw
  return isBucket(first) ? first : 'all'
}
