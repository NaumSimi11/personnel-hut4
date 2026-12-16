<script setup lang="ts">
import { linkedinHref } from '@/lib/linkedin'
import { computed, nextTick, onMounted, ref } from 'vue'
import { useRoute } from 'vue-router'
import { z } from 'zod'
import { supabase } from '@/lib/supabase'
import { useAuthStore } from '@/stores/auth'
import { useHiringLookupsStore } from '@/stores/hiringLookups'
import ApplicationFilesCard from '@/components/ApplicationFilesCard.vue'
import ApplicationInterviewsCard from '@/components/ApplicationInterviewsCard.vue'
import ApplicationOfferCard from '@/components/ApplicationOfferCard.vue'
import AddEmployeeDialog from '@/components/AddEmployeeDialog.vue'
import CandidateFilesCard from '@/components/CandidateFilesCard.vue'
import ImportedHireCard, { type ZohoHire } from '@/components/ImportedHireCard.vue'
import HiringManagerCard from '@/components/HiringManagerCard.vue'
import RejectApplicationDialog from '@/components/RejectApplicationDialog.vue'
import { friendlyRecruitmentError, salvageQuestions } from '@/lib/jobWorkspace'
import { contactBadge, type ContactRule } from '@/lib/candidatePool'
import { todayDb } from '@/lib/compensation'
import { answersFromRows, mergeAnswers, type AnswerRow } from '@/lib/screeningAnswers'
import CandidateHandoffDialog, { type HandoffPayload } from '@/components/CandidateHandoffDialog.vue'
import { HIRE_NEEDS_OFFER, reopenApplication, setApplicationStatus } from '@/lib/applicationStatus'
import { stageLabel } from '@/lib/dashboard'
import { deliverNotifications, deliverySentence } from '@/lib/notificationsApi'
import { candidateNextStep } from '@/lib/hiringJourney'
import { criteriaFor } from '@/lib/interviews'
import { offerPayTerms, type OfferTerms } from '@/lib/offers'
import { firstNameOf, mayConfirmHire, offerJourneyStep, showSubStatus, type LiveOfferState } from '@/lib/offerJourney'
import { missingRecordMessage } from '@/lib/missingRecord'
import StatusDialog, { type OutreachApplication } from '@/components/StatusDialog.vue'
import { notResponding, outreachLine, type SubStatusRow } from '@/lib/outreach'
import {
  closureLine,
  closedOutcome,
  firstOpenStatus,
  noStatusesHint,
  statusChangeLine,
  statusLabels,
  statusesByOutcome,
  type StageKey,
} from '@/lib/stageStatuses'

/**
 * One application, everything in one place (plan 018a): who the candidate
 * is and where they came from, their files, their answers to the job's
 * screening questions, the timeline of stage changes and notes, and the
 * decision panel — a named owner, the next action and its date, the stage
 * actions, and a reasoned rejection or withdrawal. Interviews with blind
 * scorecards and the offer state machine (plan 018b) sit in the same column.
 * Since plan 052 the candidate is a holding-wide record: their files follow
 * them to every job, the contact rule shows beside the stage, and an
 * imported hire asks HR which employee record it belongs to.
 */

type Candidate = ContactRule & {
  id: string
  full_name: string
  email: string | null
  phone: string | null
  linkedin_url: string | null
  do_not_contact_reason: string | null
  custom: unknown
}

type Application = {
  id: string
  job_id: string
  company_id: string
  stage_key: string
  sub_status_key: string | null
  in_play: boolean
  closed_at: string | null
  closed_reason: string | null
  updated_at: string
  owner_id: string | null
  next_action: string | null
  next_action_due: string | null
  source_channel_key: string | null
  source_key: string | null
  received_at: string
  rejected_reason: string | null
  withdrawn_reason: string | null
  screening_answers: unknown
  employment_period_id: string | null
  custom: unknown
  candidate: Candidate | null
  job: {
    id: string
    title: string
    status: string
    hiring_manager_id: string | null
    screening_questions: unknown
    scorecard_criteria: unknown
    skip_statuses: string[] | null
    company: { name: string } | null
  } | null
  owner: { full_name: string } | null
  employment_period: { person_id: string } | null
}

type EventRow = {
  id: string
  kind: string
  from_stage_key: string | null
  to_stage_key: string | null
  from_sub_status_key: string | null
  to_sub_status_key: string | null
  body: string | null
  created_at: string
  actor: { full_name: string } | null
}

const route = useRoute()
const auth = useAuthStore()
const applicationId = route.params.applicationId as string

const application = ref<Application | null>(null)
const onboarding = ref<{ id: string; status: string; plan_tasks: { status: string; critical: boolean }[] } | null>(null)
const onboardingError = ref(false)
const onboardingGaps = computed(() => onboarding.value?.plan_tasks.filter(t => t.critical && !['done', 'skipped'].includes(t.status)).length ?? 0)
const events = ref<EventRow[]>([])
const people = ref<{ id: string; full_name: string }[]>([])
const channelLabels = ref<Record<string, string>>({})
const sourceLabels = computed<Record<string, string>>(() => Object.fromEntries(lookups.sources.map((s) => [s.key, s.label])))
const loading = ref(true)
const error = ref<string | null>(null)

const answerRows = ref<AnswerRow[]>([])
const questionsError = ref<string | null>(null)
const handoffDialog = ref<InstanceType<typeof CandidateHandoffDialog> | null>(null)
const handoffNotice = ref('')

async function refreshQuestions(): Promise<void> {
  if (!application.value) return
  questionsError.value = null
  const { data, error: err } = await supabase.from('jobs').select('screening_questions').eq('id', application.value.job_id).maybeSingle()
  if (err || !data) { questionsError.value = 'Could not load role questions. Check your access and try again.'; return }
  const parsed = salvageQuestions(data.screening_questions)
  if (parsed.lossy) { questionsError.value = 'The saved questions could not be read. Open the role to review them.'; return }
  answerRows.value = mergeAnswers(parsed.questions, answersFromRows(answerRows.value))
}

function openHandoff(mode: 'assign' | 'outcome'): void {
  if (!application.value) return
  handoffDialog.value?.open(mode, {
    ownerId: application.value.owner_id ?? '',
    nextAction: application.value.next_action ?? '',
    nextActionDue: application.value.next_action_due ?? '',
  })
}

/** The status a screening outcome sets (plan 075): Interview's first open one, the Rejected one picked, or none. */
function handoffStatus(payload: HandoffPayload): string {
  if (payload.outcome === 'rejected') return payload.subStatusKey
  if (payload.outcome === 'interview') {
    const first = firstOpenStatus(subStatusRows.value, 'interview')
    if (!first) throw new Error(noStatusesHint(stageLabel('interview')))
    return first.key
  }
  return ''
}

async function saveHandoff(payload: HandoffPayload): Promise<void> {
  if (!application.value) throw new Error('Reload this application before continuing.')
  const current = application.value
  const terminal = payload.outcome === 'rejected'
  const statusKey = handoffStatus(payload)
  if (payload.outcome === 'interview') {
    const missing = answerRows.value.find(r => !r.orphaned && r.question.required && !r.answer.trim())
    if (missing) throw new Error(`Answer the required question before proceeding: ${missing.question.prompt}`)
  }
  // Answers typed on the page travel with a screening outcome; an assignment edit leaves them alone.
  // A rejection clears the assignment only once its status is set, below.
  const { data, error: err } = await supabase.from('applications').update({
    ...(terminal ? {} : { owner_id: payload.ownerId, next_action: payload.nextAction, next_action_due: payload.nextActionDue }),
    ...(payload.outcome ? { screening_answers: answersFromRows(answerRows.value) } : {}),
  }).eq('id', current.id).eq('updated_at', current.updated_at).select('id, updated_at').maybeSingle()
  if (err) throw new Error(friendlyReview(err.message))
  if (!data) throw new Error('This candidate changed since you opened the page. Cancel, refresh the page, and review the latest assignment.')
  // A status goes through the one door, which writes its own timeline entry; anything else is a note.
  let eventFailed = false
  let clearFailed = false
  if (statusKey) {
    const result = await setApplicationStatus([current.id], statusKey, payload.note, terminal ? payload.reasonCode : '')
    if (result.error) {
      await load()
      throw new Error(`The assignment was saved, but the status was not: ${result.error}`)
    }
    if (terminal) {
      const { error: clearErr } = await supabase.from('applications')
        .update({ owner_id: null, next_action: null, next_action_due: null }).eq('id', current.id)
      clearFailed = Boolean(clearErr)
      if (clearErr) console.error('Clearing the assignment after a rejection failed:', clearErr.message)
    }
  } else {
    const { error: eventErr } = await supabase.from('application_events').insert({
      application_id: current.id, actor_id: auth.personId, kind: 'note',
      body: payload.note || `Assigned next action: ${payload.nextAction}; due ${payload.nextActionDue}.`,
    })
    eventFailed = Boolean(eventErr)
    if (eventErr) console.error('Handoff note insert failed:', eventErr.message)
  }
  handoffNotice.value = terminal ? 'Screening outcome saved. Application closed.' : 'Assignment saved.'
  // The owner hears about it when they are newly assigned or the ask changed — not on every save.
  const ownerChanged = payload.ownerId !== (current.owner_id ?? '') || payload.nextAction !== (current.next_action ?? '') || Boolean(statusKey)
  if (!terminal && ownerChanged) handoffNotice.value += ' ' + deliverySentence(await deliverNotifications(current.id))
  if (eventFailed) handoffNotice.value += ' The timeline note could not be saved; the assignment was saved.'
  if (clearFailed) handoffNotice.value += ' The owner and next action could not be cleared. Clear them under Decision.'
  await load()
}
const answersSaving = ref(false)
const answersError = ref<string | null>(null)
const answersSaved = ref(false)

const decision = ref({ ownerId: '', nextAction: '', nextActionDue: '' })
const decisionSaving = ref(false)
const decisionError = ref<string | null>(null)
const decisionSaved = ref(false)

const noteBody = ref('')
const noteBusy = ref(false)
const noteError = ref<string | null>(null)

const stageBusy = ref(false)
const stageError = ref<string | null>(null)

const statusDialog = ref<InstanceType<typeof StatusDialog> | null>(null)
const lookups = useHiringLookupsStore()
const subStatusRows = computed<SubStatusRow[]>(() => lookups.statuses)

const rejectDialog = ref<InstanceType<typeof RejectApplicationDialog> | null>(null)
const confirmHireDialog = ref<InstanceType<typeof AddEmployeeDialog> | null>(null)
const offerCard = ref<InstanceType<typeof ApplicationOfferCard> | null>(null)

const guidance = computed(() => candidateNextStep(application.value?.stage_key ?? '', application.value?.in_play ?? true))
// The live offer as the offer card last loaded it (null: none yet).
const liveOffer = ref<LiveOfferState | null>(null)
// Any offer row at all, history included: the header's "Offer made" waits for one.
const anyOffer = ref(false)
function onOfferState(offer: LiveOfferState | null, any: boolean): void {
  liveOffer.value = offer
  anyOffer.value = any
}
const candidateFirstName = computed(() => firstNameOf(application.value?.candidate?.full_name))
// At the Offer stage — or earlier once an offer is drafted — the Next action follows the offer itself.
const offerInPlay = computed(() => {
  const a = application.value
  if (!a || !a.in_play) return false
  return a.stage_key === 'offer' || (a.stage_key === 'interview' && liveOffer.value !== null)
})
const offerStep = computed(() => offerJourneyStep(liveOffer.value, candidateFirstName.value))
async function runOfferStep(): Promise<void> {
  switch (offerStep.value.action) {
    case 'draft':
      offerCard.value?.startDraft()
      focusSection('candidate-offer')
      return
    case 'submit':
      await offerCard.value?.runStep('in_approval')
      return
    case 'send':
      await offerCard.value?.runStep('extended')
      focusSection('candidate-offer')
      return
    case 'confirm':
      openConfirmHire()
      return
    default:
      focusSection('candidate-offer')
  }
}
function focusSection(id: string): void {
  const section = document.getElementById(id)
  section?.scrollIntoView({ block: 'start' })
  section?.focus({ preventScroll: true })
}

const criteria = computed(() => criteriaFor(application.value?.job?.scorecard_criteria))

const canReview = computed(() =>
  application.value ? auth.can(application.value.company_id, 'candidates.review') : false,
)
const isTerminal = computed(() => !(application.value?.in_play ?? true))
// The job's hiring manager gets their own panel (0100); the database decides what they may do.
// The platform admin sees the panel too (0143): the admin can do everything.
const isHiringManager = computed(() => auth.isAdmin || Boolean(auth.personId && application.value?.job?.hiring_manager_id === auth.personId))
const hmApplication = computed(() => ({
  stage_key: application.value?.stage_key ?? '',
  sub_status_key: application.value?.sub_status_key ?? null,
  closed_at: application.value?.closed_at ?? null,
  job_status: application.value?.job?.status ?? '',
}))
// Closing the job marked it (plan 075): the mark shows where the status would, and no status is set until the job reopens.
const closure = computed(() => (application.value ? closureLine(application.value.closed_at, application.value.closed_reason) : null))
const statusLocked = computed(() => Boolean(closure.value) || application.value?.stage_key === 'hired')

// Statuses (plan 054 at New and Screening, plan 068 at every stage): the
// lookup labels the badge and the timeline — a retired status still reads —
// and the newest event on this page judges "not responding" exactly as D3 does.
const rejectStatuses = computed(() => statusesByOutcome(subStatusRows.value, 'rejected'))
// HR's reason codes, for a rejection recorded as a screening outcome (T9).
const reasonCodes = ref<{ key: string; label: string }[]>([])
async function loadReasonCodes(): Promise<void> {
  const { data, error: err } = await supabase.from('rejection_reasons').select('key, label').is('archived_at', null).order('sort_order')
  if (err) console.error('Rejection reasons load failed:', err.message)
  reasonCodes.value = data ?? []
}
const subStatusLabels = computed<Record<string, string>>(() => statusLabels(subStatusRows.value))
// 0140: closed by a decision (not hired, not the job's closing) — red status and Reopen.
const closedAs = computed(() => (application.value ? closedOutcome(application.value, subStatusRows.value) : null))
const canWithdraw = computed(() => Boolean(application.value?.in_play) && application.value?.stage_key !== 'hired' && !closure.value)
const headBusy = ref(false)
const headError = ref<string | null>(null)

function withdrawApplication(): void {
  if (!application.value) return
  rejectDialog.value?.open('withdraw', application.value.candidate?.full_name ?? '', [application.value.id], application.value.stage_key)
}

/** Back to the step before the close (0140). */
async function reopen(): Promise<void> {
  if (!application.value) return
  headError.value = null
  headBusy.value = true
  const result = await reopenApplication(application.value.id)
  headBusy.value = false
  if (result.error) {
    headError.value = result.error
    return
  }
  await afterClose()
}

/** A close or reopen changes the offer too (a live offer is withdrawn with its application). */
async function afterClose(): Promise<void> {
  await load()
  await offerCard.value?.reload()
}

const subStatusLabel = computed(() => subStatusLabels.value[application.value?.sub_status_key ?? ''] ?? '')
const notRespondingNow = computed(() => {
  const a = application.value
  if (!a) return false
  const newest = events.value.reduce<string | null>((acc, e) => (acc && acc >= e.created_at ? acc : e.created_at), null)
  return notResponding(
    { stage_key: a.stage_key, sub_status_key: a.sub_status_key, in_play: a.in_play, last_activity_at: newest, received_at: a.received_at, job_status: a.job?.status ?? '' },
    todayDb(),
  )
})
const outreachApplications = computed<OutreachApplication[]>(() => {
  const a = application.value
  return a ? [{ id: a.id, full_name: a.candidate?.full_name ?? '—', stage_key: a.stage_key, sub_status_key: a.sub_status_key }] : []
})

// Pool holders may open the candidate's record; everyone else stays on the application.
const canOpenCandidate = computed(() => auth.isAdmin || auth.canAnywhere('candidates.source'))
// The source (052) wins over the careers channel; a row with neither was added by hand.
const viaLabel = computed(() => {
  const a = application.value
  if (!a) return 'added by hand'
  return sourceLabels.value[a.source_key ?? ''] ?? channelLabels.value[a.source_channel_key ?? ''] ?? 'added by hand'
})
const contactRule = computed(() => (application.value?.candidate ? contactBadge(application.value.candidate, todayDb()) : ''))

// 0108 (spec 4.3): a former employee, and the candidate's other applications.
const flags = ref<{ former_employee: boolean; other_applications: number } | null>(null)
async function loadFlags(candidateId: string | undefined): Promise<void> {
  if (!candidateId) return
  const { data, error: err } = await supabase.rpc('candidate_flags', { p_candidate_id: candidateId })
  if (err) {
    console.error('candidate_flags failed:', err.message)
    return
  }
  flags.value = (data as { former_employee: boolean; other_applications: number } | null) ?? null
}
// The Zoho import never creates a person: a hired application without an
// employment record asks HR to confirm the proposed one (employment.edit).
const importedHire = computed<ZohoHire | null>(() => {
  const a = application.value
  if (!a || a.stage_key !== 'hired' || a.employment_period_id) return null
  const custom = a.custom as { zoho?: ZohoHire | null } | null
  if (!custom || typeof custom !== 'object' || !custom.zoho || typeof custom.zoho !== 'object') return null
  return auth.can(a.company_id, 'employment.edit') ? custom.zoho : null
})

const decisionInput = z.object({
  ownerId: z.union([z.literal(''), z.string().uuid()]),
  nextAction: z.string().trim().max(200, 'Keep the next action under 200 characters.'),
  nextActionDue: z.union([z.literal(''), z.string().regex(/^\d{4}-\d{2}-\d{2}$/, 'Choose a valid date.')]),
})

function stageBadgeClass(stage: string, inPlay: boolean): string {
  if (stage === 'hired') return 'green'
  if (!inPlay) return ''
  if (stage === 'offer') return 'amber'
  return 'blue'
}

function eventText(e: EventRow): string {
  if (e.kind === 'stage_change') {
    const move = `${e.from_stage_key ? stageLabel(e.from_stage_key) : '—'} → ${e.to_stage_key ? stageLabel(e.to_stage_key) : '—'}`
    return e.body ? `${move} · ${e.body}` : move
  }
  if (e.kind === 'outreach') return outreachLine(e, subStatusLabels.value)
  if (e.kind === 'status_change') return statusChangeLine(e, subStatusLabels.value)
  return e.body ?? ''
}

function eventLabel(e: EventRow): string {
  if (e.kind === 'stage_change') return 'Stage'
  if (e.kind === 'interview_feedback') return 'Feedback'
  if (e.kind === 'outreach') return 'Outreach'
  if (e.kind === 'status_change') return 'Status'
  return 'Note'
}

async function load(): Promise<void> {
  loading.value = true
  error.value = null
  const [appRes, eventsRes, peopleRes, channelsRes] = await Promise.all([
    supabase
      .from('applications')
      .select(
        `id, job_id, company_id, stage_key, sub_status_key, in_play, closed_at, closed_reason, updated_at, owner_id, next_action, next_action_due, source_channel_key, source_key,
         received_at, rejected_reason, withdrawn_reason, screening_answers, employment_period_id, custom,
         candidate:candidates(id, full_name, email, phone, linkedin_url, do_not_contact, do_not_contact_reason,
           contact_later, contact_again_after, custom),
         job:jobs(id, title, status, hiring_manager_id, screening_questions, scorecard_criteria, skip_statuses, company:companies(name)),
         owner:people!applications_owner_id_fkey(full_name),
         employment_period:employment_periods!applications_employment_period_id_fkey(person_id)`,
      )
      .eq('id', applicationId)
      .maybeSingle(),
    supabase
      .from('application_events')
      .select(
        'id, kind, from_stage_key, to_stage_key, from_sub_status_key, to_sub_status_key, body, created_at, actor:people!application_events_actor_id_fkey(full_name)',
      )
      .eq('application_id', applicationId)
      .order('created_at', { ascending: false }),
    supabase.from('people').select('id, full_name').order('full_name'),
    supabase.from('channels').select('key, label'),
  ])
  if (appRes.error || !appRes.data) {
    error.value = missingRecordMessage({
      noun: 'application',
      lookupFailed: Boolean(appRes.error),
      seesEverything: auth.isAdmin,
      plural: 'it',
    })
    console.error('Application load failed:', appRes.error?.message)
    loading.value = false
    return
  }
  application.value = appRes.data as Application
  void loadFlags(application.value.candidate?.id)
  onboarding.value = null
  onboardingError.value = false
  if (application.value.stage_key === 'hired' && application.value.employment_period_id) {
    const plan = await supabase.from('plans').select('id, status, plan_tasks(status, critical)')
      .eq('employment_period_id', application.value.employment_period_id).eq('kind', 'onboarding').maybeSingle()
    onboardingError.value = Boolean(plan.error)
    onboarding.value = plan.data
  }
  events.value = (eventsRes.data ?? []) as EventRow[]
  people.value = peopleRes.data ?? []
  channelLabels.value = Object.fromEntries((channelsRes.data ?? []).map((c) => [c.key, c.label]))

  const questions = salvageQuestions(application.value.job?.screening_questions).questions
  answerRows.value = mergeAnswers(questions, application.value.screening_answers)
  decision.value = {
    ownerId: application.value.owner_id ?? '',
    nextAction: application.value.next_action ?? '',
    nextActionDue: application.value.next_action_due ?? '',
  }
  loading.value = false
}

function setAnswer(index: number, answer: string): void {
  answerRows.value = answerRows.value.map((r, i) => (i === index ? { ...r, answer } : r))
  answersSaved.value = false
}

async function saveAnswers(): Promise<void> {
  if (!application.value) return
  answersError.value = null
  answersSaved.value = false
  answersSaving.value = true
  // RLS refuses by matching zero rows, not by erroring — select the row back.
  const { data, error: err } = await supabase
    .from('applications')
    .update({ screening_answers: answersFromRows(answerRows.value) })
    .eq('id', application.value.id)
    .select('id, updated_at')
    .maybeSingle()
  answersSaving.value = false
  if (err || !data) {
    answersError.value = friendlyReview(err?.message ?? 'row-level security')
    return
  }
  application.value = { ...application.value, updated_at: data.updated_at }
  answersSaved.value = true
}

async function saveDecision(): Promise<void> {
  if (!application.value) return
  decisionError.value = null
  decisionSaved.value = false
  const parsed = decisionInput.safeParse(decision.value)
  if (!parsed.success) {
    decisionError.value = parsed.error.issues[0]?.message ?? 'Check the decision fields.'
    return
  }
  decisionSaving.value = true
  const { data, error: err } = await supabase
    .from('applications')
    .update({
      owner_id: parsed.data.ownerId || null,
      next_action: parsed.data.nextAction || null,
      next_action_due: parsed.data.nextActionDue || null,
    })
    .eq('id', application.value.id)
    .select('updated_at, owner_id, next_action, next_action_due, owner:people!applications_owner_id_fkey(full_name)')
    .maybeSingle()
  decisionSaving.value = false
  if (err || !data) {
    decisionError.value = friendlyReview(err?.message ?? 'row-level security')
    return
  }
  const before = application.value
  application.value = { ...application.value, ...(data as Partial<Application>) }
  decisionSaved.value = true
  const live = before.in_play
  const ownerChanged = data.owner_id !== before.owner_id || data.next_action !== before.next_action
  if (live && data.owner_id && ownerChanged) handoffNotice.value = 'Assignment saved. ' + deliverySentence(await deliverNotifications(before.id))
}

async function addNote(): Promise<void> {
  if (!application.value) return
  const body = noteBody.value.trim()
  if (!body) {
    noteError.value = 'Write the note first.'
    return
  }
  noteError.value = null
  noteBusy.value = true
  const { error: err } = await supabase.from('application_events').insert({
    application_id: application.value.id,
    kind: 'note',
    body,
    actor_id: auth.personId,
  })
  noteBusy.value = false
  if (err) {
    noteError.value = friendlyReview(err.message)
    return
  }
  noteBody.value = ''
  await load()
}

/** A quick move (plan 075): the stage's first open status, through the one door. */
async function moveTo(stageKey: StageKey): Promise<void> {
  if (!application.value) return
  stageError.value = null
  const target = firstOpenStatus(subStatusRows.value, stageKey)
  if (!target) {
    stageError.value = noStatusesHint(stageLabel(stageKey))
    return
  }
  stageBusy.value = true
  const result = await setApplicationStatus([application.value.id], target.key)
  stageBusy.value = false
  if (result.error) {
    stageError.value = result.error
    return
  }
  await load()
}

function openConfirmHire(): void {
  if (!application.value) return
  // An accepted offer carries the agreed start date and pay into the hire.
  const accepted: OfferTerms | null = offerCard.value?.liveStatus() === 'accepted' ? offerCard.value.liveTerms() : null
  // 0128: no hire without an accepted offer; say so before the form, not after it.
  if (!accepted) {
    stageError.value = HIRE_NEEDS_OFFER
    return
  }
  void confirmHireDialog.value?.open({
    applicationId: application.value.id,
    candidateName: application.value.candidate?.full_name ?? '',
    candidateEmail: application.value.candidate?.email ?? null,
    candidatePhone: application.value.candidate?.phone ?? null,
    jobTitle: application.value.job?.title ?? '',
    companyId: application.value.company_id,
    startDate: accepted?.start_date,
    offerPay: offerPayTerms(accepted),
  })
}

function friendlyReview(message: string): string {
  if (/row-level security/.test(message)) return 'This action needs candidates.review in this company.'
  return friendlyRecruitmentError(message)
}

onMounted(() => {
  // "Make offer" on the job's Candidates tab lands here at #candidate-offer.
  void load().then(() => {
    if (route.hash) void nextTick(() => focusSection(route.hash.slice(1)))
  })
  void loadReasonCodes()
  // The status and source lookups load once per session (the hiring lookups store).
  void lookups.ensure()
})
</script>

<template>
  <div>
    <p v-if="error" class="error-note" role="alert">{{ error }}</p>
    <div v-if="loading" class="empty">Loading application…</div>

    <template v-else-if="application">
      <router-link
        class="back-link"
        :to="{ name: 'job', params: { jobId: application.job_id }, query: { tab: 'candidates', stage: application.stage_key } }"
      >
        ← Back to candidates
      </router-link>

      <div class="page-head">
        <div>
          <div class="eyebrow">
            Candidate · {{ application.job?.title ?? '—' }} · {{ application.job?.company?.name ?? '—' }}
          </div>
          <h1>
            <router-link
              v-if="canOpenCandidate && application.candidate"
              class="candidate-link"
              data-testid="open-candidate"
              :to="{ name: 'candidate', params: { candidateId: application.candidate.id } }"
            >
              {{ application.candidate.full_name }}
            </router-link>
            <template v-else>{{ application.candidate?.full_name ?? '—' }}</template>
          </h1>
          <p class="meta">
            <template v-if="application.candidate?.email">{{ application.candidate.email }}</template>
            <template v-else>no email</template>
            <template v-if="application.candidate?.phone"> · {{ application.candidate.phone }}</template>
            <template v-if="linkedinHref(application.candidate?.linkedin_url)">
              · <a :href="linkedinHref(application.candidate?.linkedin_url)!" target="_blank" rel="noopener noreferrer" data-testid="application-linkedin">LinkedIn ↗</a>
            </template>
            · via {{ viaLabel }}
            · received {{ new Date(application.received_at).toLocaleDateString() }}
          </p>
        </div>
        <div class="head-badges">
          <span class="badge stage-badge" :class="stageBadgeClass(application.stage_key, application.in_play)">{{ stageLabel(application.stage_key) }}</span>
          <span v-if="closure" class="badge sub-badge" data-testid="closure-badge">{{ closure }}</span>
          <span v-else-if="subStatusLabel && showSubStatus(application.sub_status_key, anyOffer)" class="badge sub-badge" :class="{ red: closedAs }" data-testid="sub-badge">{{ subStatusLabel }}</span>
          <span v-if="notRespondingNow" class="badge amber" data-testid="not-responding-badge">Not responding</span>
          <span v-if="flags?.former_employee" class="badge amber" data-testid="former-employee-badge">Former employee</span>
          <span v-if="flags?.other_applications" class="badge" data-testid="other-applications-badge">
            {{ flags.other_applications }} other application{{ flags.other_applications === 1 ? '' : 's' }}
          </span>
          <span
            v-if="contactRule"
            class="badge contact-badge"
            :class="contactRule === 'Do not contact' ? 'amber' : 'blue'"
            :title="contactRule === 'Do not contact' ? application.candidate?.do_not_contact_reason ?? undefined : undefined"
            data-testid="contact-badge"
          >
            {{ contactRule }}
          </span>
          <!-- 0140: withdrawing is possible at every stage, so it sits up here, always in sight. -->
          <button
            v-if="canReview && canWithdraw"
            class="button secondary small-btn danger-text"
            type="button"
            :disabled="stageBusy || headBusy"
            data-testid="withdraw-application"
            @click="withdrawApplication"
          >Withdraw application</button>
          <button
            v-if="canReview && closedAs"
            class="button small-btn"
            type="button"
            :disabled="headBusy"
            title="Back to the step before this close"
            data-testid="reopen-application"
            @click="reopen"
          >Reopen</button>
        </div>
      </div>
      <p v-if="headError" class="error-note" role="alert">{{ headError }}</p>

      <section class="card journey-focus" aria-label="Candidate next step">
        <div>
          <div class="eyebrow">{{ isTerminal ? 'Outcome' : 'Next action' }}</div>
          <h2 v-if="offerInPlay" data-testid="offer-next-step">{{ offerStep.title }}</h2>
          <h2 v-else>{{ !isTerminal && application.next_action ? application.next_action : guidance.title }}</h2>
          <p v-if="!isTerminal">Owner: {{ application.owner?.full_name ?? 'Not assigned' }} &middot; {{ application.next_action_due ? `Due ${application.next_action_due}` : 'No due date set' }}</p>
          <p v-if="!isTerminal && !application.owner">Assign an owner in Decision so this candidate has a clear point of contact.</p>
        </div>
        <template v-if="canReview && offerInPlay">
          <button v-if="offerStep.label" class="button" type="button" data-testid="offer-next-button" @click="runOfferStep">{{ offerStep.label }}</button>
          <button class="button secondary" type="button" @click="openHandoff('assign')">Edit assignment</button>
        </template>
        <template v-else-if="canReview && !isTerminal">
          <button v-if="application.stage_key === 'screening'" class="button" type="button" @click="openHandoff('outcome')">Record screening outcome</button>
          <button v-else class="button" type="button" @click="focusSection(guidance.target)">{{ guidance.label }}</button>
          <button class="button secondary" type="button" @click="openHandoff('assign')">Edit assignment</button>
        </template>
        <button v-else class="button secondary" type="button" @click="focusSection(guidance.target)">{{ guidance.label }}</button>
      </section>

      <HiringManagerCard
        :application-id="application.id"
        :application="hmApplication"
        :rows="subStatusRows"
        :is-hiring-manager="isHiringManager"
        @decided="load"
      />
      <p v-if="handoffNotice" class="handoff-notice" role="status">{{ handoffNotice }}</p>
      <section v-if="application.stage_key === 'hired'" class="card journey-focus" aria-label="Onboarding handoff">
        <div><div class="eyebrow">Onboarding</div>
          <h2>{{ onboarding ? onboarding.status === 'completed' ? 'Onboarding completed' : `${onboardingGaps} critical preparations outstanding` : 'Check onboarding preparations' }}</h2>
          <p v-if="onboardingError">Could not load onboarding. Try reloading the page.</p>
          <p v-else-if="!onboarding">No onboarding plan is visible with your access.</p>
          <p v-else>Open the plan to review task owners, due dates, and readiness for the first day.</p>
        </div>
        <router-link v-if="onboarding" class="button" :to="{ name: 'onboarding-plan', params: { planId: onboarding.id } }">Open onboarding</router-link>
        <router-link v-if="application.employment_period?.person_id" class="button secondary" :to="{ name: 'person', params: { personId: application.employment_period.person_id } }">View employee record</router-link>
      </section>
      <ImportedHireCard
        v-if="importedHire"
        :application-id="application.id"
        :company-id="application.company_id"
        :zoho="importedHire"
        @changed="load"
      />

      <div class="layout">
        <div class="main-column">
          <section id="candidate-review" tabindex="-1" aria-label="Candidate files">
          <ApplicationFilesCard :application-id="application.id" :company-id="application.company_id" :can-review="canReview" />
          <CandidateFilesCard
            v-if="application.candidate"
            :candidate-id="application.candidate.id"
            :can-edit="canReview"
            heading="Candidate's files — shared across their applications"
          />
          </section>
          <div id="candidate-answers" class="card" tabindex="-1">
            <div class="card-head">
              <div>
                <h2>Screening answers</h2>
                <p>Questions saved on this role. Record the candidate's responses here during screening.</p>
              </div>
            </div>
            <div v-if="!application.job" class="error-note" role="alert">The linked role is not visible. Check your access to this role.</div>
            <div v-else-if="!answerRows.length" class="empty">No questions are saved on this role. Add them on the job's Description tab and save the description.</div>
            <div class="card-body question-tools"><router-link :to="{ name: 'job', params: { jobId: application.job_id }, query: { tab: 'description' } }">View role questions</router-link><button class="button secondary small-btn" type="button" @click="refreshQuestions">Refresh questions</button></div>
            <p v-if="questionsError" class="error-note" role="alert">{{ questionsError }}</p>
            <div v-if="answerRows.length" class="card-body">
              <div v-for="(row, i) in answerRows" :key="row.question.id" class="answer-row" :class="{ orphaned: row.orphaned }">
                <label :for="`answer-${row.question.id}`" class="question">
                  {{ row.question.prompt }}
                  <span v-if="row.question.required && !row.orphaned" class="required">required</span>
                </label>
                <select
                  v-if="row.question.kind === 'yes_no'"
                  :id="`answer-${row.question.id}`"
                  :value="row.answer"
                  :disabled="!canReview || row.orphaned"
                  @change="setAnswer(i, ($event.target as HTMLSelectElement).value)"
                >
                  <option value="">Not answered</option>
                  <option value="yes">Yes</option>
                  <option value="no">No</option>
                </select>
                <select
                  v-else-if="row.question.kind === 'choice'"
                  :id="`answer-${row.question.id}`"
                  :value="row.answer"
                  :disabled="!canReview || row.orphaned"
                  @change="setAnswer(i, ($event.target as HTMLSelectElement).value)"
                >
                  <option value="">Not answered</option>
                  <option v-for="o in row.question.options ?? []" :key="o" :value="o">{{ o }}</option>
                </select>
                <textarea
                  v-else
                  :id="`answer-${row.question.id}`"
                  rows="2"
                  :value="row.answer"
                  :readonly="!canReview || row.orphaned"
                  placeholder="Not answered"
                  @input="setAnswer(i, ($event.target as HTMLTextAreaElement).value)"
                ></textarea>
              </div>
              <p v-if="answersError" class="error-note" role="alert">{{ answersError }}</p>
              <p v-if="answersSaved" class="success-note">Answers saved.</p>
              <div v-if="canReview" class="actions">
                <button class="button" type="button" :disabled="answersSaving" @click="saveAnswers">
                  {{ answersSaving ? 'Saving…' : 'Save answers' }}
                </button>
              </div>
            </div>
          </div>

          <section id="candidate-interviews" tabindex="-1" aria-label="Candidate interviews">
          <ApplicationInterviewsCard
            :application-id="application.id"
            :company-id="application.company_id"
            :can-review="canReview"
            :criteria="criteria"
          />

          </section>
          <section id="candidate-offer" tabindex="-1" aria-label="Candidate offer">
          <ApplicationOfferCard
            ref="offerCard"
            :application-id="application.id"
            :company-id="application.company_id"
            :can-review="canReview"
            :stage="application.stage_key"
            :in-play="application.in_play"
            :candidate-name="application.candidate?.full_name ?? null"
            :candidate-email="application.candidate?.email ?? null"
            @declined="load"
            @state="onOfferState"
          />
          </section>

          <div class="card">
            <div class="card-head">
              <div>
                <h2>Timeline</h2>
                <p>Stage changes, outreach and notes, newest first.</p>
              </div>
            </div>
            <form v-if="canReview" class="note-form" @submit.prevent="addNote">
              <textarea id="note-body" v-model="noteBody" rows="2" placeholder="Add a note for the team…"></textarea>
              <div class="note-actions">
                <p v-if="noteError" class="error-note" role="alert">{{ noteError }}</p>
                <button class="button secondary small-btn" type="submit" :disabled="noteBusy">Add note</button>
              </div>
            </form>
            <div v-if="!events.length" class="empty">Nothing recorded yet.</div>
            <div v-else>
              <div v-for="e in events" :key="e.id" class="event-row">
                <span class="badge">{{ eventLabel(e) }}</span>
                <div class="row-text">
                  <strong>{{ eventText(e) }}</strong>
                  <small>{{ new Date(e.created_at).toLocaleString() }} · {{ e.actor?.full_name ?? 'system' }}</small>
                </div>
              </div>
            </div>
          </div>
        </div>

        <aside class="side-column">
          <div id="candidate-decision" class="card decision-panel" tabindex="-1">
            <div class="card-head">
              <div>
                <h2>Decision</h2>
                <p>Who acts next, on what, and by when.</p>
              </div>
            </div>
            <div class="card-body">
              <p>Use the guided actions above to assign work and record outcomes.</p>
              <details><summary>Manual assignment fields</summary>
              <div class="field">
                <label for="decision-owner">Owner</label>
                <select id="decision-owner" v-model="decision.ownerId" :disabled="!canReview">
                  <option value="">Unassigned</option>
                  <option v-for="p in people" :key="p.id" :value="p.id">{{ p.full_name }}</option>
                </select>
              </div>
              <div class="field">
                <label for="decision-next">Next action</label>
                <input id="decision-next" v-model="decision.nextAction" maxlength="200" :readonly="!canReview" placeholder="e.g. Phone screen" />
              </div>
              <div class="field">
                <label for="decision-due">Due</label>
                <input id="decision-due" v-model="decision.nextActionDue" type="date" :readonly="!canReview" />
              </div>
              <p v-if="decisionError" class="error-note" role="alert">{{ decisionError }}</p>
              <p v-if="decisionSaved" class="success-note">Decision saved.</p>
              <div v-if="canReview" class="actions">
                <button class="button" type="button" :disabled="decisionSaving" @click="saveDecision">
                  {{ decisionSaving ? 'Saving…' : 'Save decision' }}
                </button>
              </div>

              </details>
              <template v-if="canReview">
                <h3 class="sub-heading">Stage</h3>
                <p v-if="stageError" class="error-note" role="alert">{{ stageError }}</p>
                <div class="stage-actions">
                  <button
                    class="button secondary small-btn"
                    type="button"
                    :disabled="stageBusy || statusLocked"
                    :title="closure ? 'Reopen the job to set a status.' : undefined"
                    data-testid="log-outreach"
                    @click="statusDialog?.open()"
                  >
                    Set status
                  </button>
                  <router-link
                    v-if="application.stage_key === 'hired' && application.employment_period?.person_id"
                    class="button secondary small-btn"
                    :to="{ name: 'person', params: { personId: application.employment_period.person_id } }"
                  >
                    Open employee profile
                  </router-link>
                  <template v-else-if="!isTerminal">
                    <button
                      v-if="application.stage_key === 'interview'"
                      class="button secondary small-btn"
                      type="button"
                      :disabled="stageBusy"
                      @click="moveTo('offer')"
                    >
                      Prepare offer
                    </button>
                    <button
                      v-if="application.stage_key === 'offer' && mayConfirmHire(liveOffer?.status)"
                      class="button small-btn"
                      type="button"
                      :disabled="stageBusy"
                      @click="openConfirmHire"
                    >
                      Confirm hire
                    </button>
                    <button
                      class="button secondary small-btn"
                      type="button"
                      :disabled="stageBusy"
                      @click="rejectDialog?.open('reject', application.candidate?.full_name ?? '', [application.id], application.stage_key)"
                    >
                      Reject
                    </button>
                  </template>
                  <p v-else-if="closure" class="reason" data-testid="closure-line">{{ closure }}</p>
                  <p v-else-if="application.rejected_reason" class="reason">Rejected: {{ application.rejected_reason }}</p>
                  <p v-else-if="application.withdrawn_reason" class="reason">Withdrawn: {{ application.withdrawn_reason }}</p>
                </div>
              </template>
            </div>
          </div>
        </aside>
      </div>
    </template>

    <CandidateHandoffDialog
      ref="handoffDialog"
      :people="people"
      :save="saveHandoff"
      :reject-statuses="rejectStatuses"
      :reasons="reasonCodes"
    />
    <RejectApplicationDialog ref="rejectDialog" :rows="subStatusRows" @decided="afterClose" />
    <StatusDialog ref="statusDialog" :applications="outreachApplications" :rows="subStatusRows" :stage-key="application?.stage_key ?? ''" :skip="application?.job?.skip_statuses ?? []" @logged="load" />
    <AddEmployeeDialog ref="confirmHireDialog" @created="load" />
  </div>
</template>

<style scoped>
.handoff-notice { padding: 12px 16px; background: #f4f6ef; border: 1px solid var(--line); border-radius: 8px; font-size: 12px; }
summary { cursor: pointer; margin-bottom: 12px; font-size: 12px; }
.journey-focus { padding: 20px 24px; margin-bottom: 20px; display: flex; align-items: center; gap: 12px; flex-wrap: wrap; }
.journey-focus > div { flex: 1; min-width: 220px; }
.journey-focus h2 { font-size: 16px; margin: 6px 0; }
.journey-focus p { color: var(--muted); font-size: 12px; margin: 6px 0; }
section[id], #candidate-decision { scroll-margin-top: 20px; }

.back-link {
  display: inline-block;
  font-size: 11px;
  color: var(--muted);
  text-decoration: none;
  margin-bottom: 14px;
}
.back-link:hover { color: var(--green); text-decoration: underline; }
.page-head {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 16px;
  flex-wrap: wrap;
  margin-bottom: 22px;
}
.meta { margin: 4px 0 0; font-size: 11px; color: var(--muted); }
.candidate-link { color: inherit; text-decoration: none; }
.candidate-link:hover { color: var(--green); text-decoration: underline; }
.head-badges { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; }
.sub-badge { background: #f0f1ef; color: var(--muted); }
#candidate-review { display: flex; flex-direction: column; gap: 18px; }
.layout { display: grid; grid-template-columns: minmax(0, 1fr) 320px; gap: 18px; align-items: start; }
@media (max-width: 960px) { .layout { grid-template-columns: 1fr; } }
.main-column, .side-column { display: flex; flex-direction: column; gap: 18px; }
.question-tools { display: flex; gap: 14px; align-items: center; }
.main-column #candidate-interviews { order: v-bind("application?.stage_key === 'interview' ? -1 : 0"); }
.main-column #candidate-offer { order: v-bind("application?.stage_key === 'offer' ? -1 : 0"); }
.answer-row { display: grid; gap: 7px; margin-bottom: 16px; }
.answer-row.orphaned { opacity: 0.7; }
.question { font-size: 11px; font-weight: 550; color: #566653; display: flex; gap: 8px; align-items: center; }
.required { font-size: 11px; text-transform: uppercase; letter-spacing: 0.06em; color: var(--muted); font-weight: 500; }
.answer-row select, .answer-row textarea, .note-form textarea {
  width: 100%;
  border: 1px solid #dce3d7;
  padding: 9px 11px;
  background: #fff;
  color: var(--ink);
  font-size: 12px;
  font-family: inherit;
  resize: vertical;
}
.answer-row textarea[readonly] { background: #fafbf9; }
.success-note { margin: 10px 0 0; font-size: 12px; color: #3e744e; }
.actions { display: flex; justify-content: flex-end; margin-top: 12px; }
.note-form { padding: 14px 24px; border-bottom: 1px solid var(--line); background: #fafbf9; }
.note-actions { display: flex; justify-content: space-between; align-items: center; gap: 12px; margin-top: 8px; }
.note-actions .error-note { margin: 0; flex: 1; }
.event-row { display: flex; align-items: flex-start; gap: 13px; padding: 13px 24px; border-top: 1px solid #edf0eb; }
.row-text { flex: 1; min-width: 0; }
.row-text strong { display: block; font-size: 12px; font-weight: 500; white-space: pre-wrap; }
.row-text small { display: block; font-size: 11px; color: var(--muted); margin-top: 3px; }
.sub-heading { font-size: 11px; font-weight: 600; letter-spacing: 0.06em; text-transform: uppercase; color: var(--muted); margin: 20px 0 10px; }
.stage-actions { display: flex; gap: 7px; flex-wrap: wrap; }
.reason { margin: 0; font-size: 12px; line-height: 1.6; }
.small-btn { font-size: 11px; padding: 7px 11px; text-decoration: none; }
</style>
