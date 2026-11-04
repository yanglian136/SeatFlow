<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage, type FormInstance, type FormRules } from 'element-plus'
import { Lock, User } from '@element-plus/icons-vue'
import { adminLogin, getCaptcha } from '@/api/auth'
import { useAuthStore } from '@/stores/auth'
import { getErrorMessage } from '@/utils/http'

const isDev = import.meta.env.DEV

const route = useRoute()
const router = useRouter()
const auth = useAuthStore()
const formRef = ref<FormInstance>()
const loading = ref(false)
const captchaLoading = ref(false)
const captchaId = ref('')
const captchaImage = ref('')

const form = reactive({
  studentNo: '',
  password: '',
  captchaCode: ''
})

const rules: FormRules = {
  studentNo: [{ required: true, message: '请输入管理员学号', trigger: 'blur' }],
  password: [{ required: true, message: '请输入密码', trigger: 'blur' }],
  captchaCode: [{ required: true, message: '请输入验证码', trigger: 'blur' }]
}

async function loadCaptcha(): Promise<void> {
  captchaLoading.value = true
  try {
    const result = await getCaptcha()
    captchaId.value = result.captchaId
    captchaImage.value = result.image
    form.captchaCode = ''
  } catch (error) {
    captchaId.value = ''
    captchaImage.value = ''
    ElMessage.error(`验证码加载失败：${getErrorMessage(error)}`)
  } finally {
    captchaLoading.value = false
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
  if (!captchaId.value) {
    ElMessage.error('验证码已失效，请刷新后重试')
    await loadCaptcha()
    return
  }
  loading.value = true
  try {
    const result = await adminLogin({
      studentNo: form.studentNo.trim(),
      password: form.password,
      captchaId: captchaId.value,
      captchaCode: form.captchaCode.trim()
    })
    if (result.user.role !== 1) {
      ElMessage.error('该账号不是管理员，请使用管理员账号登录')
      // The login attempt consumed this captcha on the server, so the next click would fail as
      // "captcha error" and read like a wrong password.
      await loadCaptcha()
      return
    }
    auth.setLogin(result)
    if (result.user.passwordChangeRequired) {
      ElMessage.warning('首次登录需要先修改初始密码')
      await router.replace('/change-password')
      return
    }
    ElMessage.success(`欢迎回来，${result.user.nickname || result.user.studentNo}`)
    const redirect = typeof route.query.redirect === 'string' && route.query.redirect.startsWith('/')
      ? route.query.redirect
      : '/dashboard'
    await router.replace(redirect)
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
    await loadCaptcha()
  } finally {
    loading.value = false
  }
}

onMounted(loadCaptcha)
</script>

<template>
  <div class="login-page">
    <el-card class="login-card" shadow="never">
      <div class="login-heading">
        <span class="brand-mark">SF</span>
        <h3>SeatFlow 管理端</h3>
      </div>

      <el-form ref="formRef" :model="form" :rules="rules" label-position="top" @keyup.enter="submit">
        <el-form-item label="学号" prop="studentNo">
          <el-input v-model="form.studentNo" placeholder="请输入管理员学号" :prefix-icon="User" autocomplete="username" />
        </el-form-item>
        <el-form-item label="密码" prop="password">
          <el-input
            v-model="form.password"
            type="password"
            show-password
            placeholder="请输入密码"
            :prefix-icon="Lock"
            autocomplete="current-password"
          />
        </el-form-item>
        <el-form-item label="验证码" prop="captchaCode">
          <div class="captcha-row">
            <el-input
              v-model="form.captchaCode"
              maxlength="4"
              placeholder="4 位字符"
              autocomplete="off"
              @keyup.enter="submit"
            />
            <button class="captcha-box" type="button" title="点击刷新验证码" @click="loadCaptcha">
              <img v-if="captchaImage" :src="captchaImage" alt="验证码" class="captcha-image" />
              <span v-else class="captcha-loading">
                {{ captchaLoading ? '加载中' : '点击刷新' }}
              </span>
            </button>
          </div>
        </el-form-item>
        <el-button class="login-button" type="primary" :loading="loading" @click="submit">
          登录
        </el-button>
      </el-form>

      <div v-if="isDev" class="login-hint">
        演示账号 admin，口令在 <code>secrets/admin_password.txt</code>
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.login-page {
  display: grid;
  place-items: center;
  min-height: 100vh;
  padding: 32px 16px;
  background-color: var(--sf-bg);
  background-image: radial-gradient(circle, rgba(38, 48, 59, 0.07) 1px, transparent 1px);
  background-size: 22px 22px;
}

.login-card {
  width: min(360px, 100%);
  border: 1px solid var(--sf-border);
  border-radius: 8px;
  box-shadow: 0 1px 2px rgba(38, 48, 59, 0.04);
  animation: sf-card-in 0.4s var(--sf-ease) backwards;
}

.login-heading {
  display: flex;
  align-items: center;
  gap: 8px;
  margin-bottom: 20px;
}

.brand-mark {
  display: grid;
  place-items: center;
  width: 24px;
  height: 24px;
  border-radius: 4px;
  background: #26303b;
  color: #fff;
  font-size: 11px;
  font-weight: 700;
}

.login-heading h3 {
  margin: 0;
  color: var(--sf-text);
  font-size: 16px;
  font-weight: 600;
}

.captcha-row {
  display: flex;
  align-items: center;
  gap: 8px;
  width: 100%;
}

.captcha-row :deep(.el-input) {
  flex: 1;
}

.captcha-box {
  display: grid;
  place-items: center;
  width: 96px;
  height: 32px;
  padding: 0;
  overflow: hidden;
  border: 1px solid #dcdfe6;
  border-radius: 4px;
  background: #f5f8fc;
  cursor: pointer;
  flex: none;
}

.captcha-box:hover {
  border-color: var(--sf-accent);
}

.captcha-image {
  display: block;
  width: 100%;
  height: 100%;
}

.captcha-loading {
  color: var(--sf-faint);
  font-size: 12px;
}

.login-button {
  width: 100%;
  margin-top: 4px;
}

.login-hint {
  margin-top: 16px;
  color: var(--sf-faint);
  font-size: 12px;
  line-height: 1.6;
}

.login-hint code {
  padding: 1px 5px;
  border-radius: 3px;
  background: #f3f6fa;
  color: var(--sf-muted);
  font-size: 12px;
}
</style>

