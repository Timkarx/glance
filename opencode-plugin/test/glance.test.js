import test from "node:test"
import assert from "node:assert/strict"
import plugin, { resolveTarget, permissions, validPermissions } from "../index.js"
import { makeHandler } from "../bridge.js"
import { mkdtemp, mkdir, writeFile, rm, realpath } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"

test("targets are canonical, bounded repository files", async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), "glance-test-")))
  try {
    await mkdir(join(root, "src"))
    await writeFile(join(root, "src", "symbol.js"), "function example() {}\n")
    const target = await resolveTarget(root, { path: "src/symbol.js", startLine: 1, startCharacter: 9 })
    assert.equal(target.name, "")
    assert.equal(target.line, 1)
    await assert.rejects(resolveTarget(root, { path: "../outside.js", startLine: 1 }), /ENOENT|outside/)
    await assert.rejects(resolveTarget(root, { path: "/etc/passwd", startLine: 1 }), /repository file/)
    await writeFile(join(root, ".env"), "secret=1")
    await assert.rejects(resolveTarget(root, { path: ".env", startLine: 1 }), /Environment/)
    await assert.rejects(resolveTarget(root, { path: "src/symbol.js", startLine: 99 }), /location/)
  } finally {
    await rm(root, { recursive: true, force: true })
  }
})

test("only the exact restrictive ruleset may be reattached", () => {
  assert(validPermissions(permissions))
  assert(!validPermissions([{ action: "*", resource: "*", effect: "allow" }]))
  assert(!validPermissions([...permissions].reverse()))
})

test("bridge dispatches concurrent request IDs and cancellation", async () => {
  const messages = []
  const pending = {}
  const handle = makeHandler(async (method, input, directory, signal) => {
    pending[input.key] = { signal, resolve: null }
    return new Promise((resolve) => { pending[input.key].resolve = () => resolve({ method, directory }) })
  }, (message) => messages.push(message))
  const first = handle({ id: 1, method: "status", directory: "/repo", input: { key: "a" } })
  const second = handle({ id: 2, method: "status", directory: "/repo", input: { key: "b" } })
  await handle({ method: "cancel", input: { id: 1 } })
  assert(pending.a.signal.aborted)
  pending.b.resolve()
  pending.a.resolve()
  await Promise.all([first, second])
  assert.deepEqual(messages.map((message) => message.id), [2, 1])
  await handle({ id: 3, method: "unknown", directory: "/repo" })
  assert.match(messages[2].error, /Invalid/)
})

test("plugin owns session policy, context and trace workflow", async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), "glance-plugin-")))
  try {
    await writeFile(join(root, "handler.js"), "function run() {}\n")
    const entries = new Map()
    const messages = []
    const sessions = new Map()
    let handlers, lastPrompt, archive
    const ctx = {
      location: { directory: root },
      storage: {
        get: async (key) => entries.get(key),
        set: async (key, value) => { entries.set(key, value) },
        remove: async (key) => { entries.delete(key) },
        scan: async ({ prefix }) => ({
          entries: [...entries].filter(([key]) => key.startsWith(prefix))
            .map(([key, value]) => ({ key, value })),
        }),
      },
      rpc: { register: async (_, methods) => { handlers = methods } },
      session: {
        create: async (input) => {
          const session = { id: "ses_test", title: input.title,
            location: input.location, permissions: input.permissions, metadata: input.metadata }
          sessions.set(session.id, session)
          return session
        },
        get: async ({ sessionID }) => sessions.get(sessionID),
        update: async (input) => { archive = input.archived },
        instructions: { entry: { put: async () => {} } },
        prompt: async (input) => {
          lastPrompt = input
          messages.push({ id: "msg_user", type: "user", text: input.text, time: { created: 1 } })
          messages.push({ type: "assistant", content: [{ type: "text", text: JSON.stringify({
            title: "run path", nodes: [{ id: "run", path: "handler.js",
              line: 1, character: 9, name: "run" }], edges: [],
          }) }], time: { created: 2, completed: 3 } })
          return { id: "msg_user", time: { created: 1 } }
        },
        wait: async () => {},
        context: async () => messages,
      },
    }
    await plugin.setup(ctx)
    const created = await handlers.sessionsCreate({})
    assert.equal(created.sessionID, "ses_test")
    assert.equal(archive, true)
    assert(validPermissions(sessions.get(created.sessionID).permissions))
    assert.equal((await handlers.sessionsList({})).sessions.length, 1)
    const graph = await handlers.trace({ sessionID: created.sessionID, question: "Follow run",
      target: { path: "handler.js", startLine: 1, startCharacter: 9 } }, {})
    assert.equal(graph.nodes[0].name, "run")
    assert.equal(lastPrompt.files[0].uri, new URL(`file://${root}/handler.js`).href)
    assert(!lastPrompt.text.includes("function run() {}"))
    assert.equal((await handlers.sessionsHistory({ sessionID: created.sessionID })).messages.length, 2)
    await assert.rejects(handlers.sessionsAttach({ sessionID: "ses_other" }))
    const second = await realpath(await mkdtemp(join(tmpdir(), "glance-other-")))
    try {
      let otherHandlers
      await plugin.setup({ ...ctx, location: { directory: second },
        rpc: { register: async (_, methods) => { otherHandlers = methods } } })
      assert.equal((await otherHandlers.sessionsList({})).sessions.length, 0)
      await assert.rejects(otherHandlers.sessionsAttach({ sessionID: created.sessionID }),
        /different repository/)
    } finally { await rm(second, { recursive: true, force: true }) }
  } finally {
    await rm(root, { recursive: true, force: true })
  }
})
