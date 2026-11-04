<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { ElMessage, ElMessageBox, type FormInstance, type FormRules } from 'element-plus'
import { Plus, Refresh } from '@element-plus/icons-vue'
import TimeAxisBar from '@/components/TimeAxisBar.vue'
import { createRoom, disableRoom, listRooms, updateRoom } from '@/api/rooms'
import type { Room, RoomForm } from '@/types/api'
import { rowStagger } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const loading = ref(false)
const submitting = ref(false)
const rooms = ref<Room[]>([])
const dialogVisible = ref(false)
const editingId = ref<number | null>(null)
const formRef = ref<FormInstance>()

const form = reactive<RoomForm>({
  name: '',
  location: '',
  openTime: '09:00',
  closeTime: '22:00',
  status: 1
})

const rules: FormRules = {
  name: [{ required: true, message: '请输入自习室名称', trigger: 'blur' }],
  location: [{ required: true, message: '请输入位置', trigger: 'blur' }],
  openTime: [{ required: true, message: '请选择开放开始时间', trigger: 'change' }],
  closeTime: [{ required: true, message: '请选择开放结束时间', trigger: 'change' }]
}

const axisMeta = computed(() => {
  const open = rooms.value.filter((room) => room.status === 1).length
  return `共 ${rooms.value.length} 间 · 启用 ${open} · 数据来自每间的 open_time / close_time`
})

function resetForm(): void {
  form.name = ''
  form.location = ''
  form.openTime = '09:00'
  form.closeTime = '22:00'
  form.status = 1
  formRef.value?.clearValidate()
}

function openCreate(): void {
  editingId.value = null
  resetForm()
  dialogVisible.value = true
}

function openEdit(row: Room): void {
  editingId.value = row.id
  form.name = row.name
  form.location = row.location
  form.openTime = row.openTime
  form.closeTime = row.closeTime
  form.status = row.status
  formRef.value?.clearValidate()
  dialogVisible.value = true
}

async function load(): Promise<void> {
  loading.value = true
  try {
    rooms.value = await listRooms()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

async function submit(): Promise<void> {
  if (!formRef.value) {
    return
  }
  const valid = await formRef.value.validate().catch(() => false)
  if (!valid) {
    return
  }
  if (form.openTime >= form.closeTime) {
    ElMessage.error('关闭时间必须晚于开放时间')
    return
  }
  submitting.value = true
  try {
    if (editingId.value === null) {
      await createRoom({
        name: form.name.trim(),
        location: form.location.trim(),
        openTime: form.openTime,
        closeTime: form.closeTime
      })
      ElMessage.success('自习室已创建')
    } else {
      await updateRoom(editingId.value, {
        name: form.name.trim(),
        location: form.location.trim(),
        openTime: form.openTime,
        closeTime: form.closeTime,
        status: form.status
      })
      ElMessage.success('自习室信息已更新')
    }
    dialogVisible.value = false
    await load()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    submitting.value = false
  }
}

async function disable(row: Room): Promise<void> {
  const confirmed = await ElMessageBox.confirm(
    `停用「${row.name}」后学生将无法预约该自习室，确定继续吗？`,
    '停用自习室',
    { confirmButtonText: '停用', cancelButtonText: '取消', type: 'warning' }
  )
    .then(() => true)
    .catch(() => false)
  if (!confirmed) {
    return
  }
  try {
    await disableRoom(row.id)
    ElMessage.success('自习室已停用')
    await load()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

onMounted(load)
</script>

<template>
  <div class="page">
    <el-card class="page-card" shadow="never">
      <div class="panel-head">
        <span class="panel-title">自习室管理</span>
        <span class="panel-meta">共 {{ rooms.length }} 间</span>
        <span class="head-spacer"></span>
        <el-button :icon="Refresh" @click="load">刷新</el-button>
        <el-button type="primary" :icon="Plus" @click="openCreate">新增自习室</el-button>
      </div>

      <el-table
        v-loading="loading"
        :data="rooms"
        row-key="id"
        empty-text="暂无自习室"
        :row-style="rowStagger"
      >
        <el-table-column prop="id" label="ID" width="80" align="right" class-name="num" />
        <el-table-column prop="name" label="名称" min-width="180" />
        <el-table-column prop="location" label="位置" min-width="220" />
        <el-table-column label="开放时间" width="180">
          <template #default="{ row }">{{ row.openTime }} - {{ row.closeTime }}</template>
        </el-table-column>
        <el-table-column label="状态" width="100">
          <template #default="{ row }">
            <span class="status" :class="row.status === 1 ? 'is-ok' : 'is-off'">
              <i></i>{{ row.status === 1 ? '启用中' : '已停用' }}
            </span>
          </template>
        </el-table-column>
        <el-table-column label="操作" width="150" fixed="right">
          <template #default="{ row }">
            <el-button link type="primary" @click="openEdit(row)">编辑</el-button>
            <el-button v-if="row.status === 1" link type="danger" @click="disable(row)">停用</el-button>
          </template>
        </el-table-column>
      </el-table>
    </el-card>

    <el-dialog
      v-model="dialogVisible"
      :title="editingId === null ? '新增自习室' : '编辑自习室'"
      width="480px"
      destroy-on-close
    >
      <el-form ref="formRef" :model="form" :rules="rules" label-width="90px">
        <el-form-item label="名称" prop="name">
          <el-input v-model="form.name" maxlength="50" show-word-limit placeholder="例如：图书馆三楼自习室" />
        </el-form-item>
        <el-form-item label="位置" prop="location">
          <el-input v-model="form.location" maxlength="100" show-word-limit placeholder="例如：图书馆三楼东侧" />
        </el-form-item>
        <el-form-item label="开放时间" required>
          <div class="time-row">
            <el-time-picker
              v-model="form.openTime"
              value-format="HH:mm"
              format="HH:mm"
              placeholder="开始"
              :clearable="false"
            />
            <span class="time-separator">至</span>
            <el-time-picker
              v-model="form.closeTime"
              value-format="HH:mm"
              format="HH:mm"
              placeholder="结束"
              :clearable="false"
            />
          </div>
        </el-form-item>
        <el-form-item v-if="editingId !== null" label="状态">
          <el-switch
            v-model="form.status"
            :active-value="1"
            :inactive-value="0"
            active-text="启用"
            inactive-text="停用"
          />
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="dialogVisible = false">取消</el-button>
        <el-button type="primary" :loading="submitting" @click="submit">保存</el-button>
      </template>
    </el-dialog>

    <el-card v-if="rooms.length" class="page-card" shadow="never">
      <div class="panel-head">
        <span class="panel-title">开放时间轴</span>
        <span class="panel-meta">{{ axisMeta }}</span>
      </div>
      <div class="panel-body">
        <TimeAxisBar
          v-for="room in rooms"
          :key="room.id"
          :label="room.name"
          :start="room.openTime"
          :end="room.closeTime"
          :tone="room.status === 1 ? 'is-live' : 'is-off'"
        />
        <div class="axis-scale">
          <span v-for="mark in ['0', '6', '12', '18', '24']" :key="mark">{{ mark }}:00</span>
        </div>
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.time-row {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
}

.time-row :deep(.el-date-editor) {
  flex: 1;
}

.time-separator {
  color: #8a94a6;
  font-size: 13px;
}
</style>
