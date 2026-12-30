import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import * as esbuild from "esbuild";

const __filename = fileURLToPath(import.meta.url);
const rootDir = path.dirname(__filename);
const repoRoot = path.resolve(rootDir, "..");
const outDir = path.join(repoRoot, "Rede", "macOS", "Editor", "Web");

function findPackageRoot(inputPath) {
  let dir = path.dirname(path.resolve(rootDir, inputPath));
  const nodeModulesDir = path.join(rootDir, "node_modules");
  while (dir.startsWith(nodeModulesDir) && dir !== nodeModulesDir) {
    const pkgJsonPath = path.join(dir, "package.json");
    if (fs.existsSync(pkgJsonPath)) {
      return dir;
    }
    dir = path.dirname(dir);
  }
  return null;
}

function readLicenseText(pkgDir) {
  const candidates = ["LICENSE", "LICENSE.md", "LICENSE.txt", "LICENCE", "LICENCE.md"];
  for (const candidate of candidates) {
    const full = path.join(pkgDir, candidate);
    if (fs.existsSync(full)) {
      return fs.readFileSync(full, "utf8").trim();
    }
  }
  return null;
}

function generateLicensesFile(metafile) {
  const packageDirs = new Set();
  for (const input of Object.keys(metafile.inputs)) {
    const abs = path.resolve(rootDir, input);
    if (abs.includes(`${path.sep}node_modules${path.sep}`)) {
      const pkgDir = findPackageRoot(input);
      if (pkgDir) {
        packageDirs.add(pkgDir);
      }
    }
  }

  const packages = Array.from(packageDirs)
    .map((pkgDir) => {
      const pkgJson = JSON.parse(fs.readFileSync(path.join(pkgDir, "package.json"), "utf8"));
      return {
        name: pkgJson.name ?? path.basename(pkgDir),
        version: pkgJson.version ?? "unknown",
        license: typeof pkgJson.license === "string" ? pkgJson.license : "See license text",
        homepage: pkgJson.homepage ?? pkgJson.repository?.url ?? "",
        licenseText: readLicenseText(pkgDir),
      };
    })
    .sort((a, b) => a.name.localeCompare(b.name));

  const sections = [
    "Third-Party Licenses for Rede macOS EPUB Editor Web Bundle",
    "==========================================================",
    "",
    `Bundled packages (${packages.length}):`,
    ...packages.map((p) => `- ${p.name}@${p.version} (${p.license})`),
    "",
  ];

  for (const pkg of packages) {
    sections.push("--------------------------------------------------------------------------------");
    sections.push(`${pkg.name}@${pkg.version}`);
    sections.push(`License: ${pkg.license}`);
    if (pkg.homepage) {
      sections.push(`Source: ${pkg.homepage}`);
    }
    sections.push("");
    sections.push(pkg.licenseText ?? "(No standalone LICENSE file included in package)");
    sections.push("");
  }

  return `${sections.join("\n").trimEnd()}\n`;
}

async function build() {
  fs.mkdirSync(outDir, { recursive: true });

  const jsResult = await esbuild.build({
    entryPoints: [path.join(rootDir, "src", "main.ts")],
    bundle: true,
    format: "iife",
    platform: "browser",
    target: ["safari17"],
    minify: true,
    sourcemap: false,
    metafile: true,
    absWorkingDir: rootDir,
    outfile: path.join(outDir, "epub-editor.js"),
    legalComments: "none",
  });

  await esbuild.build({
    entryPoints: [path.join(rootDir, "src", "styles.css")],
    bundle: true,
    minify: true,
    sourcemap: false,
    absWorkingDir: rootDir,
    outfile: path.join(outDir, "epub-editor.css"),
  });

  fs.copyFileSync(
    path.join(rootDir, "src", "index.html"),
    path.join(outDir, "epub-editor.html"),
  );

  const licenses = generateLicensesFile(jsResult.metafile);
  fs.writeFileSync(path.join(outDir, "epub-editor-licenses.txt"), licenses, "utf8");

  const jsSize = fs.statSync(path.join(outDir, "epub-editor.js")).size;
  const cssSize = fs.statSync(path.join(outDir, "epub-editor.css")).size;
  const htmlSize = fs.statSync(path.join(outDir, "epub-editor.html")).size;
  const licSize = fs.statSync(path.join(outDir, "epub-editor-licenses.txt")).size;

  console.log(
    `Built Rede EPUB Editor Web bundle -> ${path.relative(repoRoot, outDir)}:\n` +
      `  epub-editor.html         ${htmlSize} B\n` +
      `  epub-editor.js           ${(jsSize / 1024).toFixed(1)} KB\n` +
      `  epub-editor.css          ${(cssSize / 1024).toFixed(1)} KB\n` +
      `  epub-editor-licenses.txt ${(licSize / 1024).toFixed(1)} KB`,
  );
}

build().catch((error) => {
  console.error(error);
  process.exit(1);
});
