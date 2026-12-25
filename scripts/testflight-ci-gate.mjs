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
	"CI and release tooling fixtures": ["Test scope and required gate", "Verify Mac validation lane rules", "Verify TestFlight release tooling"],
	[NATIVE_JOB_NAME]: ["Clean Release build"],
};
// Events whose runs build this repository's main branch. A PR run (including its
// synthetic merge commit) or another workflow never counts.
export const MAIN_EVENTS = new Set(["push", "schedule", "workflow_dispatch"]);
const MAX_CANDIDATE_RUNS = 20;
// Jobs that may be skipped without spoiling release evidence. The Safari
// container app is a macOS build outside the iOS release, and push runs skip it
// unless the extension changed. The Xcode Cloud wait job is for pull requests,
// so every main run skips it and the iOS job runs on the Mac instead. The
// required gate allows Android to skip only when its inputs did not change.
// A skipped extension job still blocks reuse, as does any unknown skipped job.
const OPTIONAL_JOBS = new Set(["Safari container app build", "Xcode Cloud result", "Android unit tests, lint and debug builds"]);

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
// reason it proves nothing. Every job must succeed except a skipped OPTIONAL_JOBS
// job, so a skipped native job (proportional CI) is never proof. Full-suite mode
// requires FULL_SUITE_STEP; internal-only release mode also accepts SMOKE_SUITE_STEP.
function provenSuite(run, jobs, sha, { allowSmokeCiReuse = false } = {}) {
	const unproven = (job) => job.status !== "completed" ||
		(job.conclusion !== "success" && !(job.conclusion === "skipped" && OPTIONAL_JOBS.has(job.name)));
	if (jobs.some(unproven)) return { gap: "it contains an incomplete, unsuccessful, or skipped job" };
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
// The release and CI's iOS job share the single pigeon-ci runner, so this never
// waits for an in-progress run: scripts/release-new-build-to-testflight.mjs
// waits for main's CI before it dispatches, off the Mac.
export async function evaluateCiEvidence({ repository, sha, forceFullTests = false, allowSmokeCiReuse = false, get, excludeRunId = null }) {
	const fallback = (reason) => ({ reuseCi: false, reason });
	if (forceFullTests) return fallback("Full release tests explicitly requested.");
	if (!/^[\w.-]+\/[\w.-]+$/.test(repository) || !/^[a-f0-9]{40}$/.test(sha)) {
		return fallback("Invalid repository or exact commit identity.");
	}
	const suiteLabel = allowSmokeCiReuse ? "qualifying UI suite" : "full UI suite";
	try {
		const root = `/repos/${repository}/actions`;
		const workflow = await get(`${root}/workflows/ci.yml`);
		if (workflow.path !== ".github/workflows/ci.yml" || !Number.isSafeInteger(workflow.id)) {
			return fallback("Authoritative CI workflow identity is unavailable.");
		}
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
		// hidden by an older success.
		const gaps = [];
		for (const run of trusted.slice(0, MAX_CANDIDATE_RUNS)) {
			if (run.status !== "completed" || run.conclusion !== "success") {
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
		return fallback(`No exact-commit CI run executed the ${suiteLabel} (${gaps.join("; ") || "too many runs to inspect"}).`);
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
	const allowSmokeCiReuse = !nightly && process.env.ALLOW_SMOKE_CI_REUSE === "true";
	const result = await evaluateCiEvidence({
		repository: process.env.GITHUB_REPOSITORY ?? "",
		sha: process.env.GITHUB_SHA ?? "",
		forceFullTests: !nightly && process.env.FORCE_FULL_TESTS === "true",
		allowSmokeCiReuse,
		excludeRunId: nightly && Number.isSafeInteger(excludeRunId) ? excludeRunId : null,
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
