<script setup lang="ts">
import { computed, ref } from 'vue'
import { supabase } from '@/lib/supabase'
import { BOARD_COLUMNS, type OptionalStatus } from '@/lib/pipelineBoard'
import { nextSkipStatuses, optionalStagesEditable } from '@/lib/hiringFlow'
import { friendlyJobsError } from '@/lib/jobWorkspace'

/**
 * The job's optional stages (0105, spec 3.3): switch off the ones this job
 * does not use. Moved here from the retired pipeline board so the setting is
 * not lost; it locks once the job opens (the database refuses it after that).
 * Same columns and save path as the board had; the parent reloads on `changed`.
 */
const props = defineProps<{ jobId: string; jobStatus: string; skipStatuses: string[]; canEdit: boolean }>()
const emit = defineEmits<{ changed: [] }>()

const optionalColumns = BOARD_COLUMNS.filter((c): c is (typeof c & { optional: OptionalStatus }) => c.optional !== null)
const editable = computed(() => optionalStagesEditable(props.canEdit, props.jobStatus))
const saving = ref(false)
const error = ref<string | null>(null)

async function toggle(status: OptionalStatus, on: boolean): Promise<void> {
  saving.value = true
  error.value = null
  const next = nextSkipStatuses(props.skipStatuses, status, on)
  const { data, error: err } = await supabase.from('jobs').update({ skip_statuses: next }).eq('id', props.jobId).select('id').maybeSingle()
  saving.value = false
  if (err || !data) {
    console.error('Saving the optional stages failed:', err?.message ?? 'no row returned')
    error.value = friendlyJobsError(err?.message ?? 'row-level security')
    return
  }
  emit('changed')
}
</script>

<template>
  <div class="card optional-stages" data-testid="job-optional-stages">
    <div>
      <h3>Optional stages</h3>
      <p v-if="editable">Switch off the optional stages this job does not use. It locks once the job opens.</p>
      <p v-else>Optional stages are fixed for this job.</p>
    </div>
    <div class="toggles">
      <label v-for="c in optionalColumns" :key="c.key" class="toggle">
        <input
          :id="`pipeline-${c.key}`"
          type="checkbox"
          :checked="!skipStatuses.includes(c.optional)"
          :disabled="!editable || saving"
          @change="toggle(c.optional, ($event.target as HTMLInputElement).checked)"
        />
        {{ c.label }}
      </label>
    </div>
    <p v-if="error" class="error" role="alert">{{ error }}</p>
  </div>
</template>

<style scoped>
.optional-stages { display: flex; justify-content: space-between; gap: 12px; flex-wrap: wrap; padding: 18px 24px; }
.optional-stages h3 { margin: 0; font-size: 13px; }
.optional-stages p { margin: 4px 0 0; color: var(--muted); font-size: 12px; }
.toggles { display: flex; gap: 12px; flex-wrap: wrap; align-items: center; }
.toggle { display: inline-flex; gap: 6px; align-items: center; font-size: 13px; }
.error { flex-basis: 100%; margin: 0; color: var(--red, #b42318); }
</style>
