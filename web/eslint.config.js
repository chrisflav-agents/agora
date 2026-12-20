import js from "@eslint/js";
import reactHooks from "eslint-plugin-react-hooks";
import globals from "globals";
import tseslint from "typescript-eslint";

export default tseslint.config(
  { ignores: ["dist", "coverage", "src/api/schema.d.ts"] },
  {
    files: ["**/*.{ts,tsx,js}"],
    extends: [js.configs.recommended, ...tseslint.configs.strict],
    languageOptions: {
      ecmaVersion: 2023,
      globals: globals.browser,
    },
    plugins: { "react-hooks": reactHooks },
    rules: {
      ...reactHooks.configs.recommended.rules,
      // With `noUncheckedIndexedAccess` (tsconfig.json) every indexed read is `T | undefined`, also
      // after a bounds check (`xs[xs.length - 1]` of a non-empty array); `!` states that check.
      "@typescript-eslint/no-non-null-assertion": "off",
    },
  },
);
