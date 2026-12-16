import { supabase } from '@/lib/supabase'
import { friendlyRecruitmentError } from '@/lib/jobWorkspace'
import { offerPayTerms, offerStartDate, type OfferPay } from '@/lib/offers'

/**
 * The one door for moving an application (plan 075): every move, reject and
 * withdrawal sets a status through `set_application_status`, and the status
 * carries its stage. The RPC writes the timeline event (the note is its body)
 * and refuses what may not happen — a closed job, a hire, "Hired" itself —
 * in words fit to show as they are.
 */
export type StatusResult = { set: number; error: string | null }

/** A rejected status needs one of HR's reason codes (0125, T9); the database refuses it otherwise. */
export async function setApplicationStatus(applicationIds: ReadonlyArray<string>, subStatusKey: string, note = '', reasonCode = ''): Promise<StatusResult> {
  const ids = [...new Set(applicationIds)]
  const { data, error } = await supabase.rpc('set_application_status', {
    p_application_ids: ids,
    p_sub_status_key: subStatusKey,
    p_note: note.trim(),
    ...(reasonCode ? { p_reason_code: reasonCode } : {}),
  })
  if (error) {
    console.error('set_application_status failed:', error.message)
    return { set: 0, error: friendlyRecruitmentError(error.message) }
  }
  return { set: (data as { set?: number } | null)?.set ?? ids.length, error: null }
}

/**
 * Undo a close (0140): a rejected or withdrawn candidate goes back to the
 * status they had before it. Answers that status's label, or the refusal.
 */
export async function reopenApplication(applicationId: string): Promise<{ label: string | null; error: string | null }> {
  const { data, error } = await supabase.rpc('reopen_application', { p_application_id: applicationId })
  if (error) {
    console.error('reopen_application failed:', error.message)
    return { label: null, error: friendlyRecruitmentError(error.message) }
  }
  return { label: (data as { label?: string } | null)?.label ?? null, error: null }
}

/** The same sentence the database raises (0128): a hire follows an accepted offer. */
export const HIRE_NEEDS_OFFER =
  'Hired needs an accepted offer. Record the offer and the candidate\u2019s answer on the Offer tab first.'

/**
 * The application's accepted offer, so Confirm hire can go ahead with its
 * agreed start date; null when there is none (or it could not be read).
 */
export async function acceptedOffer(applicationId: string): Promise<{ startDate?: string; pay?: OfferPay } | null> {
  const { data, error } = await supabase.from('offers').select('terms').eq('application_id', applicationId).eq('status', 'accepted').limit(1)
  if (error) {
    console.error('Accepted offer check failed:', error.message)
    return null
  }
  const offer = (data ?? [])[0]
  return offer ? { startDate: offerStartDate(offer.terms), pay: offerPayTerms(offer.terms) } : null
}
