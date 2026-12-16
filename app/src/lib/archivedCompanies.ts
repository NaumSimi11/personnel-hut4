import { supabase } from '@/lib/supabase'

/**
 * An archived company (companies.archived_at set, 0026) leaves Overview, but
 * its jobs, requests, interviews and the like stay in the database. Overview
 * reads their ids once and every one of its queries drops those rows here —
 * one rule, not one copy per query. The set is tiny (a holding closes a
 * company now and then), so it is read whole, up to a generous bound.
 */
export const ARCHIVED_COMPANIES_LIMIT = 200

export async function loadArchivedCompanyIds(): Promise<{ ids: string[]; error: { message: string } | null }> {
  const { data, error } = await supabase
    .from('companies')
    .select('id')
    .not('archived_at', 'is', null)
    .limit(ARCHIVED_COMPANIES_LIMIT)
  if (error) return { ids: [], error }
  return { ids: (data ?? []).map((c) => c.id), error: null }
}

/** The two filters a PostgREST query builder offers that this rule needs. */
type Filterable = {
  not(column: string, operator: string, value: unknown): unknown
  or(filters: string): unknown
}

export type WithoutArchivedOptions = {
  /** The column naming the company; an embedded one is 'plan.company_id' (embed it with !inner). */
  column?: string
  /** Keep the rows with no company at all — holding-wide policies. */
  keepWithoutCompany?: boolean
}

/** The query, minus the rows of the archived companies; unchanged when none is archived. */
export function withoutArchived<Q extends Filterable>(query: Q, archivedIds: readonly string[], options: WithoutArchivedOptions = {}): Q {
  if (!archivedIds.length) return query
  const column = options.column ?? 'company_id'
  const list = `(${archivedIds.join(',')})`
  // `not in` also drops a null company, so the holding-wide rows are let through by name.
  if (options.keepWithoutCompany) return query.or(`${column}.is.null,${column}.not.in.${list}`) as Q
  return query.not(column, 'in', list) as Q
}
