<script setup lang="ts">
import { computed, onMounted, reactive, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage, type FormInstance, type FormRules } from 'element-plus'
import { Plus, Refresh } from '@element-plus/icons-vue'
import UsageBar from '@/components/UsageBar.vue'
import DayAxis from '@/components/DayAxis.vue'
import { listRooms } from '@/api/rooms'
import { batchCreateSlots, listSlots, updateSlotCapacity } from '@/api/slots'
import type { Room, Slot } from '@/types/api'
import {
  SLOT_STATUS,
  WEEKDAY_OPTIONS,
  addDays,
  formatTimeRange,
  isoDateOrToday,
  rowStagger,
  todayString
} from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

interface BatchForm {
  roomId?: number
  startDate: string
  endDate: string
  weekdays: number[]
  startTime: string
  endTime: string
  durationMinutes: number
  capacity: number
}

const route = useRoute()
const router = useRouter()

const rooms = ref<Room[]>([])
const slots = ref<Slot[]>([])
const loading = ref(false)
const batchDialogVisible = ref(false)
const batchSubmitting = ref(false)
const capacityDialogVisible = ref(false)
const capacitySubmitting = ref(false)
const selectedSlot = ref<Slot | null>(null)
const capacityValue = ref(1)
const batchFormRef = ref<FormInstance>()

const batchForm = reactive<BatchForm>({
  roomId: undefined,
  startDate: todayString(),
  endDate: addDays(todayString(), 6),
  weekdays: [1, 2, 3, 4, 5],
  startTime: '08:00',
  endTime: '22:00',
  durationMinutes: 120,
  capacity: 50
})

const batchRules: FormRules = {
  roomId: [{ required: true, message: '请选择自习室', trigger: 'change' }],
  startDate: [{ required: true, message: '请选择开始日期', trigger: 'change' }],
  endDate: [{ required: true, message: '请选择结束日期', trigger: 'change' }],
  weekdays: [{ required: true, type: 'array', message: '请选择至少一个星期', trigger: 'change' }],
  startTime: [{ required: true, message: '请选择时段开始时间', trigger: 'change' }],
  endTime: [{ required: true, message: '请选择时段结束时间', trigger: 'change' }],
  durationMinutes: [{ required: true, message: '请输入单场时长', trigger: 'blur' }],
  capacity: [{ required: true, message: '请输入容量', trigger: 'blur' }]
}

// 房间与日期都放在 URL 上：刷新、返回、把链接发给别人都能回到同一屏。
// 默认值（第一个房间、今天）不写进参数，URL 保持干净。
function writeQuery(nextRoom: number | undefined, nextDate: string): void {
  const query: Record<string, string> = {}
  if (nextRoom && nextRoom !== rooms.value[0]?.id) {
    query.room = String(nextRoom)
  }
  if (nextDate !== todayString()) {
    query.date = nextDate
  }
  void router.replace({ query })
}

const roomId = computed<number | undefined>({
  get: () => {
    const raw = Number(route.query.room)
    // 只认列表里真实存在的房间，手打的 id 一律回落到第一个，免得选择框显示一个空值
    if (Number.isInteger(raw) && rooms.value.some((room) => room.id === raw)) {
      return raw
    }
    return rooms.value[0]?.id
  },
  set: (value) => writeQuery(value, date.value)
})

const date = computed<string>({
  get: () => isoDateOrToday(route.query.date),
  set: (value) => writeQuery(roomId.value, value)
})

const usedCount = computed(() => {
  if (!selectedSlot.value) {
    return 0
  }
  return Math.max(0, selectedSlot.value.capacity - selectedSlot.value.remaining)
})

const slotMeta = computed(() => {
  if (slots.value.length === 0) {
    return date.value
  }
  const remaining = slots.value.reduce((sum, slot) => sum + slot.remaining, 0)
  return `${date.value} · ${slots.value.length} 个时段 · 余量合计 ${remaining}`
})

function statusMeta(status: string) {
  return SLOT_STATUS[status] || { label: status, tone: 'is-off' as const }
}

async function loadRooms(): Promise<void> {
  try {
    rooms.value = await listRooms()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

async function loadSlots(): Promise<void> {
  if (!roomId.value) {
    slots.value = []
    return
  }
  loading.value = true
  try {
    const result = await listSlots(roomId.value, date.value)
    slots.value = result.slots
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

function openBatchDialog(): void {
  batchForm.roomId = roomId.value || rooms.value[0]?.id
  batchForm.startDate = todayString()
  batchForm.endDate = addDays(todayString(), 6)
  batchForm.weekdays = [1, 2, 3, 4, 5]
  batchForm.startTime = '08:00'
  batchForm.endTime = '22:00'
  batchForm.durationMinutes = 120
  batchForm.capacity = 50
  batchFormRef.value?.clearValidate()
  batchDialogVisible.value = true
}

async function submitBatch(): Promise<void> {
  if (!batchFormRef.value) {
    return
  }
  const valid = await batchFormRef.value.validate().catch(() => false)
  if (!valid) {
    return
  }
  if (batchForm.endDate < batchForm.startDate) {
    ElMessage.error('结束日期不能早于开始日期')
    return
  }
  if (batchForm.startTime >= batchForm.endTime) {
    ElMessage.error('时段结束时间必须晚于开始时间')
    return
  }
  if (!batchForm.roomId) {
    return
  }
  batchSubmitting.value = true
  try {
    const result = await batchCreateSlots({
      roomId: batchForm.roomId,
      startDate: batchForm.startDate,
      endDate: batchForm.endDate,
      weekdays: batchForm.weekdays,
      startTime: batchForm.startTime,
      endTime: batchForm.endTime,
      durationMinutes: batchForm.durationMinutes,
      capacity: batchForm.capacity
    })
    ElMessage.success(`生成完成：新增 ${result.created} 个，跳过 ${result.skipped} 个已存在时段`)
    batchDialogVisible.value = false
    roomId.value = batchForm.roomId
    await loadSlots()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    batchSubmitting.value = false
  }
}

function openCapacityDialog(slot: Slot): void {
  selectedSlot.value = slot
  capacityValue.value = slot.capacity
  capacityDialogVisible.value = true
}

async function submitCapacity(): Promise<void> {
  if (!selectedSlot.value) {
    return
  }
  if (capacityValue.value < usedCount.value) {
    ElMessage.error(`容量不能低于已占用量 ${usedCount.value}`)
    return
  }
  capacitySubmitting.value = true
  try {
    await updateSlotCapacity(selectedSlot.value.slotId, capacityValue.value)
    ElMessage.success('时段容量已更新')
    capacityDialogVisible.value = false
    await loadSlots()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    capacitySubmitting.value = false
  }
}

onMounted(loadRooms)

// 房间要等列表回来才有默认值，所以不 immediate；URL 里的 room/date 一旦被解析出来就会触发取数
watch([roomId, date], () => void loadSlots())
</script>

<template>
  <div class="page">
    <el-card class="page-card" shadow="never">
      <div class="panel-head">
        <span class="panel-title">时段管理</span>
        <span class="panel-meta">{{ slotMeta }}</span>
        <span class="head-spacer"></span>
        <el-select v-model="roomId" placeholder="选择自习室" style="width: 180px">
          <el-option v-for="room in rooms" :key="room.id" :label="room.name" :value="room.id" />
        </el-select>
        <el-date-picker
          v-model="date"
          type="date"
          value-format="YYYY-MM-DD"
          :clearable="false"
          style="width: 150px"
        />
        <el-button :icon="Refresh" @click="loadSlots">刷新</el-button>
        <el-button type="primary" :icon="Plus" @click="openBatchDialog">批量生成时段</el-button>
      </div>

      <div v-if="slots.length > 0" class="axis-strip">
        <DayAxis :slots="slots" :height="12" scale="full" legend />
      </div>

      <el-table
        v-loading="loading"
        :data="slots"
        row-key="slotId"
        :empty-text="rooms.length ? '当天暂无时段' : '请先新增自习室'"
        :row-style="rowStagger"
      >
        <el-table-column label="时间" min-width="150">
          <template #default="{ row }">{{ formatTimeRange(row.startTime, row.endTime) }}</template>
        </el-table-column>
        <el-table-column label="容量 / 余量" min-width="190">
          <template #default="{ row }">
            <div class="capacity-cell">
              <span class="capacity-num">{{ row.capacity }} / {{ row.remaining }}</span>
              <UsageBar :used="row.capacity - row.remaining" :total="row.capacity" />
            </div>
          </template>
        </el-table-column>
        <el-table-column label="状态" width="120">
          <template #default="{ row }">
            <span class="status" :class="statusMeta(row.status).tone">
              <i></i>{{ statusMeta(row.status).label }}
            </span>
          </template>
        </el-table-column>
        <el-table-column label="可预约" width="100">
          <template #default="{ row }">
            <span class="status" :class="row.bookable ? 'is-ok' : 'is-off'">
              <i></i>{{ row.bookable ? '是' : '否' }}
            </span>
          </template>
        </el-table-column>
        <el-table-column label="操作" width="120" fixed="right">
          <template #default="{ row }">
            <el-button link type="primary" @click="openCapacityDialog(row)">调整容量</el-button>
          </template>
        </el-table-column>
      </el-table>
    </el-card>

    <div v-if="rooms.length === 0" class="notice">
      还没有自习室，先到<router-link to="/rooms">自习室管理</router-link>新增一个，再回来生成时段。
    </div>

    <el-dialog v-model="batchDialogVisible" title="批量生成时段" width="580px" destroy-on-close>
      <el-form ref="batchFormRef" :model="batchForm" :rules="batchRules" label-width="96px">
        <el-form-item label="自习室" prop="roomId">
          <el-select v-model="batchForm.roomId" placeholder="选择自习室" style="width: 100%">
            <el-option v-for="room in rooms" :key="room.id" :label="room.name" :value="room.id" />
          </el-select>
        </el-form-item>
        <el-form-item label="日期范围" required>
          <div class="date-range">
            <el-date-picker v-model="batchForm.startDate" type="date" value-format="YYYY-MM-DD" placeholder="开始日期" />
            <span>至</span>
            <el-date-picker v-model="batchForm.endDate" type="date" value-format="YYYY-MM-DD" placeholder="结束日期" />
          </div>
        </el-form-item>
        <el-form-item label="星期" prop="weekdays">
          <el-checkbox-group v-model="batchForm.weekdays">
            <el-checkbox v-for="day in WEEKDAY_OPTIONS" :key="day.value" :value="day.value">
              {{ day.label }}
            </el-checkbox>
          </el-checkbox-group>
        </el-form-item>
        <el-form-item label="时段范围" required>
          <div class="date-range">
            <el-time-picker v-model="batchForm.startTime" value-format="HH:mm" format="HH:mm" :clearable="false" />
            <span>至</span>
            <el-time-picker v-model="batchForm.endTime" value-format="HH:mm" format="HH:mm" :clearable="false" />
          </div>
        </el-form-item>
        <el-form-item label="单场时长" prop="durationMinutes">
          <el-input-number v-model="batchForm.durationMinutes" :min="1" :max="720" :step="30" />
          <span class="form-hint">分钟，时段范围需能被整除</span>
        </el-form-item>
        <el-form-item label="容量" prop="capacity">
          <el-input-number v-model="batchForm.capacity" :min="1" :max="100000" />
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="batchDialogVisible = false">取消</el-button>
        <el-button type="primary" :loading="batchSubmitting" @click="submitBatch">生成时段</el-button>
      </template>
    </el-dialog>

    <el-dialog v-model="capacityDialogVisible" title="调整时段容量" width="420px" destroy-on-close>
      <div v-if="selectedSlot" class="capacity-summary">
        <div>
          <span class="summary-label">时间</span>
          <strong>{{ formatTimeRange(selectedSlot.startTime, selectedSlot.endTime) }}</strong>
        </div>
        <div>
          <span class="summary-label">当前容量 / 余量</span>
          <strong>{{ selectedSlot.capacity }} / {{ selectedSlot.remaining }}</strong>
        </div>
        <div>
          <span class="summary-label">已占用</span>
          <strong>{{ usedCount }}</strong>
        </div>
      </div>
      <el-form label-width="90px" style="margin-top: 18px">
        <el-form-item label="新容量">
          <el-input-number v-model="capacityValue" :min="Math.max(1, usedCount)" :max="100000" />
        </el-form-item>
      </el-form>
      <div class="form-hint">缩容不得低于已占用量；提交后 Redis 余量缓存会按数据库重新初始化。</div>
      <template #footer>
        <el-button @click="capacityDialogVisible = false">取消</el-button>
        <el-button type="primary" :loading="capacitySubmitting" @click="submitCapacity">保存容量</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<style scoped>
/* 时段一览轴：和登录页看板、学生端自习室卡片同一套读法 */
.axis-strip {
  padding: 8px 20px 16px;
  border-bottom: 1px solid var(--sf-border-soft);
}

.capacity-cell {
  display: flex;
  align-items: center;
  gap: 10px;
}

.capacity-num {
  color: var(--sf-muted);
  font-size: 12px;
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}

.capacity-cell .usage-track {
  flex: 1;
  min-width: 60px;
}

.date-range {
  display: flex;
  align-items: center;
  gap: 8px;
  width: 100%;
}

.date-range :deep(.el-date-editor) {
  flex: 1;
}

.capacity-summary {
  display: grid;
  gap: 12px;
  padding: 16px;
  border-radius: 10px;
  background: #f6f8fb;
}

.capacity-summary > div {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
}

.summary-label {
  color: #8a94a6;
  font-size: 13px;
}

.capacity-summary strong {
  color: #1f2d3d;
  font-size: 14px;
}
</style>
