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
const NATIVE_JOB_NAME = "iOS tests and clean Release build";
// Every job listed here must succeed with these steps. The native job's UI suite
// step is checked separately (full, or smoke for internal-only releases).
const REQUIRED_STEPS = {
	"Classify validation scope": ["Classify complete change range"],
	"CI required validation": ["Require successful selected validation"],
	"Worker tests, types, and audit": ["Run npm run check"],
	"CI and release tooling fixtures": ["Test scope and required gate", "Verify TestFlight release tooling"],
	[NATIVE_JOB_NAME]: ["Clean Release build"],
};
const IN_PROGRESS_STATUSES = new Set(["queued", "in_progress", "waiting", "pending", "requested"]);
// Events whose runs build this repository's main branch. A PR run (including its
// synthetic merge commit) or another workflow never counts.
const MAIN_EVENTS = new Set(["push", "schedule", "workflow_dispatch"]);
const MAX_CANDIDATE_RUNS = 20;
// A release dispatched right after a merge can start before GitHub has created
// the push run, so a configured wait also covers a short gap with no run at all.
const NO_RUN_GRACE_MS = 180_000;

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

// Returns { suite } naming the UI suite the attempt proves, or { gap } with the
// reason it proves nothing. Jobs outside REQUIRED_STEPS may be skipped (push runs
// skip the Safari container app build unless the extension changed), but every
// required job must succeed, so a skipped native job (proportional CI) is never
// proof. Full-suite mode requires FULL_SUITE_STEP; internal-only release mode
// also accepts SMOKE_SUITE_STEP.
function provenSuite(run, jobs, sha, { allowSmokeCiReuse = false } = {}) {
	const unproven = (job) => job.status !== "completed" ||
		(job.conclusion !== "success" && (job.conclusion !== "skipped" || Object.hasOwn(REQUIRED_STEPS, job.name)));
	if (jobs.some(unproven)) return { gap: "it contains an incomplete or unsuccessful job, or a skipped required job" };
	let nativeJob;
	for (const [name, steps] of Object.entries(REQUIRED_STEPS)) {
		const matches = jobs.filter((job) => job.name === name);
		if (matches.length !== 1 || matches[0].head_sha !== sha || matches[0].run_id !== run.id || matches[0].run_attempt !== run.run_attempt) {
			return { gap: `it has no single exact-commit job named ${name}` };
		}
		for (const stepName of steps) {
			if (!stepSucceeded(matches[0], stepName)) return { gap: `required step did not succeed: ${stepName}` };
		}
		if (name === NATIVE_JOB_NAME) nativeJob = matches[0];
	}
	if (stepSucceeded(nativeJob, FULL_SUITE_STEP)) return { suite: "full unit/UI" };
	if (allowSmokeCiReuse && stepSucceeded(nativeJob, SMOKE_SUITE_STEP)) return { suite: "unit and smoke UI" };
	return {
		gap: allowSmokeCiReuse
			? `required step did not succeed: ${FULL_SUITE_STEP} or ${SMOKE_SUITE_STEP}`
			: `required step did not succeed: ${FULL_SUITE_STEP}`,
	};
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
		const start = now();
		const deadline = waitTimeoutMs > 0 ? start + waitTimeoutMs : 0;
		const noRunDeadline = deadline > 0 ? Math.min(deadline, start + NO_RUN_GRACE_MS) : 0;
		// Waking past the deadline is harmless: the next pass sees it expired and
		// falls back with the reason for the run it was waiting on.
		const pauseUntil = (until) => sleep(Math.max(0, Math.min(pollIntervalMs, until - now())));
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
			if (!trusted.length) {
				if (now() < noRunDeadline) {
					await pauseUntil(noRunDeadline);
					continue;
				}
				return fallback("No authoritative main CI run exists for this exact commit.");
			}
			// Walk newest first. Green runs that did not execute the required suite
			// (smoke pushes when full is required, skipped nightlies) are passed over;
			// any run that is not green stops the walk, so a newer failure is never
			// hidden by an older success. When the newest run is still in progress and
			// a wait budget is configured, poll until it completes or the budget ends.
			const gaps = [];
			let waiting = false;
			for (const run of trusted.slice(0, MAX_CANDIDATE_RUNS)) {
				if (run.status !== "completed" || run.conclusion !== "success") {
					if (IN_PROGRESS_STATUSES.has(run.status) && now() < deadline) {
						waiting = true;
						break;
					}
					const suiteLabel = allowSmokeCiReuse ? "qualifying CI suite" : "full suite";
					return fallback(`Exact-commit CI run ${run.id} is ${run.status}/${run.conclusion ?? "pending"} and no newer run proved the ${suiteLabel}.`);
				}
				const jobs = await readPages(get, `${root}/runs/${run.id}/attempts/${run.run_attempt}/jobs?`, "jobs");
				if (!jobs) return fallback("CI job pagination exceeded the bounded evidence limit.");
				const { suite, gap } = provenSuite(run, jobs, sha, { allowSmokeCiReuse });
				if (gap) {
					gaps.push(`run ${run.id} (${run.event}): ${gap}`);
					continue;
				}
				// A concurrent rerun must not let a now-stale successful attempt through.
				const current = await get(`${root}/runs/${run.id}`);
				if (current.run_attempt !== run.run_attempt || current.status !== "completed" || current.conclusion !== "success" || current.head_sha !== sha) {
					return fallback("CI changed while evidence was being checked.");
				}
				return { reuseCi: true, reason: `Exact main commit passed all CI jobs and the ${suite} suite and Release build in ${run.event} run ${run.id}, attempt ${run.run_attempt}.`, runId: run.id, runAttempt: run.run_attempt };
			}
			if (waiting) {
				await pauseUntil(deadline);
				continue;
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
