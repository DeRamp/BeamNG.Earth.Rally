<template>
  <!-- (ui revamp) The one dialog every question over the menu uses (the name, sharing your times, the BeamNG.Earth
       helper): the page dimmed, one panel in the middle in the menu's type. What goes in it is the prompt's own; its
       title is an h1, its lines p, its buttons a row at the foot (.er-dlg-btns). -->
  <div class="er-dlg">
    <div class="er-dlg-card" :style="{ width: width + 'px' }"><slot /></div>
  </div>
</template>

<script setup>
defineProps({
  width: { type: Number, default: 680 },
})
</script>

<style lang="scss" scoped>
.er-dlg {
  position: fixed; inset: 0; z-index: 50; display: flex; align-items: center; justify-content: center;
  background: rgba(0, 0, 0, 0.62);
}
.er-dlg-card {
  max-width: 92%; box-sizing: border-box; background: var(--er-panel); border-radius: 0.5rem; padding: 36px 42px 30px;
  color: var(--er-ink); box-shadow: 0 10px 40px rgba(0, 0, 0, 0.6);
  :slotted(h1) { margin: 0 0 12px; font-size: 32px; font-weight: 800; letter-spacing: -0.01em; }
  :slotted(p) { font-size: 17px; line-height: 1.5; color: var(--er-ink-2); margin: 0 0 16px; }
  :slotted(.er-dlg-btns) { display: flex; gap: 14px; justify-content: flex-end; margin-top: 8px; }
  :slotted(.er-dlg-small) { font-size: 14px; color: var(--er-muted); }
}
</style>
