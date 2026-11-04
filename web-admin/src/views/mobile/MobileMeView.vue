<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import { useAuthStore } from '@/stores/auth'
import { myViolations } from '@/api/student'
import type { ViolationRecord } from '@/types/api'
import { getErrorMessage } from '@/utils/http'

const auth = useAuthStore()
const router = useRouter()
const records = ref<ViolationRecord[]>([])
const loading = ref(true)

onMounted(async () => {
  try {
    records.value = (await myViolations(1, 10)).records.records
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
})
</script>

<template>
  <div class="m-narrow">
    <div class="m-card">
      <div class="m-card-title">
        <span>{{ auth.user?.nickname || auth.user?.studentNo }}</span>
        <span class="m-sub">{{ auth.user?.studentNo }}</span>
      </div>
      <div class="m-row">
        <span class="m-sub">违约次数</span>
        <span class="m-strong">{{ auth.user?.violationCount ?? 0 }}</span>
      </div>
      <div class="m-row">
        <span class="m-sub">当前状态</span>
        <span class="status" :class="auth.user?.banned ? 'is-bad' : 'is-ok'">
          <i></i>{{ auth.user?.banned ? `封禁至 ${auth.user?.banUntil}` : '正常' }}
        </span>
      </div>
      <div class="m-row">
        <span class="m-sub">联系方式</span>
        <span class="m-sub">{{ auth.user?.phone || '未填写' }}</span>
      </div>
    </div>

    <div class="m-card">
      <div class="m-card-title"><span>违约记录</span></div>
      <div v-if="loading" class="skel m-skel" />
      <div v-else-if="records.length === 0" class="m-empty">没有违约记录，保持住。</div>
      <div v-for="item in records" :key="item.id" class="m-row">
        <span class="m-sub">{{ item.typeText }}</span>
        <span class="m-sub">{{ item.createdAt.slice(0, 16) }}</span>
      </div>
    </div>

    <button class="m-btn m-wide" type="button" @click="router.push('/m/password')">修改密码</button>
    <a class="m-admin-link" href="/login">管理员入口</a>
  </div>
</template>

<style scoped>
.m-strong {
  color: var(--sf-text);
  font-variant-numeric: tabular-nums;
}

.m-wide {
  width: 100%;
  height: 42px;
  margin-bottom: 10px;
}

.m-admin-link {
  display: block;
  color: var(--sf-muted);
  font-size: 12px;
  text-align: center;
  text-decoration: none;
}

@media (min-width: 1000px) {
  .m-wide {
    width: 200px;
  }

  .m-admin-link {
    text-align: left;
  }
}
</style>
