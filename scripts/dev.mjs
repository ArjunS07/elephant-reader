import { spawn } from 'node:child_process'
import { mkdir, mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const scratch = await mkdtemp(join(tmpdir(), 'elephant-dev-'))
const binary = join(scratch, process.platform === 'win32' ? 'elephant.exe' : 'elephant')
const database = resolve(root, process.env.DATABASE_PATH || 'data/elephant-dev.db')
const apiPort = (process.env.PORT || '8080').replace(/^:/, '')
const env = {
  ...process.env,
  DATABASE_PATH: database,
  STATIC_DIR: join(scratch, 'no-static'),
}
const children = new Set()
let stopping = false

function run(command, args, options = {}) {
  return new Promise((resolveRun, reject) => {
    const child = spawn(command, args, { cwd: root, env, stdio: 'inherit', ...options })
    child.once('error', reject)
    child.once('exit', (code, signal) => {
      if (code === 0) resolveRun()
      else reject(new Error(`${command} exited with ${signal || code}`))
    })
  })
}

function start(command, args, name) {
  const child = spawn(command, args, { cwd: root, env, stdio: 'inherit' })
  children.add(child)
  child.once('exit', (code, signal) => {
    children.delete(child)
    if (!stopping) {
      console.error(`${name} exited with ${signal || code}`)
      void stop(code || 1)
    }
  })
  return child
}

async function waitForApi(child) {
  const deadline = Date.now() + 20_000
  while (Date.now() < deadline) {
    if (child.exitCode != null) throw new Error('API exited during startup')
    try {
      const response = await fetch(`http://127.0.0.1:${apiPort}/v1/health`)
      if (response.ok) return
    } catch {
      // The server is still binding its port.
    }
    await new Promise((resolveWait) => setTimeout(resolveWait, 100))
  }
  throw new Error('API did not become healthy within 20 seconds')
}

async function stop(code = 0) {
  if (stopping) return
  stopping = true
  for (const child of children) child.kill('SIGTERM')
  await new Promise((resolveWait) => setTimeout(resolveWait, 150))
  for (const child of children) child.kill('SIGKILL')
  await rm(scratch, { recursive: true, force: true })
  process.exit(code)
}

process.once('SIGINT', () => { void stop(0) })
process.once('SIGTERM', () => { void stop(0) })

try {
  await mkdir(dirname(database), { recursive: true })
  console.log(`Building Go server`)
  await run('go', ['build', '-o', binary, './cmd/elephant'])
  console.log(`Migrating and seeding ${database}`)
  await run(binary, ['seed'])
  const api = start(binary, ['serve'], 'API')
  await waitForApi(api)
  console.log(`API ready on http://127.0.0.1:${apiPort}`)
  const vite = process.platform === 'win32'
    ? join(root, 'node_modules', '.bin', 'vite.cmd')
    : join(root, 'node_modules', '.bin', 'vite')
  start(vite, [], 'Vite')
} catch (error) {
  console.error(error instanceof Error ? error.message : error)
  await stop(1)
}

await new Promise(() => {})
