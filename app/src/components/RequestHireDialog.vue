<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { defaultRequestCompany, noDepartmentsHint, requestFormInput, requestableCompanies } from '@/lib/hiringRequestForm'
import { supabase } from '@/lib/supabase'
import { useAuthStore } from '@/stores/auth'
import { deliverNotifications, deliverySentence } from '@/lib/notificationsApi'
import { bandFields, parseSalaryBand } from '@/lib/salaryBand'
import { loadCompanyStructure } from '@/lib/companyStructure'
import LocationInput from '@/components/locations/LocationInput.vue'
import CurrencySelect from '@/components/CurrencySelect.vue'
import { DEFAULT_CURRENCY } from '@/lib/currency'

/**
 * Request a new hire — or revise one that was sent back (plan 042). A new
 * request submits straight to `submitted`; a revision updates the same row
 * and resubmits it. The database trigger (app.gate_hiring_request_transitions)
 * and RLS enforce who may decide, who may resubmit, and that a submitted
 * request cannot be edited; this dialog only collects the request itself.
 */
export type RevisionTarget = {
  id: string
  company_id: string
  title: string
  reason: string | null
  headcount: number
  target_start_date: string | null
  hiring_manager_id: string | null
  change_reason: string | null
  budget?: unknown
  department_id?: string | null
  location_id?: string | null
  employment_type_key?: string | null
}

const emit = defineEmits<{ created: [notice: string | null]; revised: [notice: string | null] }>()

const auth = useAuthStore()
const dialog = ref<HTMLDialogElement | null>(null)
const allCompanies = ref<{ id: string; name: string }[]>([])
// Only the companies where this person may request a hire; a request sent
// back for revision keeps its own company even if it is not among them.
const companies = computed(() => {
  const mine = requestableCompanies(allCompanies.value, auth.can)
  const own = revising.value?.company_id
  if (!own || mine.some((c) => c.id === own)) return mine
  return [...mine, ...allCompanies.value.filter((c) => c.id === own)]
})
const people = ref<{ id: string; full_name: string }[]>([])
const form = ref({
  companyId: '',
  title: '',
  reason: '',
  headcount: 1,
  targetStartDate: '',
  hiringManagerId: '',
  bandMin: '',
  bandMax: '',
  bandCurrency: DEFAULT_CURRENCY,
  departmentId: '',
  locationName: '',
  employmentTypeKey: '',
})
// The request's saved location, shown by name once the company's locations load.
const savedLocationId = ref<string | null>(null)
// 0111: the department a request hires for, for the dashboard.
// 0117 (D15): and its location, from the same company structure.
const departments = ref<{ id: string; name: string }[]>([])
const locations = ref<{ id: string; name: string }[]>([])
// True once the chosen company's structure has loaded, so the hint below
// does not flash while it is still on its way.
const structureLoaded = ref(false)
const departmentsHint = computed(() => {
  if (!structureLoaded.value || departments.value.length) return null
  const name = allCompanies.value.find((c) => c.id === form.value.companyId)?.name
  return name ? noDepartmentsHint(name) : null
})
const employmentTypes = ref<{ key: string; label: string }[]>([])
watch(
  () => form.value.companyId,
  async (id) => {
    departments.value = []
    locations.value = []
    structureLoaded.value = false
    if (!id) return
    try {
      const structure = await loadCompanyStructure(id)
      departments.value = structure.departments
      locations.value = structure.locations
      structureLoaded.value = true
    } catch (e) {
      console.error('Departments load failed:', e instanceof Error ? e.message : e)
    }
    const keepDept = departments.value.some((d) => d.id === form.value.departmentId)
    const savedName = locations.value.find((l) => l.id === savedLocationId.value)?.name
    form.value = {
      ...form.value,
      departmentId: keepDept ? form.value.departmentId : '',
      locationName: form.value.locationName || savedName || '',
    }
  },
)
const error = ref<string | null>(null)
const busy = ref(false)
const revising = ref<RevisionTarget | null>(null)

function open(): void {
  error.value = null
  revising.value = null
  form.value = {
    companyId: defaultRequestCompany(companies.value),
    title: '',
    reason: '',
    headcount: 1,
    targetStartDate: '',
    hiringManagerId: '',
    departmentId: '',
    locationName: '',
    employmentTypeKey: '',
    ...bandFields(null),
  }
  savedLocationId.value = null
  dialog.value?.showModal()
}

// 0110 (spec 10.4): an approved request. A new start date or hiring manager
// saves as it is; a change to title, reason, headcount or band goes back
// through the approval route.
const amending = ref(false)
function openAmend(target: RevisionTarget): void {
  openRevision(target)
  amending.value = true
}

/** Prefilled with the request that was sent back; saving resubmits it. */
function openRevision(target: RevisionTarget): void {
  error.value = null
  amending.value = false
  revising.value = target
  form.value = {
    companyId: target.company_id,
    title: target.title,
    reason: target.reason ?? '',
    headcount: target.headcount,
    targetStartDate: target.target_start_date ?? '',
    hiringManagerId: target.hiring_manager_id ?? '',
    departmentId: target.department_id ?? '',
    locationName: locations.value.find((l) => l.id === target.location_id)?.name ?? '',
    employmentTypeKey: target.employment_type_key ?? '',
    ...bandFields(target.budget),
  }
  savedLocationId.value = target.location_id ?? null
  dialog.value?.showModal()
}
defineExpose({ open, openRevision, openAmend })

async function submit(): Promise<void> {
  error.value = null
  const parsed = requestFormInput.safeParse(form.value)
  if (!parsed.success) {
    error.value = parsed.error.issues[0]?.message ?? 'Check the form.'
    return
  }
  const band = parseSalaryBand(form.value.bandMin, form.value.bandMax, form.value.bandCurrency)
  if (band.error) {
    error.value = band.error
    return
  }
  busy.value = true
  try {
    // HR, 26 Nov: the location is typed in; a new place becomes one of the company's locations.
    let locationId: string | null = null
    if (parsed.data.locationName) {
      const loc = await supabase.rpc('ensure_location', { p_company_id: parsed.data.companyId, p_name: parsed.data.locationName })
      if (loc.error || !loc.data) throw new Error(loc.error?.message || 'Could not save the location.')
      locationId = loc.data as string
    }
    if (revising.value && amending.value) {
      const { data, error: rpcErr } = await supabase.rpc('amend_hiring_request', {
        p_request_id: revising.value.id,
        p: {
          title: parsed.data.title,
          reason: parsed.data.reason || null,
          headcount: parsed.data.headcount,
          target_start_date: parsed.data.targetStartDate || null,
          hiring_manager_id: parsed.data.hiringManagerId || null,
          budget: band.band,
          department_id: parsed.data.departmentId,
          location_id: locationId,
          employment_type_key: parsed.data.employmentTypeKey || null,
        },
      })
      if (rpcErr) throw new Error(friendly(rpcErr.message))
      dialog.value?.close()
      const again = (data as { reapproval?: boolean } | null)?.reapproval
      emit('revised', again ? `Back in approval — the change needs the route again. ${deliverySentence(await deliverNotifications(revising.value.id))}` : 'Saved. No new approval was needed.')
      return
    }
    if (revising.value) {
      const { data, error: updErr } = await supabase
        .from('hiring_requests')
        .update({
          title: parsed.data.title,
          reason: parsed.data.reason || null,
          headcount: parsed.data.headcount,
          target_start_date: parsed.data.targetStartDate || null,
          hiring_manager_id: parsed.data.hiringManagerId || null,
          budget: band.band,
          department_id: parsed.data.departmentId,
          location_id: locationId,
          employment_type_key: parsed.data.employmentTypeKey || null,
          status: 'submitted',
        })
        .eq('id', revising.value.id)
        .select('id')
        .maybeSingle()
      if (updErr || !data) throw new Error(friendly(updErr?.message ?? 'row-level security'))
      dialog.value?.close()
      emit('revised', deliverySentence(await deliverNotifications(revising.value.id)))
      return
    }
    const { data: created, error: insertErr } = await supabase.from('hiring_requests').insert({
      company_id: parsed.data.companyId,
      title: parsed.data.title,
      reason: parsed.data.reason || null,
      headcount: parsed.data.headcount,
      target_start_date: parsed.data.targetStartDate || null,
      hiring_manager_id: parsed.data.hiringManagerId || null,
      budget: band.band,
      department_id: parsed.data.departmentId,
      location_id: locationId,
      employment_type_key: parsed.data.employmentTypeKey || null,
      requested_by: auth.personId,
      status: 'submitted',
    }).select('id').maybeSingle()
    if (insertErr) throw new Error(friendly(insertErr.message))
    dialog.value?.close()
    emit('created', created ? deliverySentence(await deliverNotifications(created.id)) : null)
  } catch (e) {
    error.value = e instanceof Error ? e.message : 'Could not create the hiring request.'
  } finally {
    busy.value = false
  }
}

function friendly(message: string): string {
  if (message.includes('Only the requester')) return 'Only the person who requested this hire can revise and resubmit it.'
  if (message.includes('cannot be edited')) return 'This request is in review and cannot be edited; ask the approver to send it back.'
  if (/row-level security/.test(message))
    return 'You do not have permission to request hires for this company.'
  return message
}

// Only people who could actually own the vacancy in the chosen company — HR and
// above. The list follows the company, because the right names differ per one.
async function loadManagers(companyId: string): Promise<void> {
  if (!companyId) { people.value = []; return }
  const { data, error: err } = await supabase.rpc('hiring_managers', { p_company_id: companyId })
  if (err) {
    console.error('Hiring managers load failed:', err.message)
    people.value = []
    return
  }
  people.value = (data ?? []) as { id: string; full_name: string }[]
  // A manager chosen for another company is no longer a valid answer.
  if (form.value.hiringManagerId && !people.value.some((p) => p.id === form.value.hiringManagerId)) {
    form.value.hiringManagerId = ''
  }
}
watch(() => form.value.companyId, loadManagers)

onMounted(async () => {
  const companiesRes = await supabase.from('companies').select('id, name').is('archived_at', null).order('name')
  if (companiesRes.error) console.error('Companies load failed:', companiesRes.error.message)
  allCompanies.value = companiesRes.data ?? []
  const typesRes = await supabase.from('employment_types').select('key, label').is('archived_at', null).order('sort_order')
  if (typesRes.error) console.error('Employment types load failed:', typesRes.error.message)
  employmentTypes.value = typesRes.data ?? []
  if (!form.value.companyId) form.value.companyId = defaultRequestCompany(companies.value)
  await loadManagers(form.value.companyId)
})
</script>

<template>
  <dialog ref="dialog" class="request-hire" aria-labelledby="request-hire-title">
    <form class="body" novalidate @submit.prevent="submit">
      <div class="eyebrow">Recruitment</div>
      <h2 id="request-hire-title">{{ amending ? 'Change the approved request.' : revising ? 'Revise and resubmit.' : 'Request a hire.' }}</h2>
      <p v-if="!amending && revising?.change_reason" class="change-reason" data-testid="revision-reason">
        <b>Changes requested:</b> {{ revising.change_reason }}
      </p>
      <p class="hint">
        {{ amending
          ? 'A new start date or hiring manager saves straight away. Changing the title, reason, headcount or salary band sends it back for approval.'
          : revising
          ? 'Edit the request below; saving sends it back to the approval queue for another review.'
          : 'This starts the request stage. An approver with the right capability decides it next — you cannot decide your own request.' }}
      </p>
      <div class="grid">
        <div class="field">
          <label for="rh-company">Company</label>
          <select id="rh-company" v-model="form.companyId" :disabled="!!revising">
            <option v-if="!companies.length" value="" disabled>You cannot request hires in any company</option>
            <option v-for="c in companies" :key="c.id" :value="c.id">{{ c.name }}</option>
          </select>
        </div>
        <div class="field">
          <label for="rh-title">Job title</label>
          <input id="rh-title" v-model="form.title" required maxlength="120" />
        </div>
        <div class="field">
          <label for="rh-headcount">Headcount</label>
          <input id="rh-headcount" v-model="form.headcount" type="number" min="1" required />
        </div>
        <div class="field">
          <label for="rh-department">Department</label>
          <select id="rh-department" v-model="form.departmentId" required>
            <option value="" disabled>Choose a department</option>
            <option v-for="d in departments" :key="d.id" :value="d.id">{{ d.name }}</option>
          </select>
          <small v-if="departmentsHint" class="hint" data-testid="no-departments-hint">{{ departmentsHint }}</small>
        </div>
        <fieldset class="field band">
          <legend>Salary band (optional)</legend>
          <div class="band-row">
            <input id="rh-band-min" v-model="form.bandMin" inputmode="decimal" placeholder="From" aria-label="Band from" />
            <input id="rh-band-max" v-model="form.bandMax" inputmode="decimal" placeholder="To" aria-label="Band to" />
            <CurrencySelect id="rh-band-currency" v-model="form.bandCurrency" aria-label="Currency" class="currency" />
          </div>
        </fieldset>
        <div class="field">
          <label for="rh-start">Target start date (optional)</label>
          <input id="rh-start" v-model="form.targetStartDate" type="date" />
        </div>
        <div class="field">
          <label for="rh-manager">Hiring manager</label>
          <select id="rh-manager" v-model="form.hiringManagerId" required>
            <option value="" disabled>Choose the hiring manager</option>
            <option v-if="!people.length" disabled>Nobody here holds HR or recruitment access</option>
            <option v-for="p in people" :key="p.id" :value="p.id">{{ p.full_name }}</option>
          </select>
        </div>
        <div class="field">
          <label for="rh-location">Location (optional)</label>
          <LocationInput id="rh-location" v-model="form.locationName" :suggestions="locations.map((l) => l.name)" aria-label="Where the position is based" />
          <small class="hint">Where the position is based: Skopje, Struga, Vilnius, Lithuania…</small>
        </div>
        <div class="field">
          <label for="rh-type">Employment type (optional)</label>
          <select id="rh-type" v-model="form.employmentTypeKey">
            <option value="">Not set</option>
            <option v-for="t in employmentTypes" :key="t.key" :value="t.key">{{ t.label }}</option>
          </select>
        </div>
      </div>
      <div class="field">
        <label for="rh-reason">Reason (optional)</label>
        <textarea id="rh-reason" v-model="form.reason" rows="3" maxlength="2000"></textarea>
      </div>
      <p v-if="error" class="error-note" role="alert">{{ error }}</p>
      <div class="actions">
        <button class="button secondary" type="button" @click="dialog?.close()">Cancel</button>
        <button class="button" type="submit" :disabled="busy">
          {{ busy ? 'Saving…' : amending ? 'Save changes' : revising ? 'Resubmit request' : 'Request hire' }}
        </button>
      </div>
    </form>
  </dialog>
</template>

<style scoped>
.band { border: 0; padding: 0; margin: 0; display: grid; gap: 6px; }
.band legend { font-size: 0.85rem; color: var(--muted); padding: 0; }
.band-row { display: flex; gap: 8px; flex-wrap: wrap; }
.band-row input { flex: 1 1 120px; min-width: 0; }
.band-row .currency { flex: 0 0 auto; }
.request-hire {
  border: 0;
  border-radius: 15px;
  padding: 0;
  width: min(560px, calc(100vw - 36px));
  box-shadow: 0 25px 100px #122f3038;
  color: var(--ink);
}
.request-hire::backdrop { background: #18372d70; }
.body { padding: 26px 28px; }
h2 { font-size: 19px; margin: 10px 0 10px; }
.hint { font-size: 11px; color: var(--muted); line-height: 1.6; margin-bottom: 16px; }
.grid { display: grid; grid-template-columns: 1fr 1fr; gap: 0 16px; }
@media (max-width: 560px) { .grid { grid-template-columns: 1fr; } }
textarea {
  width: 100%;
  border: 1px solid #dce3d7;
  padding: 11px 12px;
  background: #fff;
  color: var(--ink);
  font-size: 12px;
  font-family: inherit;
  resize: vertical;
}
.actions { display: flex; gap: 9px; justify-content: flex-end; margin-top: 14px; }
.change-reason { margin: 0 0 8px; padding: 10px 12px; border-radius: 9px; background: #e8eef8; color: #3f5f8f; font-size: 12px; line-height: 1.5; }
</style>
