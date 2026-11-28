import test from "node:test"
import assert from "node:assert/strict"
import plugin, { resolveTarget, permissions, validPermissions } from "../index.js"
import { loadHistory, makeHandler, watchProgress } from "../bridge.js"
import { completedViews } from "../views.js"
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
  const handle = makeHandler(async (method, input, directory, signal, progress) => {
    pending[input.key] = { signal, progress, resolve: null }
    return new Promise((resolve) => { pending[input.key].resolve = () => resolve({ method, directory }) })
  }, (message) => messages.push(message))
  const first = handle({ id: 1, method: "status", directory: "/repo", input: { key: "a" } })
  const second = handle({ id: 2, method: "status", directory: "/repo", input: { key: "b" } })
  await handle({ method: "cancel", input: { id: 1 } })
  assert(pending.a.signal.aborted)
  pending.a.progress({ status: "late" })
  pending.b.resolve()
  pending.a.resolve()
  await Promise.all([first, second])
  assert.deepEqual(messages.map((message) => message.id), [2, 1])
  await handle({ id: 3, method: "unknown", directory: "/repo" })
  assert.match(messages[2].error, /Invalid/)
})

test("bridge forwards progress under the matching request ID", async () => {
  const messages = []
  const handle = makeHandler(async (_, __, ___, ____, progress) => {
    progress({ status: "Reading files", text: "", reasoning: "" })
    return { text: "Final" }
  }, (message) => messages.push(message))
  await handle({ id: 8, method: "ask", directory: "/repo", input: {} })
  assert.deepEqual(messages, [
    { id: 8, progress: { status: "Reading files", text: "", reasoning: "" } },
    { id: 8, output: { text: "Final" } },
  ])
})

test("event watcher filters location and session, streams reasoning and stops on close", async () => {
  const received = []
  let push
  let ended = false
  const events = []
  const source = { event: { subscribe: ({ types }) => {
    assert(types.includes("session.text.delta"))
    return {
      [Symbol.asyncIterator]() { return this },
      next() {
        if (events.length) return Promise.resolve({ value: events.shift() })
        return new Promise((resolve) => { push = resolve })
      },
      return() {
        ended = true
        if (push) push({ done: true })
        return Promise.resolve({ done: true })
      },
    }
  } } }
  const emit = (type, directory = "/repo", sessionID = "ses_one", data = {}) => {
    const item = { type, ...(directory ? { location: { directory } } : {}),
      data: { sessionID, assistantMessageID: "msg_one", ...data } }
    if (push) { const next = push; push = null; next({ value: item }) }
    else events.push(item)
  }
  const watcher = watchProgress(source, "ses_one", "/repo", (value) => received.push(value),
    new AbortController().signal)
  emit("server.connected")
  await watcher.ready
  emit("session.text.delta", "/other", "ses_one", { delta: "wrong location" })
  emit("session.text.delta", "/repo", "ses_other", { delta: "wrong session" })
  emit("session.reasoning.delta", "/repo", "ses_one", { ordinal: 0, delta: "Model note" })
  emit("session.text.delta", "/repo", "ses_one", { ordinal: 1, delta: "Hello" })
  await new Promise((resolve) => setTimeout(resolve, 120))
  assert.deepEqual(received, [{ status: "Writing answer…", reasoning: "Model note", text: "Hello",
    steps: [{ kind: "reasoning", text: "Model note" }, { kind: "text", text: "Hello" }] }])
  emit("session.tool.input.started", null, "ses_one", { id: "tool_one", name: "read" })
  emit("session.tool.called", null, "ses_one", { id: "tool_one", input: { path: "src/file.lua" } })
  emit("session.tool.success", null, "ses_one", { id: "tool_one",
    content: [{ type: "text", text: "local answer = 42" }] })
  emit("session.text.started", null, "ses_one", { assistantMessageID: "msg_two", ordinal: 0 })
  const longReply = "Second turn " + "continued ".repeat(1400)
  emit("session.text.delta", null, "ses_one", { assistantMessageID: "msg_two", ordinal: 0,
    delta: longReply })
  await new Promise((resolve) => setTimeout(resolve, 120))
  assert.equal(received[1].text, longReply)
  assert.deepEqual(received[1].steps.map((step) => step.kind),
    ["reasoning", "text", "tool", "text"])
  assert.match(received[1].steps[2].text, /read · src\/file.lua\nlocal answer = 42/)
  watcher.close()
  assert(ended)
  emit("session.text.delta", "/repo", "ses_one", { delta: "late" })
  assert.equal(received.length, 2)
})

test("history uses all paginated messages, including turns before compaction", async () => {
  const items = []
  for (let i = 0; i < 45; i++) {
    items.push({ type: "user", text: `Question ${i}` })
    items.push({ type: "assistant", content: [{ type: "text", text: `Answer ${i}` }] })
  }
  items.push({ type: "compaction" }, { type: "user", text: "Question: why?\n\nSelected source at file:1",
    metadata: { glanceQuestion: "Question: why?" } })
  items.push({ type: "assistant", content: [{ type: "text",
    text: JSON.stringify({ answer: "**Markdown**", files: [] }) }] })
  const queries = []
  const source = { message: { list: async (input) => {
    queries.push(input)
    const offset = input.cursor ? Number(input.cursor) : 0
    return { data: items.slice(offset, offset + 30),
      cursor: { next: offset + 30 < items.length ? String(offset + 30) : null } }
  } } }
  const history = await loadHistory(source, "ses_test")
  assert.equal(history.messages.length, 92)
  assert.equal(history.messages[0].text, "Question 0")
  assert.equal(history.messages.at(-2).question, "Question: why?")
  assert.equal(history.messages.at(-1).text, "**Markdown**")
  assert.equal(queries[0].order, "asc")
  assert(queries.slice(1).every((query) => query.cursor && query.order === undefined))
})

test("plugin owns session policy, context and scoped chat workflow", async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), "glance-plugin-")))
  try {
    await writeFile(join(root, "handler.js"), "function run() {}\n")
    const entries = new Map()
    const messages = []
    const sessions = new Map()
    let handlers, lastPrompt, archive
    const tools = new Map()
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
      tool: { transform: async (register) => register({ add(tool) { tools.set(tool.name, tool) } }) },
      session: {
        hook: async () => {},
        create: async (input) => {
          const session = { id: "ses_test", title: input.title,
            location: input.location, permissions: input.permissions, metadata: input.metadata }
          sessions.set(session.id, session)
          return session
        },
        get: async ({ sessionID }) => sessions.get(sessionID),
        remove: async ({ sessionID }) => { sessions.delete(sessionID) },
        update: async (input) => { archive = input.archived },
        instructions: { entry: { put: async () => {} } },
        prompt: async (input) => {
          lastPrompt = input
          sessions.get(input.sessionID).title = "Trace the run path"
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
    const context = { sessionID: created.sessionID }
    const location = { path: "handler.js", line: 1, character: 9 }
    const operation = { symbol: "run", label: "Entry", location: { path: "handler.js", startLine: 1, endLine: 1 } }
    const payloads = {
      locations: { locations: [operation] },
      walkthrough: { steps: [{ ...operation, environment: "Unknown" }] },
      call_tree: { direction: "callees", location },
      diagram: { nodes: [{ id: "a", label: "Entry", location }, { id: "b", label: "Output" }],
        edges: [{ from: "a", to: "b", label: "writes" }] },
      type_layout: { mode: "bytes", location },
    }
    for (const [kind, fields] of Object.entries(payloads)) {
      const input = { title: kind, ...fields }
      const name = `glance_show_${kind}`
      assert.match((await tools.get(name).execute(input, context)).content, /Accepted/)
      const message = { type: "assistant", content: [{ type: "tool", name, state: { status: "completed", input } },
        { type: "tool", name, state: { status: "error", input } }] }
      assert.deepEqual(completedViews([message]), [{ kind, data: input }])
    }
    await assert.rejects(tools.get("glance_show_diagram").execute({ ...payloads.diagram,
      edges: [{ from: "a", to: "missing", label: "invalid" }] }, context), /declared nodes/)
    await assert.rejects(tools.get("glance_show_locations").execute(payloads.locations,
      { sessionID: "ses_unknown" }), /not found/)
    await assert.rejects(tools.get("glance_show_locations").execute({ locations: [
      { ...operation, location: { path: "handler.js", startLine: 2, endLine: 1 } },
    ] }, context), /endLine/)
    assert.equal(created.sessionID, "ses_test")
    assert.equal(archive, true)
    assert.equal(sessions.get(created.sessionID).title, undefined)
    assert(validPermissions(sessions.get(created.sessionID).permissions))
    assert.equal((await handlers.sessionsList({})).sessions.length, 1)
    const answer = await handlers.ask({ sessionID: created.sessionID, question: "Follow run",
      target: { path: "handler.js", startLine: 1, startCharacter: 9 } }, {})
    assert.ok(answer.text)
    assert.equal(lastPrompt.metadata.glanceScope, "Ask about source · handler.js:1")
    assert.equal(lastPrompt.metadata.glanceQuestion, "Follow run")
    assert.match(lastPrompt.text, /^Follow run\n\nSelected symbol at handler\.js:1/)
    assert.equal((await handlers.sessionsList({})).sessions[0].title, "Trace the run path")
    assert.equal(lastPrompt.files[0].uri, new URL(`file://${root}/handler.js`).href)
    assert(!lastPrompt.text.includes("function run() {}"))
    await handlers.askProject({ sessionID: created.sessionID, question: "How is configuration loaded?" }, {})
    assert.equal(lastPrompt.text, "How is configuration loaded?")
    assert.equal(lastPrompt.files, undefined)
    assert.deepEqual(await handlers.sessionsHistory({ sessionID: created.sessionID }),
      { authorized: true })
    assert.deepEqual(await handlers.sessionsForget({ sessionID: created.sessionID }), { forgotten: true })
    assert.equal((await handlers.sessionsList({})).sessions.length, 0)
    await assert.rejects(handlers.sessionsAttach({ sessionID: "ses_other" }))
    assert(sessions.has(created.sessionID), "forget must leave the OpenCode session intact")
    await handlers.sessionsAttach({ sessionID: created.sessionID })
    await assert.rejects(handlers.sessionsDelete({ sessionID: "ses_other" }))
    const second = await realpath(await mkdtemp(join(tmpdir(), "glance-other-")))
    try {
      let otherHandlers
      await plugin.setup({ ...ctx, location: { directory: second },
        rpc: { register: async (_, methods) => { otherHandlers = methods } } })
      assert.equal((await otherHandlers.sessionsList({})).sessions.length, 0)
      await assert.rejects(otherHandlers.sessionsAttach({ sessionID: created.sessionID }),
        /different repository/)
      await assert.rejects(otherHandlers.sessionsDelete({ sessionID: created.sessionID }),
        /different repository/)
    } finally { await rm(second, { recursive: true, force: true }) }
    assert.deepEqual(await handlers.sessionsDelete({ sessionID: created.sessionID }), { deleted: true })
    assert(!sessions.has(created.sessionID))
    assert.equal((await handlers.sessionsList({})).sessions.length, 0)
  } finally {
    await rm(root, { recursive: true, force: true })
  }
})
