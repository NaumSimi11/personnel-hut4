import { beforeEach, describe, expect, it, vi } from 'vitest'

const from = vi.hoisted(() => vi.fn())
vi.mock('@/lib/supabase', () => ({ supabase: { from } }))

import { ARCHIVED_COMPANIES_LIMIT, loadArchivedCompanyIds, withoutArchived } from './archivedCompanies'

/** A query builder that records the filters put on it. */
function fakeQuery() {
  const calls: unknown[][] = []
  const q = {
    calls,
    not(column: string, op: string, value: unknown) {
      calls.push(['not', column, op, value])
      return q
    },
    or(filters: string) {
      calls.push(['or', filters])
      return q
    },
  }
  return q
}

describe('withoutArchived', () => {
  it('leaves the query alone when no company is archived', () => {
    const q = fakeQuery()
    expect(withoutArchived(q, [])).toBe(q)
    expect(q.calls).toEqual([])
  })

  it('drops rows of the archived companies by company_id', () => {
    const q = fakeQuery()
    withoutArchived(q, ['c1', 'c2'])
    expect(q.calls).toEqual([['not', 'company_id', 'in', '(c1,c2)']])
  })

  it('filters on another column, such as an embedded plan', () => {
    const q = fakeQuery()
    withoutArchived(q, ['c1'], { column: 'plan.company_id' })
    expect(q.calls).toEqual([['not', 'plan.company_id', 'in', '(c1)']])
  })

  it('keeps holding-wide rows (no company) when asked', () => {
    const q = fakeQuery()
    withoutArchived(q, ['c1', 'c2'], { keepWithoutCompany: true })
    expect(q.calls).toEqual([['or', 'company_id.is.null,company_id.not.in.(c1,c2)']])
  })
})

describe('loadArchivedCompanyIds', () => {
  let seen: unknown[][]
  beforeEach(() => {
    seen = []
    from.mockReset()
  })

  function companies(result: { data: unknown; error: unknown }) {
    const q: Record<string, unknown> = {}
    for (const m of ['select', 'not', 'limit']) {
      q[m] = (...args: unknown[]) => {
        seen.push([m, ...args])
        return q
      }
    }
    q.then = (resolve: (v: unknown) => unknown) => resolve(result)
    return q
  }

  it('reads only the ids of archived companies, bounded', async () => {
    from.mockImplementation(() => companies({ data: [{ id: 'c1' }, { id: 'c2' }], error: null }))
    const res = await loadArchivedCompanyIds()
    expect(from).toHaveBeenCalledWith('companies')
    expect(seen).toContainEqual(['select', 'id'])
    expect(seen).toContainEqual(['not', 'archived_at', 'is', null])
    expect(seen).toContainEqual(['limit', ARCHIVED_COMPANIES_LIMIT])
    expect(res).toEqual({ ids: ['c1', 'c2'], error: null })
  })

  it('answers no ids and the error when the read fails', async () => {
    from.mockImplementation(() => companies({ data: null, error: { message: 'boom' } }))
    expect(await loadArchivedCompanyIds()).toEqual({ ids: [], error: { message: 'boom' } })
  })
})
