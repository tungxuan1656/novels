import { createHash } from "node:crypto";
import { mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import { build } from "esbuild";
import { validateBundleOutput } from "./bundle-gate.mjs";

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

	const emittedJS = await readFile(tmpEngineURL, "utf8");
	validateBundleOutput({
		metafile: result.metafile,
		warnings: result.warnings,
		emittedJS,
	});
	const inputPaths = Object.keys(result.metafile.inputs);

	// Atomically publish validated artifacts only after all gates pass.
	await rename(tmpEngineURL, finalEngineURL);

	const html = `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' abook-pi:; connect-src abook-pi:; style-src 'none'; img-src 'none'; frame-src 'none'; object-src 'none';">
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
