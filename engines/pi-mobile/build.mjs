import { createHash } from "node:crypto";
import { mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import { build } from "esbuild";

const outdir = new URL("./dist/", import.meta.url);
await mkdir(outdir, { recursive: true });

const NODE_BUILTINS = new Set([
	"assert",
	"async_hooks",
	"buffer",
	"child_process",
	"cluster",
	"console",
	"constants",
	"crypto",
	"dgram",
	"diagnostics_channel",
	"dns",
	"domain",
	"events",
	"fs",
	"fs/promises",
	"http",
	"http2",
	"https",
	"inspector",
	"module",
	"net",
	"os",
	"path",
	"path/posix",
	"path/win32",
	"perf_hooks",
	"process",
	"punycode",
	"querystring",
	"readline",
	"repl",
	"stream",
	"stream/promises",
	"stream/web",
	"string_decoder",
	"sys",
	"timers",
	"timers/promises",
	"tls",
	"tty",
	"url",
	"util",
	"v8",
	"vm",
	"wasi",
	"worker_threads",
	"zlib",
]);

const FORBIDDEN_PACKAGES = [
	"esbuild-wasm",
	"quickjs-wasi",
	"pi-codemode",
	"pi-coding-agent",
	"pi-tui",
	"pi-mcp",
];

// Browser-only overrides for pi-ai's Node/Bun ambient env and filesystem helpers.
// Eliminates require("node:fs") and computed import("node:fs/promises" | "node:os") from the WebKit bundle.
const browserOnlyPiAi = {
	name: "browser-only-pi-ai",
	setup(build) {
		build.onLoad({ filter: /@earendil-works\/pi-ai\/dist\/utils\/provider-env\.js$/ }, () => ({
			contents: "export function getProviderEnvValue(name, env) { return env?.[name] || undefined; }\n",
			loader: "js",
		}));
		build.onLoad({ filter: /@earendil-works\/pi-ai\/dist\/auth\/context\.js$/ }, () => ({
			contents:
				"export function defaultProviderAuthContext() { return { async env() { return undefined; }, async fileExists() { return false; } }; }\n",
			loader: "js",
		}));
	},
};

const tmpEngineURL = new URL(".engine.js.tmp", outdir);
const finalEngineURL = new URL("engine.js", outdir);

try {
	const result = await build({
		plugins: [browserOnlyPiAi],
		entryPoints: ["src/main.ts"],
		outfile: tmpEngineURL.pathname,
		bundle: true,
		format: "esm",
		platform: "browser",
		target: "safari17",
		define: {
			process: "undefined",
		},
		minifySyntax: true,
		sourcemap: false,
		metafile: true,
		logLevel: "info",
	});

	// Gate 1: Reject ANY import record targeting Node built-ins.
	const nodeViolations = [];
	for (const [file, input] of Object.entries(result.metafile.inputs)) {
		for (const imp of input.imports) {
			const raw = imp.path;
			const bare = raw.startsWith("node:") ? raw.slice(5) : raw;
			if (raw.startsWith("node:") || NODE_BUILTINS.has(bare)) {
				nodeViolations.push({ file, path: raw, kind: imp.kind });
			}
		}
	}
	if (nodeViolations.length > 0) {
		console.error("FATAL: Node built-in imports detected in browser bundle:");
		for (const v of nodeViolations) console.error(`  - [${v.kind}] ${v.path} imported by ${v.file}`);
		throw new Error("Node built-in import violation");
	}

	// Gate 2: Reject forbidden packages in bundled inputs.
	const inputPaths = Object.keys(result.metafile.inputs);
	const forbiddenHits = inputPaths.filter((p) =>
		FORBIDDEN_PACKAGES.some((pkg) => p.includes(`/${pkg}/`) || p.includes(`@${pkg}`)),
	);
	if (forbiddenHits.length > 0) {
		console.error("FATAL: Forbidden packages detected in browser bundle:");
		for (const hit of forbiddenHits) console.error(`  - ${hit}`);
		throw new Error("Forbidden package violation");
	}

	// Gate 3: Inspect emitted JS text for executable node:* imports/requires or computed dynamic loaders.
	const emittedJS = await readFile(tmpEngineURL, "utf8");
	const rawNodeMatches = emittedJS.match(
		/(?<![`\w])(?:import|require)\s*\(\s*["']node:[^"']+["']\s*\)|from\s+["']node:[^"']+["']|\bimportNodeModule\b|["']node:(?:fs|fs\/promises|os|http|https|net|tls|child_process|crypto|path|util)["']|(?<![.\w])import\s*\(\s*(?!["'])/g,
	);
	if (rawNodeMatches && rawNodeMatches.length > 0) {
		console.error("FATAL: Node built-in or computed dynamic import found in emitted bundle:", rawNodeMatches);
		throw new Error("Disallowed dynamic/node import violation");
	}

	// Atomically publish validated artifacts only after all gates pass.
	await rename(tmpEngineURL, finalEngineURL);

	const html = `<!doctype html>
<html>
<head><meta charset="utf-8"><title>ABook pi-mobile engine</title></head>
<body><script type="module" src="engine.js"></script></body>
</html>
`;
	await writeFile(new URL("index.html", outdir), html, "utf8");

	const packages = new Set();
	for (const file of inputPaths) {
		const match = /node_modules\/((?:@[^/]+\/)?[^/]+)\//.exec(file);
		if (match) packages.add(match[1]);
	}
	const sha256 = createHash("sha256").update(emittedJS).digest("hex");
	const manifest = {
		bundleBytes: Buffer.byteLength(emittedJS, "utf8"),
		sha256,
		packages: [...packages].sort(),
	};
	await writeFile(new URL("bundle-manifest.json", outdir), `${JSON.stringify(manifest, null, 2)}\n`, "utf8");
	console.log(`Built dist/engine.js (${(manifest.bundleBytes / 1024).toFixed(1)} KiB), packages: ${manifest.packages.join(", ")}`);
} catch (error) {
	await rm(tmpEngineURL, { force: true });
	await rm(finalEngineURL, { force: true });
	await rm(new URL("index.html", outdir), { force: true });
	throw error;
}
