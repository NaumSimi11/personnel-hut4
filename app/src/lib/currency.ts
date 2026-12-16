import { z } from 'zod'

/**
 * The currencies HR picks from: Macedonian denar, Serbian dinar and euro.
 * One list for every currency picker (offers, hiring requests, pay records,
 * payroll, bonuses, Add employee) and one way to show an amount.
 *
 * The database keeps any three-letter code, and older records may hold
 * another one. A picker therefore adds the stored code as an extra option
 * (currencyOptions) and validation still accepts it (currencyCode), so
 * opening and saving a record never changes its currency behind HR's back.
 */

export const CURRENCIES = ['MKD', 'RSD', 'EUR'] as const
export type Currency = (typeof CURRENCIES)[number]

export const CURRENCY_LABEL: Record<Currency, string> = {
  MKD: 'MKD — Macedonian denar',
  RSD: 'RSD — Serbian dinar',
  EUR: 'EUR — Euro',
}

/** Where a new form starts. A string, since a form may hold a record's other code. */
export const DEFAULT_CURRENCY: string = 'EUR'

export type CurrencyOption = { value: string; label: string }

function isListed(code: string): code is Currency {
  return (CURRENCIES as readonly string[]).includes(code)
}

/** The picker's options; a stored code outside the list is kept as one more. */
export function currencyOptions(stored?: string | null): CurrencyOption[] {
  const listed = CURRENCIES.map((value) => ({ value, label: CURRENCY_LABEL[value] }))
  const code = (stored ?? '').trim().toUpperCase()
  return code && !isListed(code) ? [...listed, { value: code, label: code }] : listed
}

/**
 * A currency field. The picker offers only the list (plus a record's own
 * code), so this checks the shape: three letters, upper-cased.
 */
export const currencyCode = z
  .string()
  .trim()
  .toUpperCase()
  .regex(/^[A-Z]{3}$/, 'Choose a currency.')

const LOCALE = 'en-GB'
const wholeFormat = new Intl.NumberFormat(LOCALE, { maximumFractionDigits: 0 })
const fractionFormat = new Intl.NumberFormat(LOCALE, { minimumFractionDigits: 2, maximumFractionDigits: 2 })

/** "45,000 MKD"; cents only when there are any ("1,234.50 EUR"). */
export function formatMoney(amount: number, currency: string): string {
  const text = Number.isInteger(amount) ? wholeFormat.format(amount) : fractionFormat.format(amount)
  const code = currency.trim()
  return code ? `${text} ${code}` : text
}
