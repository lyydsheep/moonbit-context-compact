/**
 * Thin pi-coding-agent (v1.10+) extension bridging the 3 lifecycle hooks to
 * the compiled MoonBit native `compact serve` binary over stdio JSON-lines.
 *
 * All compaction policy, pin guardrails, artifact ledger tracking, and
 * structured summarization stay 100% inside the MoonBit engine.
 */

import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createInterface } from "node:readline";
import path from "node:path";

// Lightweight JSON Schema helpers compatible with TypeBox / AJV validators.
const strProp = (description: string) => ({ type: "string", description });
const intProp = (description: string) => ({ type: "integer", description });

interface CompactBridgeResponse {
  ok: boolean;
  op: string;
  error?: string;
  view?: {
    messages: Array<{ section: string; turn_id?: number; role: string; content: string }>;
    estimated_tokens: number;
    prefix_hash: string;
    zone: string;
  };
  outcome?: {
    ok: boolean;
    status: string;
    message: string;
    tokens_saved: number;
    content?: string;
  };
  rendered?: string;
  summary?: Record<string, unknown>;
}

/**
 * Persistent stdio JSON-lines client for the MoonBit `compact serve` binary.
 */
export class MoonBitCompactBridge {
  private proc: ChildProcessWithoutNullStreams;
  private pending: Array<(line: string) => void> = [];

  constructor(binaryPath: string, args: string[] = ["serve"]) {
    this.proc = spawn(binaryPath, args, { stdio: ["pipe", "pipe", "inherit"] });
    const rl = createInterface({ input: this.proc.stdout });
    rl.on("line", (line) => {
      const resolve = this.pending.shift();
      if (resolve) resolve(line);
    });
  }

  async call(payload: Record<string, unknown>): Promise<CompactBridgeResponse> {
    const raw = await new Promise<string>((resolve, reject) => {
      this.pending.push(resolve);
      this.proc.stdin.write(JSON.stringify(payload) + "\n", (err) => {
        if (err) reject(err);
      });
    });
    return JSON.parse(raw) as CompactBridgeResponse;
  }

  close(): void {
    this.proc.stdin.end();
    this.proc.kill();
  }
}

function extractText(content: unknown): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content
    .filter((b): b is { type: string; text?: string } => !!b && typeof b === "object")
    .filter((b) => b.type === "text" && typeof b.text === "string")
    .map((b) => b.text!)
    .join("\n");
}

function toMoonBitTurn(msg: any, id: number): Record<string, unknown> | null {
  if (!msg || typeof msg !== "object") return null;
  if (msg.role === "user") {
    return { id, role: "User", content: extractText(msg.content), tool_calls: [], tool_results: [] };
  }
  if (msg.role === "assistant") {
    const toolCalls = Array.isArray(msg.content)
      ? msg.content
          .filter((b: any) => b?.type === "toolCall")
          .map((b: any) => ({
            id: String(b.id ?? `call_${id}`),
            name: String(b.name ?? ""),
            arguments: typeof b.arguments === "string" ? b.arguments : JSON.stringify(b.arguments ?? {}),
          }))
      : [];
    return {
      id,
      role: "Assistant",
      content: extractText(msg.content),
      tool_calls: toolCalls,
      tool_results: [],
    };
  }
  if (msg.role === "toolResult") {
    return {
      id,
      role: "Tool",
      content: "",
      tool_calls: [],
      tool_results: [
        {
          call_id: String(msg.toolCallId ?? `res_${id}`),
          tool_name: String(msg.toolName ?? "tool"),
          content: extractText(msg.content),
          is_error: Boolean(msg.isError),
        },
      ],
    };
  }
  return null;
}

export default function contextCompactExtension(pi: any) {
  const binary =
    process.env.MOONBIT_COMPACT_BIN ||
    path.resolve(process.cwd(), "_build/native/release/build/cmd/compact/compact.exe");
  const maxTokens = Number(process.env.MOONBIT_COMPACT_MAX_TOKENS || "32000");

  const bridge = new MoonBitCompactBridge(binary, ["serve"]);
  let initialized = false;
  let syncedMessageCount = 0;
  let pinSeq = 1;

  async function ensureInit() {
    if (initialized) return;
    await bridge.call({ op: "init", system_prompt: "", max_tokens: maxTokens });
    initialized = true;
  }

  async function syncMessages(messages: any[]) {
    await ensureInit();
    for (let i = syncedMessageCount; i < messages.length; i++) {
      const turn = toMoonBitTurn(messages[i], i + 1);
      if (turn) {
        await bridge.call({ op: "append_turn", turn });
      }
    }
    syncedMessageCount = messages.length;
  }

  // Hook 1: Pre-send context projection (`pi.on("context")`)
  // Injects pinned constraints, deterministic ArtifactLedger, folded blocks, and Yellow budget hint.
  pi.on("context", async (event: { messages: any[] }) => {
    await syncMessages(event.messages);
    await bridge.call({ op: "enforce_guardrails" });
    const resp = await bridge.call({ op: "build_context" });
    if (!resp.ok || !resp.view) return {};

    const overlayBlocks = resp.view.messages
      .filter((m) => ["pinned", "artifact_ledger", "folded_branch", "budget_hint"].includes(m.section))
      .map((m) => m.content);

    if (overlayBlocks.length === 0) return {};

    // Prepend deterministic state summary without destroying Pi's underlying session JSONL.
    const stateNote = {
      role: "user",
      content: [{ type: "text", text: overlayBlocks.join("\n\n") }],
      timestamp: Date.now(),
    };
    return { messages: [stateNote, ...event.messages] };
  });

  // Hook 2: Register the 3 model-callable compaction tools (`pi.registerTool`)
  pi.registerTool({
    name: "fold_branch",
    label: "Fold Branch",
    description: "Fold a completed or dead-end exploration turn range into a concise verified conclusion.",
    promptSnippet: "Fold finished exploration branches to keep context focused.",
    parameters: {
      type: "object",
      properties: {
        from_turn: intProp("Inclusive start turn id"),
        to_turn: intProp("Inclusive end turn id"),
        conclusion: strProp("Verified conclusion replacing the folded turns"),
      },
      required: ["from_turn", "to_turn", "conclusion"],
    },
    async execute(toolCallId: string, params: Record<string, unknown>) {
      await ensureInit();
      const resp = await bridge.call({
        op: "tool_call",
        call: { id: toolCallId, name: "fold_branch", arguments: JSON.stringify(params) },
      });
      const text = resp.outcome?.message ?? resp.error ?? "fold_branch failed";
      return { content: [{ type: "text", text }] };
    },
  });

  pi.registerTool({
    name: "compress_checkpoint",
    label: "Compress Checkpoint",
    description: "Create a structured milestone checkpoint separating verified facts from open hypotheses.",
    promptSnippet: "Create structured context checkpoints after milestones.",
    parameters: {
      type: "object",
      properties: {
        goal: strProp("Current overarching task goal"),
        verified_facts: { type: "array", items: { type: "string" } },
        open_hypotheses: { type: "array", items: { type: "string" } },
        next_step: strProp("Immediate next action"),
      },
      required: ["goal", "verified_facts", "next_step"],
    },
    async execute(toolCallId: string, params: Record<string, unknown>) {
      await ensureInit();
      const resp = await bridge.call({
        op: "tool_call",
        call: { id: toolCallId, name: "compress_checkpoint", arguments: JSON.stringify(params) },
      });
      const text = resp.outcome?.message ?? resp.error ?? "compress_checkpoint failed";
      return { content: [{ type: "text", text }] };
    },
  });

  pi.registerTool({
    name: "read_offloaded",
    label: "Read Offloaded",
    description: "Losslessly read back a slice of an offloaded large tool output by ref_id.",
    promptSnippet: "Retrieve exact slices of offloaded large tool outputs when needed.",
    parameters: {
      type: "object",
      properties: {
        ref_id: strProp("Offloaded reference id, e.g. obs_t3_c1"),
        offset: intProp("Character offset (default 0)"),
        limit: intProp("Max characters to read (default 2000)"),
      },
      required: ["ref_id"],
    },
    async execute(toolCallId: string, params: Record<string, unknown>) {
      await ensureInit();
      const resp = await bridge.call({
        op: "tool_call",
        call: { id: toolCallId, name: "read_offloaded", arguments: JSON.stringify(params) },
      });
      const text = resp.outcome?.content ?? resp.outcome?.message ?? resp.error ?? "not found";
      return { content: [{ type: "text", text }] };
    },
  });

  // Hook 3: Intercept Pi's default compaction (`pi.on("session_before_compact")`)
  // Replaces free-text summary with Pinned Constraints + ArtifactLedger + Structured Summary.
  pi.on("session_before_compact", async (event: any) => {
    await ensureInit();
    const toSummarize = event?.preparation?.messagesToSummarize ?? [];
    await syncMessages(toSummarize);
    const resp = await bridge.call({ op: "before_compact" });
    if (!resp.ok || !resp.rendered) return {};

    return {
      compaction: {
        summary: resp.rendered,
        firstKeptEntryId: event.preparation.firstKeptEntryId,
        tokensBefore: event.preparation.tokensBefore,
        details: { source: "moonbit-context-compact", structured: resp.summary },
      },
    };
  });

  // Optional convenience command: `/pin <constraint text>`
  if (typeof pi.registerCommand === "function") {
    pi.registerCommand("pin", {
      description: "Pin a standing constraint into the MoonBit compaction engine",
      async handler(args: string) {
        const text = (args || "").trim();
        if (!text) return;
        await ensureInit();
        await bridge.call({
          op: "pin_constraint",
          constraint: {
            id: `pin_${pinSeq++}`,
            kind: "Prohibition",
            priority: 100,
            text,
            added_at_turn: syncedMessageCount,
            status: "Active",
          },
        });
      },
    });
  }

  pi.on("session_shutdown", () => {
    bridge.close();
  });
}
