/**
 * Claude-Code-style status bar
 *
 * Replaces the built-in footer with a two-line bar:
 *   [Model] 📁 folder | 🌿 branch | 🧠 █░░░░░░░░░ 4% | $0.23 | 📥1.2k 📤345 | ⏳ 3m 8s | 📅 12m
 *   ⏵⏵ plan mode ON | caveman: lite
 *
 * Data sources:
 * - model / context usage / tokens / cost: ctx.model, ctx.getContextUsage(), session branch
 * - branch: footerData.getGitBranch()
 * - timers: ⏳ = current prompt processing time (live while running, frozen after
 *   agent_settled); 📅 = sum of all prompt processing times in the session
 * - plan mode: "plan-mode:changed" event from the plan-mode extension (persisted entry on resume)
 * - caveman level: ~/.pi/agent/caveman.json (defaultLevel)
 */

import type { AssistantMessage } from "@earendil-works/pi-ai";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { truncateToWidth } from "@earendil-works/pi-tui";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { basename, join } from "node:path";

const CAVE_MAN_CONFIG = join(homedir(), ".pi", "agent", "caveman.json");
const BAR_WIDTH = 10;

function fmtTokens(n: number): string {
	if (n < 1000) return String(n);
	if (n < 1_000_000) return `${(n / 1000).toFixed(1)}k`;
	return `${(n / 1_000_000).toFixed(1)}M`;
}

function fmtDuration(ms: number): string {
	const s = Math.floor(ms / 1000);
	if (s < 60) return `${s}s`;
	const m = Math.floor(s / 60);
	if (m < 60) return `${m}m ${s % 60}s`;
	const h = Math.floor(m / 60);
	return `${h}h ${m % 60}m`;
}

function usageBar(pct: number): string {
	const filled = Math.min(BAR_WIDTH, Math.max(0, Math.round((pct / 100) * BAR_WIDTH)));
	return "█".repeat(filled) + "░".repeat(BAR_WIDTH - filled);
}

function readCavemanLevel(): string | undefined {
	try {
		const data = JSON.parse(readFileSync(CAVE_MAN_CONFIG, "utf8")) as { defaultLevel?: unknown };
		return typeof data.defaultLevel === "string" ? data.defaultLevel : undefined;
	} catch {
		return undefined;
	}
}

function collectSessionUsage(ctx: ExtensionContext): { input: number; output: number; cost: number } {
	let input = 0;
	let output = 0;
	let cost = 0;
	for (const entry of ctx.sessionManager.getBranch()) {
		if (entry.type !== "message" || entry.message.role !== "assistant") continue;
		const usage = (entry.message as AssistantMessage).usage;
		if (!usage) continue;
		input += usage.input ?? 0;
		output += usage.output ?? 0;
		cost += usage.cost?.total ?? 0;
	}
	return { input, output, cost };
}

export default function (pi: ExtensionAPI) {
	// Timer A: elapsed time of the current prompt's processing; frozen at its
	// final value after the agent settles, until the next prompt restarts it.
	// Timer B: sum of all prompt processing times in this session.
	let promptStartedAt: number | undefined;
	let lastPromptMs: number | undefined;
	let totalAgentMs = 0;
	let planEnabled = false;
	let planExecuting = false;
	let requestRender: (() => void) | undefined;

	pi.events.on("plan-mode:changed", (data: { enabled?: boolean; executing?: boolean } = {}) => {
		planEnabled = data.enabled ?? false;
		planExecuting = data.executing ?? false;
		requestRender?.();
	});

	pi.on("before_agent_start", async (event) => {
		if (event.messageType === "user" && promptStartedAt == null) promptStartedAt = Date.now();
	});

	pi.on("agent_settled", async () => {
		if (promptStartedAt == null) return;
		const elapsed = Date.now() - promptStartedAt;
		totalAgentMs += elapsed;
		lastPromptMs = elapsed;
		promptStartedAt = undefined;
	});

	pi.on("session_start", async (event, ctx) => {
		if (event.reason === "startup" || event.reason === "new") {
			promptStartedAt = undefined;
			lastPromptMs = undefined;
			totalAgentMs = 0;
		}

		// Restore plan mode state from the persisted entry (resume/fork).
		// If no entry exists, plan mode follows the plan-mode extension's flag
		// default (on) and announces itself via "plan-mode:changed". Don't reset
		// here: that extension's session_start may have already emitted before
		// ours runs, and a reset would clobber its state.
		for (const entry of ctx.sessionManager.getEntries()) {
			if (entry.type === "custom" && entry.customType === "plan-mode") {
				const data = entry.data as { enabled?: boolean; executing?: boolean } | undefined;
				planEnabled = data?.enabled ?? true;
				planExecuting = data?.executing ?? false;
			}
		}

		if (ctx.mode !== "tui") return;

		ctx.ui.setFooter((tui, theme, footerData) => {
			const unsubBranch = footerData.onBranchChange(() => tui.requestRender());
			const timer = setInterval(() => tui.requestRender(), 1000);
			requestRender = () => tui.requestRender();

			return {
				dispose() {
					clearInterval(timer);
					unsubBranch();
					requestRender = undefined;
				},
				invalidate() {},
				render(width: number): string[] {
					const sep = theme.fg("dim", " | ");
					const parts: string[] = [];

					// Model
					const model = ctx.model;
					parts.push(`🤖 ${theme.fg("accent", theme.bold(model ? model.name || model.id : "no-model"))}`);

					// Folder
					parts.push(`📁 ${theme.fg("muted", basename(ctx.cwd))}`);

					// Git branch
					const branch = footerData.getGitBranch();
					if (branch) parts.push(`🌿 ${theme.fg("success", branch)}`);

					// Context usage
					const usage = ctx.getContextUsage();
					const contextWindow = model?.contextWindow;
					if (usage?.tokens != null && contextWindow) {
						const pct = Math.min(100, Math.round((usage.tokens / contextWindow) * 100));
						const color = pct < 50 ? "success" : pct < 80 ? "warning" : "error";
						parts.push(`🧠 ${theme.fg(color, usageBar(pct))} ${theme.fg("dim", `${pct}%`)}`);
					}

					// Session tokens + cost
					const session = collectSessionUsage(ctx);
					parts.push(theme.fg("dim", `$${session.cost.toFixed(2)}`));
					parts.push(theme.fg("dim", `📥${fmtTokens(session.input)} 📤${fmtTokens(session.output)}`));

					// Timer A: current prompt processing time (live, or frozen after settle)
					const currentMs = promptStartedAt != null ? Date.now() - promptStartedAt : lastPromptMs;
					if (currentMs != null) {
						// ⏳ (U+23F3) has emoji-default presentation; ⏱ (U+23F1) renders
						// text-width in some terminals and overlaps the following digits.
						parts.push(`⏳ ${theme.fg(promptStartedAt != null ? "accent" : "dim", fmtDuration(currentMs))}`);
					}
					// Timer B: sum of all prompt processing times (live-includes current run)
					const sumMs = totalAgentMs + (promptStartedAt != null ? Date.now() - promptStartedAt : 0);
					if (sumMs > 0) {
						parts.push(`📅 ${theme.fg("dim", fmtDuration(sumMs))}`);
					}

					const line1 = parts.join(sep);

					// Line 2: plan mode + caveman level
					const line2Parts: string[] = planEnabled
						? [theme.fg("warning", "⏵⏵ plan mode ON")]
						: [theme.fg("dim", "plan mode off")];
					if (planExecuting) line2Parts.push(theme.fg("accent", "executing plan"));
					const cavemanLevel = readCavemanLevel();
					if (cavemanLevel) line2Parts.push(theme.fg("dim", `caveman: ${cavemanLevel}`));

					return [
						truncateToWidth(line1, width),
						truncateToWidth(line2Parts.join(sep), width),
					];
				},
			};
		});
	});

	pi.on("session_shutdown", async (_event, ctx) => {
		requestRender = undefined;
		if (ctx.mode === "tui") ctx.ui.setFooter(undefined);
	});
}