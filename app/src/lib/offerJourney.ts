/**
 * The candidate page's words for an offer in play (walkthrough, 16 Dec): the
 * Next action card names the real next step of the live offer, "Confirm hire"
 * appears only once the offer is accepted, and the header's "Offer made" chip
 * waits for an offer to exist. The database stays the rule (advance_offer,
 * 0128's "Hired needs an accepted offer"); this only keeps the page honest.
 */

/** What the primary button does: open the draft form, run an offer step, or confirm the hire. */
export type OfferJourneyAction = 'draft' | 'submit' | 'send' | 'answer' | 'confirm'
export type OfferJourneyStep = { title: string; label: string | null; action: OfferJourneyAction | null }
/** The live offer as the page sees it: its status and, in approval, who the step waits for. */
export type LiveOfferState = { status: string; waitingOn: string | null }

export function firstNameOf(fullName: string | null | undefined): string {
  return fullName?.trim().split(/\s+/)[0] || 'the candidate'
}

export function offerJourneyStep(offer: LiveOfferState | null, firstName: string): OfferJourneyStep {
  switch (offer?.status) {
    case 'draft':
      return { title: 'Submit the offer for approval', label: 'Submit for approval', action: 'submit' }
    case 'in_approval':
      return { title: `Waiting for ${offer.waitingOn || 'the approver'} to approve`, label: null, action: null }
    case 'approved':
      return { title: `Send the offer to ${firstName}`, label: `Send offer to ${firstName}`, action: 'send' }
    case 'extended':
      return { title: `Record ${firstName}'s answer`, label: 'Record answer', action: 'answer' }
    case 'accepted':
      return { title: 'Confirm the hire', label: 'Confirm hire', action: 'confirm' }
    default:
      return { title: 'Draft the offer', label: 'Draft offer', action: 'draft' }
  }
}

/** "Confirm hire" shows only when the live offer is accepted — the database refuses it before. */
export function mayConfirmHire(liveStatus: string | null | undefined): boolean {
  return liveStatus === 'accepted'
}

/** Said after the offer is sent: where the email went, or that it is the recruiter's to send. */
export function offerSentNotice(firstName: string, queuedTo: string | null, hasEmail: boolean): string {
  if (queuedTo) return `Offer emailed to ${queuedTo}.`
  if (!hasEmail) return `Offer marked as sent — ${firstName} has no email, send it yourself.`
  return `Offer marked as sent — no email went to ${firstName}, send it yourself.`
}

/** The header shows "Offer made" only once an offer row exists; other statuses as they are. */
export function showSubStatus(subStatusKey: string | null | undefined, hasOffer: boolean): boolean {
  return subStatusKey !== 'offer_made' || hasOffer
}
