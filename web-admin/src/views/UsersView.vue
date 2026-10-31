<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue'
import { ElMessage, ElMessageBox, type FormInstance, type FormRules } from 'element-plus'
import { Refresh, Search } from '@element-plus/icons-vue'
import { listUsers, resetUserPassword, unbanUser } from '@/api/users'
import type { AdminUser } from '@/types/api'
import { getErrorMessage } from '@/utils/http'

const users = ref<AdminUser[]>([])
const total = ref(0)
const page = ref(1)
const size = ref(10)
const loading = ref(false)
const keyword = ref('')

const passwordDialogVisible = ref(false)
const passwordSubmitting = ref(false)
const resetTarget = ref<AdminUser | null>(null)
const passwordFormRef = ref<FormInstance>()
const passwordForm = reactive({
  newPassword: '',
  confirmPassword: ''
})

const passwordRules: FormRules = {
  newPassword: [
    { required: true, message: '请输入新密码', trigger: 'blur' },
    { min: 8, max: 64, message: '密码长度需为 8-64 位', trigger: 'blur' }
  ],
  confirmPassword: [
    { required: true, message: '请再次输入新密码', trigger: 'blur' },
    {
      validator: (_rule, value, callback) => {
        if (value !== passwordForm.newPassword) {
          callback(new Error('两次输入的密码不一致'))
        } else {
          callback()
        }
      },
      trigger: 'blur'
    }
  ]
}

async function load(): Promise<void> {
  loading.value = true
  try {
    const result = await listUsers({
      keyword: keyword.value.trim() || undefined,
      page: page.value,
      size: size.value
    })
    users.value = result.records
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
  keyword.value = ''
  page.value = 1
  load()
}

function handleSizeChange(): void {
  page.value = 1
  load()
}

async function unban(row: AdminUser): Promise<void> {
  const confirmed = await ElMessageBox.confirm(
    `确定解除 ${row.studentNo} 的违约限制吗？解除后违约计数从 0 重新累计。`,
    '解除限制',
    { confirmButtonText: '解除', cancelButtonText: '取消', type: 'warning' }
  )
    .then(() => true)
    .catch(() => false)
  if (!confirmed) {
    return
  }
  try {
    await unbanUser(row.id)
    ElMessage.success('已解除违约限制')
    await load()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

function openPasswordDialog(row: AdminUser): void {
  resetTarget.value = row
  passwordForm.newPassword = ''
  passwordForm.confirmPassword = ''
  passwordFormRef.value?.clearValidate()
  passwordDialogVisible.value = true
}

async function submitPassword(): Promise<void> {
  if (!passwordFormRef.value || !resetTarget.value) {
    return
  }
  const valid = await passwordFormRef.value.validate().catch(() => false)
  if (!valid) {
    return
  }
  passwordSubmitting.value = true
  try {
    await resetUserPassword(resetTarget.value.id, passwordForm.newPassword)
    ElMessage.success('密码已重置')
    passwordDialogVisible.value = false
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    passwordSubmitting.value = false
  }
}

onMounted(load)
</script>

<template>
  <div class="page">
    <el-card class="page-card" shadow="never">
      <div class="page-toolbar">
        <div>
          <div class="panel-title">用户管理</div>
          <div class="panel-subtitle">按学号或昵称搜索用户，解除违约限制或重置密码</div>
        </div>
        <div class="toolbar-spacer"></div>
        <el-input
          v-model="keyword"
          placeholder="学号 / 昵称"
          clearable
          style="width: 220px"
          @keyup.enter="search"
        />
        <el-button type="primary" :icon="Search" @click="search">搜索</el-button>
        <el-button :icon="Refresh" @click="reset">重置</el-button>
      </div>
    </el-card>

    <el-card class="page-card" shadow="never">
      <el-table v-loading="loading" :data="users" row-key="id" empty-text="暂无用户">
        <el-table-column prop="id" label="ID" width="80" />
        <el-table-column prop="studentNo" label="学号" min-width="150" />
        <el-table-column prop="nickname" label="昵称" min-width="140" />
        <el-table-column prop="phone" label="联系方式" min-width="140">
          <template #default="{ row }">{{ row.phone || '-' }}</template>
        </el-table-column>
        <el-table-column label="角色" width="100">
          <template #default="{ row }">
            <el-tag :type="row.role === 1 ? 'warning' : 'info'" effect="plain">
              {{ row.role === 1 ? '管理员' : '学生' }}
            </el-tag>
          </template>
        </el-table-column>
        <el-table-column prop="violationCount" label="违约次数" width="100" />
        <el-table-column label="状态" width="120">
          <template #default="{ row }">
            <el-tag :type="row.banned ? 'danger' : 'success'" effect="light">
              {{ row.banned ? '封禁中' : '正常' }}
            </el-tag>
          </template>
        </el-table-column>
        <el-table-column prop="banUntil" label="封禁截止" width="180">
          <template #default="{ row }">{{ row.banUntil || '-' }}</template>
        </el-table-column>
        <el-table-column label="操作" width="190" fixed="right">
          <template #default="{ row }">
            <el-button v-if="row.banned" link type="warning" @click="unban(row)">解除限制</el-button>
            <el-button link type="primary" @click="openPasswordDialog(row)">重置密码</el-button>
          </template>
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

    <el-dialog v-model="passwordDialogVisible" title="重置用户密码" width="420px" destroy-on-close>
      <div v-if="resetTarget" class="dialog-target">
        正在为 <strong>{{ resetTarget.studentNo }}</strong> 设置新密码
      </div>
      <el-form ref="passwordFormRef" :model="passwordForm" :rules="passwordRules" label-width="90px">
        <el-form-item label="新密码" prop="newPassword">
          <el-input v-model="passwordForm.newPassword" type="password" show-password autocomplete="new-password" />
        </el-form-item>
        <el-form-item label="确认密码" prop="confirmPassword">
          <el-input v-model="passwordForm.confirmPassword" type="password" show-password autocomplete="new-password" />
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="passwordDialogVisible = false">取消</el-button>
        <el-button type="primary" :loading="passwordSubmitting" @click="submitPassword">确认重置</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<style scoped>
.dialog-target {
  margin-bottom: 16px;
  padding: 10px 12px;
  border-radius: 8px;
  background: #f6f8fb;
  color: #606d7f;
  font-size: 13px;
}
</style>
