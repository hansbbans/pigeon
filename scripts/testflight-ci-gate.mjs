import { appendFile } from "node:fs/promises";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

// External TestFlight releases (internal_only=false) and the nightly check
// (--full-suite-exists) require a CI run that executed the FULL UI suite
// ("Run unit and full UI tests") for this exact main commit. Internal-only
// TestFlight releases (ALLOW_SMOKE_CI_REUSE=true) may also reuse an exact-SHA
// main run that passed "Run unit and smoke UI tests" and "Clean Release build".
export const FULL_SUITE_STEP = "Run unit and full UI tests";
export const SMOKE_SUITE_STEP = "Run unit and smoke UI tests";
const REQUIRED_STEPS = {
	"Classify validation scope": ["Classify complete change range"],
	"CI required validation": ["Require successful selected validation"],
	"Worker tests, types, and audit": ["Run npm run check"],
	"CI and release tooling fixtures": ["Test scope and required gate", "Verify TestFlight release tooling"],
};
const NATIVE_JOB_NAME = "iOS tests and clean Release build";
const IN_PROGRESS_STATUSES = new Set(["queued", "in_progress", "waiting", "pending", "requested"]);
// Events whose runs build this repository's main branch. A PR run (including its
// synthetic merge commit) or another workflow never counts.
const MAIN_EVENTS = new Set(["push", "schedule", "workflow_dispatch"]);
const MAX_CANDIDATE_RUNS = 20;

async function readPages(get, path, key) {
	const items = [];
	for (let page = 1; ; page += 1) {
		if (page > 10) return null;
		const payload = await get(`${path}&per_page=100&page=${page}`);
		if (!Array.isArray(payload[key])) throw new Error(`Malformed CI ${key} response.`);
		items.push(...payload[key]);
		if (payload[key].length < 100) return items;
	}
}

function stepSucceeded(job, stepName) {
	const matchesSteps = job.steps?.filter((step) => step.name === stepName) ?? [];
	return matchesSteps.length === 1 && matchesSteps[0].status === "completed" && matchesSteps[0].conclusion === "success";
}

// Returns null when the attempt proves a qualifying CI run, otherwise the
// reason it does not. A skipped native job (proportional CI) is never proof.
// Full-suite mode requires FULL_SUITE_STEP; internal-only release mode may also
// accept SMOKE_SUITE_STEP alongside Clean Release build and all other required jobs.
function suiteGap(run, jobs, sha, { allowSmokeCiReuse = false } = {}) {
	if (jobs.some((job) => job.status !== "completed" || job.conclusion !== "success")) {
		return "it contains an incomplete, skipped, or unsuccessful job";
	}
	for (const [name, steps] of Object.entries(REQUIRED_STEPS)) {
		const matches = jobs.filter((job) => job.name === name);
		if (matches.length !== 1 || matches[0].head_sha !== sha || matches[0].run_id !== run.id || matches[0].run_attempt !== run.run_attempt) {
			return `it has no single exact-commit job named ${name}`;
		}
		for (const stepName of steps) {
			if (!stepSucceeded(matches[0], stepName)) {
				return `required step did not succeed: ${stepName}`;
			}
		}
	}
	const nativeMatches = jobs.filter((job) => job.name === NATIVE_JOB_NAME);
	if (nativeMatches.length !== 1 || nativeMatches[0].head_sha !== sha || nativeMatches[0].run_id !== run.id || nativeMatches[0].run_attempt !== run.run_attempt) {
		return `it has no single exact-commit job named ${NATIVE_JOB_NAME}`;
	}
	const nativeJob = nativeMatches[0];
	if (!stepSucceeded(nativeJob, "Clean Release build")) {
		return "required step did not succeed: Clean Release build";
	}
	const fullSucceeded = stepSucceeded(nativeJob, FULL_SUITE_STEP);
	const smokeSucceeded = allowSmokeCiReuse && stepSucceeded(nativeJob, SMOKE_SUITE_STEP);
	if (!fullSucceeded && !smokeSucceeded) {
		return allowSmokeCiReuse
			? `required step did not succeed: ${FULL_SUITE_STEP} or ${SMOKE_SUITE_STEP}`
			: `required step did not succeed: ${FULL_SUITE_STEP}`;
	}
	return null;
}

// excludeRunId lets a run ask whether an earlier run already proved this commit.
export async function evaluateCiEvidence({
	repository,
	sha,
	forceFullTests = false,
	allowSmokeCiReuse = false,
	get,
	excludeRunId = null,
	waitTimeoutMs = 0,
	pollIntervalMs = 15_000,
	sleep = (ms) => new Promise((done) => setTimeout(done, ms)),
	now = Date.now,
}) {
	const fallback = (reason) => ({ reuseCi: false, reason });
	if (forceFullTests) return fallback("Full release tests explicitly requested.");
	if (!/^[\w.-]+\/[\w.-]+$/.test(repository) || !/^[a-f0-9]{40}$/.test(sha)) {
		return fallback("Invalid repository or exact commit identity.");
	}
	try {
		const root = `/repos/${repository}/actions`;
		const workflow = await get(`${root}/workflows/ci.yml`);
		if (workflow.path !== ".github/workflows/ci.yml" || !Number.isSafeInteger(workflow.id)) {
			return fallback("Authoritative CI workflow identity is unavailable.");
		}
		const deadline = waitTimeoutMs > 0 ? now() + waitTimeoutMs : 0;
		while (true) {
			const runs = await readPages(get, `${root}/workflows/${workflow.id}/runs?head_sha=${sha}&branch=main`, "workflow_runs");
			if (!runs) return fallback("CI run pagination exceeded the bounded evidence limit.");
			const trusted = runs.filter((run) =>
				run.workflow_id === workflow.id && run.path === workflow.path &&
				run.head_sha === sha && run.head_branch === "main" && MAIN_EVENTS.has(run.event) &&
				run.repository?.full_name === repository && run.head_repository?.full_name === repository &&
				Number.isSafeInteger(run.id) && Number.isSafeInteger(run.run_attempt) && run.run_attempt > 0 &&
				run.id !== excludeRunId
			).sort((a, b) => b.id - a.id);
			if (!trusted.length) return fallback("No authoritative main CI run exists for this exact commit.");
			// Walk newest first. Green runs that did not execute the required suite
			// (smoke pushes when full is required, skipped nightlies) are passed over;
			// any run that is not green stops the walk, so a newer failure is never
			// hidden by an older success. When the newest run is still in progress and
			// a wait budget is configured, poll until it completes or the budget ends.
			const gaps = [];
			let shouldWait = false;
			for (const run of trusted.slice(0, MAX_CANDIDATE_RUNS)) {
				if (run.status !== "completed" || run.conclusion !== "success") {
					if (IN_PROGRESS_STATUSES.has(run.status) && deadline > 0 && now() < deadline) {
						shouldWait = true;
						break;
					}
					const suiteLabel = allowSmokeCiReuse ? "qualifying CI suite" : "full suite";
					return fallback(`Exact-commit CI run ${run.id} is ${run.status}/${run.conclusion ?? "pending"} and no newer run proved the ${suiteLabel}.`);
				}
				const jobs = await readPages(get, `${root}/runs/${run.id}/attempts/${run.run_attempt}/jobs?`, "jobs");
				if (!jobs) return fallback("CI job pagination exceeded the bounded evidence limit.");
				const gap = suiteGap(run, jobs, sha, { allowSmokeCiReuse });
				if (gap) {
					gaps.push(`run ${run.id} (${run.event}): ${gap}`);
					continue;
				}
				// A concurrent rerun must not let a now-stale successful attempt through.
				const current = await get(`${root}/runs/${run.id}`);
				if (current.run_attempt !== run.run_attempt || current.status !== "completed" || current.conclusion !== "success" || current.head_sha !== sha) {
					return fallback("CI changed while evidence was being checked.");
				}
				const nativeJob = jobs.find((job) => job.name === NATIVE_JOB_NAME);
				const suiteKind = stepSucceeded(nativeJob, FULL_SUITE_STEP) ? "full unit/UI" : "unit and smoke UI";
				return { reuseCi: true, reason: `Exact main commit passed all CI jobs and the ${suiteKind} suite and Release build in ${run.event} run ${run.id}, attempt ${run.run_attempt}.`, runId: run.id, runAttempt: run.run_attempt };
			}
			if (shouldWait) {
				const remaining = deadline - now();
				if (remaining > 0) {
					await sleep(Math.min(pollIntervalMs, remaining));
					continue;
				}
			}
			const expectedLabel = allowSmokeCiReuse ? "qualifying UI suite" : "full UI suite";
			return fallback(`No exact-commit CI run executed the ${expectedLabel} (${gaps.join("; ") || "too many runs to inspect"}).`);
		}
	} catch (error) {
		return fallback(`CI evidence could not be verified; running full release tests (${error.message}).`);
	}
}

// Default mode: the release workflow's reuse decision (reuse_ci output).
// --full-suite-exists: the nightly CI scope check, run inside a CI run that must
// not count itself; it reports whether an earlier run already proved this commit.
async function main() {
	const nightly = process.argv.includes("--full-suite-exists");
	const excludeRunId = Number(process.env.GITHUB_RUN_ID);
	const waitSeconds = Number(process.env.CI_WAIT_TIMEOUT_SECONDS ?? "0");
	const waitTimeoutMs = !nightly && Number.isFinite(waitSeconds) && waitSeconds > 0 ? waitSeconds * 1000 : 0;
	const allowSmokeCiReuse = !nightly && process.env.ALLOW_SMOKE_CI_REUSE === "true";
	const result = await evaluateCiEvidence({
		repository: process.env.GITHUB_REPOSITORY ?? "",
		sha: process.env.GITHUB_SHA ?? "",
		forceFullTests: !nightly && process.env.FORCE_FULL_TESTS === "true",
		allowSmokeCiReuse,
		excludeRunId: nightly && Number.isSafeInteger(excludeRunId) ? excludeRunId : null,
		waitTimeoutMs,
		get: async (path) => {
			const response = await fetch(`https://api.github.com${path}`, {
				headers: { Authorization: `Bearer ${process.env.GH_TOKEN}`, Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28" },
				signal: AbortSignal.timeout(15_000),
			});
			if (!response.ok) throw new Error(`GitHub read returned HTTP ${response.status}`);
			return response.json();
		},
	});
	if (nightly) {
		await appendFile(process.env.GITHUB_OUTPUT, `full_suite_exists=${result.reuseCi}\n`);
		await appendFile(process.env.GITHUB_STEP_SUMMARY, `### Nightly full suite\n\n${result.reason}\n\nMode: ${result.reuseCi ? "skip: this main commit already passed the full suite" : "run the full suite"}.\n`);
	} else {
		await appendFile(process.env.GITHUB_OUTPUT, `reuse_ci=${result.reuseCi}\nci_run_id=${result.runId ?? ""}\nci_run_attempt=${result.runAttempt ?? ""}\n`);
		await appendFile(process.env.GITHUB_STEP_SUMMARY, `### Release test evidence\n\n${result.reason}\n\nMode: ${result.reuseCi ? "reuse exact-commit CI" : "full release tests"}.\n`);
	}
	console.log(JSON.stringify(result));
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) await main();
