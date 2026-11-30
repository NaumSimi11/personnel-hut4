<script setup lang="ts">
import { computed, ref } from 'vue'
import { supabase } from '@/lib/supabase'
import type { JobBackTarget } from '@/lib/hiringFlow'

/**
 * Ask for a job past Ready to go back to Draft or Ready (0138). The move waits
 * for an approval on the hiring request's route, decided from My approvals;
 * request_job_back checks jobs.edit, the reason and that nothing else is
 * waiting, and its refusals are shown as it phrases them.
 */

const MAX_REASON = 2000

const emit = defineEmits<{ requested: [to: JobBackTarget] }>()

const dialog = ref<HTMLDialogElement | null>(null)
const jobId = ref('')
const to = ref<JobBackTarget>('draft')
const reason = ref('')
const busy = ref(false)
const error = ref<string | null>(null)

const toLabel = computed(() => (to.value === 'ready' ? 'Ready' : 'Draft'))
const canSend = computed(() => !busy.value && reason.value.trim().length > 0 && reason.value.length <= MAX_REASON)

function open(id: string, target: JobBackTarget): void {
  jobId.value = id
  to.value = target
  reason.value = ''
  error.value = null
  dialog.value?.showModal()
}
defineExpose({ open })

async function send(): Promise<void> {
  const text = reason.value.trim()
  if (!text) {
    error.value = 'Say why the job goes back.'
    return
  }
  if (text.length > MAX_REASON) {
    error.value = 'Keep the reason to 2,000 characters or fewer.'
    return
  }
  busy.value = true
  error.value = null
  const { error: err } = await supabase.rpc('request_job_back', { p_job_id: jobId.value, p_to: to.value, p_reason: text })
  busy.value = false
  if (err) {
    console.error('request_job_back failed:', err.message)
    error.value = err.message
    return
  }
  dialog.value?.close()
  emit('requested', to.value)
}
</script>

<template>
  <dialog ref="dialog" class="job-back" aria-labelledby="job-back-title" data-testid="job-back-dialog">
    <form class="body" novalidate @submit.prevent="send">
      <div class="eyebrow">Needs approval</div>
      <h2 id="job-back-title">Back to {{ toLabel }}?</h2>
      <p class="hint">
        The job stays as it is until a hiring approver agrees. They read your reason in My approvals.
      </p>
      <label for="job-back-reason">Reason</label>
      <textarea
        id="job-back-reason"
        v-model="reason"
        rows="4"
        :maxlength="MAX_REASON"
        required
        :disabled="busy"
        data-testid="job-back-reason"
      />
      <p class="hint count">{{ reason.length }} / {{ MAX_REASON }}</p>
      <p v-if="error" class="error-note" role="alert">{{ error }}</p>
      <div class="actions">
        <button class="button secondary" type="button" :disabled="busy" @click="dialog?.close()">Cancel</button>
        <button class="button" type="submit" :disabled="!canSend" data-testid="job-back-send">
          {{ busy ? 'Sending…' : 'Ask for approval' }}
        </button>
      </div>
    </form>
  </dialog>
</template>

<style scoped>
.job-back {
  border: 0;
  border-radius: 15px;
  padding: 0;
  width: min(480px, calc(100vw - 36px));
  box-shadow: 0 25px 100px #122f3038;
  color: var(--ink);
}
.job-back::backdrop { background: #18372d70; }
.body { padding: 26px 28px; }
h2 { font-size: 19px; margin: 10px 0 10px; }
label { display: block; font-size: 12px; font-weight: 600; margin: 0 0 6px; }
textarea { width: 100%; box-sizing: border-box; font: inherit; font-size: 13px; }
.hint { font-size: 11px; color: var(--muted); line-height: 1.6; margin: 0 0 12px; }
.count { text-align: right; margin-top: 4px; }
.actions { display: flex; justify-content: flex-end; gap: 10px; margin-top: 8px; }
</style>
