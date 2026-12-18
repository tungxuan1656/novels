import { createHash } from "node:crypto";
import { copyFile, mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import { build } from "esbuild";
import { validateBundleOutput } from "./bundle-gate.mjs";

const EXPECTED_QUICKJS_WASI_VERSION = "3.6.2";

const outdir = new URL("./dist/", import.meta.url);
await mkdir(outdir, { recursive: true });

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
const tmpWasmURL = new URL(".quickjs.wasm.tmp", outdir);
const finalWasmURL = new URL("quickjs.wasm", outdir);
const quickjsPkgURL = new URL("./node_modules/quickjs-wasi/package.json", import.meta.url);
const quickjsWasmSrcURL = new URL("./node_modules/quickjs-wasi/quickjs.wasm", import.meta.url);

try {
	const quickjsPkg = JSON.parse(await readFile(quickjsPkgURL, "utf8"));
	if (quickjsPkg.version !== EXPECTED_QUICKJS_WASI_VERSION) {
		throw new Error(
			`Expected pinned quickjs-wasi@${EXPECTED_QUICKJS_WASI_VERSION}, found ${quickjsPkg.version}`,
		);
	}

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

	const emittedJS = await readFile(tmpEngineURL, "utf8");
	validateBundleOutput({
		metafile: result.metafile,
		warnings: result.warnings,
		emittedJS,
	});
	const inputPaths = Object.keys(result.metafile.inputs);

	// Stage and hash pinned QuickJS Wasm before publishing artifacts atomically.
	await copyFile(quickjsWasmSrcURL, tmpWasmURL);
	const wasmBytes = await readFile(tmpWasmURL);
	if (wasmBytes.length < 1024 || wasmBytes[0] !== 0x00 || wasmBytes[1] !== 0x61 || wasmBytes[2] !== 0x73 || wasmBytes[3] !== 0x6d) {
		throw new Error("Invalid QuickJS Wasm magic header");
	}
	const wasmSha256 = createHash("sha256").update(wasmBytes).digest("hex");

	// Atomically publish validated artifacts only after all gates pass.
	await rename(tmpEngineURL, finalEngineURL);
	await rename(tmpWasmURL, finalWasmURL);

	const html = `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' abook-pi: 'wasm-unsafe-eval'; connect-src abook-pi:; style-src 'none'; img-src 'none'; frame-src 'none'; object-src 'none';">
<title>ABook pi-mobile engine</title>
</head>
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
		wasmFile: "quickjs.wasm",
		wasmPackageVersion: quickjsPkg.version,
		wasmBytes: wasmBytes.length,
		wasmSha256,
		packages: [...packages].sort(),
	};
	await writeFile(new URL("bundle-manifest.json", outdir), `${JSON.stringify(manifest, null, 2)}\n`, "utf8");
	console.log(
		`Built dist/engine.js (${(manifest.bundleBytes / 1024).toFixed(1)} KiB) + dist/quickjs.wasm (${(manifest.wasmBytes / 1024).toFixed(1)} KiB), packages: ${manifest.packages.join(", ")}`,
	);
} catch (error) {
	await rm(tmpEngineURL, { force: true });
	await rm(finalEngineURL, { force: true });
	await rm(tmpWasmURL, { force: true });
	await rm(finalWasmURL, { force: true });
	await rm(new URL("index.html", outdir), { force: true });
	throw error;
}
