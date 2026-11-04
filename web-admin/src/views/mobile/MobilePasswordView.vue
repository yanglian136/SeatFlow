<script setup lang="ts">
import { reactive, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import { useAuthStore } from '@/stores/auth'
import { changeMyPassword, studentLogin } from '@/api/student'
import { getErrorMessage } from '@/utils/http'

const auth = useAuthStore()
const router = useRouter()
const busy = ref(false)
const form = reactive({ oldPassword: '', newPassword: '', confirmPassword: '' })

async function submit(): Promise<void> {
  if (form.newPassword.length < 8) {
    ElMessage.error('新密码至少 8 位')
    return
  }
  if (form.newPassword !== form.confirmPassword) {
    ElMessage.error('两次输入的新密码不一致')
    return
  }
  busy.value = true
  try {
    await changeMyPassword({ oldPassword: form.oldPassword, newPassword: form.newPassword })
    // 改密会让 token_version +1，手上这张令牌当场失效，必须重新登录一次
    const result = await studentLogin({ studentNo: auth.user?.studentNo || '', password: form.newPassword })
    auth.setLogin(result)
    ElMessage.success('密码已更新')
    await router.replace('/m')
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <div class="m-narrow m-form">
    <div v-if="auth.mustChangePassword" class="m-card m-force">首次登录或口令被重置后，必须先设置自己的密码。</div>
    <div class="m-card">
      <div class="m-field">
        <label for="p-old">当前密码</label>
        <input id="p-old" v-model="form.oldPassword" class="m-input" type="password" autocomplete="current-password" />
      </div>
      <div class="m-field">
        <label for="p-new">新密码</label>
        <input id="p-new" v-model="form.newPassword" class="m-input" type="password" placeholder="8-64 位" autocomplete="new-password" />
      </div>
      <div class="m-field">
        <label for="p-re">确认新密码</label>
        <input id="p-re" v-model="form.confirmPassword" class="m-input" type="password" autocomplete="new-password" />
      </div>
      <button class="m-btn m-wide" type="button" :disabled="busy" @click="submit">
        {{ busy ? '提交中' : '保存新密码' }}
      </button>
    </div>
    <p class="m-sub m-tip">保存后需要用新密码重新登录。</p>
  </div>
</template>

<style scoped>
.m-force {
  border-left: 3px solid #b5811f;
  color: #8a6a1f;
  font-size: 13px;
}

.m-wide {
  width: 100%;
  height: 42px;
}

.m-tip {
  margin-top: 10px;
  text-align: center;
}
</style>
