// `swift sdk install <url>` sometimes aborts after it has installed the SDK (#61), so download it here and give Swift a file.
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";

const { SWIFT_SDK_URL: url, SWIFT_SDK_CHECKSUM: expected } = process.env;

const response = await fetch(url);
if (!response.ok) throw new Error(`${url}: ${response.status}`);
const archive = Buffer.from(await response.arrayBuffer());

// Swift checks a checksum only for a URL.
const actual = createHash("sha256").update(archive).digest("hex");
if (actual !== expected) throw new Error(`checksum of ${url}: expected ${expected}, got ${actual}`);

const directory = await mkdtemp(join(tmpdir(), "swift-sdk-"));
const file = join(directory, basename(new URL(url).pathname));
await writeFile(file, archive);
const { status, signal, error } = spawnSync("swift", ["sdk", "install", file], { stdio: "inherit" });
await rm(directory, { recursive: true });
if (error) throw error;
if (status !== 0) throw new Error(`swift sdk install: ${signal ?? status}`);
