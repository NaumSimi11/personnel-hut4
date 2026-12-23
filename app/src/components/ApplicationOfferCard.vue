<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { latestRoundSteps, stepLine, type TrailRow, type TrailStep } from '@/lib/approvalTrail'
import { supabase } from '@/lib/supabase'
import { useAuthStore } from '@/stores/auth'
import { useDialogStore } from '@/stores/dialogs'
import { friendlyRecruitmentError } from '@/lib/jobWorkspace'
import {
  groupOfferTemplates,
  offerActions,
  offerNextStep,
  offerStatusLabel,
  offerTermsInput,
  termsFromOffer,
  termsToRow,
  type OfferTerms,
  type OfferTermsForm,
  OFFER_STAGES,
  offerStage,
} from '@/lib/offers'
import JobStepper from '@/components/JobStepper.vue'
import CurrencySelect from '@/components/CurrencySelect.vue'
import { formatMoney } from '@/lib/currency'
import { firstNameOf, offerSentNotice, type LiveOfferState } from '@/lib/offerJourney'

/**
 * The offer for one application (plan 018b): explicit terms, then a state
 * machine enforced by advance_offer — draft → in approval → approved (by
 * someone else) → extended → accepted / declined. One live offer per
 * application (unique index in 0003); superseded ones stay as history.
 */

type Offer = {
  id: string
  status: string
  terms: unknown
  created_by: string | null
  approved_by: string | null
  accepted_at: string | null
  extended_at: string | null
  expires_on: string | null
  in_band: boolean | null
  band_note: string | null
  returned_reason: string | null
  answered_by_candidate_at: string | null
  contract_required: boolean
  contract_file_id: string | null
  decline_reason: string | null
  created_at: string
  author: { full_name: string } | null
  approver: { full_name: string } | null
}

/** `inPlay` false: rejected, withdrawn, hired or closed with its job — no new offer is drafted. */
const props = withDefaults(
  defineProps<{
    applicationId: string
    companyId: string
    canReview: boolean
    stage: string
    inPlay?: boolean
    candidateName?: string | null
    candidateEmail?: string | null
  }>(),
  { inPlay: true, candidateName: null, candidateEmail: null },
)
// declined: the application closed as Offer declined too (0140), so the page reloads it.
// state: the live offer (or null), and whether any offer exists at all (history included),
// after every load, so the page's Next action and chips follow it.
const emit = defineEmits<{ accepted: [terms: OfferTerms]; declined: []; state: [offer: LiveOfferState | null, anyOffer: boolean] }>()

const auth = useAuthStore()
// Where the live offer sits on its chain, so the card shows the whole route
// rather than only the step it happens to be on.
const stageNow = computed(() => (live.value ? offerStage(live.value.status) : null))
const dialogs = useDialogStore()
const offers = ref<Offer[]>([])
const payBases = ref<{ key: string; label: string }[]>([])
const employmentTypes = ref<{ key: string; label: string }[]>([])
const loading = ref(true)
const error = ref<string | null>(null)
const busy = ref(false)
const editing = ref(false)
const form = ref<OfferTermsForm>(termsFromOffer(null))

const can = (cap: string) => auth.can(props.companyId, cap)
const live = computed(() => offers.value.find((o) => !['declined', 'withdrawn'].includes(o.status)) ?? null)
const history = computed(() => offers.value.filter((o) => o.id !== live.value?.id))
const canDraft = computed(() => props.canReview && props.inPlay && !live.value && ['interview', 'offer'].includes(props.stage))

const firstName = computed(() => firstNameOf(props.candidateName))
function actionsFor(o: Offer) {
  return offerActions(o, auth.personId, can, firstName.value)
}
// After "Send offer to …": where the email went, or that it is ours to send.
const sentNotice = ref<string | null>(null)
async function noticeAfterSend(offerId: string): Promise<void> {
  // candidate_emails (0102, 0106) is not in the generated types; read it untyped.
  type Query = {
    select: (c: string) => Query
    eq: (c: string, v: string) => Query
    maybeSingle: () => PromiseLike<{ data: unknown; error: { message: string } | null }>
  }
  const untyped = supabase as unknown as { from: (table: string) => Query }
  const { data, error: err } = await untyped.from('candidate_emails').select('email_to').eq('offer_id', offerId).eq('kind', 'offer').maybeSingle()
  if (err) console.error('Offer email lookup failed:', err.message)
  const queuedTo = (data as { email_to?: string } | null)?.email_to ?? null
  sentNotice.value = offerSentNotice(firstName.value, queuedTo, Boolean(props.candidateEmail?.trim()))
}

/** Only a complete set of terms renders; a seeded `{}` shows as "no terms yet". */
function terms(o: Offer): OfferTerms | null {
  const t = o.terms as Partial<OfferTerms> | null
  if (!t || typeof t !== 'object') return null
  if (typeof t.salary !== 'number' || typeof t.currency !== 'string' || typeof t.start_date !== 'string') return null
  return t as OfferTerms
}

function labelFor(list: { key: string; label: string }[], key: string): string {
  return list.find((x) => x.key === key)?.label ?? key
}

function badgeClass(status: string): string {
  if (status === 'accepted' || status === 'approved') return 'green'
  if (status === 'in_approval' || status === 'extended') return 'amber'
  return status === 'draft' ? 'blue' : ''
}

async function load(): Promise<void> {
  loading.value = true
  error.value = null
  const [offersRes, basesRes, typesRes] = await Promise.all([
    supabase
      .from('offers')
      .select(
        `id, status, terms, created_by, approved_by, accepted_at, extended_at, expires_on, in_band, band_note, returned_reason, answered_by_candidate_at, contract_required, contract_file_id, decline_reason, created_at,
         author:people!offers_created_by_fkey(full_name),
         approver:people!offers_approved_by_fkey(full_name)`,
      )
      .eq('application_id', props.applicationId)
      .order('created_at', { ascending: false }),
    supabase.from('pay_bases').select('key, label').order('sort_order'),
    supabase.from('employment_types').select('key, label').is('archived_at', null).order('sort_order'),
  ])
  if (offersRes.error) {
    error.value = 'Could not load the offer. Check your access and connection.'
    console.error('Offers load failed:', offersRes.error.message)
  }
  offers.value = (offersRes.data ?? []) as Offer[]
  payBases.value = basesRes.data ?? []
  employmentTypes.value = typesRes.data ?? []
  loading.value = false
}

// 0110 (spec 6.1): offer templates fill the candidate-facing lines; every line stays editable.
const offerTemplates = ref<{ id: string; name: string; bonus: string | null; benefits: string | null; conditions: string | null; notes: string | null; company_id: string | null }[]>([])
async function loadOfferTemplates(): Promise<void> {
  const { data, error: err } = await supabase
    .from('offer_templates')
    .select('id, name, bonus, benefits, conditions, notes, company_id')
    .or(`company_id.is.null,company_id.eq.${props.companyId}`)
    .order('name')
  if (err) console.error('Offer templates load failed:', err.message)
  offerTemplates.value = data ?? []
}
const templateGroups = computed(() => groupOfferTemplates(offerTemplates.value, props.companyId))
const canManageTemplates = computed(() => auth.isAdmin || auth.can(props.companyId, 'access.manage'))
function applyTemplate(id: string): void {
  const t = offerTemplates.value.find((x) => x.id === id)
  if (!t) return
  form.value = {
    ...form.value,
    bonus: t.bonus ?? form.value.bonus ?? '',
    benefits: t.benefits ?? form.value.benefits ?? '',
    conditions: t.conditions ?? form.value.conditions ?? '',
    notes: form.value.notes || t.notes || '',
  }
}

function startEditing(): void {
  void loadOfferTemplates()
  form.value = termsFromOffer(live.value?.terms ?? null)
  editing.value = true
  error.value = null
}

async function saveTerms(): Promise<void> {
  error.value = null
  const parsed = offerTermsInput.safeParse(form.value)
  if (!parsed.success) {
    error.value = parsed.error.issues[0]?.message ?? 'Check the offer terms.'
    return
  }
  busy.value = true
  const row = termsToRow(parsed.data)
  if (live.value) {
    const { data, error: err } = await supabase
      .from('offers')
      .update({ terms: row })
      .eq('id', live.value.id)
      .select('id')
      .maybeSingle()
    busy.value = false
    if (err || !data) {
      error.value = err ? friendlyRecruitmentError(err.message) : 'Terms can only be edited while the offer is a draft.'
      return
    }
  } else {
    const { error: err } = await supabase.from('offers').insert({
      application_id: props.applicationId,
      company_id: props.companyId, // derived server-side
      terms: row,
      created_by: auth.personId,
    })
    busy.value = false
    if (err) {
      error.value = friendlyRecruitmentError(err.message)
      return
    }
  }
  editing.value = false
  await load()
}

// 0104: the offer's approval steps, latest round.
const steps = ref<TrailStep[]>([])
async function loadSteps(offerId: string | undefined): Promise<void> {
  if (!offerId) {
    steps.value = []
    return
  }
  const { data, error: err } = await supabase
    .from('approval_tasks')
    .select('subject_id, round, position, label, status, comment, acted_at, approver:people!approval_tasks_approver_id_fkey(full_name), actor:people!approval_tasks_acted_by_fkey(full_name)')
    .eq('subject_type', 'offer')
    .eq('subject_id', offerId)
  if (err) {
    console.error('Offer approval steps load failed:', err.message)
    return
  }
  steps.value = latestRoundSteps((data ?? []) as unknown as TrailRow[])[offerId] ?? []
}
// Who the offer waits on in approval: the named approver, else the step's name.
const waitingOn = computed(() => {
  const step = steps.value.find((st) => st.state === 'waiting')
  if (!step) return null
  return step.who ?? `the ${step.label}`
})
watch(
  () => [live.value?.id, live.value?.status, waitingOn.value, loading.value, offers.value.length] as const,
  () => {
    if (loading.value) return
    emit('state', live.value ? { status: live.value.status, waitingOn: waitingOn.value } : null, offers.value.length > 0)
  },
  { immediate: true },
)
watch(
  () => live.value?.id + ':' + live.value?.status,
  () => void loadSteps(live.value?.id),
)

// 0106: the signed contract (one of the application's files) is recorded on the offer; since 0133 it is optional.
const files = ref<{ id: string; original_name: string }[]>([])
const contractPick = ref('')
async function loadFiles(): Promise<void> {
  const { data, error: err } = await supabase
    .from('application_files')
    .select('id, original_name')
    .eq('application_id', props.applicationId)
    .order('created_at', { ascending: false })
  if (err) {
    console.error('Application files load failed:', err.message)
    return
  }
  files.value = data ?? []
}
watch(
  () => live.value?.status,
  (status) => {
    if (status === 'accepted') {
      contractPick.value = live.value?.contract_file_id ?? ''
      void loadFiles()
    }
  },
  { immediate: true },
)
async function saveContract(o: Offer): Promise<void> {
  busy.value = true
  error.value = null
  const { error: err } = await supabase.rpc('record_signed_contract', { p_offer_id: o.id, p_file_id: contractPick.value || null })
  busy.value = false
  if (err) {
    console.error('record_signed_contract failed:', err.message)
    error.value = err.message
    return
  }
  await load()
}

// 0103: a sent offer expires (a week by default); its author is reminded two days before.
const expiryDraft = ref('')
async function saveExpiry(o: Offer): Promise<void> {
  if (!expiryDraft.value || expiryDraft.value === o.expires_on) return
  busy.value = true
  error.value = null
  const { error: err } = await supabase.rpc('set_offer_expiry', { p_offer_id: o.id, p_expires_on: expiryDraft.value })
  busy.value = false
  if (err) {
    console.error('set_offer_expiry failed:', err.message)
    error.value = err.message
    expiryDraft.value = o.expires_on ?? ''
    return
  }
  await load()
}

async function advance(o: Offer, to: string): Promise<void> {
  error.value = null
  let reason: string | null = null
  if (to === 'declined') {
    const answer = await dialogs.askReason({
      title: 'Why did the candidate decline?',
      hint: 'The reason stays with the offer in its history.',
      confirmLabel: 'Record decline',
    })
    if (!answer) return
    reason = answer.reason
  } else if (to === 'accepted' && o.status === 'approved') {
    const ok = await dialogs.confirmAction({
      title: `${firstName.value || 'The candidate'} already agreed to this offer?`,
      hint: 'The offer is recorded as accepted without being sent, so no email goes to the candidate. Use this when they agreed in person or by phone.',
      confirmLabel: 'Record as accepted',
    })
    if (!ok) return
  } else if (to === 'withdrawn') {
    const answer = await dialogs.askReason({
      title: 'Why is the offer being withdrawn?',
      hint: 'The offer moves to history; a new one can be drafted afterwards.',
      required: false,
      confirmLabel: 'Withdraw offer',
      danger: true,
    })
    if (!answer) return
    reason = answer.reason
  }
  busy.value = true
  sentNotice.value = null
  const { error: err } = await supabase.rpc('advance_offer', {
    p_offer_id: o.id,
    p_to_status: to,
    p_reason: reason ?? undefined,
  })
  busy.value = false
  if (err) {
    error.value = friendlyRecruitmentError(err.message)
    return
  }
  await load()
  if (to === 'extended') await noticeAfterSend(o.id)
  if (to === 'declined') emit('declined')
  if (to === 'accepted') {
    const t = terms(o)
    if (t) emit('accepted', t)
  }
}

onMounted(load)
/** The page's Next action runs the same steps as the card's own buttons. */
function startDraft(): void {
  if (canDraft.value && !editing.value) startEditing()
}
async function runStep(to: string): Promise<void> {
  if (live.value && actionsFor(live.value).some((a) => a.to === to)) await advance(live.value, to)
}
defineExpose({
  reload: load,
  liveTerms: () => (live.value ? terms(live.value) : null),
  liveStatus: () => live.value?.status ?? null,
  startDraft,
  runStep,
})
</script>

<template>
  <div class="card offer-card">
    <div class="card-head">
      <div>
        <h2>Offer</h2>
        <p>Agree the terms, get them approved, then send the offer.</p>
      </div>
      <button v-if="canDraft && !editing" class="button secondary" type="button" @click="startEditing">
        Draft offer
      </button>
      <button
        v-else-if="live?.status === 'draft' && canReview && !editing"
        class="button secondary"
        type="button"
        @click="startEditing"
      >
        Edit terms
      </button>
    </div>
    <p v-if="error" class="error-note" role="alert" style="margin: 16px 24px">{{ error }}</p>
    <p v-if="sentNotice" class="sent-notice" role="status" data-testid="offer-sent-notice">{{ sentNotice }}</p>

    <form v-if="editing" class="terms-form" @submit.prevent="saveTerms">
      <div class="grid">
        <div class="field">
          <label for="offer-salary">Salary</label>
          <input id="offer-salary" v-model="form.salary" type="number" min="0" step="0.01" inputmode="decimal" />
        </div>
        <div class="field">
          <label for="offer-currency">Currency</label>
          <CurrencySelect id="offer-currency" v-model="form.currency" />
        </div>
        <div class="field">
          <label for="offer-basis">Pay basis</label>
          <select id="offer-basis" v-model="form.payBasis">
            <option v-for="b in payBases" :key="b.key" :value="b.key">{{ b.label }}</option>
          </select>
        </div>
        <div class="field">
          <label for="offer-start">Start date</label>
          <input id="offer-start" v-model="form.startDate" type="date" />
        </div>
        <div class="field">
          <label for="offer-type">Employment type</label>
          <select id="offer-type" v-model="form.employmentType">
            <option v-for="t in employmentTypes" :key="t.key" :value="t.key">{{ t.label }}</option>
          </select>
        </div>
      </div>
      <div class="field">
        <label for="offer-template">Start from a template</label>
        <select id="offer-template" :value="''" @change="applyTemplate(($event.target as HTMLSelectElement).value)">
          <option value="">Pick a template…</option>
          <optgroup v-if="templateGroups.company.length" label="This company">
            <option v-for="t in templateGroups.company" :key="t.id" :value="t.id">{{ t.name }}</option>
          </optgroup>
          <optgroup v-if="templateGroups.shared.length" label="All companies">
            <option v-for="t in templateGroups.shared" :key="t.id" :value="t.id">{{ t.name }}</option>
          </optgroup>
        </select>
        <small v-if="!templateGroups.company.length" data-testid="offer-template-hint">
          This company has no template of its own yet.
          <RouterLink v-if="canManageTemplates" :to="{ name: 'hiring', query: { tab: 'settings', company: companyId } }">Add one under Hiring → Settings</RouterLink>
          <template v-else>An admin adds one under Hiring → Settings.</template>
        </small>
      </div>
      <div class="field">
        <label for="offer-bonus">Bonus (shown to the candidate)</label>
        <input id="offer-bonus" v-model="form.bonus" maxlength="300" />
      </div>
      <div class="field">
        <label for="offer-benefits">Benefits (shown to the candidate)</label>
        <textarea id="offer-benefits" v-model="form.benefits" rows="2" maxlength="2000"></textarea>
      </div>
      <div class="field">
        <label for="offer-conditions">Conditions (shown to the candidate)</label>
        <textarea id="offer-conditions" v-model="form.conditions" rows="2" maxlength="2000"></textarea>
      </div>
      <div class="field">
        <label for="offer-notes">Notes (internal)</label>
        <textarea id="offer-notes" v-model="form.notes" rows="2" maxlength="1000"></textarea>
      </div>
      <div class="actions">
        <button class="button secondary" type="button" @click="editing = false">Cancel</button>
        <button class="button" type="submit" :disabled="busy">{{ busy ? 'Saving…' : 'Save terms' }}</button>
      </div>
    </form>

    <div v-if="loading" class="empty">Loading offer…</div>
    <div v-else-if="!live && !editing" class="empty">
      <template v-if="stage === 'hired'">Hired — the accepted offer is in the history below.</template>
      <template v-else-if="!inPlay">This application is closed, so no offer is drafted.</template>
      <template v-else-if="['interview', 'offer'].includes(stage)">No offer drafted yet.</template>
      <template v-else>An offer can be drafted once the candidate reaches the interview stage.</template>
    </div>
    <div v-else-if="live" class="offer-body">
      <JobStepper
        v-if="stageNow"
        :current="stageNow"
        :steps="OFFER_STAGES"
        label="Offer progress"
        compact
      />
      <div class="offer-head">
        <div class="row-text">
          <strong v-if="terms(live)">
            {{ formatMoney(terms(live)!.salary, terms(live)!.currency) }} · {{ labelFor(payBases, terms(live)!.pay_basis) }}
            · starts {{ terms(live)!.start_date }} · {{ labelFor(employmentTypes, terms(live)!.employment_type) }}
          </strong>
          <small>
            Drafted by {{ live.author?.full_name ?? '—' }}
            <template v-if="live.approver"> · approved by {{ live.approver.full_name }}</template>
            <template v-if="live.extended_at"> · sent {{ new Date(live.extended_at).toLocaleDateString() }}</template>
            <template v-if="live.accepted_at"> · accepted {{ new Date(live.accepted_at).toLocaleDateString() }}</template>
          </small>
          <small v-if="live.band_note" :class="{ 'band-out': live.in_band === false }" data-testid="offer-band">{{ live.band_note }}</small>
          <small v-if="live.status === 'draft' && live.returned_reason" class="band-out" data-testid="offer-returned">Sent back: {{ live.returned_reason }}</small>
          <ol v-if="steps.length && ['in_approval', 'approved', 'extended'].includes(live.status)" class="offer-steps" data-testid="offer-steps">
            <li v-for="st in steps" :key="st.position">{{ stepLine(st) }}</li>
          </ol>
          <small v-if="live.answered_by_candidate_at" data-testid="offer-answered">
            Answered by the candidate {{ new Date(live.answered_by_candidate_at).toLocaleDateString() }}
          </small>
          <div v-if="live.status === 'accepted' && live.contract_required" class="contract" data-testid="offer-contract">
            <template v-if="canReview">
              <label for="offer-contract">Signed contract</label>
              <select id="offer-contract" v-model="contractPick" :disabled="busy">
                <option value="">Not received yet</option>
                <option v-for="f in files" :key="f.id" :value="f.id">{{ f.original_name }}</option>
              </select>
              <button class="button secondary small-btn" type="button" :disabled="busy || contractPick === (live.contract_file_id ?? '')" @click="saveContract(live)">Save</button>
            </template>
            <small v-if="!live.contract_file_id">Optional: upload the signed contract under Files and pick it here. The hire does not wait for it.</small>
            <small v-else>Signed contract recorded.</small>
          </div>
          <small v-if="live.status === 'extended'" class="expiry" data-testid="offer-expiry">
            <template v-if="canReview">
              <label for="offer-expires">Expires</label>
              <input
                id="offer-expires"
                type="date"
                :value="live.expires_on ?? ''"
                :min="new Date().toISOString().slice(0, 10)"
                :disabled="busy"
                @input="expiryDraft = ($event.target as HTMLInputElement).value"
                @change="saveExpiry(live)"
              />
            </template>
            <template v-else-if="live.expires_on">Expires {{ live.expires_on }}</template>
          </small>
          <small v-if="terms(live)?.notes">{{ terms(live)!.notes }}</small>
        </div>
        <span class="badge" :class="badgeClass(live.status)">{{ offerStatusLabel(live.status) }}</span>
      </div>
      <div class="actions left">
        <button
          v-for="a in actionsFor(live)"
          :key="a.to"
          class="button small-btn"
          :class="{ secondary: a.to !== offerNextStep(live.status) }"
          type="button"
          :disabled="busy"
          @click="advance(live, a.to)"
        >
          {{ a.label }}
        </button>
      </div>
    </div>

    <details v-if="history.length" class="history">
      <summary>Previous offers ({{ history.length }})</summary>
      <div v-for="o in history" :key="o.id" class="history-row">
        <span class="badge">{{ offerStatusLabel(o.status) }}</span>
        <small>
          <template v-if="terms(o)">{{ formatMoney(terms(o)!.salary, terms(o)!.currency) }} · starts {{ terms(o)!.start_date }}</template>
          <template v-if="o.decline_reason"> · {{ o.decline_reason }}</template>
        </small>
      </div>
    </details>
  </div>
</template>

<style scoped>
.expiry { display: inline-flex; align-items: center; gap: 6px; }
.band-out { color: var(--amber); }
.sent-notice { margin: 12px 24px 0; padding: 9px 12px; border-radius: 9px; background: #eaf4ec; color: var(--green); font-size: 12px; }
.contract { display: flex; gap: 6px; align-items: center; flex-wrap: wrap; font-size: 12px; }
.offer-steps { margin: 4px 0 0; padding-left: 18px; font-size: 12px; color: var(--muted); }
.terms-form { padding: 16px 24px 18px; border-top: 1px solid var(--line); background: #fafbf9; }
.grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(190px, 100%), 1fr)); gap: 0 16px; }
@media (max-width: 640px) { .grid { grid-template-columns: 1fr; } }
.field textarea {
  width: 100%;
  border: 1px solid #dce3d7;
  padding: 9px 11px;
  background: #fff;
  color: var(--ink);
  font-size: 12px;
  font-family: inherit;
  resize: vertical;
}
.actions { display: flex; gap: 9px; justify-content: flex-end; }
.actions.left { justify-content: flex-start; flex-wrap: wrap; margin-top: 12px; }
.offer-body { padding: 16px 24px 18px; border-top: 1px solid #edf0eb; }
.offer-head { display: flex; align-items: center; gap: 13px; flex-wrap: wrap; }
.row-text { flex: 1; min-width: 220px; }
.row-text strong { display: block; font-size: 12px; font-weight: 550; }
.row-text small { display: block; font-size: 11px; color: var(--muted); margin-top: 4px; }
.inline-note { margin: 10px 0 0; font-size: 11px; color: var(--amber); }
.small-btn { font-size: 11px; padding: 7px 11px; }
.history { border-top: 1px solid var(--line); }
.history summary { padding: 12px 24px; font-size: 11px; color: var(--muted); cursor: pointer; }
.history-row { display: flex; align-items: center; gap: 10px; padding: 8px 24px 12px; font-size: 11px; }
</style>
