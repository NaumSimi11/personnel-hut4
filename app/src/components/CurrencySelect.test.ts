import { describe, expect, it } from 'vitest'
import { createSSRApp } from 'vue'
import { renderToString } from 'vue/server-renderer'
import CurrencySelect from '@/components/CurrencySelect.vue'

// Server-rendered, like CandidateMatches.test.ts: the repo has no DOM harness.
function render(modelValue: string): Promise<string> {
  return renderToString(createSSRApp(CurrencySelect, { modelValue, id: 'pay-currency' }))
}

function options(html: string): string[] {
  return [...html.matchAll(/<option[^>]*value="([^"]*)"/g)].map((m) => m[1]!)
}

describe('CurrencySelect', () => {
  it('is a picker of MKD, RSD and EUR in plain words, carrying the id it was given', async () => {
    const html = await render('EUR')
    expect(html).toMatch(/^<select[^>]*id="pay-currency"/)
    expect(options(html)).toEqual(['MKD', 'RSD', 'EUR'])
    expect(html).toContain('MKD — Macedonian denar')
    expect(html).toMatch(/<option[^>]*value="EUR"[^>]*selected/)
  })

  it('keeps a record’s other currency selected rather than changing it', async () => {
    const html = await render('USD')
    expect(options(html)).toEqual(['MKD', 'RSD', 'EUR', 'USD'])
    expect(html).toMatch(/<option[^>]*value="USD"[^>]*selected/)
  })
})
