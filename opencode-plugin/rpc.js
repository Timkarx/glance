import { Rpc } from "@opencode/plugin/rpc"

const target = {
  type: "object",
  properties: {
    path: { type: "string" },
    startLine: { type: "integer", minimum: 1 },
    startCharacter: { type: "integer", minimum: 0 },
    endLine: { type: "integer", minimum: 1 },
    endCharacter: { type: "integer", minimum: 0 },
    name: { type: "string" },
    snapshot: { type: "string", maxLength: 12000 },
  },
  required: ["path", "startLine", "startCharacter"],
  additionalProperties: false,
}

const session = { type: "object", properties: { sessionID: { type: "string" } },
  required: ["sessionID"], additionalProperties: false }
const output = { type: "object", additionalProperties: true }
const withTarget = {
  type: "object",
  properties: { sessionID: { type: "string" }, target },
  required: ["sessionID", "target"], additionalProperties: false,
}
const withQuestion = {
  type: "object",
  properties: { ...withTarget.properties, question: { type: "string", minLength: 1, maxLength: 2000 } },
  required: ["sessionID", "target", "question"], additionalProperties: false,
}
const question = {
  type: "object",
  properties: { sessionID: { type: "string" }, question: { type: "string", minLength: 1, maxLength: 2000 } },
  required: ["sessionID", "question"], additionalProperties: false,
}

export const Glance = Rpc.define({
  id: "glance",
  events: {},
  methods: {
    status: { input: { type: "object", additionalProperties: false }, output },
    sessionsList: { input: { type: "object", additionalProperties: false }, output },
    sessionsCreate: {
      input: { type: "object", properties: {
        title: { type: "string", maxLength: 100 },
        model: { type: "string" },
      }, additionalProperties: false },
      output,
    },
    sessionsAttach: { input: session, output },
    sessionsForget: { input: session, output },
    sessionsDelete: { input: session, output },
    sessionsHistory: { input: session, output },
    ask: { input: withQuestion, output },
    summarize: { input: withTarget, output },
    askProject: { input: question, output },
  },
})
