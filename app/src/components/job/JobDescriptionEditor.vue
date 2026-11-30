<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { supabase } from '@/lib/supabase'
import ScreeningQuestionsEditor from '@/components/ScreeningQuestionsEditor.vue'
import { criteriaFor, criteriaInput, type Criterion } from '@/lib/interviews'
import { makeReadyOffered, readyAfterDescriptionSave } from '@/lib/hiringFlow'
import { friendlyJobsError, salvageQuestions, screeningQuestionsInput, type JobDetail, type ScreeningQuestion } from '@/lib/jobWorkspace'

/**
 * What candidates read and answer, and what interviewers score (Setup step 2).
 * Moved out of the job page so Setup can hold it as one step of the checklist.
 * Saving bumps the description revision so published listings can tell they
 * are stale. A draft job becomes Ready by itself once it is described; the
 * parent reloads the job on `saved`. A draft that already has a saved
 * description (one approved back to Draft, or described before this) gets a
 * "Make the job Ready" button instead of needing a re-save.
 */
const props = defineProps<{ job: JobDetail; canEdit: boolean }>()
const emit = defineEmits<{ saved: [] }>()

const descriptionDraft = ref('')
const questionsDraft = ref<ScreeningQuestion[]>([])
const criteriaDraft = ref<Criterion[]>([])
// Stored questions in an unrecognisable shape: never save over them.
const questionsUnreadable = ref(false)
const saving = ref(false)
const error = ref<string | null>(null)
const savedRevision = ref<number | null>(null)
const readying = ref(false)
const offerReady = computed(() => props.canEdit && makeReadyOffered(props.job))

/** Drafts start from the stored job, and again whenever a new revision lands. */
function seed(): void {
  descriptionDraft.value = props.job.description ?? ''
  const salvaged = salvageQuestions(props.job.screening_questions)
  questionsDraft.value = salvaged.questions
  questionsUnreadable.value = salvaged.lossy
  criteriaDraft.value = criteriaFor(props.job.scorecard_criteria)
}

// Two sources, compared one by one: a reload of the same revision (say, after
// the hiring manager changes) must not wipe an unsaved draft.
watch([() => props.job.id, () => props.job.description_revision], seed, { immediate: true })

function updateCriterion(index: number, patch: Partial<Criterion>): void {
  criteriaDraft.value = criteriaDraft.value.map((c, i) => (i === index ? { ...c, ...patch } : c))
}

function addCriterion(): void {
  criteriaDraft.value = [...criteriaDraft.value, { id: crypto.randomUUID(), label: '' }]
}

function removeCriterion(index: number): void {
  criteriaDraft.value = criteriaDraft.value.filter((_, i) => i !== index)
}

async function save(): Promise<void> {
  error.value = null
  savedRevision.value = null
  if (questionsUnreadable.value) {
    error.value = 'The stored screening questions are in an unexpected format; saving would erase them. Ask an admin to repair them first.'
    return
  }
  const parsed = screeningQuestionsInput.safeParse(questionsDraft.value)
  if (!parsed.success) {
    error.value = parsed.error.issues[0]?.message ?? 'Check the screening questions.'
    return
  }
  const criteria = criteriaInput.safeParse(criteriaDraft.value)
  if (!criteria.success) {
    error.value = criteria.error.issues[0]?.message ?? 'Check the scorecard criteria.'
    return
  }
  saving.value = true
  const revision = props.job.description_revision + 1
  const { data, error: err } = await supabase
    .from('jobs')
    .update({
      description: descriptionDraft.value,
      screening_questions: parsed.data,
      scorecard_criteria: criteria.data,
      description_revision: revision,
    })
    .eq('id', props.job.id)
    .select('id')
    .maybeSingle()
  saving.value = false
  // Zero rows back means RLS refused the write (a grant revoked since the page loaded).
  if (err || !data) {
    console.error('Saving the description failed:', err?.message ?? 'no row returned')
    error.value = friendlyJobsError(err?.message ?? 'row-level security')
    return
  }
  savedRevision.value = revision
  if (readyAfterDescriptionSave(props.job.status, descriptionDraft.value)) await markReady()
  emit('saved')
}

/** "Make the job Ready": the same move as after a save, for a draft already described. */
async function makeReady(): Promise<void> {
  error.value = null
  readying.value = true
  const ok = await markReady()
  readying.value = false
  if (ok) emit('saved')
}

/** Draft → Ready, only after a successful save; the description is kept even if this is refused. */
async function markReady(): Promise<boolean> {
  const { data, error: err } = await supabase
    .from('jobs')
    .update({ status: 'ready' })
    .eq('id', props.job.id)
    .eq('status', 'draft')
    .select('id')
    .maybeSingle()
  if (err) {
    console.error('Marking the job ready failed:', err.message)
    error.value = `Description saved, but the job could not be marked ready: ${friendlyJobsError(err.message)}`
    return false
  }
  if (!data) {
    error.value = 'Description saved, but the job could not be marked ready. Reload the page and check its status.'
    return false
  }
  return true
}
</script>

<template>
  <div class="card" data-testid="job-description-editor">
    <div class="card-head">
      <div>
        <h2>Description &amp; screening</h2>
        <p>What candidates read and answer. Saving records a new revision; live listings are flagged until republished.</p>
      </div>
    </div>
    <div class="card-body">
      <label class="field-label" for="job-description">Description</label>
      <textarea
        id="job-description"
        v-model="descriptionDraft"
        rows="8"
        :readonly="!canEdit"
        placeholder="Describe the role, responsibilities, and requirements…"
      ></textarea>
      <h3 class="sub-heading">Screening questions <small class="optional">optional</small></h3>
      <ScreeningQuestionsEditor v-model="questionsDraft" :disabled="!canEdit" />

      <h3 class="sub-heading">Scorecard criteria <small class="optional">optional</small></h3>
      <p class="sub-hint">What every interviewer rates 1–4; set them per role and hiring manager. Leave none and the four standard criteria are used. Existing scorecards keep the labels they were scored against.</p>
      <div class="criteria">
        <div v-for="(c, i) in criteriaDraft" :key="c.id" class="criterion-row">
          <input
            class="criterion-label"
            :value="c.label"
            :disabled="!canEdit"
            maxlength="80"
            :aria-label="`Criterion ${i + 1}`"
            @input="updateCriterion(i, { label: ($event.target as HTMLInputElement).value })"
          />
          <input
            class="criterion-description"
            :value="c.description ?? ''"
            :disabled="!canEdit"
            maxlength="200"
            placeholder="What good looks like (optional)"
            :aria-label="`Description for criterion ${i + 1}`"
            @input="updateCriterion(i, { description: ($event.target as HTMLInputElement).value })"
          />
          <button class="button secondary small-btn" type="button" :disabled="!canEdit" @click="removeCriterion(i)">Remove</button>
        </div>
        <button class="button secondary small-btn" type="button" :disabled="!canEdit" @click="addCriterion">Add criterion</button>
      </div>
      <p v-if="error" class="error-note" role="alert">{{ error }}</p>
      <p v-if="savedRevision !== null" class="success-note">Description saved (revision {{ savedRevision }}).</p>
      <div v-if="canEdit" class="actions">
        <button class="button" :class="{ secondary: offerReady }" type="button" :disabled="saving || readying" @click="save">
          {{ saving ? 'Saving…' : 'Save description' }}
        </button>
        <button
          v-if="offerReady"
          class="button"
          type="button"
          :disabled="saving || readying"
          data-testid="make-job-ready"
          @click="makeReady"
        >{{ readying ? 'Making it Ready…' : 'Make the job Ready' }}</button>
      </div>
    </div>
  </div>
</template>

<style scoped>
.field-label { display: block; font-size: 11px; font-weight: 550; color: #566653; margin-bottom: 7px; }
.sub-heading { font-size: 12px; margin: 20px 0 10px; }
.sub-hint { margin: -6px 0 10px; font-size: 11px; color: var(--muted); }
.optional { font-weight: 400; color: var(--muted); font-size: 11px; margin-left: 6px; }
.criteria { display: grid; gap: 8px; }
.criterion-row { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
.criterion-label, .criterion-description {
  border: 1px solid #dce3d7;
  padding: 9px 11px;
  background: #fff;
  color: var(--ink);
  font-size: 12px;
}
.criterion-label { flex: 1; min-width: 160px; }
.criterion-description { flex: 2; min-width: 220px; }
.criteria .small-btn { align-self: center; }
.small-btn { font-size: 11px; padding: 7px 11px; text-decoration: none; }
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
textarea[readonly] { background: #fafbf9; }
.success-note { margin: 12px 0 0; font-size: 12px; color: #3e744e; }
.actions { display: flex; justify-content: flex-end; gap: 8px; margin-top: 14px; }
</style>
