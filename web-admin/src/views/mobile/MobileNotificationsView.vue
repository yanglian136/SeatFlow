<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { ElMessage } from 'element-plus'
import { markAllNotificationsRead, markNotificationRead, myNotifications } from '@/api/student'
import type { NotificationItem } from '@/types/api'
import { getErrorMessage } from '@/utils/http'

const loading = ref(true)
const rows = ref<NotificationItem[]>([])

async function load(): Promise<void> {
  loading.value = true
  try {
    const page = await myNotifications({ page: 1, size: 30 })
    rows.value = page.records
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

async function read(row: NotificationItem): Promise<void> {
  if (row.read) {
    return
  }
  try {
    await markNotificationRead(row.id)
    row.read = true
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

async function readAll(): Promise<void> {
  try {
    const result = await markAllNotificationsRead()
    ElMessage.success(`已标记 ${result.updated} 条为已读`)
    await load()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

onMounted(load)
</script>

<template>
  <div>
    <div v-if="rows.some((row) => !row.read)" class="m-bar">
      <span class="m-sub">有未读通知</span>
      <button class="m-btn ghost" type="button" @click="readAll">全部已读</button>
    </div>
    <div v-if="loading" class="skel m-skel" />
    <template v-else>
      <div v-if="rows.length === 0" class="m-empty">还没有通知。</div>
      <div v-else class="m-grid">
        <div
          v-for="row in rows"
          :key="row.id"
          class="m-card m-note-item"
          :class="{ 'is-unread': !row.read }"
          @click="read(row)"
        >
          <div class="m-card-title">
            <span>{{ row.title }}</span>
            <span class="m-sub">{{ row.createdAt }}</span>
          </div>
          <div class="m-sub">{{ row.content }}</div>
        </div>
      </div>
    </template>
  </div>
</template>

<style scoped>
.m-bar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 10px;
  padding: 8px 12px;
  border: 1px solid var(--sf-border);
  border-radius: 8px;
  background: #fff;
}

.m-note-item.is-unread {
  border-left: 3px solid var(--sf-accent);
}

.m-note-item {
  cursor: pointer;
}
</style>
