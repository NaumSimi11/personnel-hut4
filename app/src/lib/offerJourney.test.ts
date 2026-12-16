import { describe, expect, it } from 'vitest'
import { firstNameOf, mayConfirmHire, offerJourneyStep, offerSentNotice, showSubStatus } from './offerJourney'

describe('offerJourneyStep — the Next action card once an offer is in play (walkthrough, 16 Dec)', () => {
  it('no offer yet: draft it, and the primary button opens the draft form', () => {
    expect(offerJourneyStep(null, 'Marija')).toEqual({ title: 'Draft the offer', label: 'Draft offer', action: 'draft' })
  })

  it('a draft goes for approval', () => {
    expect(offerJourneyStep({ status: 'draft', waitingOn: null }, 'Marija')).toEqual({
      title: 'Submit the offer for approval', label: 'Submit for approval', action: 'submit',
    })
  })

  it('in approval: says who it waits for and offers no button', () => {
    expect(offerJourneyStep({ status: 'in_approval', waitingOn: 'Ana Petrova' }, 'Marija')).toEqual({
      title: 'Waiting for Ana Petrova to approve', label: null, action: null,
    })
    expect(offerJourneyStep({ status: 'in_approval', waitingOn: null }, 'Marija').title).toBe('Waiting for the approver to approve')
  })

  it('approved: send it to the candidate by first name', () => {
    expect(offerJourneyStep({ status: 'approved', waitingOn: null }, 'Marija')).toEqual({
      title: 'Send the offer to Marija', label: 'Send offer to Marija', action: 'send',
    })
  })

  it('sent: record the answer', () => {
    expect(offerJourneyStep({ status: 'extended', waitingOn: null }, 'Marija')).toEqual({
      title: "Record Marija's answer", label: 'Record answer', action: 'answer',
    })
  })

  it('accepted: confirm the hire', () => {
    expect(offerJourneyStep({ status: 'accepted', waitingOn: null }, 'Marija')).toEqual({
      title: 'Confirm the hire', label: 'Confirm hire', action: 'confirm',
    })
  })
})

describe('mayConfirmHire', () => {
  it('only once the live offer is accepted', () => {
    expect(mayConfirmHire('accepted')).toBe(true)
    for (const s of [null, 'draft', 'in_approval', 'approved', 'extended']) expect(mayConfirmHire(s)).toBe(false)
  })
})

describe('firstNameOf', () => {
  it('takes the first word, or says "the candidate"', () => {
    expect(firstNameOf('  Marija Petrovska ')).toBe('Marija')
    expect(firstNameOf('')).toBe('the candidate')
    expect(firstNameOf(null)).toBe('the candidate')
  })
})

describe('offerSentNotice — after "Send offer to …"', () => {
  it('names the address the offer email was queued for', () => {
    expect(offerSentNotice('Marija', 'marija@example.com', true)).toBe('Offer emailed to marija@example.com.')
  })
  it('says to send it yourself when there is no email', () => {
    expect(offerSentNotice('Marija', null, false)).toBe('Offer marked as sent — Marija has no email, send it yourself.')
  })
  it('says no email went when one exists but none was queued (e.g. Do not contact)', () => {
    expect(offerSentNotice('Marija', null, true)).toBe('Offer marked as sent — no email went to Marija, send it yourself.')
  })
})

describe('showSubStatus — the header chip', () => {
  it('hides "Offer made" until an offer exists', () => {
    expect(showSubStatus('offer_made', false)).toBe(false)
    expect(showSubStatus('offer_made', true)).toBe(true)
  })
  it('leaves every other status alone', () => {
    expect(showSubStatus('hr_interview', false)).toBe(true)
  })
})
