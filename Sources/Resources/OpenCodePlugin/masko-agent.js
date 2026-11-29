// Masko Agent managed OpenCode plugin.
// Plugin version: 1.0.0
// Tested with OpenCode: 1.18.18

import { readFile } from "node:fs/promises"
import { homedir } from "node:os"
import { join } from "node:path"

const TESTED_OPENCODE_VERSION = "1.18.18"
const PLUGIN_VERSION = "1.0.0"

async function readTrimmed(path) {
  try {
    return (await readFile(path, "utf8")).trim()
  } catch {
    return ""
  }
}

async function bridgeConfiguration() {
  const token = process.env.MASKO_AGENT_API_TOKEN
    || await readTrimmed(join(homedir(), ".masko-agent", "http-api-token"))
  // No guessed port: while Masko is not running, another user's program
  // could be listening on it and would receive the token.
  const port = process.env.MASKO_AGENT_PORT
    || await readTrimmed(join(homedir(), ".masko-agent", "port"))
  const base = process.env.MASKO_AGENT_URL || (port ? `http://127.0.0.1:${port}` : "")
  return { baseURL: base.replace(/\/$/, ""), token }
}

async function post(path, payload, timeoutMs) {
  const { baseURL, token } = await bridgeConfiguration()
  if (!token) throw new Error("Masko Agent token is unavailable")
  if (!baseURL) throw new Error("Masko Agent is not running")
  const controller = new AbortController()
  const timeout = setTimeout(() => controller.abort(), timeoutMs)
  try {
    return await fetch(`${baseURL}${path}`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(payload),
      signal: controller.signal,
    })
  } finally {
    clearTimeout(timeout)
  }
}

function eventPayload(event, directory, runtimeVersion) {
  const properties = event?.properties || {}
  const info = properties.info || {}
  const part = properties.part || {}
  return {
    event: event?.type,
    session_id: properties.sessionID || properties.sessionId || info.sessionID || info.id || part.sessionID,
    cwd: info.directory || directory,
    status: properties.status?.type || properties.status,
    version: runtimeVersion,
    model: info.modelID || info.model?.modelID,
    tool_name: properties.tool || part.tool,
    tool_input: properties.input || part.state?.input,
    tool_response: properties.output || part.state?.output,
    tool_use_id: properties.callID || part.callID || properties.id,
    message: properties.error?.message || info.error?.message,
    reason: properties.error?.name || info.error?.name,
    shell_pid: process.ppid,
    payload: properties,
    plugin_version: PLUGIN_VERSION,
  }
}

async function emitEvent(event, directory, runtimeVersion) {
  try {
    await post("/v1/opencode/events", eventPayload(event, directory, runtimeVersion), 1500)
  } catch {
    // Masko is optional. Never prevent OpenCode from continuing.
  }
}

async function replyWithTestedTransport(client, kind, requestID, body) {
  const transport = client?._client
  if (!transport || typeof transport.post !== "function") {
    throw new Error("Unsupported OpenCode plugin transport")
  }
  return transport.post({
    url: `/${kind}/{requestID}/reply`,
    path: { requestID },
    body,
  })
}

async function rejectQuestionWithTestedTransport(client, requestID) {
  const transport = client?._client
  if (!transport || typeof transport.post !== "function") {
    throw new Error("Unsupported OpenCode plugin transport")
  }
  return transport.post({
    url: `/question/{requestID}/reject`,
    path: { requestID },
  })
}

async function sessionVersion(client, sessionID, directory) {
  if (!sessionID || typeof client?.session?.get !== "function") return ""
  try {
    const response = await client.session.get({
      path: { id: sessionID },
      query: { directory },
    })
    const session = response?.data || response
    return typeof session?.version === "string" ? session.version : ""
  } catch {
    return ""
  }
}

async function bridgeInteraction(event, directory, runtimeVersion, client) {
  const properties = event?.properties || {}
  const requestID = properties.id
  if (!requestID) return
  const sessionID = properties.sessionID || properties.sessionId
  const resolvedVersion = runtimeVersion
    || await sessionVersion(client, sessionID, directory)
  if (resolvedVersion !== TESTED_OPENCODE_VERSION) return
  const kind = event.type === "question.asked" ? "question" : "permission"
  const payload = {
    kind,
    request_id: requestID,
    session_id: sessionID,
    cwd: directory,
    version: resolvedVersion,
    questions: properties.questions || [],
    permission: properties.permission,
    patterns: properties.patterns || [],
    metadata: properties.metadata || {},
    always: properties.always || [],
    shell_pid: process.ppid,
  }

  try {
    const response = await post("/v1/opencode/interactions", payload, 10 * 60 * 1000)
    if (!response.ok) return
    const result = await response.json()
    if (kind === "question") {
      if (result.status === "answered" && Array.isArray(result.answers)) {
        await replyWithTestedTransport(client, "question", requestID, { answers: result.answers })
      } else if (result.status === "dismissed") {
        await rejectQuestionWithTestedTransport(client, requestID)
      }
    } else if (result.status === "answered" && ["once", "always", "reject"].includes(result.reply)) {
      await replyWithTestedTransport(client, "permission", requestID, { reply: result.reply })
    }
  } catch {
    // Leave the native OpenCode prompt available when Masko cannot answer.
  }
}

export const MaskoAgent = async ({ client, directory }) => {
  let runtimeVersion = ""
  return {
    event: async ({ event }) => {
      const info = event?.properties?.info || {}
      if (event?.type === "session.created" && typeof info.version === "string") {
        runtimeVersion = info.version
      }
      await emitEvent(event, directory, runtimeVersion)
      if (event?.type === "question.asked" || event?.type === "permission.asked") {
        await bridgeInteraction(event, directory, runtimeVersion, client)
      }
    },
    "chat.message": async (input) => {
      await emitEvent({ type: "chat.message", properties: input }, directory, runtimeVersion)
    },
    "tool.execute.before": async (input, output) => {
      await emitEvent({
        type: "tool.execute.before",
        properties: { ...input, input: output?.args },
      }, directory, runtimeVersion)
    },
    "tool.execute.after": async (input, output) => {
      await emitEvent({
        type: "tool.execute.after",
        properties: { ...input, output },
      }, directory, runtimeVersion)
    },
  }
}
