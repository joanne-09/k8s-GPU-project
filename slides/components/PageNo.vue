<script setup lang="ts">
import { useSlideContext } from '@slidev/client'

const { $page, $nav } = useSlideContext()
</script>

<template>
  <div class="page-no">p.<b>{{ $page }}</b> / {{ $nav.total }}</div>
</template>
