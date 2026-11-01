<script setup lang="ts">
import { reactive, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ElMessage, type FormInstance, type FormRules } from 'element-plus'
import { Lock } from '@element-plus/icons-vue'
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
    <el-card class="password-card" shadow="never">
      <div class="heading">
        <div class="eyebrow">ACCOUNT SECURITY</div>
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
            size="large"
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
            size="large"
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
            size="large"
            type="password"
            show-password
            placeholder="请再次输入新密码"
            :prefix-icon="Lock"
            autocomplete="new-password"
          />
        </el-form-item>
        <el-button class="submit-button" type="primary" size="large" :loading="loading" @click="submit">
          保存新密码
        </el-button>
      </el-form>

      <div class="account-line">
        <span>当前账号</span>
        <code>{{ auth.user?.studentNo || '-' }}</code>
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.password-page {
  display: grid;
  place-items: center;
  min-height: 100vh;
  padding: 40px 20px;
  background: linear-gradient(135deg, #182433 0%, #22364c 55%, #1d2c3e 100%);
}

.password-card {
  width: min(460px, 100%);
  padding: 12px 14px 6px;
  border: none;
  border-radius: 20px;
  box-shadow: 0 28px 70px rgba(4, 12, 24, 0.38);
}

.heading {
  margin-bottom: 22px;
}

.eyebrow {
  color: #409eff;
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 1.6px;
}

.heading h3 {
  margin: 8px 0 6px;
  color: #1f2d3d;
  font-size: 26px;
}

.heading p {
  margin: 0;
  color: #8a94a6;
  font-size: 13px;
  line-height: 1.6;
}

.submit-button {
  width: 100%;
  margin-top: 6px;
  border: none;
  border-radius: 10px;
  background: linear-gradient(135deg, #409eff, #337ecc);
  font-weight: 600;
  letter-spacing: 0.4px;
}

.account-line {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  margin-top: 18px;
  padding-top: 16px;
  border-top: 1px dashed #e4eaf2;
  color: #9aa5b5;
  font-size: 12px;
}

.account-line code {
  padding: 4px 8px;
  border-radius: 6px;
  background: #f3f6fa;
  color: #5b6b80;
  font-size: 12px;
}
</style>
