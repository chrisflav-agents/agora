// Generates src/schema.ts from docs/openapi.yaml with openapi-typescript, plus a named alias for
// every component schema (`Snapshot`, `Order`, …), so the SDK's types cannot drift from the
// specification (docs/design.md §11). `npm run gen:api` regenerates it; CI runs `npm run check:api`.
import { readFile, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import openapiTS, { astToString } from "openapi-typescript";

const spec = new URL("../../../docs/openapi.yaml", import.meta.url);
const target = new URL("../src/schema.ts", import.meta.url);

const ast = await openapiTS(spec, { defaultNonNullable: false });
const body = astToString(ast);
const names = [...body.matchAll(/^ {8}([A-Za-z][A-Za-z0-9]*): /gm)];
// the component schema names: the keys of `components.schemas`
const start = body.indexOf("export interface components {");
const schemasStart = body.indexOf("    schemas: {", start);
const schemasEnd = body.indexOf("\n    };", schemasStart);
const schemaNames = names
  .filter((m) => m.index > schemasStart && m.index < schemasEnd)
  .map((m) => m[1]);
const aliases = schemaNames
  .map((n) => `export type ${n} = components["schemas"]["${n}"];`)
  .join("\n");
const generated =
  "// Generated from docs/openapi.yaml by `npm run gen:api` (openapi-typescript). Do not edit.\n" +
  "/* eslint-disable */\n\n" +
  body +
  "\n// Named aliases of the component schemas.\n" +
  aliases +
  "\n";

if (process.argv.includes("--write")) {
  await writeFile(target, generated);
  console.log(`wrote ${fileURLToPath(target)}`);
} else {
  const current = await readFile(target, "utf8").catch(() => "");
  if (current !== generated) {
    console.error("src/schema.ts does not match docs/openapi.yaml; run `npm run gen:api`.");
    process.exit(1);
  }
  console.log("src/schema.ts matches docs/openapi.yaml");
}
