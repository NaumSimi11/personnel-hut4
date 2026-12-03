<script setup lang="ts">
import { ref, useId } from 'vue'
import { supabase } from '@/lib/supabase'
import { useAuthStore } from '@/stores/auth'
import { friendlyRecruitmentError } from '@/lib/jobWorkspace'
import { INTERVIEW_KINDS, interviewInput, interviewToForm } from '@/lib/interviews'

/**
 * The one form that books an interview (plan 018b; a dialog since plan
 * 2026-11-30, Task 5), so the job's Candidates tab can schedule in place
 * right after "Invite to interview" and the application page uses the same
 * form. Validation is interviewInput's; the database derives the company.
 * open(interview) reschedules that interview instead (2 Dec): the same form,
 * filled in, saved over the booking and its panel.
 * `scheduled` carries a warning when the interview saved but its panel did
 * not; `cancel` is the dialog closed without booking.
 */

const props = defineProps<{ applicationId: string; companyId: string }>()
const emit = defineEmits<{ scheduled: [warning: string | null]; cancel: [] }>()

const auth = useAuthStore()
// The dialog is mounted more than once on a page (the Candidates tab and an
// expanded row's interviews card), so its element ids are made unique.
const uid = useId()
const ids = {
  title: `${uid}-schedule-title`,
  kind: `${uid}-iv-kind`,
  when: `${uid}-iv-when`,
  duration: `${uid}-iv-duration`,
  location: `${uid}-iv-location`,
  panel: `${uid}-iv-panel`,
}
const dialog = ref<HTMLDialogElement | null>(null)
const people = ref<{ id: string; full_name: string }[]>([])
const busy = ref(false)
const error = ref<string | null>(null)
const emptyForm = () => ({ kind: 'technical', scheduledAt: '', durationMinutes: '60', location: '', panel: [] as string[] })
const form = ref(emptyForm())
/** The interview being rescheduled, or null when booking a new one. */
const editingId = ref<string | null>(null)

/** The panel picker's people; loaded when the dialog opens, not with every card. */
async function loadPeople(): Promise<void> {
  const { data, error: err } = await supabase.from('people').select('id, full_name').order('full_name')
  if (err) {
    console.error('Panel people load failed:', err.message)
    error.value = 'Could not load the people for the panel. You can still save the interview without one.'
    return
  }
  people.value = data ?? []
}

function open(existing?: Parameters<typeof interviewToForm>[0] & { id: string }): void {
  editingId.value = existing?.id ?? null
  form.value = existing ? interviewToForm(existing) : emptyForm()
  error.value = null
  dialog.value?.showModal()
  void loadPeople()
}
defineExpose({ open })

function cancel(): void {
  dialog.value?.close()
  emit('cancel')
}

async function save(): Promise<void> {
  error.value = null
  const parsed = interviewInput.safeParse(form.value)
  if (!parsed.success) {
    error.value = parsed.error.issues[0]?.message ?? 'Check the interview details.'
    return
  }
  busy.value = true
  if (editingId.value) {
    await saveReschedule(editingId.value, parsed.data)
    return
  }
  const { data, error: err } = await supabase
    .from('interviews')
    .insert({
      application_id: props.applicationId,
      company_id: props.companyId, // derived server-side; passed for the insert type
      kind: parsed.data.kind,
      scheduled_at: new Date(parsed.data.scheduledAt).toISOString(),
      duration_minutes: parsed.data.durationMinutes,
      location: parsed.data.location || null,
      created_by: auth.personId,
    })
    .select('id')
    .single()
  if (err || !data) {
    busy.value = false
    console.error('Interview insert failed:', err?.message)
    error.value = friendlyRecruitmentError(err?.message ?? 'Could not schedule the interview.')
    return
  }
  let warning: string | null = null
  if (parsed.data.panel.length) {
    const { error: panelErr } = await supabase
      .from('interview_panel')
      .insert(parsed.data.panel.map((person_id) => ({ interview_id: data.id, person_id })))
    if (panelErr) {
      console.error('Interview panel insert failed:', panelErr.message)
      warning = `Interview saved, but the panel was not: ${friendlyRecruitmentError(panelErr.message)}`
    }
  }
  busy.value = false
  dialog.value?.close()
  emit('scheduled', warning)
}

/** Rescheduling: the booking moves and the panel becomes the one chosen (people added and taken off). */
async function saveReschedule(id: string, input: ReturnType<typeof interviewInput.parse>): Promise<void> {
  const { data, error: err } = await supabase
    .from('interviews')
    .update({
      kind: input.kind,
      scheduled_at: new Date(input.scheduledAt).toISOString(),
      duration_minutes: input.durationMinutes,
      location: input.location || null,
    })
    .eq('id', id)
    .select('id')
    .maybeSingle()
  if (err || !data) {
    busy.value = false
    console.error('Interview reschedule failed:', err?.message)
    error.value = friendlyRecruitmentError(err?.message ?? 'row-level security')
    return
  }
  const { data: current, error: readErr } = await supabase.from('interview_panel').select('person_id').eq('interview_id', id)
  let warning: string | null = null
  if (readErr) {
    warning = `Interview moved, but the panel could not be checked: ${friendlyRecruitmentError(readErr.message)}`
  } else {
    const had = new Set((current ?? []).map((r) => r.person_id))
    const want = new Set(input.panel)
    const gone = [...had].filter((p) => !want.has(p))
    const added = [...want].filter((p) => !had.has(p))
    const removed = gone.length ? await supabase.from('interview_panel').delete().eq('interview_id', id).in('person_id', gone) : { error: null }
    const inserted = added.length ? await supabase.from('interview_panel').insert(added.map((person_id) => ({ interview_id: id, person_id }))) : { error: null }
    const panelErr = removed.error ?? inserted.error
    if (panelErr) {
      console.error('Interview panel update failed:', panelErr.message)
      warning = `Interview moved, but the panel was not updated: ${friendlyRecruitmentError(panelErr.message)}`
    }
  }
  busy.value = false
  dialog.value?.close()
  emit('scheduled', warning)
}
</script>

<template>
  <dialog ref="dialog" class="schedule" :aria-labelledby="ids.title" data-testid="schedule-interview-dialog" @cancel="emit('cancel')">
    <form class="body" novalidate @submit.prevent="save">
      <h2 :id="ids.title">{{ editingId ? 'Reschedule interview' : 'Schedule interview' }}</h2>
      <div class="grid">
        <div class="field">
          <label :for="ids.kind">Kind</label>
          <select :id="ids.kind" v-model="form.kind">
            <option v-for="k in INTERVIEW_KINDS" :key="k.key" :value="k.key">{{ k.label }}</option>
          </select>
        </div>
        <div class="field">
          <label :for="ids.when">When</label>
          <input :id="ids.when" v-model="form.scheduledAt" type="datetime-local" required />
        </div>
        <div class="field">
          <label :for="ids.duration">Duration (minutes)</label>
          <input :id="ids.duration" v-model="form.durationMinutes" type="number" min="15" max="480" step="15" />
        </div>
        <div class="field">
          <label :for="ids.location">Location or link</label>
          <input :id="ids.location" v-model="form.location" maxlength="200" placeholder="Room, address or video link" />
        </div>
      </div>
      <div class="field">
        <label :for="ids.panel">Panel</label>
        <select :id="ids.panel" v-model="form.panel" multiple size="4">
          <option v-for="p in people" :key="p.id" :value="p.id">{{ p.full_name }}</option>
        </select>
        <small class="field-hint">Who is scheduled to interview. Anyone who can review candidates may still score.</small>
      </div>
      <p v-if="error" class="error-note" role="alert">{{ error }}</p>
      <div class="actions">
        <button class="button secondary" type="button" :disabled="busy" @click="cancel">Cancel</button>
        <button class="button" type="submit" :disabled="busy" data-testid="schedule-save">{{ busy ? 'Saving…' : 'Save interview' }}</button>
      </div>
    </form>
  </dialog>
</template>

<style scoped>
.schedule {
  border: 0;
  border-radius: 15px;
  padding: 0;
  width: min(560px, calc(100vw - 36px));
  box-shadow: 0 25px 100px #122f3038;
  color: var(--ink);
}
.schedule::backdrop { background: #18372d70; }
.body { padding: 26px 28px; }
h2 { font-size: 19px; margin: 0 0 16px; }
.grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(190px, 100%), 1fr)); gap: 0 16px; }
.field-hint { display: block; font-size: 11px; color: var(--muted); margin-top: -8px; margin-bottom: 12px; }
.field select[multiple] { height: auto; }
.actions { display: flex; gap: 9px; justify-content: flex-end; margin-top: 14px; }
</style>
