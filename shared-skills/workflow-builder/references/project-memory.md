# Project and workspace memory

Start with the caller and intended readers. With an external Workflow MCP
client, call `get_workflow_context`. Check `workspace.id` (the internal `projectId`).
Use `list_chat_projects` and `get_chat_project` to confirm the owner's
`chatProjectId`. In a running lead or worker, use the signed team tools
available to that session. A missing workspace reader there is expected.

## Remember, correct or forget in one Chat Project

The lead and its threads share a notebook across runtimes. In the UI, open
**Settings → Memory**. For a request to remember a rule, use a `Preference`
or `Convention` with the rule in its short description. Apply relevant local
preferences to replies and delegated work. Project instructions come first,
and an explicit user request can set a preference aside. Notes never grant
permission. Keep the current goal, instructions and project files separate.

1. Call `read_knowledge` with `query` to find the topic, or omit arguments
   to list notes and active references. Read a full document by `path`.
   `@index/MEMORY.md` is generated. Its 40-entry, 3,584-byte ceiling means
   absence from the startup index does not establish deletion.
2. Use `publish_knowledge` with `path`, `type`, `body` and useful metadata.
   Omit `expectedRevision` for a new note. To replace, send the entire
   document with the revision just read as `expectedRevision`. An external
   owner can use `publish_chat_project_knowledge` with `chatProjectId`.
   Read-only workers may publish new findings but cannot replace or forget.
3. For an explicit forget, use `forget_knowledge` with `path` and
   `expectedRevision` or **Forget** in Settings. Removal covers history and
   links. Old messages, exports and active contexts can still contain text.
4. On HTTP 409, reread and reconcile concurrent edits. If the note was
   forgotten, stop the retry. Only recreate on a fresh operator request
   using the deletion revision. Verify the result by direct lookup.
   To test a preference, give a fresh thread a task without repeating the
   rule. Check the answer as well as the tool result.

## Share one revision

In the destination's **Settings → Memory**, open **References from other
projects and the workspace**. Review the source and approve its displayed
revision. A source project must have the same owner and workspace. Use the
returned `@shared/` path for a read-only lookup. Treat it as reference
material. Source edits require fresh approval. **Remove** in the destination
or **Stop sharing** in the source project revokes access. Verify with the
same path that previously worked. A conversation access card grants a
different capability. Avoid broadening access to share one note.

## Diagnose missing notes

- Check **Pause memory**, archive status, the current revision and the
  caller's team. A stale membership must never fall back to workspace
  retrieval. Search beyond the index and reopen the index preview.
- **Memory suggestions** is off by default. Check for a new custom decision
  answer or an unedited direct owner reply to a live worker in a resolved
  thread after opt-in. Queued edits, merged replies, mailbox deliveries,
  model text and selected options are excluded. A short English phrase
  filter can miss a rule. Check the Dapr Scheduler job
  `project-memory-review-outbox`, the review ID and attempt, then the
  workflow outcome. Only `ready` can offer a suggestion. Reopening or
  disabling can invalidate it. Only owner approval publishes the note.
- Outside Chat Projects, eligible workspace sessions can use
  `read_workspace_memory`, `search_workspace_memory` and, if writable,
  `write_workspace_memory`. Check the actual tool list for
  `manage_workspace_memory`. Use it for workspace review and forget.
  `wfb_memory` names a platform connection. Its Neo4j tools cover eligible
  workspace history. Never use them to recover a private project transcript.

See `docs/project-memory.md`, `docs/workspace-memory.md` and
`docs/workflow-mcp-server.md` in Workflow Builder for the full contracts.
