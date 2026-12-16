import { describe, expect, it } from 'vitest'
import { employmentActions, type ActionPeriod } from './employmentActions'

const TODAY = '2026-12-16'
const ALL = { editEmployment: true, startDeparture: true }

function period(over: Partial<ActionPeriod>): ActionPeriod {
  return { status: 'active', start_date: '2025-01-01', end_date: null, transferred_to_period_id: null, ...over }
}

describe('employmentActions — did not start is a closed record', () => {
  const dns = period({ status: 'did_not_start', start_date: '2026-12-10', end_date: '2026-12-10' })

  it('offers only Correct', () => {
    expect(employmentActions(dns, TODAY, ALL)).toEqual({
      correct: true,
      scheduleChange: false,
      transfer: false,
      confirmFirstDay: false,
      didNotStart: false,
      scheduleDeparture: false,
      cancelDeparture: false,
      markAsFormer: false,
    })
  })

  it('offers nothing without the right to edit employment', () => {
    const a = employmentActions(dns, TODAY, { editEmployment: false, startDeparture: true })
    expect(Object.values(a).some(Boolean)).toBe(false)
  })
})

describe('employmentActions — former', () => {
  it('offers only Correct', () => {
    const a = employmentActions(period({ status: 'former', end_date: '2026-01-31' }), TODAY, ALL)
    expect(a.correct).toBe(true)
    expect(a.scheduleChange || a.transfer || a.cancelDeparture || a.markAsFormer || a.scheduleDeparture).toBe(false)
  })
})

describe('employmentActions — Mark as former', () => {
  it('shows for an active, started period with a scheduled departure', () => {
    const a = employmentActions(period({ end_date: '2026-12-31' }), TODAY, ALL)
    expect(a.markAsFormer).toBe(true)
    expect(a.cancelDeparture).toBe(true)
  })

  it('shows on the start date itself', () => {
    expect(employmentActions(period({ start_date: TODAY, end_date: '2026-12-31' }), TODAY, ALL).markAsFormer).toBe(true)
  })

  it('is hidden for an active period that has not started yet', () => {
    expect(employmentActions(period({ start_date: '2027-01-05', end_date: '2027-02-01' }), TODAY, ALL).markAsFormer).toBe(false)
  })

  it('is hidden for a pre-start period, while Cancel departure stays', () => {
    const a = employmentActions(period({ status: 'pre_start', start_date: '2026-12-01', end_date: '2026-12-31' }), TODAY, ALL)
    expect(a.markAsFormer).toBe(false)
    expect(a.cancelDeparture).toBe(true)
  })

  it('is hidden with no departure scheduled', () => {
    const a = employmentActions(period({}), TODAY, ALL)
    expect(a.markAsFormer).toBe(false)
    expect(a.cancelDeparture).toBe(false)
    expect(a.scheduleDeparture).toBe(true)
  })

  it('is hidden for a transfer — the transfer closes the period', () => {
    const a = employmentActions(period({ end_date: '2026-12-31', transferred_to_period_id: 'p2' }), TODAY, ALL)
    expect(a.markAsFormer).toBe(false)
    expect(a.cancelDeparture).toBe(false)
    expect(a.transfer).toBe(false)
  })

  it('needs the departure capability', () => {
    const a = employmentActions(period({ end_date: '2026-12-31' }), TODAY, { editEmployment: true, startDeparture: false })
    expect(a.markAsFormer).toBe(false)
    expect(a.cancelDeparture).toBe(false)
  })
})

describe('employmentActions — live periods', () => {
  it('offers change and transfer to an editor of an active period', () => {
    const a = employmentActions(period({}), TODAY, ALL)
    expect(a.correct && a.scheduleChange && a.transfer).toBe(true)
  })

  it('offers Confirm first day for a pre-start period whose day has come', () => {
    expect(employmentActions(period({ status: 'pre_start', start_date: TODAY }), TODAY, ALL).confirmFirstDay).toBe(true)
    expect(employmentActions(period({ status: 'pre_start', start_date: '2027-01-05' }), TODAY, ALL).confirmFirstDay).toBe(false)
  })

  it('offers Did not start for pre-start and within a week of an active start', () => {
    expect(employmentActions(period({ status: 'pre_start', start_date: '2027-01-05' }), TODAY, ALL).didNotStart).toBe(true)
    expect(employmentActions(period({ start_date: '2026-12-12' }), TODAY, ALL).didNotStart).toBe(true)
    expect(employmentActions(period({ start_date: '2026-11-01' }), TODAY, ALL).didNotStart).toBe(false)
  })
})
