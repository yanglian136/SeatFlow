<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue'
import { ElMessage } from 'element-plus'
import { Refresh, Search } from '@element-plus/icons-vue'
import { listOperationLogs } from '@/api/logs'
import type { OperationLog } from '@/types/api'
import { ACTION_LABELS, ACTION_OPTIONS, TARGET_TYPE_OPTIONS } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const logs = ref<OperationLog[]>([])
const total = ref(0)
const page = ref(1)
const size = ref(10)
const loading = ref(false)

const filters = reactive({
  action: '',
  targetType: '',
  targetId: '',
  operatorId: '',
  result: undefined as number | undefined
})

function actionLabel(action: string): string {
  return ACTION_LABELS[action] || action
}

async function load(): Promise<void> {
  loading.value = true
  try {
    const operatorId = /^\d+$/.test(filters.operatorId) ? Number(filters.operatorId) : undefined
    const result = await listOperationLogs({
      action: filters.action || undefined,
      targetType: filters.targetType || undefined,
      targetId: filters.targetId.trim() || undefined,
      operatorId,
      result: filters.result,
      page: page.value,
      size: size.value
    })
    logs.value = result.records
    total.value = result.total
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

function search(): void {
  page.value = 1
  load()
}

function reset(): void {
  filters.action = ''
  filters.targetType = ''
  filters.targetId = ''
  filters.operatorId = ''
  filters.result = undefined
  page.value = 1
  load()
}

function handleSizeChange(): void {
  page.value = 1
  load()
}

onMounted(load)
</script>

<template>
  <div class="page">
    <el-card class="page-card" shadow="never">
      <div class="page-toolbar">
        <div>
          <div class="panel-title">操作日志</div>
          <div class="panel-subtitle">审计管理员核销、解封、容量调整、规则修改等关键操作，成功和失败均留痕</div>
        </div>
      </div>
      <div class="page-toolbar filter-row">
        <el-select v-model="filters.action" placeholder="全部操作" clearable style="width: 170px">
          <el-option v-for="item in ACTION_OPTIONS" :key="item.value" :label="item.label" :value="item.value" />
        </el-select>
        <el-select v-model="filters.targetType" placeholder="全部目标" clearable style="width: 140px">
          <el-option v-for="item in TARGET_TYPE_OPTIONS" :key="item.value" :label="item.label" :value="item.value" />
        </el-select>
        <el-input v-model="filters.targetId" placeholder="目标 ID" clearable style="width: 140px" />
        <el-input
          v-model="filters.operatorId"
          placeholder="操作人 ID"
          clearable
          style="width: 140px"
        />
        <el-select v-model="filters.result" placeholder="全部结果" clearable style="width: 130px">
          <el-option label="成功" :value="1" />
          <el-option label="失败" :value="0" />
        </el-select>
        <el-button type="primary" :icon="Search" @click="search">查询</el-button>
        <el-button :icon="Refresh" @click="reset">重置</el-button>
      </div>
    </el-card>

    <el-card class="page-card" shadow="never">
      <el-table v-loading="loading" :data="logs" row-key="id" empty-text="暂无操作日志">
        <el-table-column prop="createdAt" label="操作时间" width="180" />
        <el-table-column label="操作人" width="150">
          <template #default="{ row }">
            <div class="primary-text">{{ row.operatorStudentNo }}</div>
            <div class="secondary-text">ID {{ row.operatorId }}</div>
          </template>
        </el-table-column>
        <el-table-column label="操作" width="150">
          <template #default="{ row }">
            <el-tag effect="light">{{ actionLabel(row.action) }}</el-tag>
          </template>
        </el-table-column>
        <el-table-column label="目标" min-width="150">
          <template #default="{ row }">
            <span class="target-type">{{ row.targetType }}</span>
            <span class="target-id">{{ row.targetId || '-' }}</span>
          </template>
        </el-table-column>
        <el-table-column label="结果" width="90">
          <template #default="{ row }">
            <el-tag :type="row.result === 1 ? 'success' : 'danger'" effect="light">
              {{ row.result === 1 ? '成功' : '失败' }}
            </el-tag>
          </template>
        </el-table-column>
        <el-table-column prop="detail" label="说明" min-width="180" show-overflow-tooltip />
        <el-table-column prop="errorMessage" label="失败原因" min-width="200" show-overflow-tooltip>
          <template #default="{ row }">{{ row.errorMessage || '-' }}</template>
        </el-table-column>
      </el-table>
      <div class="table-footer">
        <el-pagination
          v-model:current-page="page"
          v-model:page-size="size"
          :total="total"
          :page-sizes="[10, 20, 50]"
          layout="total, sizes, prev, pager, next"
          @current-change="load"
          @size-change="handleSizeChange"
        />
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.filter-row {
  margin-top: 18px;
  gap: 10px;
}

.primary-text {
  color: #1f2d3d;
  font-weight: 500;
}

.secondary-text {
  color: #9aa5b5;
  font-size: 12px;
}

.target-type {
  display: inline-block;
  margin-right: 6px;
  padding: 1px 6px;
  border-radius: 4px;
  background: #f2f5f9;
  color: #7d8a9c;
  font-size: 11px;
}

.target-id {
  color: #1f2d3d;
  font-size: 13px;
}
</style>
