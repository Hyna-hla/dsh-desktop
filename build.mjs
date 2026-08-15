/**
 * dsh-desktop build: host ESM bundle + copy the PowerShell helper into lib/
 * (the install script only ships lib/, so the helper must live beside the JS).
 */
import { build } from 'esbuild'
import { copyFileSync, mkdirSync, readFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { join } from 'node:path'

const pkg = JSON.parse(readFileSync('package.json', 'utf8'))
void pkg

mkdirSync('lib', { recursive: true })
copyFileSync(join('scripts', 'desktop.ps1'), join('lib', 'desktop.ps1'))

await build({
  entryPoints: ['src/index.ts'],
  outfile: 'lib/index.js',
  bundle: true,
  format: 'esm',
  platform: 'node',
  target: ['node20'],
  sourcemap: true,
  external: ['@deepseek-ai/cordis', '@deepseek-ai/dsh-*'],
  logLevel: 'info',
})

execFileSync(process.execPath, [join('node_modules', 'typescript', 'lib', 'tsc.js'), '-p', 'tsconfig.json'], { stdio: 'inherit' })
