import { describe, expect, it } from 'vitest'
import { CURRENCIES, CURRENCY_LABEL, DEFAULT_CURRENCY, currencyCode, currencyOptions, formatMoney } from './currency'

describe('CURRENCIES', () => {
  it('is MKD, RSD and EUR, in that order', () => {
    expect(CURRENCIES).toEqual(['MKD', 'RSD', 'EUR'])
  })

  it('names each one in plain words', () => {
    expect(CURRENCY_LABEL).toEqual({
      MKD: 'MKD — Macedonian denar',
      RSD: 'RSD — Serbian dinar',
      EUR: 'EUR — Euro',
    })
  })

  it('starts on EUR', () => {
    expect(DEFAULT_CURRENCY).toBe('EUR')
  })
})

describe('currencyOptions', () => {
  it('offers the three currencies', () => {
    expect(currencyOptions()).toEqual([
      { value: 'MKD', label: 'MKD — Macedonian denar' },
      { value: 'RSD', label: 'RSD — Serbian dinar' },
      { value: 'EUR', label: 'EUR — Euro' },
    ])
  })

  it('keeps an unknown stored code as an extra option, so the record is never changed silently', () => {
    expect(currencyOptions('USD')).toEqual([
      { value: 'MKD', label: 'MKD — Macedonian denar' },
      { value: 'RSD', label: 'RSD — Serbian dinar' },
      { value: 'EUR', label: 'EUR — Euro' },
      { value: 'USD', label: 'USD' },
    ])
  })

  it('adds nothing for a known code, an empty one, or a known code in lower case', () => {
    expect(currencyOptions('MKD')).toHaveLength(3)
    expect(currencyOptions('')).toHaveLength(3)
    expect(currencyOptions(null)).toHaveLength(3)
    expect(currencyOptions(' rsd ')).toHaveLength(3)
  })
})

describe('currencyCode', () => {
  it('accepts the three codes, trimmed and upper-cased', () => {
    expect(currencyCode.parse(' mkd ')).toBe('MKD')
    expect(currencyCode.parse('RSD')).toBe('RSD')
    expect(currencyCode.parse('EUR')).toBe('EUR')
  })

  it('still accepts a code a record already holds', () => {
    expect(currencyCode.parse('USD')).toBe('USD')
  })

  it('refuses an empty or malformed code', () => {
    expect(currencyCode.safeParse('').success).toBe(false)
    expect(currencyCode.safeParse('euro').success).toBe(false)
  })
})

describe('formatMoney', () => {
  it('groups thousands, en-GB, with the code after the amount', () => {
    expect(formatMoney(45000, 'MKD')).toBe('45,000 MKD')
    expect(formatMoney(1200000, 'RSD')).toBe('1,200,000 RSD')
  })

  it('shows cents only when there are any', () => {
    expect(formatMoney(1234.5, 'EUR')).toBe('1,234.50 EUR')
    expect(formatMoney(0, 'EUR')).toBe('0 EUR')
  })

  it('leaves the code off when there is none', () => {
    expect(formatMoney(500, '')).toBe('500')
  })
})
