<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { supabase } from '@/lib/supabase'
import { useDialogStore } from '@/stores/dialogs'
import { useHiringLookupsStore } from '@/stores/hiringLookups'
import AddCandidateDialog from '@/components/AddCandidateDialog.vue'
import UploadCvsDialog from '@/components/UploadCvsDialog.vue'
import PickFromPoolDialog from '@/components/PickFromPoolDialog.vue'
import AddEmployeeDialog from '@/components/AddEmployeeDialog.vue'
import RejectApplicationDialog from '@/components/RejectApplicationDialog.vue'
import ScheduleInterviewDialog from '@/components/ScheduleInterviewDialog.vue'
import StatusDialog, { type OutreachApplication } from '@/components/StatusDialog.vue'
import JobCandidateRow from '@/components/job/JobCandidateRow.vue'
import { orderNewestFirst } from '@/lib/applicationQueries'
import { HIRE_NEEDS_OFFER, acceptedOffer, reopenApplication, setApplicationStatus } from '@/lib/applicationStatus'
import { LIST_PAGE } from '@/lib/pageAll'
import { createRequestGate } from '@/lib/requestGate'
import { friendlyDetachError } from '@/lib/detachApplication'
import { criteriaFor } from '@/lib/interviews'
import type { JobDetail } from '@/lib/jobWorkspace'
import type { NextAction } from '@/lib/hiringFlow'
import { STAGE_LABEL, closedOutcome, firstOpenStatus, noStatusesHint, statusFilterGroups, statusLabels } from '@/lib/stageStatuses'
import { CANDIDATE_COLUMNS, keepSelected, rowStatusLabel, landingStage, splitClosed, stageFromQuery, stageViews, type CandidateRow, type StageViewKey } from '@/lib/candidateStages'

/**
 * The job's Candidates tab (plan 2026-11-30, Task 5): one stage at a time
 * (?stage=, Screening by default), each candidate with one button for their
 * next step. Inviting opens the schedule form here and moves the candidate to
 * Interview only once the interview is saved (cancelled: they stay put); their interviews open in the row to be marked held and scored;
 * Make offer moves them to Offer and goes to the offer terms. The list is
 * paged (LIST_PAGE) and filtered by stage in the query, with each row's
 * interviews and offers in the same query. Closed rows wait under "Closed".
 * `changed` asks the page to recount; `hired` also reloads the job.
 */

const props = defineProps<{
  job: JobDetail
  canReview: boolean
  canApproveOffer: boolean
  canSource: boolean
  stageInPlay: Record<string, number>
  stageClosed: Record<string, number>
  hiredCount: number
  total: number
}>()
const emit = defineEmits<{ changed: []; hired: [] }>()

const route = useRoute()
const router = useRouter()
const dialogs = useDialogStore()
const lookups = useHiringLookupsStore()

const rows = ref<CandidateRow[]>([])
const matching = ref(0)
const listLoading = ref(false)
const loadingMore = ref(false)
const listError = ref<string | null>(null)
const actionError = ref<string | null>(null)
const busyId = ref<string | null>(null)
const selectedIds = ref<string[]>([])
const expandedIds = ref<string[]>([])
const statusFilter = ref('')
const statusTarget = ref<CandidateRow[]>([])
const scheduleFor = ref('')

const addCandidateDialog = ref<InstanceType<typeof AddCandidateDialog> | null>(null)
const uploadCvsDialog = ref<InstanceType<typeof UploadCvsDialog> | null>(null)
const pickFromPoolDialog = ref<InstanceType<typeof PickFromPoolDialog> | null>(null)
const confirmHireDialog = ref<InstanceType<typeof AddEmployeeDialog> | null>(null)
const rejectDialog = ref<InstanceType<typeof RejectApplicationDialog> | null>(null)
const scheduleDialog = ref<InstanceType<typeof ScheduleInterviewDialog> | null>(null)
const statusDialog = ref<InstanceType<typeof StatusDialog> | null>(null)

const views = computed(() => stageViews(props.stageInPlay, props.hiredCount, props.stageClosed))
const stage = computed<StageViewKey>(() => stageFromQuery(route.query.stage, route.query.tab, landingStage(views.value)))
const split = computed(() => splitClosed(rows.value))
const statusRows = computed(() => lookups.statuses)
const labels = computed(() => statusLabels(statusRows.value))
const filterOptions = computed(() => statusFilterGroups(statusRows.value, [stage.value])[0]?.options ?? [])
const criteria = computed(() => criteriaFor(props.job.scorecard_criteria))
const hasMore = computed(() => rows.value.length < matching.value)
const selectedRows = computed(() => split.value.active.filter((a) => selectedIds.value.includes(a.id)))
const inPipeline = computed(() => rows.value.flatMap((a) => (a.candidate && a.in_play ? [a.candidate.id] : [])))
const statusApplications = computed<OutreachApplication[]>(() =>
  statusTarget.value.map((a) => ({ id: a.id, full_name: a.candidate?.full_name ?? '—', stage_key: a.stage_key, sub_status_key: a.sub_status_key })),
)
const expandable = (a: CandidateRow) => (stage.value === 'interview' || stage.value === 'offer') && a.in_play

/** One window of this stage's applications; the status filter runs in the query too. */
function fetchPage(from: number) {
  let query = supabase.from('applications').select(CANDIDATE_COLUMNS, { count: 'exact' }).eq('job_id', props.job.id).eq('stage_key', stage.value)
  if (statusFilter.value) query = query.eq('sub_status_key', statusFilter.value)
  return orderNewestFirst(query).range(from, from + LIST_PAGE - 1)
}

const gate = createRequestGate()

async function loadList(): Promise<void> {
  const ticket = gate.next()
  listError.value = null
  loadingMore.value = false
  listLoading.value = true
  const page = await fetchPage(0)
  if (!gate.isCurrent(ticket)) return
  listLoading.value = false
  if (page.error) {
    listError.value = 'Could not load candidates. Check your access and connection.'
    console.error('Candidates load failed:', page.error.message)
    return
  }
  rows.value = (page.data ?? []) as unknown as CandidateRow[]
  matching.value = page.count ?? rows.value.length
  selectedIds.value = keepSelected(selectedIds.value, rows.value)
}

async function loadMore(): Promise<void> {
  if (listLoading.value || loadingMore.value || !hasMore.value) return
  const ticket = gate.snapshot()
  loadingMore.value = true
  listError.value = null
  const page = await fetchPage(rows.value.length)
  if (!gate.isCurrent(ticket)) return
  loadingMore.value = false
  if (page.error) {
    listError.value = 'Could not load more candidates. Check your connection and try again.'
    console.error('Candidates load-more failed:', page.error.message)
    return
  }
  rows.value = [...rows.value, ...((page.data ?? []) as unknown as CandidateRow[])]
  matching.value = page.count ?? matching.value
}

/** After any change: this view again, and the page's counts. */
async function reload(): Promise<void> {
  emit('changed')
  await loadList()
}

watch(stage, () => {
  selectedIds.value = []
  expandedIds.value = []
  actionError.value = null
  if (statusFilter.value) statusFilter.value = '' // the watch below reloads
  else void loadList()
})
watch(statusFilter, () => void loadList())
void loadList()

function showStage(key: StageViewKey): Promise<unknown> {
  return router.replace({ query: { ...route.query, tab: 'candidates', stage: key } })
}

function toggleSelected(id: string, checked: boolean): void {
  selectedIds.value = checked ? [...new Set([...selectedIds.value, id])] : selectedIds.value.filter((x) => x !== id)
}

function toggleExpanded(id: string): void {
  expandedIds.value = expandedIds.value.includes(id) ? expandedIds.value.filter((x) => x !== id) : [...expandedIds.value, id]
}

function openStatus(target: CandidateRow[]): void {
  statusTarget.value = target
  statusDialog.value?.open()
}

async function onStatusSet(): Promise<void> {
  selectedIds.value = []
  await reload()
}

/** The stage's first open status, through the one door; the error is shown, and false returned, on refusal. */
async function moveTo(app: CandidateRow, stageKey: 'interview' | 'offer'): Promise<boolean> {
  actionError.value = null
  const target = firstOpenStatus(statusRows.value, stageKey)
  if (!target) {
    actionError.value = noStatusesHint(STAGE_LABEL[stageKey])
    return false
  }
  busyId.value = app.id
  const result = await setApplicationStatus([app.id], target.key)
  busyId.value = null
  if (result.error) {
    actionError.value = result.error
    return false
  }
  return true
}

// The candidate an open "Invite to interview" is for; they move to Interview only once it is saved.
const inviting = ref<CandidateRow | null>(null)

async function openSchedule(app: CandidateRow, invite = false): Promise<void> {
  inviting.value = invite ? app : null
  scheduleFor.value = app.id
  await nextTick()
  scheduleDialog.value?.open()
}

/** Invite: book the interview first; a cancelled form leaves the candidate where they were. */
async function invite(app: CandidateRow): Promise<void> {
  actionError.value = null
  await openSchedule(app, true)
}

async function makeOffer(app: CandidateRow): Promise<void> {
  if (!(await moveTo(app, 'offer'))) return
  emit('changed')
  await router.push({ name: 'application', params: { applicationId: app.id }, hash: '#candidate-offer' })
}

async function onScheduled(warning: string | null): Promise<void> {
  const invited = inviting.value
  inviting.value = null
  if (invited && invited.stage_key === 'screening') {
    if (!(await moveTo(invited, 'interview'))) {
      // The interview is booked; only the stage move was refused — say both.
      actionError.value = `Interview booked, but ${invited.candidate?.full_name ?? 'the candidate'} was not moved to Interview: ${actionError.value ?? ''}`.trim()
      await reload()
      return
    }
    actionError.value = warning
    emit('changed')
    await showStage('interview') // the stage watch reloads the list
    return
  }
  actionError.value = warning
  await reload()
}

async function openConfirmHire(app: CandidateRow): Promise<void> {
  actionError.value = null
  // 0128: no hire without an accepted offer; say so before the form, not after it.
  const offer = await acceptedOffer(app.id)
  if (!offer) {
    actionError.value = HIRE_NEEDS_OFFER
    return
  }
  void confirmHireDialog.value?.open({
    applicationId: app.id,
    candidateName: app.candidate?.full_name ?? '',
    candidateEmail: app.candidate?.email ?? null,
    candidatePhone: app.candidate?.phone ?? null,
    jobTitle: props.job.title,
    companyId: props.job.company_id,
    startDate: offer.startDate, // the agreed start date, as on the application page
    offerPay: offer.pay, // and the agreed pay
  })
}

/** Undo a rejection or withdrawal (0140): back to the step before it. */
async function reopen(app: CandidateRow): Promise<void> {
  actionError.value = null
  busyId.value = app.id
  const result = await reopenApplication(app.id)
  busyId.value = null
  if (result.error) {
    actionError.value = result.error
    return
  }
  emit('changed')
  await reload()
}

function onNext(app: CandidateRow, action: NonNullable<NextAction>): void {
  if (action.kind === 'invite') void invite(app)
  else if (action.kind === 'schedule') void openSchedule(app)
  else if (action.kind === 'offer') void makeOffer(app)
  else void openConfirmHire(app)
}

// The same dialog as the application page: a Rejected status, set through the one door.
function reject(app: CandidateRow): void {
  rejectDialog.value?.open('reject', app.candidate?.full_name ?? '', [app.id], app.stage_key)
}

async function onHired(): Promise<void> {
  emit('hired')
  await loadList()
}

async function deleteApplication(app: CandidateRow): Promise<void> {
  if (!props.canReview || busyId.value) return
  busyId.value = app.id
  actionError.value = null
  try {
    const confirmed = await dialogs.confirmAction({
      title: `Delete ${app.candidate?.full_name ?? 'this candidate'}'s application?`,
      hint: `This permanently removes their application and its notes and stage history from ${props.job.title}. Their candidate profile, other applications and any employee record will remain. This cannot be undone.`,
      confirmLabel: 'Delete application',
      danger: true,
    })
    if (!confirmed) return
    const { error: err } = await supabase.rpc('delete_job_application', { p_application_id: app.id })
    if (err) {
      console.error('Delete application failed:', err.message)
      actionError.value = friendlyDetachError(err.message)
      return
    }
    selectedIds.value = selectedIds.value.filter((id) => id !== app.id)
    await reload()
  } catch (e) {
    console.error('Delete confirmation failed:', e)
    actionError.value = 'Could not confirm deletion. Refresh the page before trying again.'
  } finally {
    busyId.value = null
  }
}
</script>

<template>
  <div class="card applications-card">
    <div class="card-head">
      <div>
        <h2>Candidates</h2>
        <p>One stage at a time; each candidate shows the next step to take.</p>
      </div>
      <div class="head-actions">
        <button v-if="canReview" class="button secondary" type="button" :disabled="!selectedRows.length" data-testid="log-outreach" @click="openStatus(selectedRows)">
          Set status
        </button>
        <button v-if="canSource" class="button secondary" type="button" data-testid="source-from-pool" @click="pickFromPoolDialog?.open()">Source from pool</button>
        <button class="button secondary" type="button" @click="addCandidateDialog?.open()">Add candidate</button>
        <button class="button" type="button" @click="uploadCvsDialog?.open()">Upload CVs</button>
      </div>
    </div>

    <nav class="stage-views" aria-label="Stages">
      <router-link
        v-for="v in views"
        :key="v.key"
        class="stage-view"
        :class="{ active: stage === v.key }"
        :to="{ query: { ...route.query, tab: 'candidates', stage: v.key } }"
        :aria-current="stage === v.key ? 'page' : undefined"
        :data-testid="`stage-view-${v.key}`"
        replace
      >{{ v.label }} <span class="count">{{ v.count }}</span><span v-if="v.closed" class="closed-count" :data-testid="`stage-closed-${v.key}`">{{ v.closed }} closed</span></router-link>
    </nav>

    <p v-if="listError" class="error-note" role="alert" style="margin: 16px 24px">{{ listError }}</p>
    <p v-if="actionError" class="error-note" role="alert" style="margin: 16px 24px">{{ actionError }}</p>
    <div v-if="!total" class="empty">No candidates yet. Add one to start the pipeline.</div>
    <template v-else>
      <div class="filter-row">
        <label v-if="filterOptions.length" class="filter">
          <span>Status</span>
          <select v-model="statusFilter" data-testid="filter-sub-status">
            <option value="">Any status</option>
            <option v-for="s in filterOptions" :key="s.key" :value="s.key">{{ s.label }}</option>
          </select>
        </label>
        <span v-if="selectedIds.length" class="selection-note" data-testid="selection-count">{{ selectedIds.length }} selected</span>
      </div>
      <div v-if="listLoading && !rows.length" class="empty">Loading candidates…</div>
      <div v-else-if="!split.active.length" class="empty">No one at this stage{{ statusFilter ? ' with this status' : '' }}.</div>
      <JobCandidateRow
        v-for="a in split.active"
        :key="a.id"
        :app="a"
        :job-status="job.status"
        :company-id="job.company_id"
        :criteria="criteria"
        :can-review="canReview"
        :can-approve-offer="canApproveOffer"
        :can-source="canSource"
        :status-label="rowStatusLabel(a.sub_status_key, a.sub_status_key ? (labels[a.sub_status_key] ?? null) : null, a.interviews)"
        :selected="selectedIds.includes(a.id)"
        :selectable="a.stage_key !== 'hired'"
        :busy="busyId !== null"
        :expanded="expandedIds.includes(a.id)"
        :expandable="expandable(a)"
        @select="toggleSelected(a.id, $event)"
        @next="onNext(a, $event)"
        @reject="reject(a)"
        @set-status="openStatus([a])"
        @remove="deleteApplication(a)"
        @toggle="toggleExpanded(a.id)"
        @changed="reload"
      />
      <details v-if="split.closed.length" class="closed-group" data-testid="closed-group" open>
        <summary>Closed ({{ split.closed.length }})</summary>
        <JobCandidateRow
          v-for="a in split.closed"
          :key="a.id"
          :app="a"
          :job-status="job.status"
          :company-id="job.company_id"
          :criteria="criteria"
          :can-review="canReview"
          :can-approve-offer="canApproveOffer"
          :can-source="canSource"
          :status-label="rowStatusLabel(a.sub_status_key, a.sub_status_key ? (labels[a.sub_status_key] ?? null) : null, a.interviews)"
          :closed-as="closedOutcome(a, statusRows)"
          :selected="false"
          :selectable="false"
          :busy="busyId !== null"
          :expanded="false"
          :expandable="false"
          @set-status="openStatus([a])"
          @remove="deleteApplication(a)"
          @reopen="reopen(a)"
        />
      </details>
      <div v-if="hasMore" class="load-more">
        <span>Showing {{ rows.length }} of {{ matching }}</span>
        <button class="button secondary" type="button" :disabled="loadingMore || listLoading" data-testid="load-more-applications" @click="loadMore">
          {{ loadingMore ? 'Loading…' : 'Load more' }}
        </button>
      </div>
    </template>

    <AddCandidateDialog ref="addCandidateDialog" :job-id="job.id" :company-id="job.company_id" @created="reload" />
    <UploadCvsDialog ref="uploadCvsDialog" :job-id="job.id" :company-id="job.company_id" @created="reload" />
    <PickFromPoolDialog ref="pickFromPoolDialog" :job-id="job.id" :company-id="job.company_id" :job-title="job.title" :in-pipeline="inPipeline" @created="reload" />
    <AddEmployeeDialog ref="confirmHireDialog" @created="onHired" />
    <RejectApplicationDialog ref="rejectDialog" :rows="statusRows" @decided="reload" />
    <StatusDialog ref="statusDialog" :applications="statusApplications" :rows="statusRows" :stage-key="stage" :skip="job.skip_statuses ?? []" @logged="onStatusSet" />
    <ScheduleInterviewDialog ref="scheduleDialog" :application-id="scheduleFor" :company-id="job.company_id" @scheduled="onScheduled" @cancel="inviting = null" />
  </div>
</template>

<style scoped>
/* .card clips its overflow; the row's More menu must hang outside it. */
.applications-card { overflow: visible; }
.head-actions { display: flex; gap: 8px; flex-wrap: wrap; }
.stage-views { display: flex; gap: 6px; flex-wrap: wrap; padding: 12px 24px; border-top: 1px solid #edf0eb; }
.stage-view { display: inline-flex; align-items: center; gap: 6px; padding: 6px 12px; border-radius: 999px; font-size: 12px; color: var(--muted); text-decoration: none; border: 1px solid var(--line); }
.stage-view.active { color: #fff; background: var(--green); border-color: var(--green); font-weight: 600; }
.stage-view .count { font-size: 11px; padding: 0 6px; border-radius: 999px; background: #0000000f; }
.stage-view .closed-count { font-size: 11px; color: #b42318; }
.stage-view.active .closed-count { color: #ffd9d4; }
.filter-row { display: flex; align-items: center; gap: 16px; flex-wrap: wrap; padding: 12px 24px; border-top: 1px solid #edf0eb; background: #fafbf9; }
.filter-row:empty { display: none; }
.filter { display: flex; align-items: center; gap: 8px; font-size: 11px; color: var(--muted); }
.filter select { border: 1px solid var(--line); background: #fff; padding: 7px 10px; font-size: 12px; color: var(--ink); }
.selection-note { margin-left: auto; font-size: 11px; color: var(--muted); }
.closed-group { border-top: 1px solid var(--line); }
.closed-group summary { padding: 12px 24px; font-size: 12px; color: var(--muted); cursor: pointer; }
.load-more { display: flex; align-items: center; justify-content: center; gap: 12px; padding: 16px 24px; color: var(--muted, #667085); }
</style>
