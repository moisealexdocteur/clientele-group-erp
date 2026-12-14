import { expect, test } from '@playwright/test'
import { apiCall, signIn } from './helpers'

const name = 'Ouvrir la messagerie professionnelle dans un nouvel onglet'

test('messagerie accessible au toucher dès la connexion', async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 720 })
  await page.goto('/connexion')
  const link = page.getByRole('link', { name: 'Ouvrir le courriel professionnel dans un nouvel onglet' })
  await expect(link).toBeVisible()
  await expect(link).toHaveAttribute('href', 'https://webmail.clientelegroup.tech/')
  await expect(link).toHaveAttribute('rel', 'noopener noreferrer')
  const box = await link.boundingBox()
  expect(box?.width).toBeGreaterThanOrEqual(48)
  expect(box?.height).toBeGreaterThanOrEqual(48)
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(320)
})

test('messagerie accessible dans les espaces authentifiés', async ({ page, request }) => {
  const suffix = Date.now().toString(36).toUpperCase().slice(-5)
  const company = await apiCall(request, 'POST', '/system/configuration/companies', {
    code: `LIEN-${suffix}`,
    legal_name: 'Société de recette',
    display_name: 'Société de recette',
    base_currency: 'USD',
    activity: 'car_rental',
  })
  await signIn(page, company.data.id)
  await page.setViewportSize({ width: 320, height: 720 })
  await page.goto('/societes')
  const choiceLink = page.getByRole('link', { name })
  await expect(choiceLink).toBeVisible()
  await expect(choiceLink).toHaveAttribute('href', 'https://webmail.clientelegroup.tech/')
  await page.goto('/location')
  const mobileLink = page.getByRole('link', { name })
  await expect(mobileLink).toBeVisible()
  await expect(mobileLink).toHaveAttribute('href', 'https://webmail.clientelegroup.tech/')
  await expect(mobileLink).toHaveAttribute('rel', 'noopener noreferrer')
  const box = await mobileLink.boundingBox()
  expect(box?.width).toBeGreaterThanOrEqual(48)
  expect(box?.height).toBeGreaterThanOrEqual(48)
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(320)

  await page.setViewportSize({ width: 1280, height: 800 })
  await expect(page.getByRole('link', { name })).toBeVisible()
})
