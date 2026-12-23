import { z } from 'zod'
import { DEFAULT_CURRENCY, currencyCode } from '@/lib/currency'

/**
 * Offers (plan 018b). Terms are explicit fields in offers.terms; status moves
 * only through advance_offer (migration 0014), which enforces the transition
 * table and that the approver is not the author. This file validates the
 * builder form and mirrors the transitions so the UI offers only what the
 * database would accept.
 */

export type OfferTerms = {
  salary: number
  currency: string
  pay_basis: string
  start_date: string
  employment_type: string
  notes?: string
  // 0110 (spec 6.1): drafted from an offer template, shown to the candidate.
  bonus?: string
  benefits?: string
  conditions?: string
}

export const offerTermsInput = z
  .object({
    salary: z.coerce.number().positive('Enter the salary amount.').max(100_000_000, 'That salary looks wrong.'),
    currency: currencyCode,
    payBasis: z.string().min(1, 'Choose how the salary is expressed.'),
    startDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, 'Choose the start date.'),
    employmentType: z.string().min(1, 'Choose the employment type.'),
    notes: z.string().trim().max(1000, 'Keep the notes under 1000 characters.'),
    bonus: z.string().trim().max(300, 'Keep the bonus under 300 characters.').default(''),
    benefits: z.string().trim().max(2000, 'Keep the benefits under 2000 characters.').default(''),
    conditions: z.string().trim().max(2000, 'Keep the conditions under 2000 characters.').default(''),
  })
  .transform((input) => ({ ...input, salary: Math.round(input.salary * 100) / 100 }))

// The form holds strings (inputs); the schema coerces the salary.
export type OfferTermsForm = {
  salary: string
  currency: string
  payBasis: string
  startDate: string
  employmentType: string
  notes: string
  bonus?: string
  benefits?: string
  conditions?: string
}

export function termsToRow(input: z.infer<typeof offerTermsInput>): OfferTerms {
  return {
    salary: input.salary,
    currency: input.currency,
    pay_basis: input.payBasis,
    start_date: input.startDate,
    employment_type: input.employmentType,
    ...(input.notes && { notes: input.notes }),
    ...(input.bonus && { bonus: input.bonus }),
    ...(input.benefits && { benefits: input.benefits }),
    ...(input.conditions && { conditions: input.conditions }),
  }
}

export function termsFromOffer(raw: unknown): OfferTermsForm {
  const record = raw && typeof raw === 'object' ? (raw as Record<string, unknown>) : {}
  const str = (key: string) => (typeof record[key] === 'string' ? (record[key] as string) : '')
  return {
    salary: typeof record.salary === 'number' ? String(record.salary) : '',
    currency: str('currency') || DEFAULT_CURRENCY,
    payBasis: str('pay_basis') || 'annual',
    startDate: str('start_date'),
    employmentType: str('employment_type') || 'full_time',
    notes: str('notes'),
    bonus: str('bonus'),
    benefits: str('benefits'),
    conditions: str('conditions'),
  }
}

/** The agreed start date in an offer's stored terms (offers.terms is jsonb), or nothing. */
export function offerStartDate(terms: unknown): string | undefined {
  if (!terms || typeof terms !== 'object') return undefined
  const start = (terms as Record<string, unknown>).start_date
  return typeof start === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(start) ? start : undefined
}

/** The pay an offer agreed, as the hire form takes it. */
export type OfferPay = { salary: number; currency: string; payBasis: string; employmentType: string }

/** The agreed pay in an offer's stored terms, or nothing when there is no usable salary. */
export function offerPayTerms(terms: unknown): OfferPay | undefined {
  if (!terms || typeof terms !== 'object') return undefined
  const t = terms as Record<string, unknown>
  if (typeof t.salary !== 'number' || !(t.salary > 0)) return undefined
  const str = (v: unknown) => (typeof v === 'string' ? v : '')
  return { salary: t.salary, currency: str(t.currency), payBasis: str(t.pay_basis), employmentType: str(t.employment_type) }
}

export type OfferAction = { to: string; label: string }

const NEXT_STEP: Readonly<Record<string, string>> = {
  draft: 'in_approval',
  in_approval: 'approved',
  approved: 'extended',
  extended: 'accepted',
}

/**
 * The one move the offer card highlights (the one-next-button rule): submit,
 * approve, extend, then the candidate's yes. Null once the offer is answered
 * or closed. Highlighted only when offerActions offers it to this person.
 */
export function offerNextStep(status: string): string | null {
  return Object.hasOwn(NEXT_STEP, status) ? NEXT_STEP[status] : null
}

export function offerActions(
  offer: { status: string; created_by: string | null },
  personId: string | null,
  can: (capability: string) => boolean,
  candidateFirstName = 'the candidate',
): OfferAction[] {
  const review = can('candidates.review')
  const actions: OfferAction[] = []
  switch (offer.status) {
    case 'draft':
      if (review) actions.push({ to: 'in_approval', label: 'Submit for approval' })
      break
    case 'in_approval':
      // The holding's decision (September 2026): one person may carry an offer
      // the whole way, including approving one they drafted. The separation of
      // author and approver was dropped because a company of this size often
      // has only one person holding offer.approve. `approved_by` still records
      // who approved, so an offer approved by its own author is visible in the
      // record rather than prevented.
      if (can('offer.approve')) {
        actions.push({ to: 'approved', label: 'Approve' }, { to: 'draft', label: 'Send back' })
      }
      break
    case 'approved':
      // 0151: an offer agreed in person or by phone is recorded without sending it.
      if (review) {
        const who = candidateFirstName.charAt(0).toUpperCase() + candidateFirstName.slice(1)
        actions.push({ to: 'extended', label: `Send offer to ${candidateFirstName}` }, { to: 'accepted', label: `${who} already agreed` })
      }
      break
    case 'extended':
      if (review) {
        actions.push({ to: 'accepted', label: 'Candidate accepted' }, { to: 'declined', label: 'Candidate declined' })
      }
      break
    default:
      return actions
  }
  // An offer not yet with the candidate can be withdrawn by a reviewer — the
  // author is never stuck waiting on an approver. Once extended, only the
  // candidate's answer is left; to stop there, withdraw the application (0140).
  if (review && ['draft', 'in_approval', 'approved'].includes(offer.status)) {
    actions.push({ to: 'withdrawn', label: 'Withdraw offer' })
  }
  return actions
}

/** An offer's status in plain words — "sent", not "extended". */
export function offerStatusLabel(status: string): string {
  return status === 'extended' ? 'sent' : status.replace('_', ' ')
}

/**
 * The chain an offer walks, shown as a strip on the offer card.
 *
 * The five steps are not ceremony to be compressed: submitting, approving,
 * extending and hearing back are four different people-facts, and the approver
 * may not be the author. What made them *feel* like ceremony was that the card
 * named only the current status, so there was no way to see how far along the
 * offer was or what remained. Naming the whole chain fixes that without
 * weakening a single gate.
 */
export type OfferStageId = 'draft' | 'in_approval' | 'approved' | 'extended' | 'accepted'

export const OFFER_STAGES: readonly { id: OfferStageId; number: string; label: string }[] = [
  { id: 'draft', number: '01', label: 'Drafted' },
  { id: 'in_approval', number: '02', label: 'In approval' },
  { id: 'approved', number: '03', label: 'Approved' },
  { id: 'extended', number: '04', label: 'Sent' },
  { id: 'accepted', number: '05', label: 'Accepted' },
]

/** Where a live offer sits, or null for one that left the chain. */
export function offerStage(status: string): OfferStageId | null {
  const stage = OFFER_STAGES.find((s) => s.id === status)
  return stage ? stage.id : null
}

/**
 * Offer templates for one company's offer: its own first (HR's memo, contractor
 * terms…), then the ones every company shares. Each group by name.
 */
export function groupOfferTemplates<T extends { name: string; company_id: string | null }>(
  templates: readonly T[],
  companyId: string,
): { company: T[]; shared: T[] } {
  const byName = (a: T, b: T) => a.name.localeCompare(b.name)
  return {
    company: templates.filter((t) => t.company_id === companyId).sort(byName),
    shared: templates.filter((t) => t.company_id === null).sort(byName),
  }
}
