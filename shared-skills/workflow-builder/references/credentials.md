# Choose the credential for the operation

Call `get_workflow_context` and check the acting user, workspace and scopes.
Keep secrets out of tool arguments, prompts, packages, scripts and logs.

| Operation | Where to configure it | Reference to use |
| --- | --- | --- |
| Give an agent external MCP tools | **MCP connections → Studio** | Use [the connection ID and approved tools](mcp-connections.md) from `chat_catalog` with `{"view":"mcp"}`. |
| Call an app action | **Integrations** | Inspect the action's schema and use the app connection it expects. |
| Use a generated action | **API credentials** | Find a compatible `externalId` using `credentials_list` with `actionSlug`. |
| Store a repository or custom tool secret | **Credentials** | Copy **Store ID** and **Credential ID** from the same store. A repository must also be attached to the session. |

## Scope and ownership

A new store belongs to the current workspace. Members can use and manage
its entries. Choose **Shared across workspaces** to see organization-wide
stores. Members across the organization can use those secrets. Only the
creator can edit them. Confirm the intended audience before sharing.
For the store API, omitting `projectId` uses the authenticated workspace,
a named project requires membership and explicit JSON `null` requests
organization-wide sharing. An absent workspace cannot grant that scope.

## Connect a generated action

1. Inspect `credentials_list` with the action slug and optional version.
   Check host, scheme, active status and required scopes. Check
   `credentials_usage` for published agent references before a change.
2. For user OAuth, sign in through **API credentials → Add credential**.
   For supported store-based schemes, call `credentials_list` without
   `actionSlug` and select a matching `vaultCredentials[]` pair. Pass
   `vaultId` and `credentialId` to `credentials_create` with the scheme,
   display name and smallest required set of bare hosts.
3. Use `credentials_verify` with the API credential's `externalId` to run
   a live read-only probe. Use that ID for `connection` in an action call,
   or `credential` in Chat's `add_action`. A host default affects other calls
   in the workspace. Set it only when that scope is intended.

## Change or end access

- `credentials_rotate` needs the existing `externalId` and a new store
  reference. It keeps the ID, hosts and scheme. Verify it after rotation.
- Archiving a source store or entry stops future lookups. Previously
  issued API credentials are separate. Use `credentials_revoke` to remove
  one from the workspace. Rotation and deletion request cache invalidation.
  A proxy that misses the request can keep the previous value until expiry,
  normally up to 60 seconds. Revoke at the provider to end upstream access.
- For an MCP account, use Studio's **Reconnect** on the existing connection
  and verify the tools under the execution user. Editing an API credential,
  app account or credential store leaves that MCP connection unchanged.

See `docs/credential-boundary.md` and `docs/workflow-mcp-server.md` in
Workflow Builder for request fields and execution boundaries.
