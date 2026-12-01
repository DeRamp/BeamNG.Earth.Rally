<template>
  <!-- The Leaderboards helper did not answer when the menu opened (#77; main.lua helperPromptWanted): how to add it.
       Got it hides it until the next menu open; Don't show again, until another version of the mod. Two buttons, not
       a checkbox: both reach the controller. -->
  <EarthRallyDialog :width="720">
    <h1>Add Earth Rally Leaderboards</h1>
    <p>Leaderboards compare your stage times with other players. They need a small helper add-on beside the game.</p>
    <ol>
      <li>In BeamNG.Earth, open <b>Add-ons › Add from GitHub</b>.</li>
      <li>Paste <code>DeRamp/earth-rally-leaderboards</code>.</li>
      <li>Press <b>Install</b>, then <b>Start</b>.</li>
      <li>Tick <b>Start with BeamNG.Earth</b>.</li>
    </ol>
    <p v-if="!onlineOn" class="er-dlg-small">Then turn on <b>Settings › Leaderboards</b> here.</p>
    <div class="er-dlg-btns">
      <BngButton :accent="ACCENTS.outlined" @click="close(true)">Don't show again</BngButton>
      <BngButton ref="gotIt" :accent="ACCENTS.outlined" @click="close(false)">Got it</BngButton>
    </div>
  </EarthRallyDialog>
</template>

<script setup>
import EarthRallyDialog from "./EarthRallyDialog.vue"
import { ref, onMounted, nextTick } from "vue"
import { BngButton, ACCENTS } from "@/common/components/base"
import { helperPromptClose, focusButton } from "./store.js"

defineProps({ onlineOn: Boolean })
const gotIt = ref(null)
function close(dontShow) { helperPromptClose(dontShow) }
// (the controller's A lands on Got it, not on the page under the pop-up)
onMounted(() => nextTick(() => focusButton(gotIt.value)))
</script>

<style lang="scss" scoped>
ol { margin: 0 0 16px; padding-left: 24px; font-size: 17px; line-height: 1.8; color: var(--er-ink-2); }
code { background: rgba(255, 255, 255, 0.08); border-radius: 0.25rem; padding: 1px 6px; color: var(--er-ink); }
</style>
