/**
 * dsh-desktop — host half.
 *
 * Registers OS-level desktop-control tools: the model captures the screen
 * (with Windows OCR word coordinates), moves/clicks the real mouse, types
 * Unicode text, and presses key combos. Everything runs through a PowerShell
 * helper spawned by THIS host process — outside the sandboxed shell, so the
 * whole browser (address bar included) and any other window are operable.
 */
import type { Context } from '@deepseek-ai/cordis'
import type { ContentBlock } from '@deepseek-ai/dsh-llm'
import type { ToolDefinition, ToolRunContext } from '@deepseek-ai/dsh-tools'
import { spawnSync } from 'node:child_process'
import { dirname, isAbsolute, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

export const name = 'dsh-desktop'

export const inject = ['tools']

/** Bundled helper (build.mjs copies scripts/desktop.ps1 next to lib/index.js). */
const HELPER = join(dirname(fileURLToPath(import.meta.url)), 'desktop.ps1')

interface DeskResult {
  ok: boolean
  error?: string
  [key: string]: unknown
}

function run(action: string, ...args: string[]): DeskResult {
  const proc = spawnSync('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', HELPER, action, ...args], {
    encoding: 'utf8',
    timeout: 30000,
    windowsHide: true,
  })
  const out = (proc.stdout ?? '').trim()
  if (out === '') {
    const err = (proc.stderr ?? '').trim()
    throw new Error(`desktop helper failed (${action}): ${err || `exit code ${String(proc.status)}`}`)
  }
  let parsed: DeskResult
  try {
    parsed = JSON.parse(out) as DeskResult
  } catch {
    throw new Error(`desktop helper returned non-JSON (${action}): ${out.slice(0, 200)}`)
  }
  if (parsed.ok !== true) throw new Error(parsed.error ?? `desktop helper error (${action})`)
  return parsed
}

type JsonObject = Record<string, unknown>

function jsonTool(def: {
  name: string
  description: string
  parameters: JsonObject
  execute: (args: Record<string, unknown>, exec: ToolRunContext) => Promise<unknown>
}): ToolDefinition {
  return {
    name: def.name,
    description: def.description,
    parameters: def.parameters,
    output: {
      schema: { type: 'object' },
      render: (_args: unknown, value: unknown): ContentBlock[] => [
        { type: 'text', text: JSON.stringify(value, null, 2) },
      ],
    },
    execute: def.execute,
  }
}

const num = (value: unknown, field: string): number => {
  if (typeof value !== 'number' || !Number.isFinite(value)) throw new Error(`${field} must be a number`)
  return value
}
const str = (value: unknown, field: string): string => {
  if (typeof value !== 'string' || value.trim() === '') throw new Error(`${field} must be a non-empty string`)
  return value
}

const SCREEN_TOOL = jsonTool({
  name: 'desktop_screen',
  description: '获取当前桌面虚拟屏幕的尺寸与原点（坐标范围），供点击/拖拽定位使用。',
  parameters: { type: 'object', properties: {}, additionalProperties: false },
  execute: async () => run('screen'),
})

const OCR_TOOL = jsonTool({
  name: 'desktop_ocr',
  description: '截取当前屏幕并用 Windows OCR 识别文字，返回每个词及其坐标框（x,y,w,h）。用它来定位屏幕上的任何元素（地址栏、按钮、菜单等），再配合 desktop_click 点击。',
  parameters: { type: 'object', properties: {}, additionalProperties: false },
  execute: async () => run('ocr'),
})

const CURSOR_TOOL = jsonTool({
  name: 'desktop_cursor',
  description: '获取当前鼠标光标位置。',
  parameters: { type: 'object', properties: {}, additionalProperties: false },
  execute: async () => run('cursor'),
})

const CLICK_TOOL = jsonTool({
  name: 'desktop_click',
  description: '把鼠标移动到 (x,y) 并点击。坐标来自 desktop_ocr 或 desktop_screen。button 可选 left/right/middle；double=true 双击。',
  parameters: {
    type: 'object',
    properties: {
      x: { type: 'number', description: '横坐标' },
      y: { type: 'number', description: '纵坐标' },
      button: { type: 'string', enum: ['left', 'right', 'middle'], description: '按键，默认 left' },
      double: { type: 'boolean', description: '是否双击，默认 false' },
    },
    required: ['x', 'y'],
    additionalProperties: false,
  },
  execute: async (args) => run('click', String(num(args.x, 'x')), String(num(args.y, 'y')), typeof args.button === 'string' ? args.button : '', args.double === true ? '1' : '0'),
})

const TYPE_TOOL = jsonTool({
  name: 'desktop_type',
  description: '向当前聚焦的窗口输入 Unicode 文本（支持中文）。配合 desktop_press 使用：例如先 desktop_press "ctrl+l" 聚焦浏览器地址栏，再 desktop_type 输入网址。',
  parameters: {
    type: 'object',
    properties: { text: { type: 'string', description: '要输入的文本' } },
    required: ['text'],
    additionalProperties: false,
  },
  execute: async (args) => run('type', Buffer.from(str(args.text, 'text'), 'utf8').toString('base64')),
})

const PRESS_TOOL = jsonTool({
  name: 'desktop_press',
  description: '按下键盘组合键，如 "ctrl+l"（浏览器地址栏）、"enter"、"escape"、"alt+tab"、"f5"、"ctrl+t"（新标签页）、"ctrl+w"（关标签页）、方向键等。修饰键 ctrl/alt/shift/win 与主键用 + 连接。',
  parameters: {
    type: 'object',
    properties: { combo: { type: 'string', description: '组合键，小写，用 + 连接，如 ctrl+l' } },
    required: ['combo'],
    additionalProperties: false,
  },
  execute: async (args) => run('press', str(args.combo, 'combo')),
})

const DRAG_TOOL = jsonTool({
  name: 'desktop_drag',
  description: '从 (x1,y1) 按住左键拖到 (x2,y2)（窗口拖动、选中文本、滑块拖动等）。',
  parameters: {
    type: 'object',
    properties: {
      x1: { type: 'number' }, y1: { type: 'number' }, x2: { type: 'number' }, y2: { type: 'number' },
    },
    required: ['x1', 'y1', 'x2', 'y2'],
    additionalProperties: false,
  },
  execute: async (args) => run('drag', String(num(args.x1, 'x1')), String(num(args.y1, 'y1')), String(num(args.x2, 'x2')), String(num(args.y2, 'y2'))),
})

const SCREENSHOT_TOOL = jsonTool({
  name: 'desktop_screenshot',
  description: '截取当前屏幕保存为 PNG 文件（供用户查看或存档）。path 可选；缺省保存到当前会话工作区的 desktop-shot-<时间戳>.png。',
  parameters: {
    type: 'object',
    properties: { path: { type: 'string', description: '可选：保存路径（相对路径基于会话工作区）' } },
    additionalProperties: false,
  },
  execute: async (args, exec) => {
    const cwd = exec.agent?.session.header.cwd ?? process.cwd()
    let target: string
    if (typeof args.path === 'string' && args.path.trim() !== '') {
      target = isAbsolute(args.path) ? args.path : resolve(cwd, args.path)
    } else {
      target = join(cwd, `desktop-shot-${Date.now()}.png`)
    }
    return run('shot', target)
  },
})

// Arrow function on purpose: cordis 4 treats a prototype-bearing function
// declaration as a class constructor.
export const apply = (ctx: Context) => {
  const tools = [SCREEN_TOOL, OCR_TOOL, CURSOR_TOOL, CLICK_TOOL, TYPE_TOOL, PRESS_TOOL, DRAG_TOOL, SCREENSHOT_TOOL]
  for (const tool of tools) {
    ctx.effect(() => ctx.tools.register(tool), `dsh-desktop: ${tool.name}`)
  }
}
