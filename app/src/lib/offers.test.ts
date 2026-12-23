import { describe, expect, it } from 'vitest'
import { OFFER_STAGES, offerActions, offerNextStep, offerStage, offerPayTerms, offerStartDate, offerStatusLabel, offerTermsInput, termsFromOffer, groupOfferTemplates } from './offers'

describe('offerTermsInput', () => {
  it('accepts salary, currency, pay basis, start date and employment type', () => {
    const parsed = offerTermsInput.safeParse({
      salary: '52000',
      currency: 'eur',
      payBasis: 'annual',
      startDate: '2026-11-02',
      employmentType: 'full_time',
      notes: ' Laptop provided ',
    })
    expect(parsed.success).toBe(true)
    if (parsed.success) {
      expect(parsed.data).toEqual({
        salary: 52000,
        currency: 'EUR',
        payBasis: 'annual',
        startDate: '2026-11-02',
        employmentType: 'full_time',
        notes: 'Laptop provided',
        bonus: '',
        benefits: '',
        conditions: '',
      })
    }
  })

  it('rejects a non-positive salary, a bad currency code and a missing start date', () => {
    const bad = offerTermsInput.safeParse({ salary: '0', currency: 'EUR', payBasis: 'annual', startDate: '2026-11-02', employmentType: 'full_time', notes: '' })
    expect(bad.success).toBe(false)
    if (!bad.success) expect(bad.error.issues[0]?.message).toBe('Enter the salary amount.')
    expect(offerTermsInput.safeParse({ salary: '1', currency: 'euros', payBasis: 'annual', startDate: '2026-11-02', employmentType: 'full_time', notes: '' }).success).toBe(false)
    expect(offerTermsInput.safeParse({ salary: '1', currency: 'EUR', payBasis: 'annual', startDate: '', employmentType: 'full_time', notes: '' }).success).toBe(false)
  })
})

describe('termsFromOffer', () => {
  it('maps stored terms back to the form, tolerating missing keys', () => {
    expect(termsFromOffer({ salary: 52000, currency: 'EUR', pay_basis: 'annual', start_date: '2026-11-02' })).toEqual({
      salary: '52000',
      currency: 'EUR',
      payBasis: 'annual',
      startDate: '2026-11-02',
      employmentType: 'full_time',
      notes: '',
      bonus: '',
      benefits: '',
      conditions: '',
    })
    expect(termsFromOffer(null).salary).toBe('')
  })
})

describe('offerActions', () => {
  const me = 'p-me'
  const can = (caps: string[]) => (cap: string) => caps.includes(cap)

  it('lets a reviewer submit a draft', () => {
    expect(offerActions({ status: 'draft', created_by: me }, me, can(['candidates.review']))).toEqual([
      { to: 'in_approval', label: 'Submit for approval' },
      { to: 'withdrawn', label: 'Withdraw offer' },
    ])
  })

  it('lets whoever holds offer.approve approve, including the person who drafted it', () => {
    // The holding decided one person may carry an offer the whole way. Who
    // approved is still recorded on the offer, so author-approved-their-own is
    // visible in the record rather than prevented.
    expect(offerActions({ status: 'in_approval', created_by: me }, me, can(['offer.approve']))).toEqual([
      { to: 'approved', label: 'Approve' },
      { to: 'draft', label: 'Send back' },
    ])
    expect(offerActions({ status: 'in_approval', created_by: 'other' }, me, can(['offer.approve']))).toEqual([
      { to: 'approved', label: 'Approve' },
      { to: 'draft', label: 'Send back' },
    ])
  })

  it('still offers nothing but a withdrawal to someone who cannot approve', () => {
    // Approving takes offer.approve; candidates.review alone is not enough.
    expect(offerActions({ status: 'in_approval', created_by: me }, me, can(['candidates.review']))).toEqual([
      { to: 'withdrawn', label: 'Withdraw offer' },
    ])
  })

  it('walks approved → extended → accepted / declined; once extended only the candidate\'s answer is left', () => {
    expect(offerActions({ status: 'approved', created_by: me }, me, can(['candidates.review']), 'Marija')).toEqual([
      { to: 'extended', label: 'Send offer to Marija' },
      { to: 'accepted', label: 'Marija already agreed' },
      { to: 'withdrawn', label: 'Withdraw offer' },
    ])
    expect(offerActions({ status: 'extended', created_by: me }, me, can(['candidates.review']))).toEqual([
      { to: 'accepted', label: 'Candidate accepted' },
      { to: 'declined', label: 'Candidate declined' },
    ])
    expect(offerActions({ status: 'accepted', created_by: me }, me, can(['candidates.review']))).toEqual([])
  })

  it('records an offer agreed in person straight from approved, only for a reviewer', () => {
    expect(offerActions({ status: 'approved', created_by: me }, me, can(['candidates.review'])).map((a) => a.label)).toContain(
      'The candidate already agreed',
    )
    expect(offerActions({ status: 'approved', created_by: me }, me, can([]))).toEqual([])
  })
})

describe('OFFER_STAGES', () => {
  it('names the chain an offer walks, in order', () => {
    expect(OFFER_STAGES.map((s) => s.id)).toEqual([
      'draft',
      'in_approval',
      'approved',
      'extended',
      'accepted',
    ])
  })

  it('numbers them so the card reads like the job strip', () => {
    expect(OFFER_STAGES.map((s) => s.number)).toEqual(['01', '02', '03', '04', '05'])
  })

  it('labels them in words, not database keys', () => {
    expect(OFFER_STAGES.map((s) => s.label)).toEqual([
      'Drafted',
      'In approval',
      'Approved',
      'Sent',
      'Accepted',
    ])
  })
})

describe('offerStage', () => {
  it('places a live offer on the chain', () => {
    expect(offerStage('draft')).toBe('draft')
    expect(offerStage('in_approval')).toBe('in_approval')
    expect(offerStage('approved')).toBe('approved')
    expect(offerStage('extended')).toBe('extended')
    expect(offerStage('accepted')).toBe('accepted')
  })

  it('shows no chain for an offer that ended off it', () => {
    // Withdrawn and declined leave the chain rather than finish it, and the
    // card already states which; drawing a half-lit strip would only mislead.
    expect(offerStage('withdrawn')).toBeNull()
    expect(offerStage('declined')).toBeNull()
  })

  it('shows no chain for a status it does not recognise', () => {
    expect(offerStage('something_new')).toBeNull()
  })
})

describe('offerStartDate', () => {
  it('reads the agreed start date from stored terms', () => {
    expect(offerStartDate({ salary: 42000, currency: 'EUR', start_date: '2026-12-30' })).toBe('2026-12-30')
  })

  it('gives nothing for missing, blank or malformed terms', () => {
    expect(offerStartDate(null)).toBeUndefined()
    expect(offerStartDate({})).toBeUndefined()
    expect(offerStartDate({ start_date: '' })).toBeUndefined()
    expect(offerStartDate({ start_date: 'next week' })).toBeUndefined()
    expect(offerStartDate('2026-12-30')).toBeUndefined()
  })
})

describe('offerNextStep', () => {
  it('names the one move to highlight for each open status', () => {
    expect(offerNextStep('draft')).toBe('in_approval')
    expect(offerNextStep('in_approval')).toBe('approved')
    expect(offerNextStep('approved')).toBe('extended')
    expect(offerNextStep('extended')).toBe('accepted')
  })

  it('highlights nothing once the offer is answered or closed', () => {
    for (const status of ['accepted', 'declined', 'withdrawn', 'something_new']) {
      expect(offerNextStep(status)).toBeNull()
    }
  })

  it('leaves one primary action at most, and none for someone who cannot take the step', () => {
    const can = (caps: string[]) => (cap: string) => caps.includes(cap)
    const primaries = (status: string, caps: string[]) =>
      offerActions({ status, created_by: 'p' }, 'p', can(caps)).filter((a) => a.to === offerNextStep(status))
    expect(primaries('draft', ['candidates.review']).map((a) => a.label)).toEqual(['Submit for approval'])
    expect(primaries('in_approval', ['candidates.review', 'offer.approve']).map((a) => a.label)).toEqual(['Approve'])
    expect(primaries('in_approval', ['candidates.review'])).toEqual([])
    expect(primaries('approved', ['candidates.review']).map((a) => a.label)).toEqual(['Send offer to the candidate'])
    expect(primaries('extended', ['candidates.review']).map((a) => a.label)).toEqual(['Candidate accepted'])
  })
})

describe('offer words without jargon', () => {
  it('calls an extended offer "sent"', () => {
    expect(offerStatusLabel('extended')).toBe('sent')
    expect(offerStatusLabel('in_approval')).toBe('in approval')
    expect(OFFER_STAGES.find((s) => s.id === 'extended')?.label).toBe('Sent')
  })
})

describe('offerPayTerms — the agreed pay an accepted offer carries into the hire', () => {
  it('reads salary, currency, pay basis and employment type from stored terms', () => {
    expect(offerPayTerms({ salary: 45000, currency: 'MKD', pay_basis: 'monthly', employment_type: 'full_time', start_date: '2027-01-04' })).toEqual({
      salary: 45000, currency: 'MKD', payBasis: 'monthly', employmentType: 'full_time',
    })
  })
  it('gives nothing for terms without a usable salary', () => {
    expect(offerPayTerms({})).toBeUndefined()
    expect(offerPayTerms(null)).toBeUndefined()
    expect(offerPayTerms({ salary: 0, currency: 'MKD' })).toBeUndefined()
  })
})

describe('groupOfferTemplates', () => {
  it("puts the company's own templates first and keeps the shared ones apart, each by name", () => {
    const t = (id: string, name: string, company_id: string | null) => ({ id, name, company_id })
    const groups = groupOfferTemplates(
      [t('1', 'Standard', null), t('2', 'Memo', 'hut4'), t('3', 'Other co', 'synami'), t('4', 'Contractor', 'hut4')],
      'hut4',
    )
    expect(groups.company.map((x) => x.name)).toEqual(['Contractor', 'Memo'])
    expect(groups.shared.map((x) => x.name)).toEqual(['Standard'])
  })

  it('has no company group when the company has none of its own', () => {
    expect(groupOfferTemplates([{ id: '1', name: 'Standard', company_id: null }], 'hut4').company).toEqual([])
  })
})
