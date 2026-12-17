#!/usr/bin/env node
/**
 * QuotaPulse MCP Server for T3 Code (Zero-dependency Node.js stdio JSON-RPC)
 *
 * Exposes two tools for any T3 Code agent:
 *   1. quota_status      — Live or cached quota summary for AGY, Codex, OpenCode Go + T3 Code 7d telemetry
 *   2. quota_render_html — Generates a self-contained HTML dashboard snapshot (any of the 5 styles / 3 modes)
 *                          ready to render inside T3 Code via html_preview / html_render
 */

import { execFile } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const COLLECTOR = path.join(ROOT, "collector", "quota_collector.py");
const AGENT_HUB = path.join(ROOT, "collector", "agent_hub.py");
const TEMPLATE = path.join(ROOT, "ui", "dashboard.html");
const CACHE_DIR = path.join(os.homedir(), ".cache", "quotapulse");

function runAgentHub(ping = false) {
  return new Promise((resolve, reject) => {
    const args = ping ? [AGENT_HUB, "--scan", "--ping"] : [AGENT_HUB, "--scan"];
    execFile("/usr/bin/python3", args, { timeout: 10000, maxBuffer: 4 * 1024 * 1024 }, (err, stdout, stderr) => {
      if (err) return reject(new Error(stderr?.trim() || err.message));
      try {
        resolve(JSON.parse(stdout));
      } catch (e) {
        reject(new Error(`Invalid agent_hub JSON: ${e.message}`));
      }
    });
  });
}

function runCollector(live = false) {
  return new Promise((resolve, reject) => {
    const args = live ? [COLLECTOR] : [COLLECTOR, "--cached"];
    const env = {
      ...process.env,
      PATH: `${path.join(os.homedir(), ".local", "bin")}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${process.env.PATH || ""}`,
    };
    execFile("/usr/bin/python3", args, { env, timeout: 25000, maxBuffer: 4 * 1024 * 1024 }, (err, stdout, stderr) => {
      if (err) return reject(new Error(stderr?.trim() || err.message));
      try {
        resolve(JSON.parse(stdout));
      } catch (e) {
        reject(new Error(`Invalid collector JSON: ${e.message}`));
      }
    });
  });
}

function buildStandaloneHtml(snapshot, { metric = "remaining" } = {}) {
  let html = fs.readFileSync(TEMPLATE, "utf8");
  const inject = `<script>window.__INITIAL_QUOTA__ = ${JSON.stringify(snapshot)};</script>`;
  html = html.replace("<body>", `<body>\n${inject}`);
  if (metric === "used") {
    html = html.replace(`metric: "remaining",`, `metric: "used",`);
  }
  return html;
}

function compactSnapshot(snap) {
  const clone = JSON.parse(JSON.stringify(snap));
  if (clone.t3Summary && clone.t3Summary.heatmap) {
    // Keep aggregate heatmap stats, drop bulky 140-day array from text tool responses
    const { days, ...meta } = clone.t3Summary.heatmap;
    clone.t3Summary.heatmap = meta;
  }
  return clone;
}

function formatTextSummary(snap) {
  const lines = [`QuotaPulse 3.2 快照 (${snap.collectedAt})`];
  if (snap.recommendation?.headline) {
    const c = snap.recommendation.caution ? ` | ⚠ ${snap.recommendation.caution}` : "";
    lines.push(`★ ${snap.recommendation.headline}${c}`);
  }
  for (const p of snap.providers || []) {
    lines.push(`\n• ${p.name}${p.plan ? ` [${p.plan}]` : ""}${p.account ? ` (${p.account})` : ""}`);
    if (p.error) lines.push(`  ⚠ ${p.error}`);
    for (const w of p.windows || []) {
      const rem = w.remainingPercent != null ? `${w.remainingPercent.toFixed(1)}% 剩余` : "--";
      const used = w.usedPercent != null ? `${w.usedPercent.toFixed(1)}% 已用` : "--";
      const rst = w.resetsAt ? ` · 重置 ${w.resetsAt}` : "";
      lines.push(`  - ${w.label}: ${rem} (${used})${rst}`);
    }
    if (p.id === "codex" && p.extras?.resetCreditsCount > 0) {
      lines.push(`  - 免费重置次数: ${p.extras.resetCreditsCount} (最近过期: ${p.extras.nextResetCreditExpiresAt || "未知"})`);
    }
  }
  const t3 = snap.t3Summary;
  if (t3?.available) {
    const hm = t3.heatmap;
    const streak = hm ? ` | 活跃 ${hm.activeDays}天 · 连续 ${hm.currentStreak}天` : "";
    const m30 = t3.last30d ? ` | 30日 $${t3.last30d.costUsd.toFixed(0)}` : "";
    lines.push(`\n• T3 Code 本地统计: 今日 $${t3.today.costUsd.toFixed(2)} | 7日 $${t3.last7d.costUsd.toFixed(2)}${m30} | 7日缓存节省 $${t3.last7d.cacheSavingsUsd.toFixed(2)}${streak}`);
  }
  return lines.join("\n");
}

const TOOLS = [
  {
    name: "quota_status",
    description: "Fetch real-time quota, reset times, burn pace, and T3 Code usage stats for local Antigravity (AGY), Codex, and OpenCode Go accounts.",
    inputSchema: {
      type: "object",
      properties: {
        live: {
          type: "boolean",
          description: "Set true to force fresh live CLI fetch (~8-11s); false returns instant cache if present.",
          default: true,
        },
      },
    },
  },
  {
    name: "quota_render_html",
    description: "Generate a self-contained styled HTML quota dashboard snapshot (5 themes, 3 layout modes) written to disk for T3 Code html_preview / browser viewing.",
    inputSchema: {
      type: "object",
      properties: {
        theme: {
          type: "string",
          enum: ["t3-obsidian", "zen-paper", "frosted-glass", "braun-instrument", "cyber-terminal"],
          default: "t3-obsidian",
        },
        mode: {
          type: "string",
          enum: ["popover", "widget", "strip"],
          default: "popover",
        },
        metric: {
          type: "string",
          enum: ["remaining", "used"],
          default: "remaining",
        },
        live: { type: "boolean", default: false },
      },
    },
  },
  {
    name: "agent_configs",
    description: "Inspect sanitized local AI agent configurations (Codex, Claude Code, T3 Code, OpenCode, Antigravity), CC-Switch profiles, unified MCP servers, Skills counts, and local proxy tunnel status (never exposes secrets).",
    inputSchema: {
      type: "object",
      properties: {
        ping: {
          type: "boolean",
          description: "If true, also TCP-probe remote endpoints for latency.",
          default: false,
        },
      },
    },
  },
];

process.stdout.on("error", (err) => {
  if (err && err.code === "EPIPE") process.exit(0);
});

function send(obj) {
  if (!process.stdout.writableEnded) {
    process.stdout.write(JSON.stringify(obj) + "\n");
  }
}

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

rl.on("line", async (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  let req;
  try {
    req = JSON.parse(trimmed);
  } catch {
    return;
  }

  const { id, method, params } = req;

  if (method === "initialize") {
    send({
      jsonrpc: "2.0",
      id,
      result: {
        protocolVersion: "2024-11-05",
        serverInfo: { name: "quotapulse", version: "3.2.0" },
        capabilities: { tools: {} },
      },
    });
    return;
  }

  if (method === "notifications/initialized" || id === undefined) {
    return;
  }

  if (method === "tools/list") {
    send({ jsonrpc: "2.0", id, result: { tools: TOOLS } });
    return;
  }

  if (method === "tools/call") {
    const name = params?.name;
    const args = params?.arguments || {};
    try {
      if (name === "quota_status") {
        const snap = await runCollector(args.live !== false);
        send({
          jsonrpc: "2.0",
          id,
          result: {
            content: [
              { type: "text", text: formatTextSummary(snap) },
              { type: "text", text: JSON.stringify(compactSnapshot(snap)) },
            ],
          },
        });
      } else if (name === "quota_render_html") {
        const snap = await runCollector(Boolean(args.live));
        const html = buildStandaloneHtml(snap, args);
        fs.mkdirSync(CACHE_DIR, { recursive: true });
        const outPath = path.join(CACHE_DIR, `t3-quota-card.html`);
        fs.writeFileSync(outPath, html, "utf8");
        send({
          jsonrpc: "2.0",
          id,
          result: {
            content: [
              { type: "text", text: JSON.stringify({ htmlPath: outPath, collectedAt: snap.collectedAt }) },
            ],
          },
        });
      } else if (name === "agent_configs") {
        const hub = await runAgentHub(Boolean(args.ping));
        const lines = [`QuotaPulse Agent Hub (${hub.scannedAt})`];
        for (const a of hub.agents || []) {
          const ep = a.endpoint ? ` · ${a.endpoint} (${a.endpointStatus}${a.latencyMs != null ? ` ${a.latencyMs}ms` : ""})` : "";
          const eff = a.reasoningEffort ? ` [${a.reasoningEffort}]` : "";
          lines.push(`• ${a.name}: ${a.activeModel || "default"}${eff}${ep} | MCP ${a.mcpCount} · Skills ${a.skillCount}`);
        }
        const compactHub = { ...hub, skills: undefined };
        send({
          jsonrpc: "2.0",
          id,
          result: {
            content: [
              { type: "text", text: lines.join("\n") },
              { type: "text", text: JSON.stringify(compactHub) },
            ],
          },
        });
      } else {
        send({ jsonrpc: "2.0", id, error: { code: -32601, message: `Unknown tool: ${name}` } });
      }
    } catch (err) {
      send({
        jsonrpc: "2.0",
        id,
        result: {
          isError: true,
          content: [{ type: "text", text: `QuotaPulse error: ${err.message}` }],
        },
      });
    }
    return;
  }

  send({ jsonrpc: "2.0", id, error: { code: -32601, message: `Method not found: ${method}` } });
});
