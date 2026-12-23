<script setup lang="ts">
import { reopenedRequestNotice } from '@/lib/hiringFlow'
import { computed, onMounted, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { supabase } from '@/lib/supabase'
import { friendlyDeleteError, mayDeleteHiringRequests, requestDeletable } from '@/lib/hiringDelete'
import { useDialogStore } from '@/stores/dialogs'
import RequestHireDialog from '@/components/RequestHireDialog.vue'
import DecideHiringRequestDialog from '@/components/DecideHiringRequestDialog.vue'
import JobOpeningsPanel from '@/components/hiring/JobOpeningsPanel.vue'
import ApplicantsPanel from '@/components/hiring/ApplicantsPanel.vue'
import TalentPoolPanel from '@/components/hiring/TalentPoolPanel.vue'
import LabelsPanel from '@/components/hiring/LabelsPanel.vue'
import { arrivalId, revealByTestId } from '@/lib/arrival'
import { JOB_STATUS_LABEL } from '@/lib/hiringTabs'
import { FILE_BUCKET } from '@/lib/applicationFiles'
import { filterChips, requestsIn, statusFromQuery, type RequestFilter } from '@/lib/requestFilters'
import MyApprovalsPanel from '@/components/hiring/MyApprovalsPanel.vue'
import ApprovalRoutesPanel from '@/components/hiring/ApprovalRoutesPanel.vue'
import HiringSettingsPanel from '@/components/hiring/HiringSettingsPanel.vue'
import { useAuthStore } from '@/stores/auth'
import { latestRoundSteps, stepLine, type TrailRow, type TrailStep } from '@/lib/approvalTrail'
import { currentOpenSteps, mayDecideRequest, type DecisionStep } from '@/lib/requestDecision'
import { awaitingLabel } from '@/lib/companyOps'
import { deliverNotifications, deliverySentence } from '@/lib/notificationsApi'
import { todayDb } from '@/lib/compensation'
import {
  DEFAULT_REVIEW_DAYS,
  cancelNotice,
  cancelRequest,
  holdRequest,
  lifecycleActions,
  requestStatusLabel,
  reopenRequest,
  resumeRequest,
  reviewDate,
} from '@/lib/requestLifecycle'

type HiringRequestRow = {
  id: string
  title: string
  reason: string | null
  headcount: number
  target_start_date: string | null
  status: string
  change_reason: string | null
  budget: unknown
  department_id: string | null
  location_id: string | null
  employment_type_key: string | null
  hold_reason: string | null
  hold_review_on: string | null
  cancel_reason: string | null
  requested_by: string | null
  hiring_manager_id: string | null
  decided_at: string | null
  company_id: string
  company: { name: string } | null
  requester: { full_name: string } | null
  manager: { full_name: string } | null
  decider: { full_name: string } | null
  jobs: { id: string; status: string }[]
  history: HistoryRow[]
}
type HistoryRow = { id: string; kind: string; reason: string | null; at: string; actor: { full_name: string } | null }

const router = useRouter()
const route = useRoute()
const auth = useAuthStore()
const dialogs = useDialogStore()

// Requests · Job openings · Applicants (plan 044) — the prototype's Recruitment
// tabs, on the URL. The Talent pool (plan 052) is holding-wide and exists only
// for pool holders; Labels renames the hiring vocabulary and is admin-only
// (both lookups are admin_write). An unknown or hidden tab falls back to the
// requests.
type TabId = 'requests' | 'approvals' | 'openings' | 'applicants' | 'pool' | 'labels' | 'routes' | 'settings'
const TABS = computed<{ id: TabId; label: string }[]>(() => [
  { id: 'requests', label: 'Hiring requests' },
  { id: 'approvals', label: 'My approvals' },
  { id: 'openings', label: 'Job openings' },
  { id: 'applicants', label: 'Applicants' },
  ...(auth.isAdmin || auth.canAnywhere('candidates.source') ? [{ id: 'pool' as const, label: 'Talent pool' }] : []),
  ...(auth.isAdmin ? [{ id: 'labels' as const, label: 'Labels' }] : []),
  ...(auth.isAdmin || auth.canAnywhere('access.manage') ? [{ id: 'routes' as const, label: 'Approval routes' }] : []),
  ...(auth.isAdmin || auth.canAnywhere('access.manage') ? [{ id: 'settings' as const, label: 'Settings' }] : []),
])
const activeTab = computed<TabId>(() => {
  const raw = route.query.tab
  const id = Array.isArray(raw) ? raw[0] : raw
  return TABS.value.some((t) => t.id === id) ? (id as TabId) : 'requests'
})
function selectTab(id: TabId): void {
  void router.replace({ query: { ...route.query, tab: id } })
}
const requests = ref<HiringRequestRow[]>([])
// One click-filter per status present; ?status= keeps the choice in the link.
const statusFilter = computed<RequestFilter>(() => statusFromQuery(route.query.status))
const chips = computed(() => filterChips(requests.value))
const shown = computed(() => requestsIn(requests.value, statusFilter.value))
function pickStatus(key: RequestFilter): void {
  void router.replace({ query: { ...route.query, status: key === 'all' ? undefined : key } })
}
const decideDialog = ref<InstanceType<typeof DecideHiringRequestDialog> | null>(null)
// The request the decide dialog is open for, so its notice can name who was told.
const decidingId = ref<string | null>(null)
const notice = ref<string | null>(null)
const openHistory = ref<Record<string, boolean>>({})
const loading = ref(true)
const error = ref<string | null>(null)
const actionError = ref<string | null>(null)
const busyId = ref<string | null>(null)
const requestDialog = ref<InstanceType<typeof RequestHireDialog> | null>(null)
// Configured hiring approver per company (plan 024) — informational routing;
// the jobs.approve + not-the-requester gate is enforced by the database.
const approvers = ref<Record<string, { person: { full_name: string } | null }>>({})

function badgeClass(status: string): string {
  if (status === 'approved') return 'green'
  if (status === 'submitted') return 'amber'
  if (status === 'changes_requested') return 'blue'
  if (status === 'on_hold') return 'amber'
  if (status === 'filled') return 'green'
  return ''
}

/** Approve / Request changes / Reject only for someone the server would let decide the current step. */
function canDecide(r: HiringRequestRow): boolean {
  return mayDecideRequest(r, currentSteps.value[r.id], decisionViewer.value, listedForMe.value.has(r.id))
}
/** The requester revises a request that was sent back (jobs.edit and admins may too). */
function canRevise(r: HiringRequestRow): boolean {
  return r.status === 'changes_requested' && (r.requested_by === auth.personId || auth.isAdmin || auth.can(r.company_id, 'jobs.edit'))
}
const HISTORY_LABEL: Record<string, string> = {
  draft: 'Drafted',
  submitted: 'Submitted',
  changes_requested: 'Changes requested',
  resubmitted: 'Revised and resubmitted',
  approved: 'Approved',
  rejected: 'Rejected',
  cancelled: 'Cancelled',
  on_hold: 'Put on hold',
  resumed: 'Resumed',
  filled: 'Filled',
  reopened: 'Reopened',
}
function stamp(iso: string): string {
  return new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' })
}
/**
 * Deleting a request that came to nothing (plan 063). The rule is the
 * database's — `jobs.hiring_request_id` is NO ACTION, so a request that became
 * a job cannot go — and this says so before the click rather than after. It
 * lives here as well as on the company page because this is where the requests
 * are actually worked.
 */
function deleteVerdict(r: HiringRequestRow) {
  const permitted = mayDeleteHiringRequests((c) => auth.can(r.company_id, c))
  return requestDeletable({ jobStatus: jobFor(r)?.status ?? null, status: r.status }, permitted)
}

/** Its closed job first, with the job's applications (0141); false and the error shown when refused. */
async function removeJobOf(r: HiringRequestRow): Promise<boolean> {
  const job = jobFor(r)
  if (!job) return true
  const { data, error: err } = await supabase.rpc('delete_closed_job', { p_job_id: job.id })
  if (err) {
    actionError.value = err.message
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

async function removeRequest(r: HiringRequestRow): Promise<void> {
  if (!deleteVerdict(r).canDelete) return
  const ok = await dialogs.confirmAction({
    title: `Delete "${r.title}"?`,
    hint: jobFor(r)
      ? 'Its closed job goes too, with its candidates\' applications, interviews, offers and files. The candidates stay in the talent pool. This cannot be undone.'
      : 'No job was opened from it, so nothing is lost. This cannot be undone.',
    confirmLabel: 'Delete request',
    danger: true,
  })
  if (!ok) return
  actionError.value = null
  busyId.value = r.id
  if (!(await removeJobOf(r))) {
    busyId.value = null
    return
  }
  // `.select()` so a delete the policies filtered away is not reported as a
  // success: PostgREST returns no error for a row it simply could not see.
  const { data, error: err } = await supabase.from('hiring_requests').delete().eq('id', r.id).select('id')
  busyId.value = null
  if (err) {
    actionError.value = friendlyDeleteError(err.message)
    return
  }
  if (!data?.length) {
    actionError.value = 'That request was not deleted — you may not have permission to.'
    return
  }
  notice.value = `"${r.title}" deleted.`
  await load()
}

function toggleHistory(id: string): void {
  openHistory.value = { ...openHistory.value, [id]: !openHistory.value[id] }
}

async function load(): Promise<void> {
  loading.value = true
  error.value = null
  const ownersRes = await supabase
    .from('workflow_owners')
    .select('company_id, person:people!workflow_owners_person_id_fkey(full_name)')
    .eq('role_key', 'hr_owner')
  if (ownersRes.error) console.error('Workflow owners load failed:', ownersRes.error.message)
  approvers.value = Object.fromEntries(
    (ownersRes.data ?? []).map((o) => [o.company_id, { person: o.person as unknown as { full_name: string } | null }]),
  )
  const { data, error: err } = await supabase
    .from('hiring_requests')
    .select(
      `id, title, reason, headcount, target_start_date, status, change_reason, budget, department_id, location_id, employment_type_key, hold_reason, hold_review_on, cancel_reason,
       requested_by, hiring_manager_id, decided_at, company_id,
       company:companies(name),
       requester:people!hiring_requests_requested_by_fkey(full_name),
       manager:people!hiring_requests_hiring_manager_id_fkey(full_name),
       decider:people!hiring_requests_decided_by_fkey(full_name),
       jobs:jobs!jobs_hiring_request_id_fkey(id, status),
       history:hiring_request_history(id, kind, reason, at, actor:people!hiring_request_history_actor_id_fkey(full_name))`,
    )
    .order('created_at', { ascending: false })
  if (err) {
    error.value = 'Could not load hiring requests. Check your access and connection.'
    console.error('Hiring requests load failed:', err.message)
  } else {
    requests.value = ((data ?? []) as unknown as HiringRequestRow[]).map((r) => ({
      ...r,
      history: [...(r.history ?? [])].sort((a, b) => a.at.localeCompare(b.at)),
    }))
    await loadTrails(requests.value.map((r) => r.id))
  }
  loading.value = false
}

async function approve(row: HiringRequestRow): Promise<void> {
  actionError.value = null
  busyId.value = row.id
  // The current step of the route (0104); the request is approved when the last step is.
  const { data, error: err } = await supabase.rpc('decide_hiring_request', { p_request_id: row.id, p_decision: 'approved' })
  busyId.value = null
  if (err) {
    console.error('decide_hiring_request failed:', err.message)
    actionError.value = friendlyDecisionError(err.message)
    return
  }
  const done = (data as { subject_status?: string } | null)?.subject_status === 'approved'
  await load()
  notice.value = `${done ? 'Approved.' : 'Your step is approved; the next approver is told.'} ${deliverySentence(await deliverNotifications(row.id))}`
}

function requestChanges(row: HiringRequestRow): void {
  actionError.value = null
  decidingId.value = row.id
  decideDialog.value?.open('changes', row)
}

function reject(row: HiringRequestRow): void {
  actionError.value = null
  decidingId.value = row.id
  decideDialog.value?.open('reject', row)
}
async function onDecided(status: 'changes_requested' | 'rejected'): Promise<void> {
  void load()
  notice.value = `${status === 'changes_requested' ? 'Sent back with your note; the requester can revise and resubmit it.' : 'Request rejected.'} ${deliverySentence(await deliverNotifications(decidingId.value ?? undefined))}`
}
// The approval route of each request (0104; spec 1.4): every step of the latest round.
const trails = ref<Record<string, TrailStep[]>>({})
// The step waiting on each request, and the requests My approvals lists for
// this person — together they decide who sees the decision buttons.
const currentSteps = ref<Record<string, DecisionStep>>({})
const listedForMe = ref<ReadonlySet<string>>(new Set())
const decisionViewer = computed(() => ({ personId: auth.personId, isAdmin: auth.isAdmin, can: auth.can }))
async function loadTrails(ids: string[]): Promise<void> {
  if (!ids.length) {
    trails.value = {}
    currentSteps.value = {}
    listedForMe.value = new Set()
    return
  }
  const [{ data, error: err }, mine] = await Promise.all([
    supabase
      .from('approval_tasks')
      .select('subject_id, round, position, label, status, comment, acted_at, approver_id, capability, approver:people!approval_tasks_approver_id_fkey(full_name), actor:people!approval_tasks_acted_by_fkey(full_name)')
      .eq('subject_type', 'request')
      .in('subject_id', ids),
    supabase.rpc('my_approvals'),
  ])
  if (mine.error) console.error('my_approvals failed:', mine.error.message)
  listedForMe.value = new Set(
    ((mine.data ?? []) as { subject_type: string; subject_id: string }[])
      .filter((t) => t.subject_type === 'request')
      .map((t) => t.subject_id),
  )
  if (err) {
    console.error('Approval trail load failed:', err.message)
    return
  }
  trails.value = latestRoundSteps((data ?? []) as unknown as TrailRow[])
  currentSteps.value = currentOpenSteps((data ?? []) as unknown as DecisionStep[])
}

const viewer = computed(() => ({ personId: auth.personId, can: (c: string, cap: string) => auth.can(c, cap) }))
function actionsFor(row: HiringRequestRow) {
  return lifecycleActions(row, viewer.value)
}

async function hold(row: HiringRequestRow): Promise<void> {
  const answer = await dialogs.askReason({
    title: `Put "${row.title}" on hold?`,
    eyebrow: 'Hiring request',
    hint: 'Its job openings pause too and come off the careers page. Resume puts everything back where it was.',
    label: 'Why it is on hold',
    value: { label: 'Review again in (days)', initial: DEFAULT_REVIEW_DAYS, min: 1 },
    confirmLabel: 'Put on hold',
  })
  if (!answer) return
  await runLifecycle(row, () => holdRequest(row.id, answer.reason, reviewDate(todayDb(), answer.value ?? DEFAULT_REVIEW_DAYS)), () => 'Request on hold. Its job openings are paused.')
}

async function resume(row: HiringRequestRow): Promise<void> {
  await runLifecycle(row, () => resumeRequest(row.id), () => 'Request resumed; its job openings are back where they were.')
}

async function cancelIt(row: HiringRequestRow): Promise<void> {
  const answer = await dialogs.askReason({
    title: `Cancel "${row.title}"?`,
    eyebrow: 'Hiring request',
    hint: 'Its open job openings close with this reason. If it was approved, HR or the requester can reopen it later.',
    label: 'Why it is cancelled',
    confirmLabel: 'Cancel request',
  })
  if (!answer) return
  await runLifecycle(row, () => cancelRequest(row.id, answer.reason), cancelNotice)
}

async function reopenIt(row: HiringRequestRow): Promise<void> {
  const ok = await dialogs.confirmAction({
    title: `Reopen "${row.title}"?`,
    hint: 'It goes back to Approved. Job openings its cancel closed come back with their candidates.',
    confirmLabel: 'Reopen',
  })
  if (!ok) return
  await runLifecycle(row, () => reopenRequest(row.id), () => 'Request reopened.')
  // After the reload: say what state its job is in now, and what to do next.
  if (actionError.value) return
  const fresh = requests.value.find((r) => r.id === row.id)
  if (fresh) notice.value = reopenedRequestNotice(jobFor(fresh)?.status ?? null)
}

async function runLifecycle(
  row: HiringRequestRow,
  act: () => ReturnType<typeof resumeRequest>,
  done: (data: Record<string, unknown>) => string,
): Promise<void> {
  actionError.value = null
  notice.value = null
  busyId.value = row.id
  const result = await act()
  busyId.value = null
  if (!result.ok) {
    actionError.value = result.error
    return
  }
  notice.value = done(result.data)
  await load()
}

function revise(row: HiringRequestRow): void {
  actionError.value = null
  requestDialog.value?.openRevision(row)
}
function onRevised(managerNotice: string | null): void {
  notice.value = `Resubmitted — back in the approval queue.${managerNotice ? ` ${managerNotice}` : ''}`
  void load()
}
function onCreated(managerNotice: string | null): void {
  notice.value = managerNotice ? `Request submitted. ${managerNotice}` : null
  void load()
}

function friendlyDecisionError(message: string): string {
  if (message.includes('jobs.approve'))
    return 'Approving needs the jobs.approve capability in this company.'
  if (message.includes('their own'))
    return 'You requested this hire — a different approver must decide it.'
  return message
}

function jobFor(row: HiringRequestRow): { id: string; status: string } | null {
  return row.jobs[0] ?? null
}

async function prepareJob(row: HiringRequestRow): Promise<void> {
  actionError.value = null
  busyId.value = row.id
  const { data, error: err } = await supabase
    .from('jobs')
    .insert({
      company_id: row.company_id,
      hiring_request_id: row.id,
      title: row.title,
      description: '',
      // A job starts as a draft: it opens when its description is ready and
      // a channel is published (plan 017).
      status: 'draft',
    })
    .select('id')
    .single()
  busyId.value = null
  if (err || !data) {
    actionError.value = friendlyJobError(err?.message ?? 'Could not prepare the job.')
    return
  }
  router.push({ name: 'job', params: { jobId: data.id } })
}

function openJob(jobId: string): void {
  router.push({ name: 'job', params: { jobId } })
}

function friendlyJobError(message: string): string {
  if (/row-level security/.test(message))
    return 'Preparing a job needs jobs.edit (or jobs.request/jobs.approve) in this company.'
  return message
}

/** A notification link (0139) names one request (?request=): scroll to it. */
async function revealArrival(): Promise<void> {
  const id = arrivalId(route.query, 'request')
  if (!id || activeTab.value !== 'requests') return
  if (!(await revealByTestId(`request-${id}`))) notice.value = 'That hiring request is not in your list any more.'
}

onMounted(async () => {
  await load()
  if (!error.value) await revealArrival()
})
</script>

<template>
  <div>
    <div class="page-head">
      <div>
        <div class="eyebrow">Recruitment</div>
        <h1>One role. Every handoff connected.</h1>
      </div>
      <div class="head-actions">
        <button class="button" type="button" @click="requestDialog?.open()">Request a hire</button>
      </div>
    </div>

    <div class="tabs" role="tablist" aria-label="Recruitment">
      <button
        v-for="tab in TABS"
        :key="tab.id"
        class="tab"
        :class="{ active: activeTab === tab.id }"
        type="button"
        role="tab"
        :aria-selected="activeTab === tab.id"
        :data-testid="`hiring-tab-${tab.id}`"
        @click="selectTab(tab.id)"
      >
        {{ tab.label }}
      </button>
    </div>

    <JobOpeningsPanel v-if="activeTab === 'openings'" />
    <ApplicantsPanel v-else-if="activeTab === 'applicants'" />
    <MyApprovalsPanel v-else-if="activeTab === 'approvals'" />
    <ApprovalRoutesPanel v-else-if="activeTab === 'routes'" />
    <HiringSettingsPanel v-else-if="activeTab === 'settings'" />
    <TalentPoolPanel v-else-if="activeTab === 'pool'" />
    <LabelsPanel v-else-if="activeTab === 'labels'" />
    <div v-else class="card">
      <div class="card-head">
        <div>
          <h2>Hiring requests</h2>
          <p>Every request, from submission to decision.</p>
        </div>
      </div>
      <p v-if="error" class="error-note" role="alert" style="margin: 16px 24px">{{ error }}</p>
      <template v-else>
        <p v-if="actionError" class="error-note" role="alert" style="margin: 16px 24px">
          {{ actionError }}
        </p>
        <p v-if="notice" class="notice" role="status">{{ notice }}</p>
        <div v-if="loading" class="empty">Loading hiring requests…</div>
        <div v-else-if="!requests.length" class="empty">
          No hiring requests yet. Request a hire to start the journey.
        </div>
        <div v-else>
          <nav class="status-chips" aria-label="Filter by status">
            <button
              v-for="c in chips"
              :key="c.key"
              type="button"
              class="status-chip"
              :class="{ active: statusFilter === c.key }"
              :aria-pressed="statusFilter === c.key"
              :data-testid="`request-filter-${c.key}`"
              @click="pickStatus(c.key)"
            >{{ c.label }} <span class="count">{{ c.count }}</span></button>
          </nav>
          <div v-if="!shown.length" class="empty">No hiring requests with this status.</div>
          <div v-for="r in shown" :key="r.id" class="request-row" :data-testid="`request-${r.id}`">
            <div class="row-text">
              <strong>{{ r.title }}</strong>
              <small>
                {{ r.company?.name ?? '—' }} · requested by {{ r.requester?.full_name ?? '—' }} ·
                headcount {{ r.headcount }}
                <template v-if="r.target_start_date"> · start {{ r.target_start_date }}</template>
                <template v-if="r.manager?.full_name"> · manager {{ r.manager.full_name }}</template>
              </small>
              <p v-if="r.change_reason && r.status === 'changes_requested'" class="change-reason" data-testid="changes-requested">
                <b>Changes requested<template v-if="r.decider"> by {{ r.decider.full_name }}</template>:</b> {{ r.change_reason }}
              </p>
              <p v-else-if="r.change_reason && r.status === 'rejected'" class="change-reason rejected">
                <b>Rejected<template v-if="r.decider"> by {{ r.decider.full_name }}</template>:</b> {{ r.change_reason }}
              </p>
              <p v-if="r.status === 'submitted' && !trails[r.id]?.length" class="awaiting">{{ awaitingLabel(approvers[r.company_id]) }}</p>
              <ol v-if="trails[r.id]?.length" class="trail" :data-testid="`trail-${r.id}`">
                <li v-for="st in trails[r.id]" :key="st.position" :class="`trail-${st.state}`">{{ stepLine(st) }}</li>
              </ol>
              <p v-if="r.status === 'on_hold'" class="change-reason" :data-testid="`on-hold-${r.id}`">
                <b>On hold<template v-if="r.hold_review_on"> · review {{ r.hold_review_on }}</template>:</b> {{ r.hold_reason }}
              </p>
              <p v-if="r.status === 'cancelled' && r.cancel_reason" class="change-reason rejected"><b>Cancelled:</b> {{ r.cancel_reason }}</p>
              <button v-if="r.history.length > 1" class="linkish" type="button" @click="toggleHistory(r.id)">
                {{ openHistory[r.id] ? 'Hide history' : `History (${r.history.length})` }}
              </button>
              <ol v-if="openHistory[r.id]" class="history" :data-testid="`history-${r.id}`">
                <li v-for="h in r.history" :key="h.id">
                  <b>{{ HISTORY_LABEL[h.kind] ?? h.kind }}</b> · {{ h.actor?.full_name ?? 'system' }} · {{ stamp(h.at) }}
                  <span v-if="h.reason"> — “{{ h.reason }}”</span>
                </li>
              </ol>
            </div>
            <span class="badges">
              <span class="badge" :class="badgeClass(r.status)">{{ requestStatusLabel(r.status) }}</span>
              <span
                v-if="jobFor(r)"
                class="badge"
                :class="jobFor(r)!.status === 'closed' ? 'red' : badgeClass(jobFor(r)!.status)"
                :data-testid="`request-job-status-${r.id}`"
              >Job: {{ JOB_STATUS_LABEL[jobFor(r)!.status] ?? jobFor(r)!.status }}</span>
            </span>
            <div class="row-actions">
              <button
                v-if="mayDeleteHiringRequests((c) => auth.can(r.company_id, c))"
                class="button secondary small-btn danger-text"
                type="button"
                :disabled="busyId === r.id || !deleteVerdict(r).canDelete"
                :title="deleteVerdict(r).reason ?? 'This request ended and nothing came of it, so it can go.'"
                :data-testid="`delete-request-${r.id}`"
                @click="removeRequest(r)"
              >
                Delete
              </button>
            </div>
            <div v-if="actionsFor(r).hold || actionsFor(r).resume || actionsFor(r).cancel || actionsFor(r).reopen" class="row-actions">
              <button v-if="r.status === 'approved'" class="button secondary small-btn" type="button" :disabled="busyId === r.id" :data-testid="`amend-request-${r.id}`" @click="requestDialog?.openAmend(r)">Change</button>
              <button v-if="actionsFor(r).hold" class="button secondary small-btn" type="button" :disabled="busyId === r.id" :data-testid="`hold-request-${r.id}`" @click="hold(r)">Put on hold</button>
              <button v-if="actionsFor(r).resume" class="button small-btn" type="button" :disabled="busyId === r.id" :data-testid="`resume-request-${r.id}`" @click="resume(r)">Resume</button>
              <button v-if="actionsFor(r).cancel" class="button secondary small-btn danger-text" type="button" :disabled="busyId === r.id" :data-testid="`cancel-request-${r.id}`" @click="cancelIt(r)">Cancel request</button>
              <button v-if="actionsFor(r).reopen" class="button small-btn" type="button" :disabled="busyId === r.id" :data-testid="`reopen-request-${r.id}`" @click="reopenIt(r)">Reopen</button>
            </div>
            <div v-if="canRevise(r)" class="row-actions">
              <button class="button small-btn" type="button" :disabled="busyId === r.id" @click="revise(r)">Edit and resubmit</button>
            </div>
            <div v-if="canDecide(r)" class="row-actions">
              <button
                class="button secondary small-btn"
                type="button"
                :disabled="busyId === r.id"
                @click="approve(r)"
              >
                Approve
              </button>
              <button
                class="button secondary small-btn"
                type="button"
                :disabled="busyId === r.id"
                @click="requestChanges(r)"
              >
                Request changes
              </button>
              <button
                class="button secondary small-btn"
                type="button"
                :disabled="busyId === r.id"
                @click="reject(r)"
              >
                Reject
              </button>
            </div>
            <div v-else-if="r.status === 'approved'" class="row-actions">
              <button
                v-if="!jobFor(r)"
                class="button small-btn"
                type="button"
                :disabled="busyId === r.id"
                @click="prepareJob(r)"
              >
                Prepare job
              </button>
              <button
                v-else
                class="button small-btn"
                type="button"
                @click="openJob(jobFor(r)!.id)"
              >
                Open job
              </button>
            </div>
            <div v-if="r.status !== 'approved' && jobFor(r)" class="row-actions">
              <button class="button secondary small-btn" type="button" :data-testid="`open-job-${r.id}`" @click="openJob(jobFor(r)!.id)">Open job</button>
            </div>
          </div>
        </div>
      </template>
    </div>

    <RequestHireDialog ref="requestDialog" @created="onCreated" @revised="onRevised" />
    <DecideHiringRequestDialog ref="decideDialog" @decided="onDecided" />
  </div>
</template>

<style scoped>
.status-chips { display: flex; gap: 6px; flex-wrap: wrap; padding: 12px 24px; border-bottom: 1px solid #edf0eb; }
.status-chip { display: inline-flex; align-items: center; gap: 6px; padding: 6px 12px; border-radius: 999px; font-size: 12px; color: var(--muted); background: #fff; border: 1px solid var(--line); cursor: pointer; }
.status-chip.active { color: #fff; background: var(--green); border-color: var(--green); font-weight: 600; }
.status-chip .count { font-size: 11px; padding: 0 6px; border-radius: 999px; background: #0000000f; }
.badges { display: flex; flex-direction: column; gap: 4px; align-items: flex-end; }
.page-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16px;
  flex-wrap: wrap;
}
.head-actions { display: flex; gap: 9px; flex-wrap: wrap; }
h1 { margin-bottom: 24px; }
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
  min-height: 36px;
}
.tab.active { color: var(--green); font-weight: 600; border-bottom-color: var(--green); }
.request-row {
  display: flex;
  align-items: center;
  gap: 13px;
  padding: 15px 24px;
  border-top: 1px solid #edf0eb;
  flex-wrap: wrap;
}
.row-text { flex: 1; min-width: 220px; }
.row-text strong { display: block; font-size: 12px; font-weight: 550; }
.row-text small { display: block; font-size: 11px; color: var(--muted); margin-top: 4px; }
.change-reason { margin: 6px 0 0; font-size: 11px; color: var(--amber); }
.awaiting { margin: 4px 0 0; font-size: 11px; color: var(--amber); }
.trail { margin: 6px 0 0; padding-left: 18px; font-size: 11px; color: var(--muted); display: grid; gap: 2px; }
.trail-waiting { color: var(--amber); font-weight: 600; }
.trail-done { color: var(--green); }
.trail-returned, .trail-stopped { color: var(--red, #b42318); }
.row-actions { display: flex; gap: 7px; flex-wrap: wrap; }
.small-btn { font-size: 11px; padding: 7px 11px; }
.change-reason.rejected { background: #fbeeee; color: var(--red); }
.notice { margin: 16px 24px 0; padding: 10px 14px; border-radius: 9px; background: #edf5ed; color: #3e744e; font-size: 12px; }
.linkish { background: none; border: 0; color: var(--green); font-size: 11px; text-decoration: underline; text-underline-offset: 2px; padding: 4px 0 0; }
.history { margin: 6px 0 0; padding-left: 18px; font-size: 11px; color: var(--muted); display: grid; gap: 3px; }
.history b { color: var(--ink); font-weight: 600; }
</style>
