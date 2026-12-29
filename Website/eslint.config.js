import prettier from 'eslint-config-prettier';
import path from 'node:path';
import js from '@eslint/js';
import stylistic from '@stylistic/eslint-plugin';
import tailwind from 'eslint-plugin-better-tailwindcss';
import astro from 'eslint-plugin-astro';
import { defineConfig, includeIgnoreFile } from 'eslint/config';
import globals from 'globals';
import ts from 'typescript-eslint';

const multilineDeclarations = [
	'multiline-const',
	'multiline-let',
	'multiline-var'
];

const gitignorePath = path.resolve(import.meta.dirname, '.gitignore');

export default defineConfig(
	includeIgnoreFile(gitignorePath),
	js.configs.recommended,
	ts.configs.recommended,
	astro.configs.recommended,
	{
		files: ['**/*.astro'],
		extends: [tailwind.configs.correctness],
		settings: {
			'better-tailwindcss': {
				entryPoint: path.resolve(import.meta.dirname, 'src/styles/home.css')
			}
		},
		rules: {
			'better-tailwindcss/no-duplicate-classes': 'error',
			'better-tailwindcss/enforce-canonical-classes': 'error',
			'better-tailwindcss/enforce-consistent-class-order': 'error',
			'better-tailwindcss/no-unknown-classes': [
				'error',
				{
					ignore: [
						'^(choices|close|controls|demo|feature|folder|illustration|lead|legal|row|selected|toolbar|traffic-lights|window)$'
					]
				}
			]
		}
	},
	prettier,
	{
		languageOptions: { globals: { ...globals.browser, ...globals.node } },
		rules: {
			'no-undef': 'off'
		}
	},
	{
		plugins: { '@stylistic': stylistic },
		rules: {
			'@stylistic/padding-line-between-statements': [
				'error',
				{ blankLine: 'always', prev: '*', next: 'multiline-block-like' },
				{ blankLine: 'always', prev: 'multiline-block-like', next: '*' },
				{
					blankLine: 'always',
					prev: {
						selector:
							'IfStatement:has(> :matches(ReturnStatement, ThrowStatement))'
					},
					next: '*'
				},
				{ blankLine: 'always', prev: ['const', 'let', 'var'], next: '*' },
				{
					blankLine: 'any',
					prev: ['const', 'let', 'var'],
					next: ['const', 'let', 'var']
				},
				{ blankLine: 'always', prev: multilineDeclarations, next: '*' },
				{ blankLine: 'always', prev: '*', next: multilineDeclarations },
				{ blankLine: 'always', prev: '*', next: 'return' },
				{ blankLine: 'always', prev: 'function', next: '*' }
			],
			curly: ['error', 'all']
		}
	}
);
