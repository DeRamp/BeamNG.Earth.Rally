<template>
  <!-- The Leaderboards helper did not answer when the menu opened (#77; main.lua helperPromptWanted). With
       BeamNG.Earth's add-ons there (install.can): the notice and one Install press (main.lua uiHelperInstall:
       added, downloaded, started, started with BeamNG.Earth); else, or when that fails, the steps by hand.
       Not now hides it until the next menu open; Don't show again, until another version of the mod. -->
  <EarthRallyDialog :width="720">
    <h1>Add Earth Rally Leaderboards</h1>
    <template v-if="auto">
      <p v-if="!install.installed">{{ install.notice }}</p>
      <p v-else-if="!install.running">The Leaderboards helper is installed but not running.</p>
      <p v-else>The Leaderboards helper is running but not answering.</p>
      <p v-if="!onlineOn && !started" class="er-dlg-small">Sent when Leaderboards are on: your board name, the stage, the car, the time and where the car went.</p>
      <p v-if="started" class="er-dlg-small" :class="{ 'er-bad': install.step === 'failed' || install.step === 'quiet' }">{{ install.text }}</p>
    </template>
    <template v-else>
      <p>Leaderboards compare your stage times with other players. They need a small helper add-on beside the game.</p>
      <ol>
        <li>In BeamNG.Earth, open <b>Add-ons › Add from GitHub</b>.</li>
        <li>Paste <code>DeRamp/earth-rally-leaderboards</code>.</li>
        <li>Press <b>Install</b>, then <b>Start</b>.</li>
        <li>Tick <b>Start with BeamNG.Earth</b>.</li>
      </ol>
      <p v-if="!onlineOn" class="er-dlg-small">Then turn on <b>Settings › Leaderboards</b> here.</p>
    </template>
    <div class="er-dlg-btns">
      <BngButton v-if="busy" ref="main" :accent="ACCENTS.outlined" @click="close(false)">Hide</BngButton>
      <BngButton v-else-if="install && install.step === 'done'" ref="main" :accent="ACCENTS.outlined" @click="close(false)">Close</BngButton>
      <template v-else-if="auto">
        <BngButton :accent="ACCENTS.outlined" @click="close(true)">Don't show again</BngButton>
        <BngButton ref="main" :accent="ACCENTS.outlined" @click="close(false)">Not now</BngButton>
        <BngButton :accent="ACCENTS.main" @click="doInstall">{{ mainLabel }}</BngButton>
      </template>
      <template v-else>
        <BngButton :accent="ACCENTS.outlined" @click="close(true)">Don't show again</BngButton>
        <BngButton ref="main" :accent="ACCENTS.outlined" @click="close(false)">Got it</BngButton>
      </template>
    </div>
  </EarthRallyDialog>
</template>

<script setup>
import EarthRallyDialog from "./EarthRallyDialog.vue"
import { ref, computed, watch, onMounted, nextTick } from "vue"
import { BngButton, ACCENTS } from "@/common/components/base"
import { helperPromptClose, helperInstall, focusButton } from "./store.js"

const props = defineProps({ onlineOn: Boolean, install: Object })
const main = ref(null)
// (the one-press install when BeamNG.Earth's add-ons are there; once pressed, its progress, then Close when the helper
// answers, or Try again with why it did not)
const started = computed(() => !!(props.install && props.install.step))
const auto = computed(() => !!(props.install && props.install.can))
const busy = computed(() => started.value && !["done", "quiet", "failed"].includes(props.install.step))
const mainLabel = computed(() => {
  const i = props.install || {}
  if (i.step === "failed" || i.step === "quiet") return "Try again"
  if (i.installed && i.running) return "Restart" + (props.onlineOn ? "" : " and turn on")
  return (i.installed ? "Start" : "Install") + (props.onlineOn ? "" : " and turn on")
})
function close(dontShow) { helperPromptClose(dontShow) }
function doInstall() { helperInstall() }
// (the controller's A lands on Not now / Got it / Hide / Close: never on Install by habit; not on the page under the pop-up; again when the buttons change)
onMounted(() => nextTick(() => focusButton(main.value)))
watch(busy, () => nextTick(() => focusButton(main.value)))
</script>

<style lang="scss" scoped>
ol { margin: 0 0 16px; padding-left: 24px; font-size: 17px; line-height: 1.8; color: var(--er-ink-2); }
code { background: rgba(255, 255, 255, 0.08); border-radius: 0.25rem; padding: 1px 6px; color: var(--er-ink); }
.er-bad { color: var(--er-flag-ink); }
</style>
