<template>
  <!-- The stats question (#76; docs/mockups-telemetry/telemetry.html, #consent): over the menu once the leaderboard
       is turned on, once. Separate from the leaderboard, which works either way. Nothing is sent before the answer; leaving the menu with it up counts as No (main.lua).
       The two buttons look the same on purpose: No must be as easy as Yes. Nothing is pre-selected. -->
  <div class="er-consent">
    <div class="er-cs-card">
      <h1>Also send anonymous stats?</h1>
      <p>Leaderboards are on by default. Separately, Earth Rally can send anonymous stats and error reports through the same
        add-on: which stages you run, whether you finish them, and what went wrong. It shows what needs fixing. Your
        leaderboard works the same either way.</p>
      <div class="er-cs-cols">
        <div class="er-cs-col yes"><h2>What it sends</h2><ul>
          <li>Mod and game version</li>
          <li>Stages and rallies started and finished, by name (your own too)</li>
          <li>Stage time, resets, retirements, the car</li>
          <li>Earth Rally's errors, personal details removed</li>
          <li>A random number, new every session</li>
          <li>Once a session, on its own: a random number kept on your PC, to count players</li></ul></div>
        <div class="er-cs-col no"><h2>Never sent</h2><ul>
          <li>Your leaderboard name, Steam or BeamNG account</li>
          <li>Your location (your IP address reaches the server but is never stored)</li>
          <li>Your other mods or your PC</li>
          <li>Your whole log (only Earth Rally's error lines, cleaned)</li></ul></div>
      </div>
      <p class="er-cs-small">Change your mind any time in <b>Settings › Privacy</b>. Full details, from DeRamp:
        github.com/DeRamp/BeamNG.Earth.Rally/PRIVACY.md</p>
      <div class="er-cs-btns">
        <BngButton :accent="ACCENTS.outlined" @click="answer('no')">No thanks</BngButton>
        <BngButton :accent="ACCENTS.outlined" @click="answer('yes')">Yes, send stats</BngButton>
      </div>
    </div>
  </div>
</template>

<script setup>
import { onMounted, onUnmounted } from "vue"
import { BngButton, ACCENTS } from "@/common/components/base"
import { statsAction } from "./store.js"

let answered = false
function answer(what) { answered = true; statsAction(what) }
onMounted(() => statsAction("shown"))
// (gone without an answer, e.g. Leaderboards turned off under it: not a No)
onUnmounted(() => { if (!answered) statsAction("hidden") })
</script>

<style lang="scss" scoped>
.er-consent {
  position: fixed; inset: 0; z-index: 50; display: flex; align-items: center; justify-content: center;
  background: rgba(0, 0, 0, 0.62);
}
.er-cs-card {
  width: 860px; max-width: 92%; background: var(--er-panel); border-radius: 0.5rem; padding: 34px 40px 30px; color: var(--er-ink);
  box-shadow: 0 10px 40px rgba(0, 0, 0, 0.6);
  h1 { margin: 0 0 12px; font-size: 30px; }
  p { font-size: 17px; line-height: 1.5; color: var(--er-ink-2); margin: 0 0 18px; }
}
.er-cs-cols { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; margin-bottom: 16px; }
.er-cs-col {
  background: rgba(255, 255, 255, 0.04); border-radius: 0.35rem; padding: 14px 18px;
  h2 { margin: 0 0 6px; font-size: 16px; }
  ul { margin: 0; padding-left: 20px; line-height: 1.7; color: var(--er-ink-2); font-size: 15.5px; }
  &.yes h2 { color: var(--er-faster-ink); }
  &.no h2 { color: var(--er-slower-ink); }
}
.er-cs-small { font-size: 14px !important; color: var(--er-muted) !important; }
.er-cs-btns { display: flex; gap: 14px; justify-content: flex-end; }
</style>
