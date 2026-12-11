<script setup lang="ts">
import { computed } from 'vue'
import { useNav } from '@slidev/client'

// Lists every slide whose frontmatter has `toc`; `toc: <text>` overrides the slide title.
const { slides } = useNav()
const entries = computed(() => slides.value
  .filter(r => r.meta?.slide?.frontmatter?.toc)
  .map((r) => {
    const fm = r.meta!.slide!.frontmatter
    return {
      no: r.no,
      part: fm.part ?? '',
      title: typeof fm.toc === 'string' ? fm.toc : r.meta!.slide!.title,
    }
  }))
</script>

<template>
  <table class="toc">
    <tbody>
      <tr v-for="e in entries" :key="e.no">
        <td class="toc-part">{{ e.part }}</td>
        <td class="toc-title">{{ e.title }}</td>
        <td class="toc-no">{{ e.no }}</td>
      </tr>
    </tbody>
  </table>
</template>
