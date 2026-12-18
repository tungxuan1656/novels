import { builtinModules } from "node:module";

export const NODE_BUILTINS = new Set([
	...builtinModules,
	...builtinModules.map((m) => (m.startsWith("node:") ? m.slice(5) : m)),
]);

export const FORBIDDEN_PACKAGES = [
	"esbuild-wasm",
	"pi-coding-agent",
	"pi-tui",
	"pi-mcp",
];

// Node-only entry points inside @earendil-works/pi-codemode that must NEVER enter the browser bundle.
export const FORBIDDEN_CODEMODE_SUBPATHS = [
	"/@earendil-works/pi-codemode/dist/index.js",
	"/@earendil-works/pi-codemode/dist/wasm.js",
	"/@earendil-works/pi-codemode/dist/runtime/worker.js",
	"/@earendil-works/pi-codemode/dist/runtime/sandbox.js",
];

const DISALLOWED_WARNING_IDS = new Set([
	"unsupported-require-call",
	"require-resolve-not-external",
	"converting-require-to-import",
	"indirect-require",
]);

/**
 * Validates an esbuild browser bundle result and its emitted JS text against:
 * 1) Node built-in import records
 * 2) Forbidden packages and Node-only pi-codemode entry points
 * 3) External imports, esbuild loader warnings, or emitted dynamic/node loaders (__require / require / import(expr))
 */
export function validateBundleOutput({ metafile, warnings = [], emittedJS }) {
	// Gate 1: Reject ANY import record targeting Node built-ins.
	const nodeViolations = [];
	for (const [file, input] of Object.entries(metafile?.inputs ?? {})) {
		for (const imp of input.imports ?? []) {
			const raw = imp.path;
			const bare = raw.startsWith("node:") ? raw.slice(5) : raw;
			if (raw.startsWith("node:") || NODE_BUILTINS.has(bare)) {
				nodeViolations.push({ file, path: raw, kind: imp.kind });
			}
		}
	}
	if (nodeViolations.length > 0) {
		const details = nodeViolations.map((v) => `[${v.kind}] ${v.path} imported by ${v.file}`).join("; ");
		throw new Error(`Node built-in import violation: ${details}`);
	}

	// Gate 2: Reject forbidden packages and Node-only codemode entry points in bundled inputs.
	const inputPaths = Object.keys(metafile?.inputs ?? {});
	const forbiddenHits = inputPaths.filter(
		(p) =>
			FORBIDDEN_PACKAGES.some((pkg) => p.includes(`/${pkg}/`) || p.includes(`@${pkg}`)) ||
			FORBIDDEN_CODEMODE_SUBPATHS.some((sub) => p.endsWith(sub)),
	);
	if (forbiddenHits.length > 0) {
		throw new Error(`Forbidden package violation: ${forbiddenHits.join(", ")}`);
	}

	// Gate 3a: Reject ANY external imports in bundled inputs or outputs (e.g. quoted https:// URLs or bare external modules).
	const externalOutputImports = [];
	for (const [outFile, output] of Object.entries(metafile?.outputs ?? {})) {
		for (const imp of output.imports ?? []) {
			externalOutputImports.push(`[${imp.kind}] ${imp.path} in ${outFile}`);
		}
	}
	for (const [inFile, input] of Object.entries(metafile?.inputs ?? {})) {
		for (const imp of input.imports ?? []) {
			if (imp.external) {
				externalOutputImports.push(`[external ${imp.kind}] ${imp.path} in ${inFile}`);
			}
		}
	}
	if (externalOutputImports.length > 0) {
		throw new Error(`Disallowed external bundle import violation: ${externalOutputImports.slice(0, 5).join("; ")}`);
	}

	// Gate 3b: Reject esbuild warnings signaling unresolved/computed require() or dynamic imports.
	const badWarnings = warnings.filter(
		(w) =>
			DISALLOWED_WARNING_IDS.has(w.id) ||
			/\brequire\b|\bdynamic\s+import\b/i.test(w.text ?? ""),
	);
	if (badWarnings.length > 0) {
		const details = badWarnings.map((w) => `${w.id || "warning"}: ${w.text}`).join("; ");
		throw new Error(`Disallowed esbuild loader warning: ${details}`);
	}

	// Gate 3c: Inspect emitted JS text for executable node:* imports/requires, __require(...), or computed dynamic loaders.
	const rawNodeMatches = emittedJS.match(
		/(?<![`\w])(?:import|require|__require)\s*\(\s*["']node:[^"']+["']\s*\)|from\s+["']node:[^"']+["']|\bimportNodeModule\b|["']node:(?:fs|fs\/promises|os|http|https|net|tls|child_process|crypto|path|util)["']|(?<![.\w])import\s*\(\s*(?!["'])|\b__require\s*\(|(?<![.\w])require\s*\(\s*(?!["'])/g,
	);
	if (rawNodeMatches && rawNodeMatches.length > 0) {
		throw new Error(`Disallowed dynamic/node loader violation: ${rawNodeMatches.slice(0, 5).join(", ")}`);
	}
}
