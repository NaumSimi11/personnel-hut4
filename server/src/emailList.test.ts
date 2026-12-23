import { describe, expect, it } from 'vitest'
import { emailListProblem, MAX_INBOX_ADDRESSES, normaliseEmailList, splitEmailList } from '../../shared/emailList.js'

describe('splitEmailList (16 Dec: an inbox is a list of people)', () => {
  it('splits on commas, semicolons and new lines; trims, lower-cases and drops repeats', () => {
    expect(splitEmailList(' HR@a.test; ana@a.test,\nhr@a.test\r\n  bo@a.test , ')).toEqual(['hr@a.test', 'ana@a.test', 'bo@a.test'])
  })
  it('an old single address is a one-item list', () => {
    expect(splitEmailList('hr@a.test')).toEqual(['hr@a.test'])
  })
  it('nothing is an empty list', () => {
    expect(splitEmailList(null)).toEqual([])
    expect(splitEmailList(undefined)).toEqual([])
    expect(splitEmailList(' ,; \n')).toEqual([])
  })
})

describe('normaliseEmailList', () => {
  it('stores the list comma-separated, or null when empty', () => {
    expect(normaliseEmailList('B@a.test;a@a.test')).toBe('b@a.test, a@a.test')
    expect(normaliseEmailList('  ')).toBeNull()
  })
})

describe('emailListProblem', () => {
  it('accepts an empty field and a list of good addresses', () => {
    expect(emailListProblem('')).toBeNull()
    expect(emailListProblem('hr@a.test, ana@a.test')).toBeNull()
  })
  it('names the address that is not one', () => {
    expect(emailListProblem('hr@a.test, ana.a.test')).toBe('“ana.a.test” is not an email address.')
  })
  it('caps the list', () => {
    const many = Array.from({ length: MAX_INBOX_ADDRESSES + 1 }, (_, i) => `p${i}@a.test`).join(',')
    expect(emailListProblem(many)).toBe(`At most ${MAX_INBOX_ADDRESSES} addresses — this has ${MAX_INBOX_ADDRESSES + 1}.`)
    expect(MAX_INBOX_ADDRESSES).toBe(10)
  })
})
