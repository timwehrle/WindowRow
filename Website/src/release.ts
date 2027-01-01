// Local previews can include draft notes. Deployments use only published GitHub releases.
const published = import.meta.env.RELEASE_VERSIONS as string | undefined;

export const versions =
	import.meta.env.DEV && published === undefined
		? Object.keys(import.meta.glob('./releases/*.md'))
				.map((path) => path.slice('./releases/'.length, -'.md'.length))
				.filter((version) => /^\d+\.\d+\.\d+$/.test(version))
				.sort((a, b) => b.localeCompare(a, 'en', { numeric: true }))
		: (published ?? '').split(',').filter(Boolean);

export const version = versions[0];

export const download =
	version &&
	`https://github.com/timwehrle/WindowRow/releases/download/v${version}/WindowRow-${version}.dmg`;
