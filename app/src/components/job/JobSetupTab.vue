<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { supabase } from '@/lib/supabase'
import JobHiringManagerField from '@/components/JobHiringManagerField.vue'
import JobTeamCard from '@/components/JobTeamCard.vue'
import JobChannelsPanel from '@/components/JobChannelsPanel.vue'
import JobPromotionPanel from '@/components/JobPromotionPanel.vue'
import JobDescriptionEditor from '@/components/job/JobDescriptionEditor.vue'
import JobOptionalStages from '@/components/job/JobOptionalStages.vue'
import { setupProgress, type SetupStepId } from '@/lib/hiringFlow'
import type { ChannelLite, JobDetail } from '@/lib/jobWorkspace'

/**
 * Everything a job needs before candidates arrive, as one numbered checklist
 * worked top to bottom (HR, 30 Nov: "we guess and go back and forth"):
 * 1 Team → 2 Description → 3 Channels → 4 Promotion (optional). Each step is
 * ticked from the job's own data (setupProgress), and the hiring manager is
 * set here only. Saving the description makes a draft job Ready; step 2 also
 * holds the optional stages. `changed` asks the page to reload the job;
 * `channels` hands it the listing rows so the stepper follows publishing.
 */
const props = defineProps<{ job: JobDetail; canEdit: boolean }>()
const emit = defineEmits<{ changed: []; channels: [rows: ChannelLite[]] }>()

const STEP_HINTS: Record<SetupStepId, string> = {
  team: 'Name the hiring manager and who else interviews.',
  description: 'What candidates read and answer, and what interviewers score. A draft job becomes Ready when this is saved.',
  channels: 'Publish the listing. Publishing the first one opens the job.',
  promotion: 'Ask Marketing to promote the listing. Skip it if you do not need it.',
}

const channels = ref<ChannelLite[]>([])
const promotions = ref<{ status: string }[]>([])
const promotionsError = ref<string | null>(null)

const steps = computed(() => setupProgress(props.job, channels.value, promotions.value))

function stateText(state: 'done' | 'todo' | 'optional'): string {
  if (state === 'done') return 'Done'
  return state === 'optional' ? 'Optional' : 'To do'
}

function onChannels(rows: ChannelLite[]): void {
  channels.value = rows
  emit('channels', rows)
}

async function loadPromotions(): Promise<void> {
  promotionsError.value = null
  const { data, error } = await supabase.from('promotions').select('status').eq('job_id', props.job.id)
  if (error) {
    console.error('Promotions check failed:', error.message)
    promotionsError.value = 'Could not check promotions.'
    return
  }
  promotions.value = data ?? []
}

onMounted(loadPromotions)
</script>

<template>
  <ol class="setup" aria-label="Job setup" data-testid="job-setup">
    <li v-for="s in steps" :key="s.id" class="setup-step" :class="s.state" :data-testid="`setup-step-${s.id}`">
      <div class="step-head">
        <span class="step-mark" aria-hidden="true">{{ s.state === 'done' ? '✓' : s.number }}</span>
        <div class="step-title">
          <h2>{{ s.number }}. {{ s.label }}</h2>
          <p>{{ STEP_HINTS[s.id] }}</p>
        </div>
        <span class="step-state" data-testid="setup-state">{{ stateText(s.state) }}</span>
      </div>

      <div v-if="s.id === 'team'" class="step-body">
        <div class="card hm-card">
          <JobHiringManagerField
            :job-id="job.id"
            :company-id="job.company_id"
            :hiring-manager-id="job.hiring_manager_id"
            :hiring-manager-name="job.hiring_manager?.full_name ?? null"
            :can-edit="canEdit"
            @changed="emit('changed')"
          />
        </div>
        <JobTeamCard :job-id="job.id" :can-edit="canEdit" />
      </div>

      <div v-else-if="s.id === 'description'" class="step-body">
        <JobDescriptionEditor :job="job" :can-edit="canEdit" @saved="emit('changed')" />
        <JobOptionalStages :job-id="job.id" :job-status="job.status" :skip-statuses="job.skip_statuses ?? []" :can-edit="canEdit" @changed="emit('changed')" />
      </div>

      <div v-else-if="s.id === 'channels'" class="step-body">
        <JobChannelsPanel
          :job-id="job.id"
          :company-id="job.company_id"
          :company-code="job.company?.short_code ?? ''"
          :job-status="job.status"
          :description-revision="job.description_revision"
          @changed="onChannels"
          @opened="emit('changed')"
        />
      </div>

      <div v-else class="step-body">
        <p v-if="promotionsError" class="error-note" role="alert">{{ promotionsError }}</p>
        <JobPromotionPanel
          :job-id="job.id"
          :company-id="job.company_id"
          :job-title="job.title"
          :company-name="job.company?.name ?? ''"
          :description="job.description ?? ''"
          @changed="loadPromotions"
        />
      </div>
    </li>
  </ol>
</template>

<style scoped>
.setup { list-style: none; margin: 0; padding: 0; display: grid; gap: 26px; }
.step-head { display: flex; align-items: flex-start; gap: 12px; margin-bottom: 12px; }
.step-mark {
  flex-shrink: 0;
  width: 26px;
  height: 26px;
  border-radius: 999px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  font-size: 12px;
  font-weight: 650;
  background: #f0f1ef;
  color: var(--muted);
}
.setup-step.done .step-mark { background: var(--green); color: #fff; }
.step-title { flex: 1; min-width: 0; }
.step-title h2 { margin: 2px 0 4px; font-size: 14px; }
.step-title p { margin: 0; font-size: 12px; color: var(--muted); }
.step-state { font-size: 11px; color: var(--muted); white-space: nowrap; padding-top: 4px; }
.setup-step.done .step-state { color: var(--green); font-weight: 600; }
.step-body { display: grid; gap: 14px; }
.hm-card { padding: 14px 20px; font-size: 12px; }
</style>
