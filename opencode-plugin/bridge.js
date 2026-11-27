import { Service } from "@opencode/client/service"
import { OpenCode } from "@opencode/client"
import { Glance } from "./rpc.js"
import { completedViews } from "./views.js"
import { createInterface } from "node:readline"
import { fileURLToPath } from "node:url"

const methods = new Set(Object.keys(Glance.methods))
let client
const streamed = new Set(["ask", "summarize", "askProject"])
const eventTypes = ["session.text.started", "session.text.delta", "session.text.ended",
  "session.reasoning.started", "session.reasoning.delta", "session.reasoning.ended",
  "session.tool.input.started", "session.tool.called", "session.tool.success",
  "session.tool.failed", "session.retry.scheduled"]

function historyText(text) {
  try {
    const data = JSON.parse(text.trim().replace(/^```(?:json)?\s*\n?/, "").replace(/\n?```\s*$/, ""))
    if (typeof data.answer === "string") return data.answer
    if (Array.isArray(data.nodes) && Array.isArray(data.edges)) {
      return "Call trace: " + (typeof data.title === "string" ? data.title : "Call trace")
    }
  } catch { /* Plain Markdown is already displayable. */ }
  return text
}

export async function loadHistory(source, sessionID, signal) {
  const messages = []
  let cursor
  do {
    const page = await source.message.list({ sessionID, limit: 100,
      ...(cursor ? { cursor } : { order: "asc" }) }, { signal })
    for (const item of page.data) {
      if (item.type === "user") {
        const question = item.metadata?.glanceQuestion
        messages.push({ role: "user", text: item.text || "", scope: item.metadata?.glanceScope,
          question: typeof question === "string" ? question : undefined })
      } else if (item.type === "assistant") {
        messages.push({ role: "assistant", views: completedViews([item]), text: historyText(
          (item.content || []).filter((part) => part.type === "text")
            .map((part) => part.text).join("\n"),
        ) })
      }
    }
    const next = page.cursor?.next
    if (next && next === cursor) throw new Error("OpenCode repeated a session history cursor")
    cursor = next
  } while (cursor)
  return { messages }
}

export function watchProgress(source, sessionID, directory, send, signal) {
  const iterator = source.event.subscribe({ types: eventTypes })[Symbol.asyncIterator]()
  let active = true
  let text = "", reasoning = "", status = "Generating…", messageID
  const steps = []
  const part = (kind, data) => {
    const key = `${data.assistantMessageID}:${data.ordinal}:${kind}`
    let item = steps.find((entry) => entry.key === key)
    if (!item) {
      item = { key, kind, text: "" }
      steps.push(item)
      if (steps.length > 20) steps.shift()
    }
    return item
  }
  const tool = (data) => {
    const key = `tool:${data.assistantMessageID}:${data.id}`
    let item = steps.find((entry) => entry.key === key)
    if (!item) {
      item = { key, kind: "tool", text: "Repository tool" }
      steps.push(item)
      if (steps.length > 20) steps.shift()
    }
    return item
  }
  let timer
  let ready
  const connected = new Promise((resolve) => { ready = resolve })
  let readyTimeout
  const flush = () => {
    timer = undefined
    if (active && !signal.aborted) send({
      text, reasoning, status,
      steps: steps.map(({ kind, text: content }) => ({ kind, text: content })),
    })
  }
  const update = () => {
    if (!timer) timer = setTimeout(flush, 80)
  }
  const run = (async () => {
    try {
      for (;;) {
        const { value: event, done } = await iterator.next()
        ready()
        if (done || !active || signal.aborted) break
        if ((event.location?.directory && event.location.directory !== directory)
            || event.data?.sessionID !== sessionID) continue
        const data = event.data
        switch (event.type) {
          case "session.text.started":
          case "session.reasoning.started":
            if (messageID !== data.assistantMessageID) {
              messageID = data.assistantMessageID
              text = ""
              reasoning = ""
            }
            part(event.type === "session.text.started" ? "text" : "reasoning", data)
            update()
            break
          case "session.text.delta":
            if (messageID !== data.assistantMessageID) text = ""
            messageID = data.assistantMessageID
            text += data.delta
            {
              const item = part("text", data)
              item.text = (item.text + data.delta).slice(-4000)
            }
            status = "Writing answer…"
            update()
            break
          case "session.text.ended":
            messageID = data.assistantMessageID
            text = data.text
            part("text", data).text = data.text.slice(-4000)
            status = "Finishing…"
            update()
            break
          case "session.reasoning.delta":
            if (messageID !== data.assistantMessageID) reasoning = ""
            messageID = data.assistantMessageID
            reasoning = (reasoning + data.delta).slice(-12000)
            {
              const item = part("reasoning", data)
              item.text = (item.text + data.delta).slice(-4000)
            }
            status = "Reasoning…"
            update()
            break
          case "session.reasoning.ended":
            messageID = data.assistantMessageID
            reasoning = data.text.slice(-12000)
            part("reasoning", data).text = data.text.slice(-4000)
            update()
            break
          case "session.tool.input.started":
            status = "Using " + data.name + "…"
            tool(data).text = data.name
            update()
            break
          case "session.tool.called":
            tool(data).text += Object.entries(data.input || {})
              .filter(([key, value]) => ["path", "filePath", "pattern", "query"].includes(key)
                && typeof value === "string")
              .map(([, value]) => ` · ${value.slice(0, 160)}`).join("")
            status = tool(data).text + "…"
            update()
            break
          case "session.tool.success":
            tool(data).text = (tool(data).text + (data.content || [])
              .filter((item) => item.type === "text" && typeof item.text === "string")
              .map((item) => "\n" + item.text.slice(0, 1200)).join("")).slice(0, 2000)
            status = "Generating…"
            update()
            break
          case "session.tool.failed":
            status = "Tool failed; continuing…"
            update()
            break
          case "session.retry.scheduled":
            status = "Retrying…"
            update()
            break
        }
      }
    } catch {
      ready() // Streaming is best-effort; the RPC still returns the final result.
    }
  })()
  return {
    ready: Promise.race([connected, new Promise((resolve) => {
      readyTimeout = setTimeout(resolve, 1500)
    })]).finally(() => clearTimeout(readyTimeout)),
    close() {
      active = false
      clearTimeout(timer)
      void iterator.return?.().catch(() => {})
      void run.catch(() => {})
    },
  }
}

async function invoke(method, input, directory, signal, progress = () => {}) {
  if (!client) {
    const endpoint = await Service.ensure()
    client = OpenCode.make({ baseUrl: endpoint.url, headers: Service.headers(endpoint) })
  }
  const watcher = streamed.has(method) && input.sessionID
    ? watchProgress(client, input.sessionID, directory, progress, signal) : null
  try {
    if (watcher) await watcher.ready
    const result = await client.rpc(Glance)[method](input, { location: { directory }, signal })
    if (method === "sessionsHistory") {
      if (result.authorized !== true) throw new Error("Glance session history was not authorized")
      return await loadHistory(client, input.sessionID, signal)
    }
    if (method === "sessionsCreate") {
      const sessionID = result.sessionID
      const info = await client.session.get({ sessionID }, { signal })
      if (info.location.directory !== directory || info.metadata?.glance !== true) {
        throw new Error("New Glance session failed its repository check")
      }
      if (!info.time.archived) await client.session.update({ sessionID, archived: true }, { signal })
      const archived = await client.session.get({ sessionID }, { signal })
      if (!archived.time.archived) throw new Error("OpenCode did not archive the new Glance session")
    }
    return result
  } catch (error) {
    client = null // A subsequent request rediscovers a restarted service.
    throw error
  } finally {
    watcher?.close()
  }
}

export function makeHandler(call, send) {
  const pending = new Map()
  return async function handle(message) {
    const { id, method, input, directory } = message || {}
    if (method === "cancel") {
      pending.get(input?.id)?.abort()
      return
    }
    if (!Number.isInteger(id) || typeof directory !== "string" || !directory.startsWith("/")
        || !methods.has(method)) {
      send({ id, error: "Invalid Glance bridge request" })
      return
    }
    const controller = new AbortController()
    pending.set(id, controller)
    try {
      const output = await call(method, input || {}, directory, controller.signal,
        (progress) => { if (!controller.signal.aborted) send({ id, progress }) })
      send({ id, output })
    } catch (error) {
      const message = error instanceof Error ? error.message : error
      send({ id, error: typeof message === "string" ? message : JSON.stringify(message) })
    } finally {
      pending.delete(id)
    }
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const send = (value) => process.stdout.write(JSON.stringify(value) + "\n")
  const handle = makeHandler(invoke, send)
  const reader = createInterface({ input: process.stdin, crlfDelay: Infinity })
  reader.on("line", (line) => {
    if (line.length > 128000) return send({ error: "Glance request exceeds size limit" })
    try { void handle(JSON.parse(line)) }
    catch (error) { send({ error: "Invalid Glance request JSON" }) }
  })
}
