import { mount } from '@vue/test-utils'
import { describe, expect, it, vi } from 'vitest'
import SignInView from './SignInView.vue'

vi.mock('vue-router', () => ({
  useRoute: () => ({ query: {} }),
  useRouter: () => ({ push: vi.fn() }),
}))

vi.mock('../../stores/session', () => ({
  useSessionStore: () => ({
    pendingEmail: '',
    takeFlashMessage: () => '',
    login: vi.fn(),
  }),
}))

vi.mock('../../stores/app', () => ({
  useAppStore: () => ({ canReachServer: false }),
}))

describe('page de connexion', () => {
  it('propose le courriel professionnel même si le serveur ERP est indisponible', () => {
    const page = mount(SignInView, { global: { stubs: { RouterLink: true } } })
    const lien = page.get('a[href="https://webmail.clientelegroup.tech/"]')

    expect(lien.text()).toBe('Ouvrir le courriel professionnel')
    expect(lien.attributes('target')).toBe('_blank')
    expect(lien.attributes('rel')).toContain('noopener')
    expect(lien.attributes('aria-label')).toContain('nouvel onglet')
    expect(lien.classes()).toContain('btn-block')
    expect(page.find('form').exists()).toBe(true)
    expect(page.find('input[type="email"]').exists()).toBe(true)
    expect(page.find('input[type="password"]').exists()).toBe(true)
  })
})
