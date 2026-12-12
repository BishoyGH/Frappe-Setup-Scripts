// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// The site is served from https://bishoygh.github.io/Frappe-Setup-Scripts/ (GitHub Pages project site).
export default defineConfig({
	site: 'https://bishoygh.github.io',
	base: '/Frappe-Setup-Scripts/',
	integrations: [
		starlight({
			title: 'Frappe Setup Scripts',
			description: 'Shell scripts and Windows tools that set up, update and run Frappe benches.',
			defaultLocale: 'root',
			locales: {
				root: { label: 'English', lang: 'en' },
			},
			social: [
				{ icon: 'github', label: 'GitHub', href: 'https://github.com/BishoyGH/Frappe-Setup-Scripts' },
			],
			editLink: {
				baseUrl: 'https://github.com/BishoyGH/Frappe-Setup-Scripts/edit/main/site/',
			},
			lastUpdated: false,
			sidebar: [
				{
					label: 'Getting started',
					items: [
						{ label: 'Linux', slug: 'getting-started/linux' },
						{ label: 'Windows', slug: 'getting-started/windows' },
					],
				},
				{
					label: 'Guides',
					items: [
						{ label: 'Creating sites', slug: 'guides/creating-sites' },
						{ label: 'Adding apps', slug: 'guides/adding-apps' },
						{ label: 'Updating and upgrading', slug: 'guides/updating' },
						{ label: 'Backups and restore', slug: 'guides/backups-and-restore' },
						{ label: 'Production setup', slug: 'guides/production-setup' },
						{ label: 'Custom apps', slug: 'guides/custom-apps' },
						{ label: 'WSL notes', slug: 'guides/wsl' },
					],
				},
				{
					label: 'Reference',
					items: [
						{ label: 'install.sh', slug: 'reference/install-sh' },
						{ label: 'update-bench.sh', slug: 'reference/update-bench-sh' },
						{ label: 'manage-sites.sh', slug: 'reference/manage-sites-sh' },
						{ label: 'bench-config.sh', slug: 'reference/bench-config-sh' },
						{ label: 'ops.sh', slug: 'reference/ops-sh' },
						{ label: 'bluegreen-upgrade.sh', slug: 'reference/bluegreen-upgrade-sh' },
						{ label: 'remove-bench.sh', slug: 'reference/remove-bench-sh' },
						{ label: 'notebook.sh', slug: 'reference/notebook-sh' },
						{ label: 'Windows .bat files', slug: 'reference/windows-bat' },
					],
				},
				{ label: 'Configuration', slug: 'configuration' },
				{ label: 'Security', slug: 'security' },
				{ label: 'Troubleshooting', slug: 'troubleshooting' },
				{ label: 'Changelog', slug: 'changelog' },
			],
		}),
	],
});
