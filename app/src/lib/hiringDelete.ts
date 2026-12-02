/**
 * Whether a hiring request or a job may be deleted from the company page
 * (task.md: "company - hiring. we need to be able to delete").
 *
 * The database already refuses the dangerous cases — `applications.job_id` and
 * `jobs.hiring_request_id` are both NO ACTION, so a job with applicants and a
 * request that became a job cannot be deleted however hard anyone tries. These
 * rules only let the page say so *before* the click, instead of turning a
 * foreign-key error into a shrug. `friendlyDeleteError` is the backstop for the
 * race where the last applicant arrives between the page load and the click.
 */

export type DeleteVerdict = { canDelete: boolean; reason: string | null }

const ALLOWED: DeleteVerdict = { canDelete: true, reason: null }
const NOT_ALLOWED = 'You do not have permission to delete this.'

/**
 * A job goes only while nothing has been received against it.
 *
 * `countVisible` (plan 056) is whether the caller could see the applications
 * at all: the count comes from PostgREST under the viewer's own RLS, so
 * somebody without `candidates.view` in that company reads zero for every job
 * and would be told nothing was ever received. An unknown count is not a
 * zero, so the button stays off and says why.
 */
export function jobDeletable(job: { applications: number }, permitted: boolean, countVisible = true): DeleteVerdict {
  if (!permitted) return { canDelete: false, reason: NOT_ALLOWED }
  if (!countVisible) {
    return {
      canDelete: false,
      reason: 'You cannot see the applications for this company, so this job cannot be deleted from here.',
    }
  }
  if (job.applications > 0) {
    const n = job.applications
    return {
      canDelete: false,
      reason: `${n} application${n === 1 ? '' : 's'} came in for this job, so it cannot be deleted. Close it instead.`,
    }
  }
  return ALLOWED
}

/** Statuses a request has ended in — the only ones that may be deleted (30 Nov). */
const ENDED_STATUSES: ReadonlySet<string> = new Set(['cancelled', 'rejected'])

/**
 * Deleting a hiring request is HR's right (`jobs.edit`; admins hold every
 * capability). A requester cancels, an approver rejects — neither deletes.
 * Mirrors the `delete` policy in migration 0136.
 */
export function mayDeleteHiringRequests(can: (capability: string) => boolean): boolean {
  return can('jobs.edit')
}

/** A request goes only once it ended (cancelled or rejected) and no job came of it. */
export function requestDeletable(request: { jobStatus: string | null; status: string }, permitted: boolean): DeleteVerdict {
  if (!permitted) return { canDelete: false, reason: 'Only HR can delete a hiring request.' }
  // 2 Dec: a closed job goes with its request (delete_closed_job, 0141).
  if (request.jobStatus === 'filled') {
    return { canDelete: false, reason: 'Someone was hired through its job, so it stays as their record.' }
  }
  if (request.jobStatus && request.jobStatus !== 'closed') {
    return { canDelete: false, reason: 'Its job is still active. Close the job first; then the request and its job can be deleted together.' }
  }
  if (!ENDED_STATUSES.has(request.status)) {
    return { canDelete: false, reason: 'Only a cancelled or rejected request can be deleted. Cancel it first.' }
  }
  return ALLOWED
}

/** A foreign-key refusal in words the page can show; anything else is passed through. */
export function friendlyDeleteError(message: string): string {
  if (/foreign key|violates foreign key constraint/i.test(message)) {
    return 'Something is already attached to this, so it cannot be deleted. Reload the page to see what changed.'
  }
  if (/row-level security/i.test(message)) return NOT_ALLOWED
  return message
}

export type JobPageDelete = DeleteVerdict & { withCandidates: boolean }

/**
 * The job page's Delete job (0141): an empty job goes as before; a closed
 * job goes with its candidates' applications (delete_closed_job), unless
 * someone was hired through it; a job still being worked is closed first.
 */
export function jobPageDelete(job: { status: string; applications: number; hired: number }): JobPageDelete {
  if (job.applications === 0) return { canDelete: true, withCandidates: false, reason: null }
  if (job.hired > 0) return { canDelete: false, withCandidates: true, reason: 'Someone was hired through this job, so it stays as their record.' }
  if (job.status !== 'closed') {
    return { canDelete: false, withCandidates: true, reason: 'Close the job first; a closed job can be deleted with its candidates.' }
  }
  return { canDelete: true, withCandidates: true, reason: null }
}
