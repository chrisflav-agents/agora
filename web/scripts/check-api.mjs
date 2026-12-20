// Checks that src/api/schema.d.ts is what openapi-typescript generates from docs/openapi.yaml,
// so the typed API client cannot drift from the specification (docs/design.md §8.1).
// `npm run gen:api` regenerates it; CI runs this check.
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import openapiTS, { astToString } from "openapi-typescript";

const spec = new URL("../../docs/openapi.yaml", import.meta.url);
const target = new URL("../src/api/schema.d.ts", import.meta.url);

const header = "// Generated from docs/openapi.yaml by `npm run gen:api` (openapi-typescript). Do not edit.\n\n";
const generated = header + astToString(await openapiTS(spec, { defaultNonNullable: false }));

if (process.argv.includes("--write")) {
  const { writeFile } = await import("node:fs/promises");
  await writeFile(target, generated);
  console.log(`wrote ${fileURLToPath(target)}`);
} else {
  const current = await readFile(target, "utf8").catch(() => "");
  if (current !== generated) {
    console.error("src/api/schema.d.ts does not match docs/openapi.yaml; run `npm run gen:api`.");
    process.exit(1);
  }
  console.log("src/api/schema.d.ts matches docs/openapi.yaml");
}
