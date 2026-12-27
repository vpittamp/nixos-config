# Coordinate project threads

Call `get_workflow_context` to confirm the workspace. Read the current
project with `get_chat_project` before steering an existing lead. Use
`docs/chat-projects.md` and the Chat guide in `docs/chat-configuration.md`
for the current contract.

- The project gives a lead and its members different instructions and
  permissions. They can share an agent or use different agents. Check
  the selected versions and any role-specific model and effort settings.
- Match the user's intent. For a plan, ask the lead to wait for approval.
  When authorized to delegate, explicitly request durable project threads,
  give each a scope and expected evidence, and state any concurrency and
  read-only limits. With `create_chat_project` put the request in
  `initialMessage`. Use `send_chat_project_message` for follow-ups.
  A request to open a blank session does not authorize sending a prompt.
- The lead can use `spawn_teammate` and send related work to existing
  members. Check membership before retrying a launch. Verify separate
  session IDs and actual worker results. A suggested thread or local
  subagent alone does not establish project membership.
- Check current instructions and the running generation separately. A
  confirmed Codex lead restart loads the current instructions and recent
  messages. Inspect queued work and decisions before a restart. Afterward
  verify the lead responds and existing workers retain their sessions and
  runtime instances. A retained transcript alone cannot prove runtime health.
- Distinguish an idle notification, a completed task and a successful tool
  result. For provider access, use [connection checks](mcp-connections.md).
