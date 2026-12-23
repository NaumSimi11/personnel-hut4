import type { FastifyInstance } from 'fastify'
import { env } from './env.js'
import { identityFromToken, serviceDb } from './supabaseAdmin.js'
import { emailGroups, renderNotificationEmail, rowOutcomes } from './notificationEmails.js'
import { deliverCandidateEmails, runHiringClocks } from './candidateEmails.js'
import { runEquipmentCheckClocks } from './equipmentClocks.js'

/**
 * POST /api/notifications/deliver — sends the queued notification emails
 * (plan 043). The database already created the rows; this is the one place
 * mail leaves from. Any signed-in person may kick it (the app does after an
 * action and on Home), it delivers whatever is pending, and the outcome is
 * recorded on each row: sent, failed (with the error, retried next kick up
 * to five times), or skipped when delivery is not configured — visible to
 * the sender in the app, never silently lost.
 */

const BATCH = 50
const MAX_ATTEMPTS = 5
let running = false

type Row = {
  id: string
  kind: string
  title: string
  body: string | null
  link: string | null
  email_to: string | null
  email_attempts: number
  dedupe_key: string
}

export async function deliverPending(): Promise<{ sent: number; failed: number; skipped: number; pending: number }> {
  const db = serviceDb()
  const key = env('RESEND_API_KEY')
  const from = env('EMAIL_FROM')
  const base = env('APP_BASE_URL')
  const { data: rows, error } = await db
    .from('notifications')
    .select('id, kind, title, body, link, email_to, email_attempts, dedupe_key')
    .eq('email_status', 'pending')
    .order('created_at', { ascending: true })
    .limit(BATCH)
  if (error) throw new Error(error.message)
  const list = (rows ?? []) as Row[]
  const result = { sent: 0, failed: 0, skipped: 0, pending: 0 }
  // The same message to the same address goes once (2 Dec): a shared HR mailbox got one copy per person.
  // Every address of a row's list gets it (16 Dec: an inbox is several people).
  const groups = emailGroups(list)
  if (groups.length > 0 && (!key || !from)) {
    // Not configured: the rows wait (they show in the app meanwhile) — nothing is lost, and
    // once the keys exist the next kick sends the backlog.
    result.pending += groups.length
  }
  const failures = new Map<(typeof groups)[number], string>()
  if (key && from) {
    for (const group of groups) {
      const message = renderNotificationEmail(group.first, base)
      try {
        const response = await fetch('https://api.resend.com/emails', {
          method: 'POST',
          headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json', 'Idempotency-Key': `notification-${group.first.id}-${group.address}` },
          body: JSON.stringify({ from, to: [group.address], subject: message.subject, html: message.html }),
          signal: AbortSignal.timeout(10_000),
        })
        if (!response.ok) throw new Error(`Resend responded ${response.status}`)
        result.sent += 1
      } catch (e) {
        const error_ = e instanceof Error ? e.message : String(e)
        console.warn(`[notifications] ${group.first.kind} ${group.first.id} not delivered to one address:`, error_)
        failures.set(group, error_)
      }
    }
  }
  const outcome = rowOutcomes(list, groups, failures)
  if (outcome.noAddress.length) {
    await db.from('notifications').update({ email_status: 'skipped', email_error: 'no address' }).in('id', outcome.noAddress)
    result.skipped += outcome.noAddress.length
  }
  if (!key || !from) return result
  const sentAt = new Date().toISOString()
  for (const row of list.filter((r) => outcome.sent.includes(r.id))) {
    await db.from('notifications').update({ email_status: 'sent', email_sent_at: sentAt, email_attempts: row.email_attempts + 1, email_error: null }).eq('id', row.id)
  }
  for (const f of outcome.failed) {
    const row = list.find((r) => r.id === f.id)
    const attempts = (row?.email_attempts ?? 0) + 1
    await db
      .from('notifications')
      .update({ email_status: attempts >= MAX_ATTEMPTS ? 'failed' : 'pending', email_attempts: attempts, email_error: f.error })
      .eq('id', f.id)
    if (attempts >= MAX_ATTEMPTS) result.failed += 1
    else result.pending += 1
  }
  return result
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const JUST_NOW_MS = 2 * 60_000

export type Notified = { name: string; email_to: string | null; email_status: string }

/**
 * Who was just told about one item (2 Dec), so the page can name them instead
 * of counting the whole queue: notifications made in the last two minutes
 * about the item itself or about one of its approval steps.
 */
async function notifiedAbout(subjectId: string): Promise<Notified[]> {
  const db = serviceDb()
  const since = new Date(Date.now() - JUST_NOW_MS).toISOString()
  const { data: tasks } = await db.from('approval_tasks').select('id').eq('subject_id', subjectId)
  const entityIds = [subjectId, ...((tasks ?? []) as { id: string }[]).map((t) => t.id)]
  const { data, error } = await db
    .from('notifications')
    .select('email_to, email_status, person:people!notifications_person_id_fkey(full_name)')
    .in('entity_id', entityIds)
    .gte('created_at', since)
    .order('created_at', { ascending: true })
  if (error) {
    console.error('[notifications] who was told could not be read:', error.message)
    return []
  }
  return ((data ?? []) as unknown as { email_to: string | null; email_status: string; person: { full_name: string } | null }[]).map((r) => ({
    name: r.person?.full_name ?? 'Someone',
    email_to: r.email_to,
    email_status: r.email_status,
  }))
}

export function registerNotificationRoutes(app: FastifyInstance): void {
  app.post('/api/notifications/deliver', async (req, reply) => {
    const token = req.headers.authorization?.replace(/^Bearer\s+/i, '')
    const identity = token ? await identityFromToken(token) : null
    if (!identity || identity.mustChangePassword) return reply.status(401).send({ error: 'Sign in to continue.' })
    if (running) return { sent: 0, failed: 0, skipped: 0, pending: 0, busy: true }
    running = true
    try {
      // The hiring deadlines run first so their alerts go out in this same kick (0103).
      await runHiringClocks()
      await runEquipmentCheckClocks()
      const delivered = await deliverPending()
      const candidates = await deliverCandidateEmails().catch((e: unknown) => {
        console.error('[candidate-emails] delivery failed:', e instanceof Error ? e.message : e)
        return null
      })
      const subject = (req.body as { subject_id?: unknown } | null)?.subject_id
      const notified = typeof subject === 'string' && UUID.test(subject) ? await notifiedAbout(subject) : undefined
      return { ...delivered, candidates, notified, configured: Boolean(env('RESEND_API_KEY') && env('EMAIL_FROM')) }
    } catch (e) {
      console.error('[notifications] delivery failed:', e instanceof Error ? e.message : e)
      return reply.status(500).send({ error: 'Delivery failed; the notifications are still queued.' })
    } finally {
      running = false
    }
  })
}
