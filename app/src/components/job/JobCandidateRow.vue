<script setup lang="ts">
import { computed } from 'vue'
import ApplicationInterviewsCard from '@/components/ApplicationInterviewsCard.vue'
import { closureLine, stageName } from '@/lib/stageStatuses'
import { currentOffer, nextInterview, offerLink, rowNextAction, type CandidateRow } from '@/lib/candidateStages'
import { INTERVIEW_KINDS, type Criterion } from '@/lib/interviews'
import { offerStatusLabel } from '@/lib/offers'
import type { NextAction } from '@/lib/hiringFlow'

/**
 * One candidate on the job's Candidates tab (plan 2026-11-30, Task 5): who
 * they are and where they stand, ONE primary button for the next step
 * (nextAction), Reject beside it, and the rarer moves (Set status, Delete
 * application) under More. In the Offer view an "Open offer" link leads to
 * the offer terms, primary while its next step is the viewer's (offerLink).
 * In the Interview and Offer views the row opens to
 * the candidate's interviews, so marking one held and scoring happen in place.
 * The row only draws and asks; JobCandidatesTab does the work.
 */

const props = defineProps<{
  app: CandidateRow
  jobStatus: string
  companyId: string
  criteria: Criterion[]
  canReview: boolean
  canApproveOffer: boolean
  canSource: boolean
  statusLabel: string | null
  /** Closed by a decision (0140): the status shows red and Reopen is offered. */
  closedAs?: 'rejected' | 'withdrew' | null
  selected: boolean
  busy: boolean
  selectable: boolean
  expanded: boolean
  expandable: boolean
}>()

const emit = defineEmits<{
  select: [checked: boolean]
  next: [action: NonNullable<NextAction>]
  reject: []
  setStatus: []
  remove: []
  reopen: []
  toggle: []
  changed: []
}>()

const name = computed(() => props.app.candidate?.full_name ?? '—')
const closure = computed(() => closureLine(props.app.closed_at, props.app.closed_reason))
const action = computed(() => (props.canReview ? rowNextAction(props.app, props.jobStatus) : null))
const booked = computed(() => nextInterview(props.app.interviews))
const offer = computed(() => currentOffer(props.app.offers))
// The Offer view's way to the offer: primary when its next step is this viewer's (offerLink).
const openOffer = computed(() => offerLink(props.app, props.jobStatus, { review: props.canReview, approve: props.canApproveOffer }))
const statusLocked = computed(() => Boolean(closure.value) || props.app.stage_key === 'hired')
const kindLabel = (key: string) => INTERVIEW_KINDS.find((k) => k.key === key)?.label ?? key

function stageBadgeClass(): string {
  if (props.app.stage_key === 'hired') return 'green'
  if (!props.app.in_play) return ''
  return props.app.stage_key === 'offer' ? 'amber' : 'blue'
}

/** Run a More item and fold the menu away again. */
function fromMenu(event: Event, then: () => void): void {
  ;(event.currentTarget as HTMLElement).closest('details')?.removeAttribute('open')
  then()
}
</script>

<template>
  <div class="application-row-wrap">
    <div class="application-row">
      <input
        v-if="canReview && selectable"
        class="select-app"
        type="checkbox"
        :disabled="statusLocked"
        :checked="selected"
        :aria-label="`Select ${name}`"
        :data-testid="`select-app-${app.id}`"
        @change="emit('select', ($event.target as HTMLInputElement).checked)"
      />
      <div class="row-text">
        <router-link
          class="candidate-link"
          :to="canSource && app.candidate ? { name: 'candidate', params: { candidateId: app.candidate.id } } : { name: 'application', params: { applicationId: app.id } }"
        >
          <strong>{{ name }}</strong>
        </router-link>
        <small>
          {{ app.candidate?.email ?? '—' }}
          <template v-if="app.source"> · via {{ app.source.label }}</template>
          <template v-if="app.owner"> · {{ app.owner.full_name }}</template>
          <template v-if="app.next_action"> · next: {{ app.next_action }}<template v-if="app.next_action_due"> by {{ app.next_action_due }}</template></template>
        </small>
        <small v-if="booked" data-testid="row-interview">Interview: {{ kindLabel(booked.kind) }} · {{ new Date(booked.scheduled_at).toLocaleString() }}</small>
        <small v-if="offer" data-testid="row-offer">Offer: {{ offerStatusLabel(offer.status) }}</small>
      </div>
      <span v-if="app.candidate?.do_not_contact" class="badge amber">Do not contact</span>
      <span class="badge" :class="stageBadgeClass()">{{ stageName(app.stage_key) }}</span>
      <!-- Not a .badge: the E2E rows locate the stage badge by that class alone. -->
      <span v-if="closure" class="sub-badge" data-testid="closure-badge">{{ closure }}</span>
      <span v-else-if="statusLabel" class="sub-badge" :class="{ closed: closedAs }" data-testid="sub-badge">{{ statusLabel }}</span>
      <div class="row-actions">
        <router-link
          v-if="app.stage_key === 'hired' && app.employment_period?.person_id"
          class="button secondary small-btn"
          :to="{ name: 'person', params: { personId: app.employment_period.person_id } }"
        >Open employee profile</router-link>
        <router-link
          v-if="openOffer"
          class="button small-btn"
          :class="{ secondary: !openOffer.primary }"
          :to="{ name: 'application', params: { applicationId: app.id }, hash: '#candidate-offer' }"
          :data-testid="`open-offer-${app.id}`"
        >Open offer</router-link>
        <button v-if="action" class="button small-btn" type="button" :disabled="busy" :data-testid="`next-${app.id}`" @click="emit('next', action)">
          {{ action.label }}
        </button>
        <button v-if="canReview && app.in_play" class="button secondary small-btn" type="button" :disabled="busy" @click="emit('reject')">Reject</button>
        <button
          v-if="canReview && closedAs"
          class="button secondary small-btn"
          type="button"
          :disabled="busy"
          title="Back to the step before this close"
          :data-testid="`reopen-${app.id}`"
          @click="emit('reopen')"
        >Reopen</button>
        <button
          v-if="expandable"
          class="button secondary small-btn"
          type="button"
          :aria-expanded="expanded"
          :data-testid="`expand-${app.id}`"
          @click="emit('toggle')"
        >Interviews {{ expanded ? '▴' : '▾' }}</button>
        <details v-if="canReview" class="more">
          <summary class="button secondary small-btn" :data-testid="`more-${app.id}`">More ▾</summary>
          <div class="more-menu">
            <button
              type="button"
              :disabled="statusLocked"
              :title="closure ? 'Reopen the job to set a status.' : undefined"
              :data-testid="`log-outreach-${app.id}`"
              @click="fromMenu($event, () => emit('setStatus'))"
            >Set status</button>
            <button
              class="delete-application"
              type="button"
              :disabled="busy"
              :aria-label="`Delete application for ${name}`"
              :data-testid="`delete-application-${app.id}`"
              @click="fromMenu($event, () => emit('remove'))"
            >Delete application</button>
          </div>
        </details>
      </div>
    </div>
    <div v-if="expanded" class="row-detail">
      <ApplicationInterviewsCard :application-id="app.id" :company-id="companyId" :can-review="canReview" :criteria="criteria" @changed="emit('changed')" />
    </div>
  </div>
</template>

<style scoped>
.application-row { display: flex; align-items: center; gap: 13px; padding: 15px 24px; border-top: 1px solid #edf0eb; flex-wrap: wrap; }
.row-text { flex: 1; min-width: 220px; }
.row-text strong { display: block; font-size: 12px; font-weight: 550; }
.row-text small { display: block; font-size: 11px; color: var(--muted); margin-top: 4px; }
.candidate-link { text-decoration: none; color: inherit; }
.candidate-link:hover strong { color: var(--green); text-decoration: underline; }
.row-actions { display: flex; gap: 7px; flex-wrap: wrap; align-items: center; }
.small-btn { font-size: 11px; padding: 7px 11px; text-decoration: none; }
.select-app { width: 15px; height: 15px; margin: 0; flex-shrink: 0; accent-color: var(--green); }
.sub-badge { display: inline-flex; align-items: center; padding: 3px 9px; border-radius: 999px; font-size: 11px; font-weight: 550; background: #f0f1ef; color: var(--muted); white-space: nowrap; }
.sub-badge.closed { background: #f8e9e9; color: var(--red); }
.more { position: relative; }
.more summary { list-style: none; cursor: pointer; }
.more summary::-webkit-details-marker { display: none; }
.more-menu { position: absolute; right: 0; top: calc(100% + 4px); z-index: 5; display: grid; min-width: 170px; padding: 6px; background: #fff; border: 1px solid var(--line); border-radius: 10px; box-shadow: 0 10px 30px #122f301f; }
.more-menu button { border: 0; background: transparent; text-align: left; padding: 8px 10px; font-size: 12px; color: var(--ink); border-radius: 7px; cursor: pointer; }
.more-menu button:hover:not(:disabled) { background: #f4f6f3; }
.more-menu button:disabled { color: var(--muted); cursor: not-allowed; }
.delete-application { color: var(--red) !important; }
.row-detail { padding: 0 24px 16px; }
</style>
