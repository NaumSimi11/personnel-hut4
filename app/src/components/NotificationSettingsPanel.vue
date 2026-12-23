<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { supabase } from '@/lib/supabase'
import { INBOXES, inboxFormProblem, normaliseInboxes, savedNotice, type InboxValues } from '@/lib/inboxSettings'

/**
 * Who else gets this company's HR, IT and Marketing emails (plans 043, 048;
 * lists and Marketing since 16 Dec, 0150): each inbox is a list of
 * addresses that gets those emails as well as the owner. Admin-only by RLS
 * on companies.
 */
const props = defineProps<{ companyId: string }>()

const empty = (): InboxValues => ({ hr: '', it: '', marketing: '' })
const values = ref<InboxValues>(empty())
const saved = ref<InboxValues>(empty())
const error = ref<string | null>(null)
const notice = ref<string | null>(null)
const busy = ref(false)
// The "Not set" notes speak of what is stored, so they wait for the read.
const loaded = ref(false)

const unchanged = computed(() => {
  const now = normaliseInboxes(values.value)
  return INBOXES.every((i) => (now[i.key] ?? '') === saved.value[i.key])
})

async function load(): Promise<void> {
  loaded.value = false
  const { data, error: err } = await supabase
    .from('companies')
    .select('hr_notification_email, it_notification_email, marketing_notification_email')
    .eq('id', props.companyId)
    .maybeSingle()
  if (err) {
    error.value = 'Could not load the notification settings.'
    console.error('Notification settings load failed:', err.message)
    return
  }
  const read: InboxValues = {
    hr: data?.hr_notification_email ?? '',
    it: data?.it_notification_email ?? '',
    marketing: data?.marketing_notification_email ?? '',
  }
  values.value = { ...read }
  saved.value = read
  loaded.value = true
}

async function save(): Promise<void> {
  error.value = null
  notice.value = null
  const problem = inboxFormProblem(values.value)
  if (problem) {
    error.value = problem
    return
  }
  const lists = normaliseInboxes(values.value)
  busy.value = true
  const { data, error: err } = await supabase
    .from('companies')
    .update({ hr_notification_email: lists.hr, it_notification_email: lists.it, marketing_notification_email: lists.marketing })
    .eq('id', props.companyId)
    .select('id')
    .maybeSingle()
  busy.value = false
  if (err || !data) {
    error.value = !err || err.message.includes('row-level security') ? 'Only platform admins change notification settings.' : err.message
    return
  }
  const stored: InboxValues = { hr: lists.hr ?? '', it: lists.it ?? '', marketing: lists.marketing ?? '' }
  saved.value = stored
  values.value = { ...stored }
  notice.value = savedNotice(lists)
}

watch(() => props.companyId, load)
onMounted(load)
</script>

<template>
  <div class="card">
    <div class="card-head">
      <div>
        <h2>Notifications</h2>
        <p>Requests to approve, asks to cancel and submitted documents are announced to whoever approves them here; IT requests and handovers to IT; job ads to write or review to Marketing. People always hear about their own requests at their work email.</p>
      </div>
    </div>
    <form class="card-body" novalidate @submit.prevent="save">
      <div v-for="i in INBOXES" :key="i.key" class="field">
        <label :for="`${i.key}-notification-email`">{{ i.label }} inbox (optional)</label>
        <textarea
          :id="`${i.key}-notification-email`"
          v-model="values[i.key]"
          rows="2"
          maxlength="3300"
          :placeholder="`${i.key}@company.com, someone@company.com`"
          :data-testid="`${i.key}-inbox`"
        />
        <p class="hint">{{ i.hint }}</p>
        <p v-if="loaded && !saved[i.key]" class="unset" :data-testid="`${i.key}-inbox-unset`">
          Not set — {{ i.label }} emails go to the {{ i.label }} owner only.<template v-if="i.key === 'hr'"> Replies to candidate emails have no HR address to go to.</template>
        </p>
      </div>
      <p v-if="error" class="error-note" role="alert">{{ error }}</p>
      <p v-if="notice" class="notice" role="status">{{ notice }}</p>
      <button class="button" type="submit" :disabled="busy || unchanged">{{ busy ? 'Saving…' : 'Save' }}</button>
    </form>
  </div>
</template>

<style scoped>
.hint { margin: 6px 0 0; font-size: 11.5px; color: var(--muted); }
.unset { margin: 4px 0 0; font-size: 11.5px; color: var(--muted); }
.notice { padding: 10px 14px; border-radius: 9px; background: #edf5ed; color: #3e744e; font-size: 12px; margin: 0 0 12px; }
</style>
