<template>
  <!-- The Leaderboards helper did not answer when the menu opened (#77; main.lua helperPromptWanted). With
       BeamNG.Earth's add-ons there (install.can): the notice and one Install press (main.lua uiHelperInstall:
       added, downloaded, started, started with BeamNG.Earth); else, or when that fails, the steps by hand.
       Not now hides it until the next menu open; Don't show again, until another version of the mod. -->
  <EarthRallyDialog :width="720">
    <h1>Add Earth Rally Leaderboards</h1>
    <template v-if="auto">
      <p>{{ install.notice }}</p>
      <p v-if="busy" class="er-dlg-small">{{ install.text }}</p>
      <p v-else-if="install.step === 'done'" class="er-dlg-small">{{ install.text }}</p>
      <p v-else-if="install.step === 'failed'" class="er-dlg-small er-bad">{{ install.text }}</p>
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
      <template v-if="auto && !started">
        <BngButton :accent="ACCENTS.outlined" @click="close(true)">Don't show again</BngButton>
        <BngButton :accent="ACCENTS.outlined" @click="close(false)">Not now</BngButton>
        <BngButton ref="main" :accent="ACCENTS.main" @click="doInstall">{{ onlineOn ? "Install" : "Install and turn on" }}</BngButton>
      </template>
      <BngButton v-else-if="auto" ref="main" :accent="ACCENTS.outlined" @click="close(false)">{{ busy ? "Hide" : "Close" }}</BngButton>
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
// (the one-press install when BeamNG.Earth's add-ons are there; once pressed, its progress, or why it failed and the
// steps by hand)
const started = computed(() => !!(props.install && props.install.step))
const auto = computed(() => !!(props.install && props.install.can) || started.value)
const busy = computed(() => started.value && props.install.step !== "done" && props.install.step !== "failed")
function close(dontShow) { helperPromptClose(dontShow) }
function doInstall() { helperInstall() }
// (the controller's A lands on the main button, not on the page under the pop-up; again when the buttons change)
onMounted(() => nextTick(() => focusButton(main.value)))
watch(started, () => nextTick(() => focusButton(main.value)))
</script>

<style lang="scss" scoped>
ol { margin: 0 0 16px; padding-left: 24px; font-size: 17px; line-height: 1.8; color: var(--er-ink-2); }
code { background: rgba(255, 255, 255, 0.08); border-radius: 0.25rem; padding: 1px 6px; color: var(--er-ink); }
.er-bad { color: var(--er-flag-ink); }
</style>
