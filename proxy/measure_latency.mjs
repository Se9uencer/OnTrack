#!/usr/bin/env node
// Measures total latency through the deployed AI proxy for the app's food-estimate
// request (non-streaming, same shape as AIClient.estimateFood). Capped at a fixed request budget and paced below the Worker's
// own rate limit (20/60s/IP, see wrangler.toml) so the numbers reflect real latency,
// not 429s from hammering it. Does not touch the meal-photo path.
//
// Usage: node measure_latency.mjs [requestCount]   (default 50, hard-capped at 50)

import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const ENDPOINT = "https://fittrack-ai.ibrahim-ansari0801.workers.dev";
const HARD_CAP = 50;
const SPACING_MS = 3_200; // keeps 20 requests inside any rolling 60s window, with margin

const PROMPT =
  'You are a nutritionist. Estimate the nutrition of a typical single serving of: chicken biryani. Respond with ONLY a JSON object, no other text, in exactly this format: {"name": "short dish name", "calories": 0, "protein_g": 0, "carbs_g": 0, "fat_g": 0}';

const __dirname = dirname(fileURLToPath(import.meta.url));

function readAppToken() {
  try {
    const text = readFileSync(join(__dirname, "..", "Config", "Secrets.xcconfig"), "utf8");
    const match = text.match(/^APP_TOKEN\s*=\s*(\S+)/m);
    return match ? match[1] : "";
  } catch {
    return "";
  }
}

function percentile(sortedValues, p) {
  if (sortedValues.length === 0) return NaN;
  const index = Math.min(sortedValues.length - 1, Math.floor((p / 100) * sortedValues.length));
  return sortedValues[index];
}

async function measureOne(appToken) {
  const headers = { "Content-Type": "application/json" };
  if (appToken) headers["x-app-token"] = appToken;

  const t0 = performance.now();
  try {
    const res = await fetch(ENDPOINT, {
      method: "POST",
      headers,
      body: JSON.stringify({
        messages: [{ role: "user", content: PROMPT }],
        temperature: 0.2,
        max_tokens: 150,
      }),
    });

    await res.text(); // include the full body in the timing
    if (res.status !== 200) {
      return { ok: false, status: String(res.status) };
    }
    return { ok: true, status: "200", totalMs: performance.now() - t0 };
  } catch (err) {
    // Network-level failure (reset connection, DNS blip, etc.) — count as a failed
    // request rather than aborting the whole run.
    return { ok: false, status: `network error: ${err.cause?.code ?? err.message}` };
  }
}

async function main() {
  const requested = Number.parseInt(process.argv[2] ?? "50", 10);
  const count = Math.min(HARD_CAP, Number.isFinite(requested) && requested > 0 ? requested : HARD_CAP);
  const appToken = readAppToken();

  console.log(`Measuring ${count} food-estimate requests against ${ENDPOINT}, paced ${SPACING_MS}ms apart...`);

  const total = [];
  const failures = [];

  for (let i = 0; i < count; i++) {
    const result = await measureOne(appToken);
    if (result.ok) {
      total.push(result.totalMs);
      console.log(
        `[${i + 1}/${count}] total=${result.totalMs.toFixed(0)}ms`
      );
    } else {
      failures.push(result.status);
      console.log(`[${i + 1}/${count}] FAILED status=${result.status}`);
    }
    if (i < count - 1) await new Promise((r) => setTimeout(r, SPACING_MS));
  }

  total.sort((a, b) => a - b);

  console.log("\n--- Results ---");
  console.log(`Successful: ${total.length}/${count}  Failed: ${failures.length}/${count}`);
  if (failures.length) console.log(`Failure statuses: ${failures.join(", ")}`);
  console.log(`Total latency — p50: ${percentile(total, 50).toFixed(0)}ms  p95: ${percentile(total, 95).toFixed(0)}ms`);
}

main();
