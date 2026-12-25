\# Shader Pack Development Rules (Iris / GLSL)

\- \*\*Target Platform:\*\* Minecraft Java with Iris Shaders (OpenGL / GLSL `#version 330 compatibility` / `#version 430` compute). OptiFine compatibility is NOT required.

\- \*\*Strict Syntax \& Buffer Safety:\*\* 

&#x20; - Do NOT alter existing `colortex0`–`colortex15` assignments, SSBO bindings, or custom image layouts unless explicitly asked.

&#x20; - Always verify `#include` paths relative to `/shaders` and check that all new uniform variables are declared properly and exposed in `shaders.properties` and `shaders/lang/en\_us.lang`.

&#x20; - DO NOT read unescessary files, only read, and write what is required to by the given instructions/prompt.

\- \*\*Workflow (No Live GPU Testing Available):\*\*

&#x20; - Work strictly one feature at a time on a clean git commit.

&#x20; - After every edit, inspect the modified `.glsl`, `.fsh`, `.vsh`, and `.csh` files for syntax errors, mismatched types (`vec3` vs `vec4`), undefined macros, or missing semicolons.

&#x20; - Check if the repository's `/scripts` or `/tests` folder has any validation scripts and run them if possible.

## Workflow & Planning Rules
- **CRITICAL — Plan Before Editing:** Before creating, modifying, or deleting any files (or running state-changing shell commands), you MUST first inspect the relevant files and output a concise step-by-step edit plan.
- List the exact file paths you intend to touch, summarize the changes for each, and highlight any risks or edge cases.
- **STOP after presenting the plan.** Do not invoke `edit`, `write_file`, or state-changing tools until the user explicitly replies to approve the plan.
- **REMOTE SYNC — Ask Before Pushing:** You may commit locally whenever needed or prompted, but ALWAYS ask the user before pushing to the remote repository: https://github.com/ScoutV41/HalationPT. When a push is approved, push to `main` unless the user states otherwise.




