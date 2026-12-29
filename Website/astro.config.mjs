// @ts-check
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
			components: { Footer: './src/components/Footer.astro' },
			tableOfContents: false,
			social: [
				{
					icon: 'github',
					label: 'GitHub',
					href: 'https://github.com/timwehrle/WindowRow'
				}
			],
			sidebar: ['docs', 'docs/shortcuts', 'docs/settings']
		})
	]
});
