import { assertEquals } from "jsr:@std/assert";
import { buildHerdrProxyEvent, createHerdrProxyEventFilter } from "./herdr-proxy.ts";

Deno.test("buildHerdrProxyEvent emits compact payload for Herdr events", () => {
  const event = buildHerdrProxyEvent({
    event_type: "herdr.changed",
    generation: 12,
    snapshot_version: 12,
    session_generation: 21,
    focus_generation: 31,
    changed_keys: ["focus_state", "active_ai_sessions", "herdr"],
    timestamp: 123.5,
    payload: {
      schema_version: "i3pm.dashboard.v2",
      generation: 12,
      snapshot_version: 12,
      session_generation: 21,
      focus_generation: 31,
      focus_state: { current_herdr_pane_id: "pane-a" },
      active_ai_sessions: [{ session_key: "session-a" }],
      herdr: { local_herdr_generation: 4 },
      projects: [{ name: "not-proxied" }],
    },
  });

  assertEquals(event, {
    schema_version: "i3pm.herdr_proxy.event.v1",
    protocol_version: 1,
    event_type: "herdr.changed",
    generation: 12,
    snapshot_version: 12,
    session_generation: 21,
    focus_generation: 31,
    changed_keys: ["focus_state", "active_ai_sessions", "herdr"],
    timestamp: 123.5,
    payload: {
      schema_version: "i3pm.dashboard.v2",
      generation: 12,
      snapshot_version: 12,
      session_generation: 21,
      focus_generation: 31,
      focus_state: { current_herdr_pane_id: "pane-a" },
      active_ai_sessions: [{ session_key: "session-a" }],
      herdr: { local_herdr_generation: 4 },
    },
  });
});

Deno.test("buildHerdrProxyEvent filters unrelated dashboard events", () => {
  const event = buildHerdrProxyEvent({
    event_type: "display.changed",
    generation: 12,
    changed_keys: ["outputs"],
    payload: { outputs: [{ name: "eDP-1" }] },
  });

  assertEquals(event, null);
});

Deno.test("buildHerdrProxyEvent filters unrelated focus-only window events", () => {
  const event = buildHerdrProxyEvent({
    event_type: "focus.changed",
    generation: 12,
    changed_keys: ["focus_state"],
    payload: {
      focus_state: {
        current_window_id: 1001,
        focused_workspace: "2",
      },
    },
  });

  assertEquals(event, null);
});

Deno.test("buildHerdrProxyEvent keeps focus-only Herdr events", () => {
  const event = buildHerdrProxyEvent({
    event_type: "focus.changed",
    generation: 12,
    changed_keys: ["focus_state"],
    timestamp: 123.5,
    payload: {
      focus_state: {
        current_herdr_pane_id: "pane-a",
      },
    },
  });

  assertEquals(event?.payload, {
    focus_state: {
      current_herdr_pane_id: "pane-a",
    },
  });
});

Deno.test("buildHerdrProxyEvent tolerates missing daemon payload", () => {
  const event = buildHerdrProxyEvent({
    event_type: "session.changed",
    generation: 12,
    changed_keys: ["active_ai_sessions"],
    timestamp: 123.5,
  });

  assertEquals(event, {
    schema_version: "i3pm.herdr_proxy.event.v1",
    protocol_version: 1,
    event_type: "session.changed",
    generation: 12,
    snapshot_version: 12,
    session_generation: 0,
    focus_generation: 0,
    changed_keys: ["active_ai_sessions"],
    timestamp: 123.5,
    payload: {},
  });
});

Deno.test("buildHerdrProxyEvent drops sessions this daemon considers remote", () => {
  // A daemon that aggregates its own remotes emits a MERGED session list.
  // Forwarding rows with is_current_host=false re-attributes other hosts'
  // sessions to this proxy's target downstream (cross-host duplication).
  const event = buildHerdrProxyEvent({
    event_type: "session.changed",
    generation: 12,
    changed_keys: ["active_ai_sessions"],
    timestamp: 123.5,
    payload: {
      active_ai_sessions: [
        { session_key: "herdr:pane:w1:p1", is_current_host: true },
        { session_key: "herdr:ryzen:pane:wB:p6", is_current_host: false },
        { session_key: "legacy-row-no-host-field" },
      ],
    },
  });

  assertEquals(
    (event?.payload as Record<string, unknown>).active_ai_sessions,
    [
      { session_key: "herdr:pane:w1:p1", is_current_host: true },
      { session_key: "legacy-row-no-host-field" },
    ],
  );
});

Deno.test("buildHerdrProxyEvent strips remote spaces, hosts, errors, and remote_herdr_generation", () => {
  const event = buildHerdrProxyEvent({
    event_type: "herdr.changed",
    generation: 20,
    changed_keys: ["herdr"],
    timestamp: 123.5,
    payload: {
      herdr: {
        local_herdr_generation: 7,
        remote_herdr_generation: { thinkpad: 999, surface: 888 },
        spaces: [
          { space_key: "local", is_current_host: true },
          { space_key: "remote", is_current_host: false },
        ],
        hosts: [
          { host: "ryzen", is_current_host: true },
          { host: "surface", is_current_host: false },
        ],
        errors: [
          { error: "local-err" },
          { error: "remote-err", remote: true },
        ],
      },
    },
  });

  const herdr = (event?.payload as Record<string, unknown>).herdr as Record<string, unknown>;
  assertEquals(herdr, {
    local_herdr_generation: 7,
    spaces: [{ space_key: "local", is_current_host: true }],
    hosts: [{ host: "ryzen", is_current_host: true }],
    errors: [{ error: "local-err" }],
  });
});

Deno.test("createHerdrProxyEventFilter suppresses remote-only echo events", () => {
  const filter = createHerdrProxyEventFilter();
  const makeEvent = (globalGen: number, gitAge: number, localGen = 10, status = "working") => ({
    event_type: "herdr.changed",
    generation: globalGen,
    snapshot_version: globalGen,
    changed_keys: ["focus_state", "active_ai_sessions", "herdr"],
    timestamp: 1000 + globalGen,
    payload: {
      focus_state: { generation: globalGen, current_herdr_pane_id: "" },
      active_ai_sessions: [
        {
          session_key: "herdr:pane:w1:p1",
          is_current_host: true,
          agent_status: status,
          git_tooltip: `Snapshot: fresh (${gitAge}s old)`,
          git_snapshot: { age_seconds: gitAge, freshness: "fresh" },
        },
        {
          session_key: "herdr:surface:pane:w2:p1",
          is_current_host: false,
          agent_status: `remote-churn-${globalGen}`,
        },
      ],
      herdr: {
        local_herdr_generation: localGen,
        remote_herdr_generation: { surface: globalGen },
      },
    },
  });

  // First event emits.
  const first = filter(makeEvent(100, 4));
  assertEquals(first !== null, true);

  // Echo caused only by remote host update + git age tick -> suppressed.
  const second = filter(makeEvent(101, 5));
  assertEquals(second, null);

  // Real local Herdr change -> emitted.
  const third = filter(makeEvent(102, 6, 11, "idle"));
  assertEquals(third !== null, true);
});
