import { describe, expect, it } from 'vitest'
import { filterChips, requestBucket, requestsIn, statusFromQuery } from './requestFilters'

const req = (status: string, job?: string) => ({ status, jobs: job ? [{ id: 'j', status: job }] : [] })

describe('requestBucket', () => {
  it('a request not yet approved is its own status', () => {
    expect(requestBucket(req('submitted'))).toBe('submitted')
    expect(requestBucket(req('cancelled', 'closed'))).toBe('cancelled')
  })
  it('an approved request follows its job once the job is live or ended', () => {
    expect(requestBucket(req('approved'))).toBe('approved')
    expect(requestBucket(req('approved', 'ready'))).toBe('approved')
    expect(requestBucket(req('approved', 'open'))).toBe('open')
    expect(requestBucket(req('approved', 'closed'))).toBe('closed')
    expect(requestBucket(req('approved', 'filled'))).toBe('filled')
  })
})

describe('filterChips', () => {
  it('All first, then only the statuses present, in a fixed order, with counts', () => {
    const rows = [req('approved', 'closed'), req('submitted'), req('approved', 'closed'), req('approved', 'open')]
    expect(filterChips(rows)).toEqual([
      { key: 'all', label: 'All', count: 4 },
      { key: 'submitted', label: 'Pending approval', count: 1 },
      { key: 'open', label: 'Job open', count: 1 },
      { key: 'closed', label: 'Job closed', count: 2 },
    ])
  })
})

describe('requestsIn', () => {
  it('keeps the rows of the chosen status; all keeps every row', () => {
    const rows = [req('approved', 'closed'), req('submitted')]
    expect(requestsIn(rows, 'closed')).toEqual([rows[0]])
    expect(requestsIn(rows, 'all')).toEqual(rows)
  })
})

describe('statusFromQuery', () => {
  it('a known status, else all', () => {
    expect(statusFromQuery('closed')).toBe('closed')
    expect(statusFromQuery(['open'])).toBe('open')
    expect(statusFromQuery('nonsense')).toBe('all')
    expect(statusFromQuery(undefined)).toBe('all')
  })
})
