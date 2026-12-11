// Default VitePress theme with the app's colours and its page-with-#
// watermark (custom.css), matching the app's welcome screen.
import { h } from 'vue'
import DefaultTheme from 'vitepress/theme'
import './custom.css'

const storeUrl = 'https://apps.apple.com/app/id6828793697'

// Apple's own "Download on the App Store" badge (unaltered artwork, black on
// light pages, white on dark ones), placed next to the hero buttons.
export const appStoreBadge = () =>
  h('a', { class: 'nmw-badge', href: storeUrl, 'aria-label': 'Download on the App Store' }, [
    h('img', { class: 'nmw-badge__light', src: '/badges/app-store-black.svg', alt: 'Download on the App Store', height: 48 }),
    h('img', { class: 'nmw-badge__dark', src: '/badges/app-store-white.svg', alt: '', 'aria-hidden': 'true', height: 48 }),
  ])

export default {
  extends: DefaultTheme,
  Layout: () => h(DefaultTheme.Layout, null, { 'home-hero-actions-after': appStoreBadge }),
}
