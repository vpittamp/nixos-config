# Author a workflow with an agent or an app action

Start with `get_workflow_context` and `get_workflow_script_spec`. A workspace
API key selects the project. An attached session supplies authorized goal,
trace and lineage context. Never pass a session ID to select the owner.

| Intent | How to author it |
| --- | --- |
| Ask a published agent | Look up a published APM package in the workspace. Use `await agent(prompt, { agent: slug })`. Configure provider tools on that package with [explicit connection IDs](mcp-connections.md). |
| Invoke a workflow action | Inspect `list_available_actions` for the exact slug and schema. Use `await action(slug, input, { connection })` when the action needs an app connection. |
| Run commands in an agent workspace | Call a published agent with the required workspace and tools. Inspect the execution and the agent session for the actual files and result. |
| Work on a live preview | Follow `preview-environments` for a host-owned DevelopmentRun and verify source sync before testing. |
| Watch a browser | Open the live preview on the agent session. Use the supported execution browser actions for checkpoints, reverts, receipts or finalization. |

## Migrate saved scripts

Use `list_available_actions` in the authenticated project. Remove
`workspace/*` and `openshell/*` action calls. Changing a connection, granting
another tool or adding a token cannot restore an absent dispatcher. Keep
preview source leases and Workflow MCP workspace tools separate from the
retired script calls.

Only `browser/checkpoint`, `browser/revert`, `browser/demo-receipt` and
`browser/finalize` remain in the browser action family. Inspect each
schema and confirm availability before calling it. For interactive browser
tools, check the session's browser capabilities. For coding evaluations
follow `evaluations` and select a compatible workflow ID in the same project.

When migrating an old script, replace CLI launch steps with a published
agent call. Remove execution preview start and stop steps. The runtime
owns the internal agent dispatch. Never call `durable/run` as an action.
Validate the exported literal `meta` and full script with
`validate_workflow_script` before saving. A direct client with write
access uses `save_workflow_script` by name. Confirm the returned ID.
For duplicate names use the specific workflow's editor. When a run is
requested, call `run_workflow_script` and check its trace and visible result.

## Editor assistance

Save local edits before opening **AI Author** on a saved dynamic script.
The published `workflow-script-author` reads context, inspects the script
spec and actions, and validates scripts. It cannot save, run or use a
connected provider. **Review in editor** validates the proposed script
and loads an unsaved draft. Review the changes and save explicitly.
On an existing run, **Ask the trace** uses the read-only
`trace-deep-analysis-agent` after checking access to the execution.
A chat response proves neither a save nor a successful provider call.
