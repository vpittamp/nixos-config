# Choose and verify a Workflow Builder MCP connection

Use this for an agent's external provider tools, Chat configuration, MCP Studio or a
workflow whose published agent cannot use a selected tool.

## Start with the caller

1. Call `get_workflow_context`. Confirm the user, workspace, scopes and any
   session attachment. The workspace slug resolves to the owning project.
   Never supply your own user, project or transport session as authority.
2. Call `chat_catalog` with `{"view":"mcp"}`. A fresh `tools/list` should
   advertise this argument. Reconnect a long-lived client after deployment
   if its schemas are stale. Use the default catalog for skills, models,
   agents, repository credentials, generated actions and packs.
3. Choose one ready connection per installation by ID, provider, mode and
   intended account. If several fit, ask which ID to use before changing
   anything. A catalog release identifies the software. A connection binds
   a release to an identity, configuration and tool grant.

| Connection mode | Who acts at the provider | Who can run it |
| --- | --- | --- |
| `personal` | The owner's provider account | That member alone, even on a shared agent |
| `workspace` | Service account explicitly shared by an admin | Authorized workspace members |
| `platform` | App supplied by the reviewed release | Authorized workspace members |
| `anonymous` | No upstream credential | Authorized workspace members |

If missing, open **MCP connections** at `/workspaces/<slug>/mcp`. Check the signed-in
user, pending discovery, disabled or expired installations, rebind requests
and empty grants. In **Studio**, choose an admitted release, enter credentials
only in secure fields, review tools and activate. For **Reconnect**, open a
fresh draft for the existing ID. Drafts and their history are private to one
member in one workspace. Replacing a deleted connection requires updating
all selections. Check **Access details** for direct agent and workflow
references and inspect indirect calls separately.

## Choose the smallest grant

Use raw names from the connection's `allowedTools`. `discoveredCount` can
be larger. The package may only narrow the grant. Use distinct names and
select each ID once. Avoid wildcards.

| Operation | Argument |
| --- | --- |
| `create_agent` | `"mcpServers":[{"name":"repo","connectionId":"<id>","allowedTools":["issue_read"]}]` |
| `chat_start_session`, `chat_apply_changes` or `agent_apply_changes` | Encode `[{"kind":"add_mcp","entry":{"name":"repo","connectionId":"<id>","tools":["issue_read"]}}]` as the string `mutationsJson` |
| Disable all tools on an existing selection | Encode `[{"kind":"set_mcp_tools","name":"repo","tools":[]}]` |
| Detach an existing selection | Encode `[{"kind":"remove_mcp","name":"repo"}]` |

Use the exact names and ID available to the caller. An explicit empty list
grants nothing. Omission on add or create follows the connection grant,
including future changes. Use `tools: null` in Chat to resume following it.
`agent_apply_changes` targets a published live-editable agent by `agentId`.
Inspect `tracked[]` for updates to tracking sessions. Pinned sessions keep
their version. `chat_apply_changes` targets one chat session by `sessionId`.

For APM, declare the name and tool list in `dependencies.mcp`. Map its name
to the ID in `runtime.connectionBindings`. Confirm that
`runtime.runtimeOverridePolicy.allowCredentialBinding` permits the binding.
Use `preflight_agent_config` with `definitionJson` before publishing a
candidate. Workflows select the published agent. A shared workflow needs
access for the execution's user.

## Verify what happened

- Check `mcp:resolution` for an inaccessible connection and
  `mcp-tools:<connectionId>` for explicitly requested names excluded by the
  grant. Both fail preflight. Check the acting user and refresh the catalog
  before editing the selection. An intentional empty list stays valid.
  Publishing and launching have their own checks.
- For a published agent inspect
  `get_agent_effective_config`, `mcpResolutionError`, `warnings`,
  `connectionId`, `toolAllowlist.effective` and `missingTools`. An empty
  intersection omits that server. Match by ID since runtime names can change.
- Discovery proves the tool list. `lastToolSuccess` proves one Studio call.
  An entered account label is a hint. Look for `verifiedRead.verifiedAccount`
  in the catalog or `lastVerifiedRead` in effective config for provider
  identity evidence. Use an approved identity read such as GitHub
  `get_me` only if the binding and grant include it. Respect provider
  scopes. Review a sample's effects before calling it and never retry an
  uncertain write blindly.
- With a detached workspace client, use `list_workspace_agents`,
  `list_chat_sessions` and `get_chat_session_tools` for observed tools in
  your Chat session. Incomplete discovery leaves availability unknown.
  Compare the pinned version and execution trace. Preflight does not call
  the MCP provider.

For a saved connection, compare its release name, version and digest with
the current catalog. An enabled installation can still refer to an unavailable
release. Inspect the tool receipt even on HTTP 200. If it reports
`mcp_release_changed`, check the current binding and consumer scope before
proposing a rebind. Do not silently move credentials to a different endpoint.
A successful Studio read establishes the Studio path. To verify the agent
path, check the session inventory and the result of an authorized read
from that session with the same binding and grant.

## Keep credentials separate

- Workflow MCP uses a workspace API key or a platform-authorized session.
  Remote HTTPS tools run through the native BFF proxy. The BFF issues execution
  capabilities under the selected binding. Never paste credentials, headers
  or arbitrary endpoints into an agent. Only the browser preset accepts its
  exact catalog URL on these authoring surfaces.
- Browser sign-in and approved 1Password autofill belong to the execution
  browser. Activepieces uses app connections for workflow actions.
  See [Credential stores and API credentials](credentials.md) for the
  `credentials_*` tools for generated actions. Declare generated
  actions under `actions` or `dependencies.actions`. A `gen_*` tool name,
  repository credential, email account or skill cannot grant MCP access.
- Check `docs/mcp-platform.md`, `docs/mcp-agent-workflows.md`,
  `docs/mcp-setup-assistant.md` and `docs/effective-agent-config.md` in
  Workflow Builder. Check the reviewed catalog in
  `src/lib/server/application/adapters/native-mcp-catalog.ts`.


## Configure a conversation

Open **Chat → Configure** or use `?session=<id>&drawer=configure` on the chat
route. Review the account, connection ID and tools. Editing a published
agent creates a private copy for this conversation. **Save as agent** publishes
a new definition. **Update saved agent** requires a separate review and affects
sessions tracking the published agent.

Use `chat_get_session` and `chat_apply_changes` for live edits on Mastra and
Dapr Agents. To preview a natural-language edit, call `chat_copilot` with
`apply: false`, inspect the exact mutations and submit only approved changes.
For other runtimes, configure the saved agent before starting a new chat.

To verify a live attachment, use one approved read-only tool. Check the
revision in `session.config_applied`. Dapr Agents can apply while idle.
Mastra can apply on the next prompt. A saved revision can precede runtime
application. Match `agent.tool_use` to a successful `agent.tool_result` by
call ID and check the returned value. For an echo test use a unique input.
A model can repeat that input without calling a tool.

For a removal test, detach the entry with `remove_mcp` and send a new prompt.
Check the new revision, absence of the connection in `chat_get_session`
and absence of calls to that server after the change. Internal platform
tools can remain available. If a long-running client still advertises
`lab_catalog`, reconnect for a fresh tool list.

Use `chat_branch_session` to compare experiments. Preserve session history
unless discard is explicitly intended.
