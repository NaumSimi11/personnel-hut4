import { describe, expect, it } from 'vitest'
import { compensationActions } from './compensation'
import { handoverActions, type Handover } from './equipment'
import { leaveActions } from './leave'
import { payrollActions } from './payroll'
import { promotionActions } from './jobWorkspace'

// 0143, 2 Dec: the platform admin can do everything, their own items included.
const all = () => true

describe('the platform admin', () => {
  it('decides their own compensation proposal', () => {
    expect(compensationActions({ status: 'proposed', proposed_by: 'me' }, 'me', all)).toEqual([])
    expect(compensationActions({ status: 'proposed', proposed_by: 'me' }, 'me', all, true).map((a) => a.to)).toEqual(['approved', 'rejected'])
  })
  it('approves a payroll period they prepared', () => {
    const period = { status: 'in_review', prepared_by: 'me' }
    expect(payrollActions(period, 'me', all).some((a) => a.key === 'approve')).toBe(false)
    expect(payrollActions(period, 'me', all, true).some((a) => a.key === 'approve')).toBe(true)
  })
  it('reviews promotion copy they drafted', () => {
    const promo = { status: 'in_review', drafted_by: 'me' }
    expect(promotionActions(promo, 'me', all).length).toBe(0)
    expect(promotionActions(promo, 'me', all, true).length).toBeGreaterThan(0)
  })
  it('decides their own leave', () => {
    const request = { status: 'pending', person_id: 'me', start_date: '2027-01-10', end_date: '2027-01-11', cancellation_requested_at: null, cancellation_declined_at: null } as Parameters<typeof leaveActions>[0]
    const keys = (isAdmin: boolean) => leaveActions(request, { personId: 'me', canApprove: true, isAdmin }, '2027-01-01').map((a) => a.key)
    expect(keys(false)).not.toContain('approve')
    expect(keys(true)).toContain('approve')
  })
  it('signs, declines or withdraws a handover between two other people', () => {
    const h = { status: 'awaiting', counterparty_id: 'b', started_by: 'a', from_person_id: 'a' } as unknown as Handover
    expect(handoverActions(h, 'admin')).toEqual([])
    expect(handoverActions(h, 'admin', true).map((a) => a.key)).toEqual(['accept', 'decline', 'cancel'])
  })
})
