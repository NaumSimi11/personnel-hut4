import { describe, expect, it } from 'vitest'
import { arrivalId } from './arrival'

const ID = '3f2b8c1e-6a4d-4e2f-9b1a-0c5d7e8f9a10'

describe('arrivalId — the item an emailed link asked to open', () => {
  it('reads the id from the named query key', () => {
    expect(arrivalId({ tab: 'approvals', task: ID }, 'task')).toBe(ID)
  })
  it('takes the first of a repeated key', () => {
    expect(arrivalId({ request: [ID, 'other'] }, 'request')).toBe(ID)
  })
  it('is null when the key is missing or empty', () => {
    expect(arrivalId({ tab: 'approvals' }, 'task')).toBeNull()
    expect(arrivalId({ task: '' }, 'task')).toBeNull()
    expect(arrivalId({ task: null }, 'task')).toBeNull()
  })
  it('refuses anything that is not an id, so it never reaches a selector', () => {
    expect(arrivalId({ task: '"] , body' }, 'task')).toBeNull()
    expect(arrivalId({ task: 'abc' }, 'task')).toBeNull()
  })
  it('accepts an id in capitals and returns it in lower case', () => {
    expect(arrivalId({ task: ID.toUpperCase() }, 'task')).toBe(ID)
  })
})
