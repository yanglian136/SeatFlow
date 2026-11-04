<script setup lang="ts">
import { reactive, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ElMessage, type FormInstance, type FormRules } from 'element-plus'
import { Lock } from '@element-plus/icons-vue'
import TimeGridBackdrop from '@/components/TimeGridBackdrop.vue'
import { changePassword } from '@/api/auth'
import { useAuthStore } from '@/stores/auth'
import { getErrorMessage } from '@/utils/http'

const router = useRouter()
const auth = useAuthStore()
const formRef = ref<FormInstance>()
const loading = ref(false)

const form = reactive({
  oldPassword: '',
  newPassword: '',
  confirmPassword: ''
})

const rules: FormRules = {
  oldPassword: [{ required: true, message: '请输入原密码', trigger: 'blur' }],
  newPassword: [
    { required: true, message: '请输入新密码', trigger: 'blur' },
    { min: 8, max: 64, message: '密码长度需为 8-64 位', trigger: 'blur' }
  ],
  confirmPassword: [
    { required: true, message: '请再次输入新密码', trigger: 'blur' },
    {
      validator: (_rule, value: string, callback) => {
        if (value !== form.newPassword) {
          callback(new Error('两次输入的新密码不一致'))
          return
        }
        callback()
      },
      trigger: 'blur'
    }
  ]
}

async function submit(): Promise<void> {
  if (!formRef.value) {
    return
  }
  const valid = await formRef.value.validate().catch(() => false)
  if (!valid) {
    return
  }
  if (form.newPassword === form.oldPassword) {
    ElMessage.error('新密码不能与原密码相同')
    return
  }
  loading.value = true
  try {
    await changePassword({ oldPassword: form.oldPassword, newPassword: form.newPassword })
    auth.logout()
    ElMessage.success('密码已修改，请用新密码重新登录')
    await router.replace('/login')
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}
</script>

<template>
  <div class="password-page">
    <TimeGridBackdrop />

    <el-card class="password-card" shadow="never">
      <div class="heading">
        <h3>修改密码</h3>
        <p v-if="auth.user?.passwordChangeRequired">
          首次登录或密码被重置后，必须设置自己的密码才能继续使用管理端。
        </p>
        <p v-else>修改后当前会话会退出，请使用新密码重新登录。</p>
      </div>

      <el-form ref="formRef" :model="form" :rules="rules" label-position="top" @keyup.enter="submit">
        <el-form-item label="原密码" prop="oldPassword">
          <el-input
            v-model="form.oldPassword"
            type="password"
            show-password
            placeholder="请输入当前密码"
            :prefix-icon="Lock"
            autocomplete="current-password"
          />
        </el-form-item>
        <el-form-item label="新密码" prop="newPassword">
          <el-input
            v-model="form.newPassword"
            type="password"
            show-password
            placeholder="8-64 位，不能与原密码相同"
            :prefix-icon="Lock"
            autocomplete="new-password"
          />
        </el-form-item>
        <el-form-item label="确认新密码" prop="confirmPassword">
          <el-input
            v-model="form.confirmPassword"
            type="password"
            show-password
            placeholder="请再次输入新密码"
            :prefix-icon="Lock"
            autocomplete="new-password"
          />
        </el-form-item>
        <el-button class="submit-button" type="primary" :loading="loading" @click="submit">
          保存新密码
        </el-button>
      </el-form>

      <div class="account-line">
        当前账号 <code>{{ auth.user?.studentNo || '-' }}</code>
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.password-page {
  position: relative;
  display: grid;
  place-items: center;
  min-height: 100vh;
  padding: 32px 16px;
  background: var(--sf-bg);
}

.password-card {
  position: relative;
  z-index: 1;
  width: min(360px, 100%);
  border: 1px solid var(--sf-border);
  border-radius: 8px;
  box-shadow: 0 1px 2px rgba(38, 48, 59, 0.04);
  animation: sf-card-in 0.4s var(--sf-ease) backwards;
}

.heading {
  margin-bottom: 18px;
}

.heading h3 {
  margin: 0 0 6px;
  color: var(--sf-text);
  font-size: 16px;
  font-weight: 600;
}

.heading p {
  margin: 0;
  color: var(--sf-muted);
  font-size: 12px;
  line-height: 1.6;
}

.submit-button {
  width: 100%;
  margin-top: 4px;
}

.account-line {
  margin-top: 16px;
  color: var(--sf-faint);
  font-size: 12px;
}

.account-line code {
  padding: 1px 5px;
  border-radius: 3px;
  background: #f3f6fa;
  color: var(--sf-muted);
  font-size: 12px;
}
</style>
