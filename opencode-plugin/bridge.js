import { Service } from "@opencode/client/service"
import { OpenCode } from "@opencode/client"
import { Glance } from "./rpc.js"
import { createInterface } from "node:readline"
import { fileURLToPath } from "node:url"

const methods = new Set(Object.keys(Glance.methods))
let client

async function invoke(method, input, directory, signal) {
  if (!client) {
    const endpoint = await Service.ensure()
    client = OpenCode.make({ baseUrl: endpoint.url, headers: Service.headers(endpoint) })
  }
  try {
    const result = await client.rpc(Glance)[method](input, { location: { directory }, signal })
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
      const output = await call(method, input || {}, directory, controller.signal)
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
