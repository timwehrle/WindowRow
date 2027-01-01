// @ts-check
import { copyFile } from 'node:fs/promises';
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import tailwindcss from '@tailwindcss/vite';

export default defineConfig({
	site: 'https://windowrow.com',
	vite: { plugins: [tailwindcss()] },
	integrations: [
		starlight({
			title: 'Window Row',
			logo: { src: './src/assets/window-row-light.png' },
			favicon: '/favicon.png',
			customCss: ['./src/styles/docs.css'],
			head: [{ tag: 'link', attrs: { rel: 'sitemap', href: '/sitemap.xml' } }],
			components: {
				Head: './src/components/DocsHead.astro',
				Search: './src/components/DocsSearch.astro',
				Footer: './src/components/Footer.astro'
			},
			tableOfContents: false,
			social: [
				{
					icon: 'github',
					label: 'GitHub',
					href: 'https://github.com/timwehrle/WindowRow'
				}
			],
			sidebar: ['docs', 'docs/shortcuts', 'docs/settings']
		}),
		{
			name: 'sitemap-alias',
			hooks: {
				// Keep the original index available for crawlers that already use it.
				'astro:build:done': ({ dir }) =>
					copyFile(
						new URL('sitemap-index.xml', dir),
						new URL('sitemap.xml', dir)
					)
			}
		}
	]
});
