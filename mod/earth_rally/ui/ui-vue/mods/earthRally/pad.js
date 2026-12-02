// A controller in use: its buttons in the hints, else the keyboard's (the owner, 2026-12-02: "if someone is using a
// controller, the controls at the bottom should be for them"). The game's own flag for the device last used, the one
// its focus ring follows (services/controls focusIfController); app.earthRallyResults.vue reads the same one.
import { computed } from "vue"
import useControls from "@/services/controls"

export function usePad() {
  const controls = useControls()
  return computed(() => !!(controls && controls.focusIfController))
}
