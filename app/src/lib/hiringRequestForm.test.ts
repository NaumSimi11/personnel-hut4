import { describe, expect, it } from 'vitest'
import { defaultRequestCompany, noDepartmentsHint, requestFormInput, requestableCompanies } from './hiringRequestForm'

const COMPANY = '10000000-0000-4000-8000-00000000000a'
const DEPT = 'e0000000-0000-4000-8000-00000000000a'
const HM = '20000000-0000-4000-8000-000000000001'

const base = {
  companyId: COMPANY,
  title: 'Backend developer',
  reason: '',
  headcount: 1,
  targetStartDate: '',
  hiringManagerId: HM,
  departmentId: DEPT,
  locationName: '',
  employmentTypeKey: '',
}

describe('requestFormInput (decision D15)', () => {
  it('accepts a request with a department and a hiring manager, location and type optional', () => {
    expect(requestFormInput.safeParse(base).success).toBe(true)
    const full = requestFormInput.safeParse({ ...base, locationName: '  Struga  ', employmentTypeKey: 'full_time' })
    expect(full.success && full.data.locationName).toBe('Struga')
  })

  it('takes the location typed in: where the position is based (HR, 26 Nov)', () => {
    const r = requestFormInput.safeParse({ ...base, locationName: 'Vilnius,   Lithuania' })
    expect(r.success && r.data.locationName).toBe('Vilnius, Lithuania')
    expect(requestFormInput.safeParse({ ...base, locationName: 'S' }).success).toBe(false)
  })

  it('requires the department', () => {
    const r = requestFormInput.safeParse({ ...base, departmentId: '' })
    expect(r.success ? '' : r.error.issues[0]?.message).toBe('Choose the department this hire is for.')
  })

  it('requires the hiring manager', () => {
    const r = requestFormInput.safeParse({ ...base, hiringManagerId: '' })
    expect(r.success ? '' : r.error.issues[0]?.message).toBe('Choose the hiring manager for this hire.')
  })

  it('still checks the title and headcount', () => {
    expect(requestFormInput.safeParse({ ...base, headcount: 0 }).success).toBe(false)
  })
})

describe('requestableCompanies / defaultRequestCompany / noDepartmentsHint', () => {
  const holding = { id: 'h', name: 'E2E Holding' }
  const snowball = { id: 's', name: 'Snowball' }
  const other = { id: 'o', name: 'Other' }
  const onlySnowball = (companyId: string, cap: string) => companyId === 's' && cap === 'jobs.request'

  it('lists only companies where the person may request a hire', () => {
    expect(requestableCompanies([holding, snowball, other], onlySnowball)).toEqual([snowball])
  })

  it('counts jobs.edit and jobs.approve as well, like the database insert rule', () => {
    const can = (companyId: string, cap: string) =>
      (companyId === 'h' && cap === 'jobs.edit') || (companyId === 'o' && cap === 'jobs.approve')
    expect(requestableCompanies([holding, snowball, other], can)).toEqual([holding, other])
  })

  it('defaults to the first company where they may request, never one they cannot', () => {
    expect(defaultRequestCompany([snowball, other])).toBe('s')
    expect(defaultRequestCompany([])).toBe('')
  })

  it('names the company when it has no departments', () => {
    expect(noDepartmentsHint('E2E Holding')).toBe(
      'E2E Holding has no departments yet — pick another company or ask an admin to add one.',
    )
  })
})
