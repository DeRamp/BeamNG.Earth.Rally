<template>
  <!-- The pause menu's Earth Rally tab: one button into the menu page (EarthRally.vue), which opens where it was
       left. index.js registers it. -->
  <div class="er-tab">
    <div class="er-tab-title">Earth Rally</div>
    <BngButton :accent="ACCENTS.main" class="er-tab-go" @click="openMenu()">Rally menu</BngButton>
    <div class="er-tab-sub">Ctrl+Alt+K opens it while you drive.</div>
  </div>
</template>

<script setup>
import { BngButton, ACCENTS } from "@/common/components/base"
import { openMenu } from "./store.js"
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
.er-tab-title { font-size: 1.4em; font-weight: 700; }
.er-tab-go { font-size: 1.15em; }
.er-tab-sub { font-size: 0.9em; color: var(--er-muted); }
</style>
