<template>
  <div class="slidev-layout section">
    <div class="section-body">
      <div v-if="$frontmatter.part" class="section-part">{{ $frontmatter.part }}</div>
      <slot />
    </div>
    <PageNo />
  </div>
</template>
