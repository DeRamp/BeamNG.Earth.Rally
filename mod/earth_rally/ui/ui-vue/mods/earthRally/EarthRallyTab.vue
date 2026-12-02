<template>
  <!-- The pause menu's Earth Rally tab: what you are driving now, if anything, and one button into the menu page
       (EarthRally.vue), which opens where it was left. index.js registers it. (ui revamp: the menu's kicker and
       type; the stage or rally under way named, so the tab says where Rally menu takes you back to) -->
  <div class="er-tab">
    <div class="er-tab-kick">Earth Rally</div>
    <div v-if="now" class="er-tab-now"><span>{{ now.what }}</span>{{ now.name }}</div>
    <BngButton :accent="ACCENTS.main" class="er-tab-go" @click="openMenu()">Rally menu</BngButton>
    <div v-if="!pad" class="er-tab-sub"><span class="er-k">Ctrl+Alt+K</span>opens it while you drive</div>
  </div>
</template>

<script setup>
import { computed, onMounted } from "vue"
import { BngButton, ACCENTS } from "@/common/components/base"
import { openMenu, state, refreshState } from "./store.js"
import { usePad } from "./pad.js"

const pad = usePad()

onMounted(() => refreshState())
// a full rally under way first, else a stage being driven
const now = computed(() => {
  const s = state.value || {}
  if (s.rallyActive && !s.rallyActive.done && s.rallyActive.name) return { what: "Rally", name: s.rallyActive.name }
  if (s.run && s.run.busy && s.run.stageName) return { what: "Stage", name: s.run.stageName }
  return null
})
</script>

<style lang="scss" scoped>
.er-tab {
  /* Earth Rally design tokens ("road book", docs/mockups-ui-revamp): one copy per root, kept identical by
     tests/test_ui_tokens.py */
  --er-ink: #f4f1ea;
  --er-ink-2: #d9d5cc;
  --er-muted: #b9b5ac;
  --er-dim: #86827a;
  --er-faint: #5b5750;
  --er-orange: #f26b1d;
  --er-orange-500: #c75b1e;
  --er-orange-ink: #ff8a45;
  --er-faster: #4cc38a;
  --er-faster-ink: #7fd8a9;
  --er-slower: #f0544a;
  --er-slower-ink: #ff7d74;
  --er-flag: #f2b33d;
  --er-flag-ink: #f6c766;
  --er-on-light: #15130f;
  --er-panel: #0e0f11;
  --er-panel-2: #1c1d20;
  --er-tarmac: #8c939d;
  --er-gravel: #c9a26b;
  --er-dirt: #8b5e3c;
  --er-snow: #dde7f0;
  display: flex; flex-direction: column; align-items: flex-start; gap: 0.75em; padding: 0.5em 0.75em 1em; color: var(--er-ink); }
.er-tab-kick { font-size: 0.85em; letter-spacing: 0.14em; text-transform: uppercase; font-weight: 700; color: var(--er-orange); }
.er-tab-now { font-size: 1.4em; font-weight: 800; letter-spacing: -0.01em;
  span { font: 700 0.7em "Overpass Mono", monospace; color: var(--er-muted); margin-right: 0.6em; } }
.er-tab-go { font-size: 1.15em; }
.er-tab-sub { font-size: 0.9em; color: var(--er-muted); }
.er-k { font-family: "Overpass Mono", monospace; font-size: 0.9em; padding: 1px 7px; margin-right: 6px; border: 1px solid var(--er-dim); border-radius: 3px; color: var(--er-ink); }
</style>
