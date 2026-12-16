import globals from "globals";

// Rules shared by the app and test code; blocks below add only what
// genuinely differs (globals, module system, extra app rules).
const sharedRules = {
  "no-unused-vars": ["error", { argsIgnorePattern: "^_" }],
  "no-undef": "error",
  quotes: ["error", "double", { avoidEscape: true }],
};

export default [
  {
    ignores: ["_site/**", "node_modules/**", "vendor/**", "src_templates/**"],
  },
  {
    files: ["assets/js/**/*.js"],
    languageOptions: {
      ecmaVersion: "latest",
      sourceType: "script",
      globals: globals.browser,
    },
    rules: {
      ...sharedRules,
      eqeqeq: ["error", "smart"],
      "no-var": "error",
      "prefer-const": "error",
    },
  },
  {
    files: ["test/**/*.js"],
    languageOptions: {
      ecmaVersion: "latest",
      sourceType: "commonjs",
      globals: globals.node,
    },
    rules: { ...sharedRules },
  },
];
