import { z } from 'zod'

/**
 * Equipment & IT (plan 029): the asset register form, the assignment and
 * IT-request action mirrors of migration 0022's functions, and labels. The
 * database owns every rule (status sync, one open assignment, employment
 * in the company, capability gates); these only shape what is offered.
 */

export const assetInput = z.object({
  // ред. бр. and Инв. бр. are optional because the sheets disagree: Synami
  // keeps both, Hut 4 keeps neither, Liquiditas has no such columns. A company
  // that does not use one leaves it empty.
  ordinal: z
    .string()
    .trim()
    .regex(/^\d*$/, 'The number must be a number.')
    .optional()
    .transform((v) => (v ? Number(v) : null)),
  assetTag: z.string().trim().min(2, 'Enter the asset tag.').max(60),
  inventoryNumber: z.string().trim().max(60).optional().transform((v) => v || null),
  typeKey: z.string().min(1, 'Choose the asset type.'),
  model: z.string().trim().max(120),
  serialNumber: z.string().trim().max(120),
  locationId: z.string(),
  note: z.string().trim().max(500, 'Keep the note under 500 characters.'),
})

export type AssetForm = z.input<typeof assetInput>

const ASSET_STATUS: Record<string, string> = {
  available: 'Available',
  reserved: 'Reserved',
  assigned: 'Assigned',
  damaged: 'Damaged',
  lost: 'Lost',
  retired: 'Retired',
}

export function assetStatusLabel(status: string): string {
  return ASSET_STATUS[status] ?? status
}

export const RETURN_STATUSES = [
  { key: 'available', label: 'Back in stock' },
  { key: 'damaged', label: 'Damaged' },
  { key: 'lost', label: 'Lost' },
  { key: 'retired', label: 'Retired' },
] as const

export type AssignmentAction = { key: 'reserve' | 'issue' | 'cancel' | 'return'; label: string }

/** What the viewer may do with an asset given its open assignment (if any). */
export function assignmentActions(
  asset: { status: string },
  open: { issued_at: string | null; returned_at: string | null } | null,
  can: (cap: string) => boolean,
): AssignmentAction[] {
  const assign = can('it.assign')
  const handle = assign || can('it.complete')
  if (asset.status === 'available') return assign ? [{ key: 'reserve', label: 'Reserve' }] : []
  if (!open || open.returned_at !== null) return []
  if (open.issued_at === null) {
    const out: AssignmentAction[] = handle ? [{ key: 'issue', label: 'Issue' }] : []
    if (assign) out.push({ key: 'cancel', label: 'Cancel reservation' })
    return out
  }
  return handle ? [{ key: 'return', label: 'Return' }] : []
}

// ------------------------------------------------------------ IT requests

export const itRequestInput = z.object({
  personId: z.string().min(1, 'Choose who it is for.'),
  title: z.string().trim().min(2, 'Enter what is needed.').max(160),
  systems: z.string().trim().max(500),
  dueDate: z.string().regex(/^(\d{4}-\d{2}-\d{2})?$/, 'Choose a date.'),
})

export type ItRequestForm = z.input<typeof itRequestInput>

export function parseSystems(raw: string): string[] {
  return raw
    .split(',')
    .map((s) => s.trim())
    .filter((s) => s.length > 0)
}

const REQUEST_STATUS: Record<string, string> = {
  open: 'Open',
  in_progress: 'In progress',
  blocked: 'Blocked',
  done: 'Done',
  cancelled: 'Cancelled',
}

export function itRequestStatusLabel(status: string): string {
  return REQUEST_STATUS[status] ?? status
}

export type ItRequestAction = { to: 'open' | 'in_progress' | 'blocked' | 'done' | 'cancelled'; label: string }

/** Mirrors advance_it_request: it.assign works a request, it.complete may close it. */
export function itRequestActions(status: string, can: (cap: string) => boolean): ItRequestAction[] {
  if (status === 'done' || status === 'cancelled') return []
  const assign = can('it.assign')
  const complete = assign || can('it.complete')
  const out: ItRequestAction[] = []
  if (assign && status !== 'in_progress') out.push({ to: 'in_progress', label: status === 'blocked' ? 'Unblock' : 'Start' })
  if (assign && status !== 'blocked') out.push({ to: 'blocked', label: 'Block' })
  if (complete) out.push({ to: 'done', label: 'Done' })
  if (assign) out.push({ to: 'cancelled', label: 'Cancel' })
  return out
}

// ------------------------------------------- the holding pool + starter kit (plan 049)

/** An asset belongs to a company, or to the holding's pool when it has none. */
export function ownerLabel(companyId: string | null, companies: Record<string, string>): string {
  if (companyId === null) return 'Holding pool'
  return companies[companyId] ?? 'Company'
}

export type KitItem = {
  item: string
  issued_at: string | null
  asset_id: string | null
  /** What went out, kept on the line since 0094; null on older lines and lines without an asset. */
  asset: { asset_tag: string; model: string | null; type_label: string | null; company_name: string | null } | null
}

function keptAsset(raw: unknown): KitItem['asset'] {
  if (!raw || typeof raw !== 'object' || typeof (raw as { asset_tag?: unknown }).asset_tag !== 'string') return null
  const o = raw as Record<string, unknown>
  const text = (v: unknown) => (typeof v === 'string' ? v : null)
  return { asset_tag: o.asset_tag as string, model: text(o.model), type_label: text(o.type_label), company_name: text(o.company_name) }
}

/** The kit items on an onboarding IT request (requested_systems), junk dropped. */
export function kitItems(raw: unknown): KitItem[] {
  if (!Array.isArray(raw)) return []
  return raw.flatMap((x) => {
    if (!x || typeof x !== 'object' || typeof (x as { item?: unknown }).item !== 'string') return []
    const o = x as { item: string; issued_at?: unknown; asset_id?: unknown; asset?: unknown }
    return [{
      item: o.item,
      issued_at: typeof o.issued_at === 'string' ? o.issued_at : null,
      asset_id: typeof o.asset_id === 'string' ? o.asset_id : null,
      asset: keptAsset(o.asset),
    }]
  })
}

export function kitProgress(items: KitItem[]): { issued: number; total: number } {
  return { issued: items.filter((i) => i.issued_at !== null).length, total: items.length }
}

const KIT_MAX = 40

/** A kit list as the database keeps it: trimmed, case-insensitively unique, capped. */
export function tidyKit(items: string[]): string[] {
  const seen = new Set<string>()
  return items
    .map((i) => i.trim())
    .filter((i) => {
      const key = i.toLowerCase()
      if (!i || seen.has(key)) return false
      seen.add(key)
      return true
    })
    .slice(0, KIT_MAX)
}

// ------------------------------------------------- asking, and handing back

export const equipmentRequestInput = z.object({
  companyId: z.string().min(1, 'Choose the company.'),
  title: z.string().trim().min(3, 'Say what you need.').max(120),
  note: z.string().trim().max(500),
})
export type EquipmentRequestForm = z.input<typeof equipmentRequestInput>

export const returnRequestInput = z.object({
  hrPersonId: z.string().min(1, 'Choose who in HR to send it to.'),
  reason: z.string().trim().max(500),
  condition: z.string().trim().max(120),
})
export type ReturnRequestForm = z.input<typeof returnRequestInput>

export type HandoverKind = 'return' | 'issue'
export type HandoverStatus = 'awaiting' | 'accepted' | 'declined' | 'cancelled'

/**
 * An asset changing hands, whichever way it is pointed.
 *
 * A return used to have its own type, its own buttons and its own wording, and
 * so did handing something out. They are the same event: somebody starts it and
 * signs, the counterparty signs, and only then does the thing move.
 *
 * Equipment never goes from one employee straight to another — it comes back to
 * HR and goes out again — so `to_person_id` being null is what "back to
 * magacin" means, and a move between two people is two of these.
 */
export type Handover = {
  readonly id: string
  readonly kind: HandoverKind
  readonly status: HandoverStatus
  readonly started_by: string
  readonly counterparty_id: string
  readonly from_person_id: string | null
  readonly to_person_id: string | null
  readonly decline_reason: string | null
  readonly signed_by_starter_at: string | null
  readonly signed_by_counterparty_at: string | null
}

/**
 * Where a person stands in a handover. Mirrors app.handover_side in the
 * database, which decides the words they actually sign.
 */
export type HandoverSideKey = 'returning' | 'receiving' | 'receivingForCompany' | 'handingOver'

export function handoverSide(h: Handover, personId: string | null): HandoverSideKey {
  if (personId !== null && personId === h.from_person_id) return 'returning'
  if (personId !== null && personId === h.to_person_id) return 'receiving'
  return h.to_person_id === null ? 'receivingForCompany' : 'handingOver'
}

export type HandoverAction = { key: 'accept' | 'decline' | 'cancel'; label: string }

// What the buttons say follows from the act, not the button. Somebody confirming
// they gave a laptop back is not "accepting" anything.
const LABELS: Record<HandoverSideKey, { accept: string; decline: string }> = {
  returning: { accept: 'Confirm I handed it over', decline: 'I still have it' },
  receiving: { accept: 'Accept it', decline: 'I did not get it' },
  receivingForCompany: { accept: 'Accept the return', decline: 'Not accepted' },
  handingOver: { accept: 'Accept it', decline: 'I did not get it' },
}

/**
 * What a viewer may do about a handover in flight.
 *
 * The two sides get different buttons: whoever started it may withdraw it until
 * the other has looked, and only the counterparty decides. Neither can do the
 * other's part, which is the whole reason the record exists.
 */
export function handoverActions(h: Handover, viewerId: string | null, isAdmin = false): HandoverAction[] {
  if (h.status !== 'awaiting' || !viewerId) return []
  // The platform admin may do either side's part (0143).
  if (isAdmin && viewerId !== h.counterparty_id && viewerId !== h.started_by) {
    return [
      { key: 'accept', label: 'Sign for them' },
      { key: 'decline', label: 'Decline for them' },
      { key: 'cancel', label: 'Withdraw' },
    ]
  }
  if (viewerId === h.counterparty_id) {
    const labels = LABELS[handoverSide(h, viewerId)]
    return [
      { key: 'accept', label: labels.accept },
      { key: 'decline', label: labels.decline },
    ]
  }
  if (viewerId === h.started_by) {
    return [{ key: 'cancel', label: viewerId === h.from_person_id ? 'Cancel the return' : 'Withdraw' }]
  }
  return []
}

/** What one side sees about a handover, in plain words. */
export function handoverStatusLine(
  h: Handover,
  viewerId: string | null,
  names: { starter: string; counterparty: string },
): string {
  switch (h.status) {
    case 'awaiting':
      return viewerId === h.counterparty_id
        ? 'Waiting for you to sign it.'
        : `Waiting for ${names.counterparty} to sign it.`
    case 'accepted':
      return h.kind === 'return'
        ? `Accepted by ${names.counterparty}. Signed by both of you.`
        : `${names.counterparty} signed for it.`
    case 'declined':
      return h.decline_reason ? `Not accepted — ${h.decline_reason}` : 'Not accepted.'
    case 'cancelled':
      return viewerId === h.started_by ? 'You withdrew this.' : `${names.starter} withdrew this.`
  }
}
