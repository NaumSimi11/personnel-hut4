<script setup lang="ts">
/**
 * The currency picker: MKD, RSD or EUR (lib/currency). A record that already
 * holds another code keeps it as one more option, still selected, so opening
 * and saving never changes it silently. Attributes (id, aria-label, class)
 * land on the <select>.
 */
import { computed, ref, watch } from 'vue'
import { CURRENCIES, currencyOptions } from '@/lib/currency'

const model = defineModel<string>({ required: true })

// The last code seen that is not on the list, so choosing EUR and then
// changing one's mind can still go back to it.
const kept = ref('')
watch(
  model,
  (value) => {
    const code = (value ?? '').trim().toUpperCase()
    if (code && !(CURRENCIES as readonly string[]).includes(code)) kept.value = code
  },
  { immediate: true },
)

const options = computed(() => currencyOptions(kept.value))
</script>

<template>
  <select v-model="model">
    <option v-for="o in options" :key="o.value" :value="o.value">{{ o.label }}</option>
  </select>
</template>
