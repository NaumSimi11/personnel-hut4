import { describe, expect, it } from 'vitest'
import { friendlyDeleteError, jobDeletable, mayDeleteHiringRequests, requestDeletable } from './hiringDelete'

describe('jobDeletable', () => {
  it('allows a job nobody has applied to', () => {
    expect(jobDeletable({ applications: 0 }, true)).toEqual({ canDelete: true, reason: null })
  })

  it('refuses a job with applications, and counts them in the reason', () => {
    expect(jobDeletable({ applications: 1 }, true).reason).toContain('1 application came in')
    expect(jobDeletable({ applications: 4 }, true).reason).toContain('4 applications came in')
    expect(jobDeletable({ applications: 1 }, true).canDelete).toBe(false)
  })

  it('refuses when the count could not be read — an unknown count is not a zero (plan 056)', () => {
    expect(jobDeletable({ applications: 0 }, true, false)).toEqual({
      canDelete: false,
      reason: 'You cannot see the applications for this company, so this job cannot be deleted from here.',
    })
  })

  it('refuses without the capability, whatever the count', () => {
    expect(jobDeletable({ applications: 0 }, false)).toEqual({
      canDelete: false,
      reason: 'You do not have permission to delete this.',
    })
  })
})

describe('requestDeletable', () => {
  // 30 Nov: only a request that ended — cancelled or rejected — may go, and only
  // for HR (jobs.edit) or an admin; a requester cancels, never deletes.
  it.each(['cancelled', 'rejected'])('allows a %s request that never became a job', (status) => {
    expect(requestDeletable({ hasJob: false, status }, true)).toEqual({ canDelete: true, reason: null })
  })

  it.each(['draft', 'submitted', 'changes_requested', 'approved', 'on_hold', 'filled'])(
    'refuses a %s request — cancel or reject it first',
    (status) => {
      const verdict = requestDeletable({ hasJob: false, status }, true)
      expect(verdict.canDelete).toBe(false)
      expect(verdict.reason).toBe('Only a cancelled or rejected request can be deleted. Cancel it first.')
    },
  )

  it('refuses a request a job was opened from, and says which way round to do it', () => {
    const verdict = requestDeletable({ hasJob: true, status: 'cancelled' }, true)
    expect(verdict.canDelete).toBe(false)
    expect(verdict.reason).toContain('Delete the job first')
  })

  it('refuses without the capability, whatever the status', () => {
    expect(requestDeletable({ hasJob: false, status: 'cancelled' }, false)).toEqual({
      canDelete: false,
      reason: 'Only HR can delete a hiring request.',
    })
  })
})

describe('mayDeleteHiringRequests', () => {
  it('is HR’s right (jobs.edit), not a requester’s or an approver’s', () => {
    expect(mayDeleteHiringRequests((c) => c === 'jobs.edit')).toBe(true)
    expect(mayDeleteHiringRequests((c) => c === 'jobs.request')).toBe(false)
    expect(mayDeleteHiringRequests((c) => c === 'jobs.approve')).toBe(false)
  })
})

describe('friendlyDeleteError', () => {
  it('turns the foreign-key refusal into something a person can act on', () => {
    expect(friendlyDeleteError('update or delete on table "jobs" violates foreign key constraint')).toContain(
      'Something is already attached',
    )
  })

  it('names the permission problem for an RLS refusal', () => {
    expect(friendlyDeleteError('new row violates row-level security policy')).toBe(
      'You do not have permission to delete this.',
    )
  })

  it('passes anything else through unchanged', () => {
    expect(friendlyDeleteError('connection reset')).toBe('connection reset')
  })
})
