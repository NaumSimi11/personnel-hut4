<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { supabase } from '@/lib/supabase'
import { useAuthStore } from '@/stores/auth'
import { candidateQueue, candidateNextStep } from '@/lib/hiringJourney'
import { useDialogStore } from '@/stores/dialogs'
import JobStepper from '@/components/JobStepper.vue'
import JobSetupTab from '@/components/job/JobSetupTab.vue'
import JobActivityPanel from '@/components/JobActivityPanel.vue'
import JobCandidatesTab from '@/components/job/JobCandidatesTab.vue'
import JobBackDialog from '@/components/job/JobBackDialog.vue'
import { missingRecordMessage } from '@/lib/missingRecord'
import AfterFillCard from '@/components/AfterFillCard.vue'
import { STAGES, STAGE_LABEL, stageName, type StageKey } from '@/lib/stageStatuses'
import { LIST_PAGE } from '@/lib/pageAll'
import { useHiringLookupsStore } from '@/stores/hiringLookups'
import {
  currentStep,
  friendlyJobsError,
  friendlyRecruitmentError,
  isPublished,
  filledNote,
  jobHeadcount,
  salvageQuestions,
  type ChannelLite,
  type JobDetail,
} from '@/lib/jobWorkspace'
import { JOB_TABS, draftJobStep, jobBackWaiting, legacyTab, liveChannelOnReadyJob, manualJobStatusOptions, type JobBackTarget, type JobTabId } from '@/lib/hiringFlow'
import { JOB_STATUS_LABEL } from '@/lib/hiringTabs'
import { jobPageDelete } from '@/lib/hiringDelete'
import { FILE_BUCKET } from '@/lib/applicationFiles'

/**
 * One approved role's workspace, in four tabs a recruiter works left to
 * right (plan 2026-11-30): Overview (status, next step, the candidates
 * waiting) · Setup (team → description → channels → promotion, one
 * checklist) · Candidates (JobCandidatesTab: by stage, ?stage=) · Activity.
 * The active tab is ?tab=; old tab ids (board, applications, description, …)
 * land on their new home.
 */

type Job = JobDetail

type ApplicationRow = {
  id: string
  stage_key: string
  sub_status_key: string | null
  in_play: boolean
  closed_at: string | null
  closed_reason: string | null
  received_at: string
  employment_period_id: string | null
  next_action: string | null
  next_action_due: string | null
  source_key: string | null
  source: { label: string } | null
  candidate: {
    id: string
    full_name: string
    email: string | null
    phone: string | null
    do_not_contact: boolean
    contact_again_after: string | null
  } | null
  owner: { full_name: string } | null
  employment_period: { person_id: string } | null
}

const route = useRoute()
const router = useRouter()
const auth = useAuthStore()
const jobId = route.params.jobId as string

const job = ref<Job | null>(null)
const lookups = useHiringLookupsStore()
// The header numbers come from the database (opening_counts, 0097), not from
// the Overview's bounded lists below.
const counts = ref({ in_play: 0, hired: 0, total: 0 })
const stageInPlay = ref<Record<string, number>>({})
const stageClosed = ref<Record<string, number>>({})
const queueRows = ref<ApplicationRow[]>([])
const hiredRows = ref<ApplicationRow[]>([])
const channels = ref<ChannelLite[]>([])
const loading = ref(true)
const error = ref<string | null>(null)
const appError = ref<string | null>(null)
const actionError = ref<string | null>(null)
const statusError = ref<string | null>(null)
const statusBusy = ref(false)

const dialogs = useDialogStore()
const activityPanel = ref<InstanceType<typeof JobActivityPanel> | null>(null)

const activeTab = computed<JobTabId>(() => {
  const raw = route.query.tab
  const id = Array.isArray(raw) ? raw[0] : raw
  return legacyTab(id ?? undefined)
})

function selectTab(id: JobTabId): void {
  router.replace({ query: { tab: id } })
}

const canEdit = computed(() => (job.value ? auth.can(job.value.company_id, 'jobs.edit') : false))
// A hint only: the pool RPCs and RLS decide (plan 052).
const canSource = computed(() => auth.isAdmin || auth.canAnywhere('candidates.source'))
// A hint only: set_application_status decides (plan 068).
const canReview = computed(() => (job.value ? auth.can(job.value.company_id, 'candidates.review') : false))
// A hint only: advance_offer decides who approves (0104 routes).
const canApproveOffer = computed(() => (job.value ? auth.can(job.value.company_id, 'offer.approve') : false))
const hiredCount = computed(() => counts.value.hired)
const activeCount = computed(() => counts.value.in_play)
const actionQueue = computed(() => candidateQueue(queueRows.value))
const liveChannels = computed(() => channels.value.filter(isPublished).length)
const liveChannelNote = computed(() => (job.value ? liveChannelOnReadyJob(job.value.status, channels.value) : null))
// A draft role has nothing in it yet, and four tiles reading zero say so less
// clearly than the status card above them already does.
const hasNumbersWorthShowing = computed(
  () => liveChannels.value > 0 || activeCount.value > 0 || hiredCount.value > 0,
)

const step = computed(() =>
  currentStep({
    status: job.value?.status ?? 'draft',
    channels: channels.value,
    applications: counts.value.total,
    hired: hiredCount.value,
  }),
)

// The status picker: only the moves made by hand (the job opens and fills
// itself). Back to Draft/Ready from a live job asks for approval (0138); while
// one such ask waits, the picker offers only the direct moves.
const pendingBack = ref<JobBackTarget | null>(null)
const pendingBackId = ref<string | null>(null)
const pendingBackBy = ref<string | null>(null)
const withdrawBackBusy = ref(false)
// A hint only: cancel_job_back (0138) lets the requester or anyone with jobs.edit withdraw.
const canWithdrawBack = computed(() => Boolean(pendingBackId.value) && (canEdit.value || pendingBackBy.value === auth.personId))
const backDialog = ref<InstanceType<typeof JobBackDialog> | null>(null)
const statusOptions = computed(() =>
  job.value ? manualJobStatusOptions(job.value.status).filter((o) => !o.needsApproval || !pendingBack.value) : [],
)
// A draft's one next step (HR, 16 Dec): Make the job Ready, or what is missing first.
const draftStep = computed(() => (job.value ? draftJobStep(job.value) : null))
const statusLabel = computed(() => (job.value ? (JOB_STATUS_LABEL[job.value.status] ?? job.value.status) : ''))
const questionCount = computed(() => (job.value ? salvageQuestions(job.value.screening_questions).questions.length : 0))
const statusChoice = ref('')
const headcount = computed(() => (job.value ? jobHeadcount(job.value) : 1))
const atOfferCount = computed(() => stageInPlay.value.offer ?? 0)
const withdrawBusy = ref(false)

// The pipeline by stage counts who is still in play there (and every hire);
// the rest — rejected, withdrawn, closed with the job — are counted once, as finished.
const stageCounts = computed(() => {
  const counted = (s: StageKey) => (s === 'hired' ? counts.value.hired : (stageInPlay.value[s] ?? 0))
  const byStage = STAGES.map((s) => ({ key: s, label: STAGE_LABEL[s], count: counted(s) }))
  const finished = Math.max(0, counts.value.total - counts.value.in_play - counts.value.hired)
  return [...byStage, { key: 'finished', label: 'Finished', count: finished }].filter((c) => c.count > 0)
})
const inInterview = computed(() => stageCounts.value.find((c) => c.key === 'interview')?.count ?? 0)

function jobBadgeClass(status: string): string {
  if (status === 'open') return 'green'
  if (status === 'filled' || status === 'ready') return 'blue'
  if (status === 'on_hold') return 'amber'
  return ''
}

function stageBadgeClass(stage: string, inPlay = true): string {
  if (stage === 'hired') return 'green'
  if (!inPlay) return ''
  if (stage === 'offer') return 'amber'
  return 'blue'
}

async function loadJob(): Promise<void> {
  error.value = null
  const { data, error: err } = await supabase
    .from('jobs')
    .select(
      `id, title, description, description_revision, screening_questions, scorecard_criteria, status, company_id, custom, hiring_manager_id, skip_statuses,
       company:companies(name, short_code),
       hiring_manager:people!jobs_hiring_manager_id_fkey(full_name),
       request:hiring_requests(title, headcount, target_start_date,
         hiring_manager:people!hiring_requests_hiring_manager_id_fkey(full_name))`,
    )
    .eq('id', jobId)
    .maybeSingle()
  if (err || !data) {
    error.value = missingRecordMessage({
      noun: 'job',
      lookupFailed: Boolean(err),
      seesEverything: auth.isAdmin,
      plural: 'it',
    })
    console.error('Job load failed:', err?.message)
    return
  }
  job.value = data as Job
}

const APPLICATION_COLUMNS = `id, stage_key, sub_status_key, in_play, closed_at, closed_reason, received_at, employment_period_id, next_action, next_action_due, source_key,
       source:candidate_sources!applications_source_key_fkey(label),
       candidate:candidates(id, full_name, email, phone, do_not_contact, contact_again_after),
       owner:people!applications_owner_id_fkey(full_name),
       employment_period:employment_periods!applications_employment_period_id_fkey(person_id)`

/** The header counts and the Overview lists; the Candidates tab loads its own rows. */
async function loadApplications(): Promise<void> {
  await Promise.all([loadCounts(), loadOverviewLists()])
}

/** Overview's action queue and hired list: their own bounded queries, not the paged list. */
async function loadOverviewLists(): Promise<void> {
  const [queue, hired] = await Promise.all([
    supabase
      .from('applications')
      .select(APPLICATION_COLUMNS)
      .eq('job_id', jobId)
      .eq('in_play', true)
      .order('next_action_due', { ascending: true, nullsFirst: false })
      .order('id')
      .limit(LIST_PAGE),
    supabase.from('applications').select(APPLICATION_COLUMNS).eq('job_id', jobId).eq('stage_key', 'hired').order('id').limit(LIST_PAGE),
  ])
  appError.value = null
  if (queue.error || hired.error) {
    appError.value = 'Could not load applications. Check your access and connection.'
    console.error('Overview lists load failed:', (queue.error ?? hired.error)?.message)
    return
  }
  queueRows.value = (queue.data ?? []) as unknown as ApplicationRow[]
  hiredRows.value = (hired.data ?? []) as unknown as ApplicationRow[]
}

/** opening_counts for the header, and who is in play at each open stage (head-only counts). */
async function loadCounts(): Promise<void> {
  const openStages = STAGES.filter((s) => s !== 'hired')
  const headCount = (s: StageKey, inPlay: boolean) =>
    supabase.from('applications').select('id', { count: 'exact', head: true }).eq('job_id', jobId).eq('in_play', inPlay).eq('stage_key', s)
  const [summary, ...perStage] = await Promise.all([
    supabase.rpc('opening_counts', { p_job_ids: [jobId] }),
    ...openStages.map((s) => headCount(s, true)),
    ...openStages.map((s) => headCount(s, false)),
  ])
  if (summary.error) {
    console.error('Opening counts load failed:', summary.error.message)
    return
  }
  const row = ((summary.data ?? []) as { in_play: number; hired: number; total: number }[])[0]
  counts.value = { in_play: row?.in_play ?? 0, hired: row?.hired ?? 0, total: row?.total ?? 0 }
  stageInPlay.value = Object.fromEntries(openStages.map((s, i) => [s, perStage[i].count ?? 0]))
  stageClosed.value = Object.fromEntries(openStages.map((s, i) => [s, perStage[openStages.length + i].count ?? 0]))
}

async function loadChannels(): Promise<void> {
  const { data } = await supabase
    .from('job_channels')
    .select('channel_key, status, published_revision')
    .eq('job_id', jobId)
  channels.value = (data ?? []) as ChannelLite[]
}

/** The move back to Draft/Ready waiting for its approval, if any (RLS: jobs.view). */
async function loadPendingBack(): Promise<void> {
  const { data, error: err } = await supabase
    .from('job_status_requests')
    .select('id, to_status, requested_by')
    .eq('job_id', jobId)
    .eq('status', 'pending')
    .maybeSingle()
  if (err) {
    console.error('Pending job status request load failed:', err.message)
    return
  }
  pendingBack.value = (data?.to_status as JobBackTarget | undefined) ?? null
  pendingBackId.value = data?.id ?? null
  pendingBackBy.value = data?.requested_by ?? null
}

function onBackRequested(to: JobBackTarget): void {
  pendingBack.value = to
  statusChoice.value = ''
  void loadPendingBack()
}

/** Withdraw the move back still waiting for approval (cancel_job_back, 0138), then reload. */
async function withdrawBack(): Promise<void> {
  const id = pendingBackId.value
  if (!id || !pendingBack.value) return
  const ok = await dialogs.confirmAction({
    title: `Withdraw the request to move this job back to ${pendingBack.value === 'ready' ? 'Ready' : 'Draft'}?`,
    hint: 'The approvers will no longer see it. You can ask again later.',
    confirmLabel: 'Withdraw request',
  })
  if (!ok) return
  statusError.value = null
  withdrawBackBusy.value = true
  const { error: err } = await supabase.rpc('cancel_job_back', { p_request_id: id })
  withdrawBackBusy.value = false
  if (err) {
    console.error('cancel_job_back failed:', err.message)
    statusError.value = err.message
  }
  await Promise.all([loadJob(), loadPendingBack()])
}

async function applyStatus(): Promise<void> {
  const to = statusChoice.value
  if (!to || !job.value) return
  const option = statusOptions.value.find((o) => o.to === to)
  if (option?.needsApproval) {
    backDialog.value?.open(job.value.id, to as JobBackTarget)
    return
  }
  await setStatus(to)
  if (!statusError.value) statusChoice.value = ''
}

/**
 * Everyone still in play on a filled job, closed at once (withdraw_in_play,
 * 0096): each keeps their status and gets the closure mark "Position
 * filled.". Asked first, naming how many and how many have an offer out.
 */
async function withdrawRest(): Promise<void> {
  if (!job.value) return
  const n = activeCount.value
  const offers = atOfferCount.value
  const ok = await dialogs.confirmAction({
    title: `Withdraw the ${n} ${n === 1 ? 'candidate' : 'candidates'} still in play?`,
    hint: `They keep their status and are marked Job closed, with the reason "Position filled."${offers ? ` ${offers} of them ${offers === 1 ? 'has' : 'have'} an offer out.` : ''} The hires stay as they are.`,
    confirmLabel: 'Withdraw them',
    danger: true,
  })
  if (!ok) return
  actionError.value = null
  withdrawBusy.value = true
  const { error: err } = await supabase.rpc('withdraw_in_play', { p_job_id: job.value.id })
  withdrawBusy.value = false
  if (err) {
    actionError.value = friendlyCandidatesError(err.message)
    return
  }
  await loadApplications()
}

async function setStatus(to: string): Promise<void> {
  if (!job.value) return
  statusError.value = null
  statusBusy.value = true
  const { data, error: err } = await supabase
    .from('jobs')
    .update({ status: to })
    .eq('id', job.value.id)
    .select('status')
    .maybeSingle()
  statusBusy.value = false
  if (err || !data) {
    statusError.value = friendlyJobsError(err?.message ?? 'row-level security')
    return
  }
  job.value = { ...job.value, status: data.status }
}

function onChannelsChanged(next: ChannelLite[]): void {
  channels.value = next
}

async function onHired(): Promise<void> {
  await Promise.all([loadApplications(), loadJob()])
}

/**
 * Delete the job itself (plan 064, 0141). An empty job goes straight from
 * the table; a closed one goes with its candidates' applications through
 * delete_closed_job, which hands back the files Storage still holds.
 */
const deleteVerdict = computed(() =>
  jobPageDelete({ status: job.value?.status ?? '', applications: counts.value.total, hired: counts.value.hired }),
)

async function deleteEmpty(id: string): Promise<boolean> {
  const { data, error: err } = await supabase.from('jobs').delete().eq('id', id).select('id')
  if (err) {
    statusError.value = friendlyJobsError(err.message)
    return false
  }
  // A row the policies filtered away comes back with no error and no rows.
  if (!data?.length) {
    statusError.value = 'That job was not deleted — you may not have permission to.'
    return false
  }
  return true
}

async function deleteWithCandidates(id: string): Promise<boolean> {
  const { data, error: err } = await supabase.rpc('delete_closed_job', { p_job_id: id })
  if (err) {
    statusError.value = err.message
    console.error('Delete closed job failed:', err.message)
    return false
  }
  const paths = ((data ?? {}) as { storage_paths?: string[] }).storage_paths ?? []
  if (paths.length) {
    const { error: fileErr } = await supabase.storage.from(FILE_BUCKET).remove(paths)
    if (fileErr) console.error('Application files not removed:', fileErr.message)
  }
  return true
}

async function removeJob(): Promise<void> {
  if (!job.value || !deleteVerdict.value.canDelete) return
  const total = counts.value.total
  const withCandidates = deleteVerdict.value.withCandidates
  const ok = await dialogs.confirmAction({
    title: `Delete ${job.value.title}?`,
    hint: withCandidates
      ? `This also deletes its ${total} application${total === 1 ? '' : 's'}, with their interviews, offers, files and history. The candidates stay in the talent pool. This cannot be undone.`
      : 'Its applicant list is empty, so nothing is lost. This cannot be undone — close it instead if you only want it out of the way.',
    confirmLabel: 'Delete job',
    danger: true,
  })
  if (!ok) return
  statusError.value = null
  statusBusy.value = true
  const removed = withCandidates ? await deleteWithCandidates(job.value.id) : await deleteEmpty(job.value.id)
  statusBusy.value = false
  if (!removed) return
  void router.push({ name: 'hiring', query: { tab: 'openings' } })
}

function friendlyCandidatesError(message: string): string {
  if (/row-level security/.test(message)) return 'This action needs candidates.review in this company.'
  return friendlyRecruitmentError(message)
}

onMounted(async () => {
  loading.value = true
  await loadJob()
  if (job.value) await Promise.all([loadApplications(), loadChannels(), loadPendingBack(), lookups.ensure()])
  loading.value = false
})
</script>

<template>
  <div>
    <p v-if="error" class="error-note" role="alert">{{ error }}</p>
    <div v-if="loading" class="empty">Loading job…</div>

    <template v-else-if="job">
      <router-link :to="{ name: 'hiring' }" class="back-link">← Back to Hiring</router-link>
      <div class="page-head">
        <div>
          <div class="eyebrow">Recruitment / {{ job.company?.name ?? '—' }}</div>
          <h1>{{ job.title }}</h1>
          <p v-if="job.request" class="job-meta">
            From hiring request "{{ job.request.title }}" · headcount {{ job.request.headcount }}
            <template v-if="job.request.target_start_date"> · target start {{ job.request.target_start_date }}</template>
          </p>
        </div>
        <span class="badge" :class="jobBadgeClass(job.status)">{{ job.status.replace('_', ' ') }}</span>
      </div>

      <JobStepper :current="step" />

      <div class="tabs" role="tablist" aria-label="Job workspace">
        <button
          v-for="tab in JOB_TABS"
          :key="tab.id"
          class="tab"
          :class="{ active: activeTab === tab.id }"
          type="button"
          role="tab"
          :aria-selected="activeTab === tab.id"
          @click="selectTab(tab.id)"
        >
          {{ tab.label }}
          <span v-if="tab.id === 'candidates' && counts.total" class="count">{{ counts.total }}</span>
        </button>
      </div>

      <section v-if="activeTab === 'overview'" class="card journey-focus" aria-label="Role next step">
        <div>
          <div class="eyebrow">Next action</div>
          <h2>{{ appError ? 'Candidate status unavailable' : actionQueue.length ? 'Keep candidates moving' : hiredCount ? 'Continue the hiring handoff' : job.status === 'draft' ? 'Prepare this role' : 'Find your next colleague' }}</h2>
          <p>{{ appError ? 'Reload the page to check candidate progress.' : actionQueue.length ? `${actionQueue.length} active candidates. Review due actions and assign an owner to each candidate.` : hiredCount ? 'Open a hired candidate to continue to their employee record and onboarding.' : draftStep ? draftStep.line : 'Publish a channel under Setup, or add candidates directly under Candidates.' }}</p>
          <p v-if="liveChannelNote" data-testid="live-channel-note">{{ liveChannelNote }}</p>
          <p v-if="['on_hold', 'closed', 'filled'].includes(job.status)">This role is {{ job.status.replace('_', ' ') }}. Review its status before starting new recruitment activity.</p>
          <small>Hiring manager: {{ job.hiring_manager?.full_name ?? 'Not assigned (set it in Setup)' }}<template v-if="job.request?.target_start_date"> &middot; Target start: {{ job.request.target_start_date }}</template></small>
        </div>
        <button class="button" type="button" @click="selectTab(actionQueue.length || hiredCount ? 'candidates' : 'setup')">{{ actionQueue.length || hiredCount ? 'View candidates' : 'Go to Setup' }}</button>
      </section>

      <!-- Overview -->
      <div v-if="activeTab === 'overview'">
        <AfterFillCard v-if="job.status === 'filled'" :job-id="job.id" :can-review="canReview" @changed="loadApplications()" />
        <section class="card journey-queue" aria-label="Candidate next actions">
          <div class="card-head"><div><h2>Candidate next actions</h2><p>Due dates first. Open a candidate to review, interview, or agree an offer.</p></div></div>
          <p v-if="appError" class="error-note" role="alert">{{ appError }}</p>
          <div v-else-if="!actionQueue.length" class="empty">No active candidates awaiting a next step.</div>
          <div v-for="a in actionQueue" v-else :key="a.id" class="journey-candidate">
            <div><router-link :to="{ name: 'application', params: { applicationId: a.id } }"><strong>{{ a.candidate?.full_name ?? 'Candidate' }}</strong></router-link>
              <p>{{ a.next_action || candidateNextStep(a.stage_key).title }}</p>
              <small>{{ a.owner?.full_name ?? 'Owner needed' }} &middot; {{ a.next_action_due ? `Due ${a.next_action_due}` : 'No due date set' }}</small>
            </div>
            <span class="badge" :class="stageBadgeClass(a.stage_key, a.in_play)">{{ stageName(a.stage_key) }}</span>
            <router-link class="button secondary small-btn" :to="{ name: 'application', params: { applicationId: a.id } }">{{ candidateNextStep(a.stage_key).label }}</router-link>
          </div>
        </section>
        <section v-if="hiredCount" class="card journey-queue" aria-label="Hired candidates">
          <div class="card-head"><div><h2>Hired &middot; continue to onboarding</h2><p>Review each new colleague's preparations and employee record.</p></div></div>
          <div v-for="a in hiredRows" :key="a.id" class="journey-candidate">
            <div><strong>{{ a.candidate?.full_name ?? 'New colleague' }}</strong><p>Hire confirmed</p></div>
            <router-link class="button secondary small-btn" :to="{ name: 'application', params: { applicationId: a.id } }">View onboarding handoff</router-link>
          </div>
        </section>
        <div v-if="hasNumbersWorthShowing" class="metrics">
          <div class="card metric-tile">
            <span class="metric-label">Live listings</span>
            <span class="metric-value">{{ liveChannels }}</span>
          </div>
          <div class="card metric-tile">
            <span class="metric-label">Active candidates</span>
            <span class="metric-value">{{ activeCount }}</span>
          </div>
          <div class="card metric-tile">
            <span class="metric-label">In interview</span>
            <span class="metric-value">{{ inInterview }}</span>
          </div>
          <div class="card metric-tile">
            <span class="metric-label">Hired</span>
            <span class="metric-value">{{ hiredCount }} / {{ headcount }}</span>
          </div>
        </div>

        <div class="card">
          <div class="card-head">
            <div>
              <h2 data-testid="job-status-text">Status: {{ statusLabel }}</h2>
              <p>The job opens when its first listing goes live and fills itself with the last hire; it can pause or close without losing candidates.</p>
            </div>
            <div v-if="canEdit" class="row-actions">
              <button
                v-if="draftStep"
                class="button small-btn"
                type="button"
                :disabled="statusBusy || !draftStep.canMakeReady"
                data-testid="job-make-ready"
                @click="setStatus('ready')"
              >
                {{ statusBusy ? 'Saving…' : 'Make the job Ready' }}
              </button>
              <template v-if="statusOptions.length">
                <select v-model="statusChoice" class="status-picker" :disabled="statusBusy" aria-label="Change status" data-testid="job-status-picker">
                  <option value="">Change status…</option>
                  <option v-for="o in statusOptions" :key="o.to" :value="o.to">{{ o.label }}</option>
                </select>
                <button
                  class="button secondary small-btn"
                  type="button"
                  :disabled="statusBusy || !statusChoice"
                  data-testid="job-status-apply"
                  @click="applyStatus"
                >
                  {{ statusBusy ? 'Saving…' : 'Apply' }}
                </button>
              </template>
              <button
                class="button secondary small-btn danger-text"
                type="button"
                :disabled="statusBusy || !deleteVerdict.canDelete"
                :title="deleteVerdict.reason ?? (deleteVerdict.withCandidates
                  ? 'A closed job can go with its candidates\' applications.'
                  : 'Nothing was ever received for this job, so it can go.')"
                data-testid="job-delete"
                @click="removeJob"
              >
                Delete job
              </button>
            </div>
          </div>
          <p v-if="pendingBack" class="pending-back">
            <span data-testid="job-back-pending">{{ jobBackWaiting(pendingBack) }}</span>
            <button
              v-if="canWithdrawBack"
              class="button secondary small-btn"
              type="button"
              :disabled="withdrawBackBusy"
              data-testid="job-back-withdraw"
              @click="withdrawBack"
            >Withdraw</button>
          </p>
          <p v-if="draftStep" class="draft-step" data-testid="job-draft-step">{{ draftStep.line }}</p>
          <p v-if="statusError" class="error-note" role="alert" style="margin: 16px 24px">{{ statusError }}</p>
          <div v-if="job.status === 'filled'" class="filled-note" data-testid="job-filled-note">
            <span>{{ filledNote(activeCount) }}</span>
            <button
              v-if="canReview && activeCount > 0"
              class="button secondary small-btn"
              type="button"
              :disabled="withdrawBusy"
              data-testid="job-withdraw-rest"
              @click="withdrawRest"
            >
              {{ withdrawBusy ? 'Withdrawing…' : 'Withdraw the rest' }}
            </button>
          </div>
          <dl class="detail-grid">
            <div>
              <dt>Description</dt>
              <dd>{{ (job.description ?? '').trim() ? `Revision ${job.description_revision}` : 'Not written yet' }}</dd>
            </div>
            <div>
              <dt>Screening questions</dt>
              <dd>{{ questionCount || 'None' }}</dd>
            </div>
            <div>
              <dt>Pipeline</dt>
              <dd>
                <template v-if="counts.total">
                  <span v-for="c in stageCounts" :key="c.key" class="stage-count">{{ c.label }} {{ c.count }}</span>
                </template>
                <template v-else>No candidates yet</template>
              </dd>
            </div>
            <div>
              <dt>Next step</dt>
              <dd>
                <template v-if="draftStep">{{ draftStep.line }}</template>
                <template v-else-if="step === 'request'">Write the description in Setup — the job becomes Ready when it's saved.</template>
                <template v-else-if="step === 'job'">Publish a listing in Setup, step 3 Channels.</template>
                <template v-else-if="step === 'publish'">Candidates will appear under Candidates.</template>
                <template v-else-if="step === 'applications'">Move candidates under Candidates through screening and interview to an offer.</template>
                <template v-else-if="job.status === 'filled'">Filled — withdraw the candidates still in play when you are ready.</template>
                <template v-else>Hired — the job fills itself once the headcount is met.</template>
              </dd>
            </div>
          </dl>
        </div>
      </div>

      <!-- Setup -->
      <JobSetupTab v-else-if="activeTab === 'setup'" :job="job" :can-edit="canEdit" @changed="loadJob" @channels="onChannelsChanged" />

      <!-- Candidates: one stage at a time -->
      <JobCandidatesTab
        v-else-if="activeTab === 'candidates'"
        :job="job"
        :can-review="canReview"
        :can-approve-offer="canApproveOffer"
        :can-source="canSource"
        :stage-in-play="stageInPlay"
        :stage-closed="stageClosed"
        :hired-count="hiredCount"
        :total="counts.total"
        @changed="loadApplications"
        @hired="onHired"
      />

      <!-- Activity -->
      <JobActivityPanel v-else-if="activeTab === 'activity'" ref="activityPanel" :job-id="job.id" />
      <JobBackDialog ref="backDialog" @requested="onBackRequested" />
    </template>

  </div>
</template>

<style scoped>
.journey-focus { padding: 20px 24px; margin-bottom: 18px; display: flex; align-items: center; justify-content: space-between; gap: 18px; flex-wrap: wrap; }
.journey-focus h2 { margin: 5px 0; }
.journey-focus p, .journey-candidate p { margin: 6px 0; font-size: 12px; }
.journey-focus small, .journey-candidate small { color: var(--muted); }
.journey-queue { margin-bottom: 18px; }
.journey-candidate { padding: 16px 24px; border-top: 1px solid var(--line); display: flex; align-items: center; gap: 16px; flex-wrap: wrap; }
.journey-candidate > div { flex: 1; min-width: 180px; }
.journey-candidate a { color: var(--ink); }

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
  margin-bottom: 18px;
}
.job-meta { margin: 4px 0 0; font-size: 11px; color: var(--muted); }
.tabs { display: flex; gap: 22px; border-bottom: 1px solid var(--line); margin-bottom: 22px; overflow: auto; }
.tab {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  border: 0;
  background: transparent;
  color: var(--muted);
  padding: 0 1px 13px;
  border-bottom: 2px solid transparent;
  border-radius: 0;
  white-space: nowrap;
  font-size: 12px;
}
.tab.active { color: var(--green); font-weight: 600; border-bottom-color: var(--green); }
.tab .count {
  font-size: 11px;
  padding: 1px 6px;
  border-radius: 999px;
  background: #f0f1ef;
  color: var(--muted);
}
.metrics { display: grid; grid-template-columns: repeat(4, 1fr); gap: 14px; margin-bottom: 22px; }
@media (max-width: 900px) { .metrics { grid-template-columns: repeat(2, 1fr); } }
.metric-tile { display: flex; flex-direction: column; gap: 8px; padding: 18px 20px; }
.metric-label { font-size: 11px; color: var(--muted); font-weight: 550; }
.metric-value { font-size: 26px; font-weight: 750; letter-spacing: -0.02em; }
.detail-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 18px 20px; padding: 20px 24px 23px; margin: 0; }
.status-picker { border: 1px solid var(--line); background: #fff; padding: 7px 10px; font-size: 12px; color: var(--ink); max-width: 100%; }
.filled-note { display: flex; align-items: center; justify-content: space-between; gap: 12px; flex-wrap: wrap; margin: 16px 24px 0; padding: 10px 14px; border-radius: 9px; background: #eef3f8; font-size: 12px; }
.pending-back { margin: 16px 24px 0; padding: 10px 14px; border-radius: 9px; background: #fbf3e2; font-size: 12px; display: flex; align-items: center; justify-content: space-between; gap: 12px; flex-wrap: wrap; }
.draft-step { margin: 16px 24px 0; padding: 10px 14px; border-radius: 9px; background: #eef3f8; font-size: 12px; }
.detail-grid dt { font-size: 11px; color: var(--muted); margin-bottom: 6px; }
.detail-grid dd { margin: 0; font-size: 12px; line-height: 1.6; }
@media (max-width: 560px) { .detail-grid { grid-template-columns: 1fr; } }
.stage-count { display: inline-block; margin-right: 10px; text-transform: capitalize; }
.row-actions { display: flex; gap: 7px; flex-wrap: wrap; }
.small-btn { font-size: 11px; padding: 7px 11px; text-decoration: none; }
</style>
